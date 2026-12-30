import Foundation
import ImageIO
import UniformTypeIdentifiers

extension Layer {
    /// GIF stays a still-compatible image layer. It has no audio or finite
    /// media edge and can be extended through any number of cycles.
    var isGIFImage: Bool {
        guard case .image(let file, _, _) = content else { return false }
        return (file as NSString).pathExtension.lowercased() == "gif"
    }
}

/// GIF delays have hundredth-second precision. Use cumulative integer ticks so a
/// long hold, a fractional FPS timeline and a reverse seek all agree at a seam.
struct GIFPlaybackClock {
    private let ends: [Int]
    var duration: Double { Double(ends.last ?? 0) * 0.01 }

    init(delays: [Double]) {
        var sum = 0
        ends = delays.map { seconds in
            let ticks = seconds.isFinite && seconds > 0
                ? max(1, Int((min(655.35, seconds) * 100).rounded())) : 10
            sum += ticks
            return sum
        }
    }

    func index(at seconds: Double) -> Int {
        guard ends.count > 1, let last = ends.last, last > 0, seconds.isFinite else { return 0 }
        let period = Double(last)
        var tick = seconds.truncatingRemainder(dividingBy: duration) * 100
        if tick < 0 { tick += period }
        let rounded = tick.rounded()
        if abs(tick - rounded) < 1e-7 { tick = rounded }
        if tick >= period { return 0 }
        var lo = 0, hi = ends.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if Double(ends[mid]) <= tick { lo = mid + 1 } else { hi = mid }
        }
        return min(lo, ends.count - 1)
    }
}

/// The renderer serializes access to each source under its image cache lock.
/// Keep compressed data and a timing index only. Decoded frames share the
/// renderer’s existing byte-limited texture cache with ordinary images.
final class GIFPlaybackSource {
    private let source: CGImageSource
    let clock: GIFPlaybackClock

    init?(url: URL) {
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let data = CGImageSourceCreateWithURL(url as CFURL, options),
              let type = CGImageSourceGetType(data), (type as String) == UTType.gif.identifier else { return nil }
        let count = CGImageSourceGetCount(data)
        guard count > 0 else { return nil }
        var delays = [Double]()
        delays.reserveCapacity(count)
        for i in 0..<count {
            let delay: Double = autoreleasepool {
                let props = CGImageSourceCopyPropertiesAtIndex(data, i, nil) as? [CFString: Any]
                let gif = props?[kCGImagePropertyGIFDictionary] as? [CFString: Any]
                let raw = (gif?[kCGImagePropertyGIFUnclampedDelayTime] as? NSNumber)?.doubleValue
                if let raw, raw.isFinite, raw > 0 { return raw }
                return (gif?[kCGImagePropertyGIFDelayTime] as? NSNumber)?.doubleValue ?? 0.1
            }
            delays.append(delay)
        }
        source = data
        clock = GIFPlaybackClock(delays: delays)
    }

    func image(at index: Int) -> CGImage? {
        guard index >= 0, index < CGImageSourceGetCount(source) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, index, [kCGImageSourceShouldCache: false] as CFDictionary)
    }
}
