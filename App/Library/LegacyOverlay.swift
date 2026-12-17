import AVFoundation
import CoreGraphics
import CoreImage
import CoreVideo
import Foundation
import OverlayCodec

/// The legacy pack clips are silent. Each operation owns its decoder from open to close.
enum LegacyOverlay {
    private enum Failure: LocalizedError {
        case invalidClip, encode, stalled

        var errorDescription: String? {
            switch self {
            case .invalidClip: return "The legacy overlay is damaged or has an unsupported format."
            case .encode: return "The legacy overlay could not be saved as an MP4."
            case .stalled: return "The video encoder stopped responding. Try again."
            }
        }
    }

    private final class Decoder {
        let handle: UnsafeMutableRawPointer
        let width: Int
        let height: Int
        let frameUS: Int64

        init(_ url: URL) throws {
            guard url.isFileURL, let handle = url.withUnsafeFileSystemRepresentation({ awi_overlay_open($0) })
            else { throw Failure.invalidClip }
            let width = Int(awi_overlay_width(handle))
            let height = Int(awi_overlay_height(handle))
            let frameUS = awi_overlay_frame_us(handle)
            guard (2...1920).contains(width), (2...1080).contains(height),
                  width.isMultiple(of: 2), height.isMultiple(of: 2),
                  (33_333...1_000_000).contains(frameUS) else {
                awi_overlay_close(handle)
                throw Failure.invalidClip
            }
            self.handle = handle
            self.width = width
            self.height = height
            self.frameUS = frameUS
        }

        deinit { awi_overlay_close(handle) }
    }

    private static let context = CIContext(options: [.cacheIntermediates: false])

    /// Call on the library's thumbnail worker. Only the first decoded frame is needed.
    static func poster(_ url: URL) -> CGImage? {
        guard !Task.isCancelled, let decoder = try? Decoder(url) else { return nil }
        var buffer: CVPixelBuffer?
        let attributes = [kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any]]
        guard CVPixelBufferCreate(nil, decoder.width, decoder.height, kCVPixelFormatType_32BGRA,
                                  attributes as CFDictionary, &buffer) == kCVReturnSuccess,
              let buffer else { return nil }
        var timestamp = Int64.min
        guard awi_overlay_next(decoder.handle, buffer, &timestamp) == 1,
              timestamp != Int64.min, !Task.isCancelled else { return nil }
        let scale = min(1, 320 / CGFloat(max(decoder.width, decoder.height)))
        let thumbnail = CIImage(cvPixelBuffer: buffer).clampedToExtent()
            .applyingFilter("CILanczosScaleTransform", parameters: [kCIInputScaleKey: scale,
                                                                    "inputAspectRatio": 1])
        let bounds = CGRect(x: 0, y: 0, width: max(1, (CGFloat(decoder.width) * scale).rounded()),
                            height: max(1, (CGFloat(decoder.height) * scale).rounded()))
        return context.createCGImage(thumbnail, from: bounds)
    }

    /// Run on the conversion worker. Keep the original and any existing destination intact.
    static func convert(_ source: URL, to destination: URL) async throws {
        try Task.checkCancellation()
        guard destination.isFileURL, !FileManager.default.fileExists(atPath: destination.path)
        else { throw Failure.encode }
        let decoder = try Decoder(source)
        let staging = destination.deletingLastPathComponent()
            .appendingPathComponent(".\(UUID().uuidString).mp4")
        defer { try? FileManager.default.removeItem(at: staging) }
        let writer = try AVAssetWriter(outputURL: staging, fileType: .mp4)
        let fps = Int((1_000_000.0 / Double(decoder.frameUS)).rounded())
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: decoder.width, AVVideoHeightKey: decoder.height,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: max(4_000_000, decoder.width * decoder.height * 12),
                AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
                AVVideoExpectedSourceFrameRateKey: fps,
                AVVideoMaxKeyFrameIntervalKey: fps * 2,
                AVVideoAllowFrameReorderingKey: false
            ]
        ])
        input.expectsMediaDataInRealTime = false
        input.mediaTimeScale = 1_000_000
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferWidthKey as String: decoder.width, kCVPixelBufferHeightKey as String: decoder.height,
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any]
        ])
        guard writer.canAdd(input) else { throw Failure.encode }
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? Failure.encode }
        defer { if writer.status == .writing { writer.cancelWriting() } }
        writer.startSession(atSourceTime: .zero)
        guard let pool = adaptor.pixelBufferPool else { throw Failure.encode }

        // The encoder may keep references after append. Cap outstanding BGRA frames even
        // while the writer reports readiness, and wait before consuming another source frame.
        let limits = [kCVPixelBufferPoolAllocationThresholdKey as String: 8] as CFDictionary
        var firstUS: Int64?
        var lastUS: Int64 = -1
        var frameCount = 0
        var deadline = ContinuousClock.now.advanced(by: .seconds(20))
        while true {
            try Task.checkCancellation()
            guard writer.status == .writing else { throw writer.error ?? Failure.encode }
            guard ContinuousClock.now < deadline else { throw Failure.stalled }
            var pixel: CVPixelBuffer?
            if input.isReadyForMoreMediaData {
                let status = CVPixelBufferPoolCreatePixelBufferWithAuxAttributes(nil, pool, limits, &pixel)
                guard status == kCVReturnSuccess || status == kCVReturnWouldExceedAllocationThreshold
                else { throw Failure.encode }
            }
            guard let pixel else {
                try await Task.sleep(for: .milliseconds(4))
                continue
            }
            var timestamp = Int64.min
            let state = awi_overlay_next(decoder.handle, pixel, &timestamp)
            try Task.checkCancellation()
            if state == 0 { break }
            guard state == 1, timestamp != Int64.min else { throw Failure.invalidClip }
            if firstUS == nil { firstUS = timestamp }
            let (pts, overflow) = timestamp.subtractingReportingOverflow(firstUS ?? timestamp)
            // Allow a little rounding headroom beyond the pack's longest 63-second clip.
            guard !overflow, pts > lastUS, pts <= 64_000_000 - decoder.frameUS,
                  frameCount < 64 * 30 else { throw Failure.invalidClip }
            let appended = autoreleasepool {
                adaptor.append(pixel, withPresentationTime: CMTime(value: pts, timescale: 1_000_000))
            }
            guard appended else { throw writer.error ?? Failure.encode }
            lastUS = pts
            frameCount += 1
            deadline = ContinuousClock.now.advanced(by: .seconds(20))
        }
        guard frameCount > 0 else { throw Failure.invalidClip }
        writer.endSession(atSourceTime: CMTime(value: lastUS + decoder.frameUS, timescale: 1_000_000))
        input.markAsFinished()
        await writer.finishWriting()
        try Task.checkCancellation()
        guard writer.status == .completed else { throw writer.error ?? Failure.encode }
        try FileManager.default.moveItem(at: staging, to: destination)
    }
}
