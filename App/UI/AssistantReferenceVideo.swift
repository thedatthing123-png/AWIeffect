import AVFoundation
import UIKit

struct AssistantReferenceVideo {
    static let maxSamples = 100
    private static let framesPerPage = 12
    struct Frame {
        let time: CMTime
        let image: CGImage
        var label: String { String(format: "%.3f s", time.seconds) }
    }

    let window: ClosedRange<Double>
    let requestedCount: Int
    let nextSampleTime: Double?
    let frames: [Frame]
    var scanSummary = ""

    static func read(_ url: URL, start: Double? = nil, end: Double? = nil, time: Double? = nil,
                     samples: Int? = nil, step: Double? = nil, region: CGRect? = nil, adaptive: Bool = false) async throws -> Self {
        if let r = region {
            guard r.origin.x >= 0, r.origin.y >= 0, r.size.width > 0, r.size.height > 0,
                  r.maxX <= 1.000001, r.maxY <= 1.000001 else {
                throw AssistantFailure.message("Choose a normalized video detail inside the frame.")
            }
        }
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        guard let track = try await asset.loadTracks(withMediaType: .video).first else {
            throw AssistantFailure.message("This reference has no video track.")
        }
        let (range, frameRate) = try await track.load(.timeRange, .nominalFrameRate)
        let lower = max(0, range.start.seconds)
        let upper = CMTimeRangeGetEnd(range).seconds
        guard lower.isFinite, upper.isFinite, upper > lower else {
            throw AssistantFailure.message("The reference video has no readable time range.")
        }
        let first = time ?? start ?? lower
        let last = time ?? end ?? upper
        guard first.isFinite, last.isFinite, first <= last, first <= upper, last >= lower else {
            throw AssistantFailure.message("Choose times inside the reference video, with start before end.")
        }
        let window = max(lower, first)...min(last, upper)
        if let step, !step.isFinite || step <= 0 {
            throw AssistantFailure.message("Choose a positive sampling interval in seconds.")
        }
        let limit = min(maxSamples, max(1, samples ?? (step == nil ? 9 : maxSamples)))
        let span = window.upperBound - window.lowerBound
        let count: Int
        let spacing: Double
        if time != nil || span == 0 {
            count = 1
            spacing = 0
        } else if let step {
            count = Int(min(Double(limit), floor(span / step + 0.000_001) + 1))
            spacing = step
        } else {
            count = limit
            spacing = count > 1 ? span / Double(count - 1) : 0
        }
        let nextTime = window.lowerBound + Double(count) * spacing
        let nextSampleTime = time == nil && step != nil && spacing > 0 && nextTime <= window.upperBound + 0.000_001
            ? min(nextTime, window.upperBound) : nil
        let frameDuration = 1 / (frameRate.isFinite && frameRate > 0 ? Double(frameRate) : 30)
        let lastReadableTime = upper - min(frameDuration / 2, (upper - lower) / 2)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        let pixelLimit: CGFloat = count == 1 ? 1200 : (count > 24 ? 320 : 432)
        let decodeLimit: CGFloat = region == nil ? pixelLimit : (count == 1 ? 4096 : 1536)
        generator.maximumSize = CGSize(width: decodeLimit, height: decodeLimit)

        var targets: [Double]?
        var evidenceNote = ""
        // Preserve explicit sample counts and cadence. Bound automatic work for long uploads.
        if adaptive, step == nil, time == nil, span > 0, span <= 60, count >= 6, region == nil {
            if let evidence = try? await ReferenceScan.analyze(url, window: window) {
                targets = evidence.targets(in: window, count: count)
                evidenceNote = " Scanned \(evidence.scanned) frames locally. Possible changes (s): " +
                    evidence.cues.prefix(32).map { String(format: "%.3f", $0.time) + " " + $0.kind.rawValue }.joined(separator: ", ") +
                    (evidence.cues.isEmpty ? "none detected." : ". These are estimates. Inspect a short interval to verify timing.")
            }
        }
        var frames: [Frame] = []
        for index in 0..<count {
            try Task.checkCancellation()
            let seconds = min(lastReadableTime, targets?[index] ?? (window.lowerBound + Double(index) * spacing))
            let target = CMTime(seconds: seconds, preferredTimescale: 60_000)
            generator.requestedTimeToleranceBefore = .zero
            generator.requestedTimeToleranceAfter = .zero
            var result = try? await generator.image(at: target)
            try Task.checkCancellation()
            // A seek at an exact presentation boundary can resolve to the preceding
            // image. Retry just inside this sample before accepting a wider tolerance.
            var duplicate = false
            if let (_, returnedTime) = result {
                duplicate = frames.contains(where: { frame in CMTimeCompare(frame.time, returnedTime) == 0 })
            }
            if (result == nil || duplicate), spacing > 0 {
                let inside = min(lastReadableTime, seconds + min(spacing, frameDuration) * 0.25)
                if inside > seconds {
                    result = try? await generator.image(at: CMTime(seconds: inside, preferredTimescale: 60_000))
                    try Task.checkCancellation()
                }
            }
            if result == nil {
                let tolerance = CMTime(seconds: min(0.1, frameDuration), preferredTimescale: 60_000)
                generator.requestedTimeToleranceBefore = tolerance
                generator.requestedTimeToleranceAfter = tolerance
                result = try? await generator.image(at: target)
                try Task.checkCancellation()
            }
            guard let (image, actualTime) = result, actualTime.seconds.isFinite,
                  !frames.contains(where: { CMTimeCompare($0.time, actualTime) == 0 }) else { continue }
            if let region {
                // Crop in display orientation. Copy the result so a tiny crop never retains the full decoder surface.
                let bounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
                let rect = region.applying(CGAffineTransform(scaleX: bounds.width, y: bounds.height)).integral.intersection(bounds)
                let scale = min(1, pixelLimit / max(rect.width, rect.height))
                let width = max(1, Int((rect.width * scale).rounded()))
                let height = max(1, Int((rect.height * scale).rounded()))
                guard let crop = image.cropping(to: rect),
                      let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { continue }
                ctx.interpolationQuality = .high
                ctx.draw(crop, in: CGRect(x: 0, y: 0, width: width, height: height))
                if let detail = ctx.makeImage() { frames.append(Frame(time: actualTime, image: detail)) }
            } else {
                frames.append(Frame(time: actualTime, image: image))
            }
        }
        guard !frames.isEmpty else {
            throw AssistantFailure.message("No frames were readable in that range. Try a different time range or a supported video file.")
        }
        return Self(window: window, requestedCount: count, nextSampleTime: nextSampleTime, frames: frames.sorted { CMTimeCompare($0.time, $1.time) < 0 }, scanSummary: evidenceNote)
    }

    var description: String {
        let times = frames.map(\.label).joined(separator: ", ")
        let coverage = frames.count < requestedCount ? " Only \(frames.count) of \(requestedCount) requested samples produced distinct timestamps." : ""
        let interval = String(format: "%.3f–%.3f s", window.lowerBound, window.upperBound)
        let continuation = nextSampleTime.map { String(format: " For the next batch at this interval, start at %.6f s.", $0) } ?? ""
        return "Requested video range \(interval). Actual frame times across pages in reading order: \(times).\(coverage)\(continuation)\(scanSummary)"
    }

    @MainActor
    func previewPages() throws -> [Data] {
        var pages: [Data] = []
        for offset in stride(from: 0, to: frames.count, by: Self.framesPerPage) {
            try Task.checkCancellation()
            let page = frames[offset..<min(offset + Self.framesPerPage, frames.count)]
            guard let image = autoreleasepool(invoking: { Self.renderPage(page, compact: frames.count > 24) }) else {
                throw AssistantFailure.message("Could not render the sampled reference frames.")
            }
            pages.append(image)
        }
        return pages
    }

    @MainActor
    private static func renderPage(_ frames: ArraySlice<Frame>, compact: Bool) -> Data? {
        if frames.count == 1, let frame = frames.first {
            return UIImage(cgImage: frame.image).jpegData(compressionQuality: 0.84)
        }
        let columns = min(3, frames.count)
        let rows = (frames.count + columns - 1) / columns
        let portrait = frames.first.map { $0.image.height > $0.image.width } ?? false
        let tileWidth: CGFloat = compact ? (portrait ? 240 : 336) : (portrait ? 312 : 432)
        let tileHeight: CGFloat = compact ? (portrait ? 336 : 240) : (portrait ? 432 : 300)
        let labelHeight: CGFloat = 25
        let size = CGSize(width: CGFloat(columns) * tileWidth, height: CGFloat(rows) * tileHeight)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: size, format: format).jpegData(withCompressionQuality: 0.82) { context in
            UIColor(white: 0.10, alpha: 1).setFill()
            context.fill(CGRect(origin: .zero, size: size))
            for (index, frame) in frames.enumerated() {
                let x = CGFloat(index % columns) * tileWidth
                let y = CGFloat(index / columns) * tileHeight
                let image = UIImage(cgImage: frame.image)
                let scale = min((tileWidth - 8) / image.size.width, (tileHeight - labelHeight - 8) / image.size.height)
                let width = image.size.width * scale
                let height = image.size.height * scale
                image.draw(in: CGRect(x: x + (tileWidth - width) / 2,
                                      y: y + (tileHeight - labelHeight - height) / 2,
                                      width: width, height: height))
                (frame.label as NSString).draw(at: CGPoint(x: x + 10, y: y + tileHeight - labelHeight),
                                                withAttributes: [.font: UIFont.monospacedDigitSystemFont(ofSize: 16, weight: .medium),
                                                                 .foregroundColor: UIColor.white])
            }
        }
    }
}
