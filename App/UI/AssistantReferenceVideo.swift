import AVFoundation
import UIKit

struct AssistantReferenceVideo {
    struct Frame {
        let time: CMTime
        let image: CGImage
        var label: String { String(format: "%.3f s", time.seconds) }
    }

    let window: ClosedRange<Double>
    let requestedCount: Int
    let frames: [Frame]

    static func read(_ url: URL, start: Double? = nil, end: Double? = nil, time: Double? = nil,
                     samples: Int = 9) async throws -> Self {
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
        let count = time != nil || window.lowerBound == window.upperBound ? 1 : min(12, max(2, samples))
        let frameDuration = 1 / (frameRate.isFinite && frameRate > 0 ? Double(frameRate) : 30)
        let lastReadableTime = upper - min(frameDuration / 2, (upper - lower) / 2)
        let spacing = count > 1 ? (window.upperBound - window.lowerBound) / Double(count - 1) : 0
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        let pixelLimit: CGFloat = count == 1 ? 1200 : 432
        generator.maximumSize = CGSize(width: pixelLimit, height: pixelLimit)

        var frames: [Frame] = []
        for index in 0..<count {
            try Task.checkCancellation()
            let seconds = min(lastReadableTime, window.lowerBound + Double(index) * spacing)
            let target = CMTime(seconds: seconds, preferredTimescale: 60_000)
            generator.requestedTimeToleranceBefore = .zero
            generator.requestedTimeToleranceAfter = .zero
            var result = try? await generator.image(at: target)
            try Task.checkCancellation()
            if result == nil {
                let tolerance = CMTime(seconds: min(0.1, frameDuration), preferredTimescale: 60_000)
                generator.requestedTimeToleranceBefore = tolerance
                generator.requestedTimeToleranceAfter = tolerance
                result = try? await generator.image(at: target)
                try Task.checkCancellation()
            }
            guard let (image, actualTime) = result, actualTime.seconds.isFinite,
                  !frames.contains(where: { CMTimeCompare($0.time, actualTime) == 0 }) else { continue }
            frames.append(Frame(time: actualTime, image: image))
        }
        guard !frames.isEmpty else {
            throw AssistantFailure.message("No frames were readable in that range. Try a different time range or a supported video file.")
        }
        return Self(window: window, requestedCount: count, frames: frames.sorted { CMTimeCompare($0.time, $1.time) < 0 })
    }

    var description: String {
        let times = frames.map(\.label).joined(separator: ", ")
        let coverage = frames.count < requestedCount ? " Only \(frames.count) of \(requestedCount) requested samples produced distinct timestamps." : ""
        let interval = String(format: "%.3f–%.3f s", window.lowerBound, window.upperBound)
        return "Video reference sampled over \(interval). Actual frame times in reading order: \(times).\(coverage)"
    }

    @MainActor
    func preview() -> Data? {
        if frames.count == 1 {
            return UIImage(cgImage: frames[0].image).jpegData(compressionQuality: 0.84)
        }
        let columns = min(3, frames.count)
        let rows = (frames.count + columns - 1) / columns
        let portrait = frames[0].image.height > frames[0].image.width
        let tileWidth: CGFloat = portrait ? 312 : 432
        let tileHeight: CGFloat = portrait ? 432 : 300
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
