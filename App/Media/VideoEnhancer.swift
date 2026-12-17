import AVFoundation
import CoreImage
import VideoToolbox

struct EnhanceSettings: Equatable {
    var doubleSize = false
    var reconstruct = false
    var temporal = 0.0
    var noise = 0.24
    var detail = 0.36
    var texture = 0.12
    var protection = 0.85
    var compression = 0.0
    var originalMix = 0.0

    var originalOnly: Bool { originalMix >= 1 }
    var needsSuperResolution: Bool { !originalOnly && (doubleSize || reconstruct) }

    /// Core Image works in linear light. A moving line at sRGB 10 → 46
    /// differs by just 0.024 there, below the noise floor of both masks.
    /// Veto visible shadow changes as well as changes in bright linear
    /// highlights. Only the decision uses the tone curve, never the blend.
    private func protectedDifference(_ a: CIImage, _ b: CIImage) -> CIImage {
        let linear = a.applyingFilter("CIDifferenceBlendMode", parameters: [kCIInputBackgroundImageKey: b])
        let display = a.applyingFilter("CILinearToSRGBToneCurve")
            .applyingFilter("CIDifferenceBlendMode", parameters: [
                kCIInputBackgroundImageKey: b.applyingFilter("CILinearToSRGBToneCurve")])
        return linear.applyingFilter("CIMaximumCompositing", parameters: [kCIInputBackgroundImageKey: display])
    }

    /// Blend only where the strongest channel difference is small. Keep the
    /// mask in the working color space and preserve the source frame bounds.
    private func lowChangeMask(_ delta: CIImage, amount: CGFloat, onset: CGFloat, cutoff: CGFloat) -> CIImage {
        let slope = -amount / (cutoff - onset)
        let bias = -cutoff * slope
        return delta.applyingFilter("CIMaximumComponent")
            .applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": CIVector(x: slope, y: 0, z: 0, w: 0),
                "inputGVector": CIVector(x: slope, y: 0, z: 0, w: 0),
                "inputBVector": CIVector(x: slope, y: 0, z: 0, w: 0),
                "inputBiasVector": CIVector(x: bias, y: bias, z: bias, w: 0)])
            .applyingFilter("CIColorClamp", parameters: [
                "inputMinComponents": CIVector(x: 0, y: 0, z: 0, w: 1),
                "inputMaxComponents": CIVector(x: amount, y: amount, z: amount, w: 1)])
    }

    /// Only borrow from the last unfiltered frame. The mask rejects changed
    /// color channels and expands motion boundaries by one source pixel.
    func stabilize(_ current: CIImage, previous: CIImage?) -> CIImage {
        guard temporal > 0, let previous, previous.extent == current.extent else { return current }
        let amount = CGFloat(min(1, temporal)) * 0.5
        let delta = protectedDifference(current, previous)
            .clampedToExtent()
            .applyingFilter("CIMorphologyMaximum", parameters: [kCIInputRadiusKey: doubleSize ? 2.0 : 1.0])
        let mask = lowChangeMask(delta, amount: amount, onset: 0.03, cutoff: 0.08).cropped(to: current.extent)
        return previous.applyingFilter("CIBlendWithMask", parameters: [
            kCIInputBackgroundImageKey: current, kCIInputMaskImageKey: mask])
    }

    func restore(_ image: CIImage, source: CIImage? = nil) -> CIImage {
        let rect = image.extent
        if originalOnly, (source ?? image).extent == rect { return source ?? image }
        var result = image.clampedToExtent()
        if compression > 0 {
            // Low-amplitude block boundaries and ringing get a short smoothing
            // pass. Reject pixels near strong local contrast such as ink and text.
            let radius = doubleSize ? 4.0 : 2.0
            let low = result.applyingFilter("CIMorphologyMinimum", parameters: [kCIInputRadiusKey: radius])
            let high = result.applyingFilter("CIMorphologyMaximum", parameters: [kCIInputRadiusKey: radius])
            let delta = protectedDifference(high, low)
            let mask = lowChangeMask(delta, amount: CGFloat(min(1, compression)), onset: 0.035, cutoff: 0.12)
            let smooth = result.applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: radius * 0.65])
            result = smooth.applyingFilter("CIBlendWithMask", parameters: [
                kCIInputBackgroundImageKey: result, kCIInputMaskImageKey: mask])
        }
        if noise > 0 {
            result = result.applyingFilter("CINoiseReduction", parameters: [
                "inputNoiseLevel": noise * 0.08, "inputSharpness": 0.0])
        }
        let clean = result
        if texture > 0 {
            result = result.applyingFilter("CIUnsharpMask", parameters: [
                kCIInputRadiusKey: 4.5, kCIInputIntensityKey: texture * 0.55])
        }
        if detail > 0 {
            result = result.applyingFilter("CISharpenLuminance", parameters: [
                kCIInputSharpnessKey: detail * 1.35, kCIInputRadiusKey: 1.1])
        }
        // Bound sharpening overshoot to the unsharpened local color envelope.
        // A flat area cannot acquire a bright or dark rim outside its local range.
        if protection > 0 && (texture > 0 || detail > 0) {
            let low = clean.applyingFilter("CIMorphologyMinimum", parameters: [kCIInputRadiusKey: 1.0])
            let high = clean.applyingFilter("CIMorphologyMaximum", parameters: [kCIInputRadiusKey: 1.0])
            let limited = result.applyingFilter("CIMaximumCompositing", parameters: [kCIInputBackgroundImageKey: low])
                .applyingFilter("CIMinimumCompositing", parameters: [kCIInputBackgroundImageKey: high])
            result = result.applyingFilter("CIDissolveTransition", parameters: [
                kCIInputTargetImageKey: limited, kCIInputTimeKey: protection])
        }
        if originalMix > 0 {
            let input = source ?? image
            if input.extent == rect {
                result = result.applyingFilter("CIDissolveTransition", parameters: [
                    kCIInputTargetImageKey: input, kCIInputTimeKey: min(1, originalMix)])
            }
        }
        return result.cropped(to: rect)
    }
}

private protocol EnhanceScaler: AnyObject {
    var attributes: [String: Any] { get }
    func scale(_ buffer: CVPixelBuffer, time: CMTime) async throws -> CVPixelBuffer
    func finish()
}

#if !targetEnvironment(simulator)
@available(iOS 26.0, *)
private final class HardwareScaler: EnhanceScaler {
    let attributes: [String: Any]
    private let processor = VTFrameProcessor()
    private let pool: CVPixelBufferPool

    init(width: Int, height: Int) throws {
        let config = VTLowLatencySuperResolutionScalerConfiguration(frameWidth: width, frameHeight: height, scaleFactor: 2)
        attributes = config.sourcePixelBufferAttributes
        var buffers: CVPixelBufferPool?
        CVPixelBufferPoolCreate(nil, nil, config.destinationPixelBufferAttributes as CFDictionary, &buffers)
        guard let buffers else { throw VideoEnhancer.Failure.buffer }
        pool = buffers
        try processor.startSession(configuration: config)
    }

    func scale(_ buffer: CVPixelBuffer, time: CMTime) async throws -> CVPixelBuffer {
        var scaled: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &scaled)
        guard let scaled, let source = VTFrameProcessorFrame(buffer: buffer, presentationTimeStamp: time),
              let target = VTFrameProcessorFrame(buffer: scaled, presentationTimeStamp: time) else {
            throw VideoEnhancer.Failure.buffer
        }
        try await processor.process(parameters: VTLowLatencySuperResolutionScalerParameters(
            sourceFrame: source, destinationFrame: target))
        return scaled
    }

    func finish() { processor.endSession() }
}
#endif

enum VideoEnhancer {
    enum Failure: String, LocalizedError {
        case source = "Choose a readable movie with a video track."
        case buffer = "There was not enough space for a video frame. Try Original size."
        case size = "Choose Original size or a smaller clip. Output is limited to 4096 pixels per side and 9 megapixels."
        case encode = "Could not write this movie. Check free space and try again."
        case audio = "Could not preserve the source audio. The original movie is unchanged."
        case stalled = "The video encoder stopped responding. Try a smaller size."
        var errorDescription: String? { rawValue }
    }

    struct Clip {
        let url: URL
        let width: Int
        let height: Int
        let duration: Double
        let transform: CGAffineTransform
        let hardware: Bool
        // Reuse the compiled filters between scrubs, comparisons and delivery.
        // The context lives only as long as this clip. Each job owns its history.
        fileprivate let renderContext = CIContext(options: [.cacheIntermediates: false])

        static func read(_ url: URL) async throws -> Clip {
            let asset = AVURLAsset(url: url)
            guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw Failure.source }
            let size = try await track.load(.naturalSize)
            let duration = try await asset.load(.duration).seconds
            guard duration.isFinite, duration > 0, size.width > 0, size.height > 0,
                  size.width <= 4096, size.height <= 4096, size.width * size.height <= 9_000_000 else { throw Failure.size }
            let w = Int(size.width), h = Int(size.height)
            var supported = false
            #if !targetEnvironment(simulator)
            if #available(iOS 26.0, *), VTLowLatencySuperResolutionScalerConfiguration.isSupported {
                supported = VTLowLatencySuperResolutionScalerConfiguration.supportedScaleFactors(
                    frameWidth: w, frameHeight: h).contains(2)
            }
            #endif
            return Clip(url: url, width: w, height: h, duration: duration,
                        transform: try await track.load(.preferredTransform), hardware: supported)
        }

        var canDouble: Bool { max(width, height) <= 2048 && width * height <= 2_250_000 }
    }

    // One decoder and one frame processor per job. A preview uses the identical pipeline.
    static func run(_ clip: Clip, settings: EnhanceSettings, previewAt: Double? = nil, motionAt: Double? = nil,
                    progress: @escaping @Sendable (Double) -> Void) async throws -> URL {
        try Task.checkCancellation()
        guard (previewAt == nil || motionAt == nil), previewAt?.isFinite != false, motionAt?.isFinite != false else {
            throw Failure.source
        }
        guard !settings.doubleSize || clip.canDouble else { throw Failure.size }
        let factor = settings.doubleSize ? 2 : 1
        let w = clip.width * factor, h = clip.height * factor
        let asset = AVURLAsset(url: clip.url)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw Failure.source }
        let reader = try AVAssetReader(asset: asset)
        var scaler: EnhanceScaler?
        // At full original mix, use the same before image as the comparison.
        // No accelerator session, temporal history or filters are needed.
        #if !targetEnvironment(simulator)
        if #available(iOS 26.0, *), settings.needsSuperResolution, clip.hardware, clip.canDouble {
            scaler = try HardwareScaler(width: clip.width, height: clip.height)
        }
        #endif
        defer { scaler?.finish() }
        var attrs = scaler?.attributes ?? [:]
        if attrs[kCVPixelBufferPixelFormatTypeKey as String] == nil {
            attrs[kCVPixelBufferPixelFormatTypeKey as String] = kCVPixelFormatType_32BGRA
        }
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: attrs)
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { throw Failure.source }
        reader.add(output)
        let total = try await asset.load(.duration)
        let motionStart = min(max(0, motionAt ?? 0), max(0, clip.duration - 2))
        let motionRange = CMTimeRange(start: CMTime(seconds: motionStart, preferredTimescale: 60000),
                                      end: CMTimeMinimum(total, CMTime(seconds: motionStart + 2, preferredTimescale: 60000)))
        let target = motionAt == nil ? min(max(0, previewAt ?? 0), clip.duration) : motionStart
        if motionAt != nil || previewAt != nil {
            // Decode into the requested time. Seeking forward to the next timestamp
            // skips the frame actually on screen, especially on variable-rate clips.
            let start = max(0, target - 0.25)
            reader.timeRange = CMTimeRange(start: CMTime(seconds: start, preferredTimescale: 60000),
                                           end: motionAt == nil ? total : motionRange.end)
        }
        guard reader.startReading() else { throw reader.error ?? Failure.source }
        defer { reader.cancelReading() }
        let context = clip.renderContext
        let rect = CGRect(x: 0, y: 0, width: w, height: h)
        let folder = FileManager.default.temporaryDirectory
        let result = folder.appendingPathComponent(UUID().uuidString + (previewAt == nil ? ".mov" : ".png"))
        var delivered = false
        defer { if !delivered { try? FileManager.default.removeItem(at: result) } }

        var prior: (image: CIImage, pts: CMTime, signature: [Int])?
        func images(_ frame: CVPixelBuffer, _ time: CMTime) async throws -> (CIImage, CIImage) {
            let original = CIImage(cvPixelBuffer: frame)
            let source = settings.doubleSize ? original.applyingFilter("CILanczosScaleTransform",
                parameters: [kCIInputScaleKey: 2.0, kCIInputAspectRatioKey: 1.0]) : original
            if settings.originalOnly {
                guard source.extent.size == rect.size else { throw Failure.buffer }
                return (source, source)
            }
            let scaled: CIImage
            if let scaler {
                let restored = CIImage(cvPixelBuffer: try await scaler.scale(frame, time: time))
                scaled = settings.doubleSize ? restored : restored.applyingFilter("CILanczosScaleTransform",
                    parameters: [kCIInputScaleKey: 0.5, kCIInputAspectRatioKey: 1.0])
            } else { scaled = source }
            guard scaled.extent.size == rect.size else { throw Failure.buffer }
            guard settings.temporal > 0 else { return (source, settings.restore(scaled, source: source)) }
            let signature = SlowMotion.signature(frame)
            let reference: CIImage?
            if let prior, time > prior.pts, time.seconds - prior.pts.seconds <= 0.125,
               !SlowMotion.isCut(prior.signature, signature, threshold: 0.15) {
                reference = prior.image
            } else { reference = nil }
            prior = (scaled, time, signature)
            return (source, settings.restore(settings.stabilize(scaled, previous: reference), source: source))
        }

        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        // Keep at most the visible frame, its temporal reference and one lookahead.
        var pending = output.copyNextSampleBuffer()
        var lookahead: CMSampleBuffer?
        if target > 0 {
            var previous: CMSampleBuffer?
            let boundary = CMTime(seconds: target, preferredTimescale: 60000)
            while let sample = pending, CMSampleBufferGetPresentationTimeStamp(sample) < boundary {
                try Task.checkCancellation()
                guard let next = output.copyNextSampleBuffer() else { break }
                if CMSampleBufferGetPresentationTimeStamp(next) > boundary {
                    lookahead = next
                    break
                }
                if settings.temporal > 0 && !settings.originalOnly { previous = sample }
                pending = next
            }
            if let previous, let buffer = CMSampleBufferGetImageBuffer(previous) {
                _ = try await images(buffer, CMSampleBufferGetPresentationTimeStamp(previous))
            }
        }
        if previewAt != nil {
            guard let sample = pending, let buffer = CMSampleBufferGetImageBuffer(sample) else { throw Failure.source }
            let (original, enhanced) = try await images(buffer, CMSampleBufferGetPresentationTimeStamp(sample))
            try Task.checkCancellation()
            func upright(_ image: CIImage) -> CIImage {
                // Movie track matrices use a top-left origin, Core Image uses bottom-left.
                let t = clip.transform
                let oriented = image.transformed(by: CGAffineTransform(a: t.a, b: -t.b, c: -t.c, d: t.d, tx: 0, ty: 0))
                let fit = min(1, 2048 / max(oriented.extent.width, oriented.extent.height))
                let size = oriented.extent.size
                let target = CGRect(x: 0, y: 0, width: (size.width * fit).rounded(), height: (size.height * fit).rounded())
                return oriented.transformed(by: CGAffineTransform(translationX: -oriented.extent.minX, y: -oriented.extent.minY))
                    .transformed(by: CGAffineTransform(scaleX: target.width / size.width, y: target.height / size.height))
                    .cropped(to: target)
            }
            let before = upright(original)
            let after = upright(enhanced)
            let pair = after.transformed(by: CGAffineTransform(translationX: before.extent.width, y: 0)).composited(over: before)
            try context.writePNGRepresentation(of: pair, to: result, format: .RGBA8, colorSpace: space)
            try Task.checkCancellation()
            delivered = true
            return result
        }

        let silent = folder.appendingPathComponent(UUID().uuidString + ".mov")
        defer { try? FileManager.default.removeItem(at: silent) }
        let writer = try AVAssetWriter(outputURL: silent, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: w, AVVideoHeightKey: h,
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: max(4_000_000, min(80_000_000, w * h * 12))]])
        var orientation = clip.transform
        orientation.tx *= CGFloat(factor)
        orientation.ty *= CGFloat(factor)
        input.transform = orientation
        let adapter = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferWidthKey as String: w, kCVPixelBufferHeightKey as String: h,
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any]])
        guard writer.canAdd(input) else { throw Failure.encode }
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? Failure.encode }
        defer { if writer.status == .writing { writer.cancelWriting() } }
        writer.startSession(atSourceTime: motionAt == nil ? .zero : motionRange.start)
        guard let pool = adapter.pixelBufferPool else { throw Failure.buffer }
        var last: CMTime?
        var lastProgress = -1.0
        while let sample = pending {
            pending = nil
            try Task.checkCancellation()
            guard let buffer = CMSampleBufferGetImageBuffer(sample) else { throw Failure.source }
            let pts = CMSampleBufferGetPresentationTimeStamp(sample)
            guard pts.isNumeric, last.map({ $0 < pts }) ?? true else { throw Failure.source }
            let deadline = ProcessInfo.processInfo.systemUptime + 20
            while !input.isReadyForMoreMediaData {
                guard writer.status == .writing else { throw writer.error ?? Failure.encode }
                guard ProcessInfo.processInfo.systemUptime < deadline else { throw Failure.stalled }
                try await Task.sleep(nanoseconds: 3_000_000)
            }
            let (original, enhanced) = try await images(buffer, pts)
            let image: CIImage
            if motionAt != nil {
                // Wipe in display coordinates so the original stays on the left in portrait too.
                let t = clip.transform
                let portrait = abs(t.b) > 0.5
                let leading: CGRect
                if portrait {
                    leading = CGRect(x: 0, y: t.c > 0 ? rect.midY : 0, width: rect.width, height: rect.midY)
                } else {
                    leading = CGRect(x: t.a > 0 ? 0 : rect.midX, y: 0, width: rect.midX, height: rect.height)
                }
                image = original.cropped(to: leading).composited(over: enhanced)
            } else { image = enhanced }
            try autoreleasepool {
                var pixel: CVPixelBuffer?
                CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pixel)
                guard let pixel else { throw Failure.buffer }
                context.render(image, to: pixel, bounds: rect, colorSpace: space)
                let stamp = motionAt == nil ? pts : CMTimeMaximum(pts, motionRange.start)
                guard adapter.append(pixel, withPresentationTime: stamp) else { throw writer.error ?? Failure.encode }
            }
            last = pts
            pending = lookahead ?? output.copyNextSampleBuffer()
            lookahead = nil
            let elapsed = motionAt == nil ? pts.seconds / clip.duration : (pts.seconds - motionStart) / motionRange.duration.seconds
            let fraction = min(0.96, max(0, elapsed * 0.96))
            if fraction - lastProgress > 0.005 { progress(fraction); lastProgress = fraction }
        }
        guard reader.status == .completed, last != nil else { throw reader.error ?? Failure.source }
        input.markAsFinished()
        writer.endSession(atSourceTime: motionAt == nil ? total : motionRange.end)
        await writer.finishWriting()
        try Task.checkCancellation()
        guard writer.status == .completed else { throw writer.error ?? Failure.encode }
        progress(0.97)
        let tracks = try await asset.loadTracks(withMediaType: .audio)
        if tracks.isEmpty || motionAt != nil {
            try FileManager.default.moveItem(at: silent, to: result)
        } else {
            let composition = AVMutableComposition()
            let movie = AVURLAsset(url: silent)
            guard let video = try await movie.loadTracks(withMediaType: .video).first,
                  let dest = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid)
            else { throw Failure.encode }
            try dest.insertTimeRange(CMTimeRange(start: .zero, duration: CMTimeMinimum(total, try await movie.load(.duration))), of: video, at: .zero)
            dest.preferredTransform = orientation
            for track in tracks {
                guard let audio = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else { throw Failure.audio }
                let range = CMTimeRangeGetIntersection(try await track.load(.timeRange), otherRange: CMTimeRange(start: .zero, duration: total))
                if !range.isEmpty { try audio.insertTimeRange(range, of: track, at: range.start) }
            }
            guard let session = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetPassthrough) else { throw Failure.audio }
            try await session.export(to: result, as: .mov)
        }
        try Task.checkCancellation()
        delivered = true
        progress(1)
        return result
    }
}
