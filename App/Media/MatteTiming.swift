/// Match the frame picked by VideoSources, including fractional-rate boundaries.
struct MatteTiming {
    let fps: Double
    let last: Int

    init(fps: Double, duration: Double) {
        let rate = fps.isFinite && fps >= 1 ? fps : 30
        self.fps = rate
        last = Self.index(duration - 1 / rate, fps: rate)
    }

    static func index(_ t: Double, fps: Double) -> Int {
        let f = t * fps + 1e-3
        guard f.isFinite, f > 0, f < Double(Int.max) else { return 0 }
        return Int(f)
    }

    func frame(at t: Double) -> Int { min(last, Self.index(t, fps: fps)) }
    func sample(_ frame: Int) -> Double { (Double(frame) + 0.5) / fps }
}

/// Source indices stay stable across trims and retiming. The review control
/// visits only those that the active edit can actually display.
struct CutoutReview: Codable, Equatable {
    enum Issue: String, Codable { case skipped, tentative }
    var frames: [Int: Issue] = [:]

    static func completed(last: Int, locked: Set<Int>, written: Set<Int>, tentative: Set<Int>) -> CutoutReview? {
        guard last >= 0, last < Int.max else { return nil }
        var review = CutoutReview()
        for f in 0...last where !locked.contains(f) {
            if !written.contains(f) { review.frames[f] = .skipped }
            else if tentative.contains(f) { review.frames[f] = .tentative }
        }
        return review.frames.isEmpty ? nil : review
    }

    /// Walk the project frame grid in playback order, wrapping once. A
    /// repeated source frame (hold or slow motion) is just one review stop.
    func destination(from time: Double, forward: Bool, fps: Double, start: Double, end: Double,
                     rate: Double, last: Int, sourceTime: (Double) -> Double) -> Double? {
        guard !frames.isEmpty, fps.isFinite, fps > 0, rate.isFinite, rate > 0, last >= 0,
              time.isFinite, start.isFinite, end.isFinite, end > max(0, start),
              let first = Int(exactly: (max(0, start) * fps).rounded(.down)),
              let limit = Int(exactly: (end * fps).rounded(.up)), first < limit,
              let here = Int(exactly: (time * fps).rounded()) else { return nil }
        func source(_ t: Double) -> Int? {
            let seconds = sourceTime(t)
            guard seconds.isFinite, seconds >= 0 else { return nil }
            return min(last, MatteTiming.index(seconds, fps: rate))
        }
        // Filter in seconds below. Rounding a fractional trim upward can
        // skip the first visible sample (e.g. 0.07 × 100 > 7 in Double).
        let current = time >= max(0, start) && time < end ? source(time) : nil
        if let current, frames.count == 1, frames[current] != nil { return nil }
        var index = (first..<limit).contains(here) ? here : (forward ? limit - 1 : first)
        for _ in first..<limit {
            if forward { index = index == limit - 1 ? first : index + 1 }
            else { index = index == first ? limit - 1 : index - 1 }
            let t = Double(index) / fps
            if t >= start, t < end, let f = source(t), f != current, frames[f] != nil { return t }
        }
        return nil
    }
}

/// Range-weighted temporal filter. When the silhouette moves, the other frame
/// has no vote at the vacated / newly covered pixels. Comparable alpha samples
/// still settle toward their local mean. Work one neighbour at a time.
struct MatteStabilizer {
    private let base: [UInt8]
    private var sums: [Float]
    private var weights: [Float]
    private static let range: [Float] = (0...255).map { difference in
        let r = Float(difference) / 96
        let t = max(0, 1 - r * r)
        return t * t
    }

    init(_ pixels: [UInt8]) {
        base = pixels
        sums = pixels.map { Float($0) }
        weights = Array(repeating: 1, count: pixels.count)
    }

    mutating func add(_ neighbour: [UInt8], weight: Double) {
        guard neighbour.count == base.count, weight.isFinite, weight > 0 else { return }
        let temporal = Float(min(1, weight))
        let kernel = Self.range
        for i in base.indices {
            let a = Int(base[i]), b = Int(neighbour[i])
            let d = abs(a - b)
            if d >= 96 { continue }
            let w = temporal * kernel[d]
            sums[i] += w * Float(b)
            weights[i] += w
        }
    }

    func resolve() -> [UInt8] {
        var out = base
        for i in out.indices {
            out[i] = UInt8(clamping: Int((sums[i] / weights[i]).rounded()))
        }
        return out
    }
}
