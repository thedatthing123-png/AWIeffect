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
