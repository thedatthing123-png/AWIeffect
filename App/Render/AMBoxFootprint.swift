/// The original filter takes one centre sample and then samples 1..<n
/// along a line. Keep that asymmetric footprint, including the repeated
/// centre of odd kernels. Collapse adjacent texels into one linear lookup.
enum AMBoxFootprint {
    static func taps(span: Float, direction: Float) -> [SIMD4<Float>]? {
        guard span.isFinite, span >= 0, span <= 190 else { return nil }
        let n = Int(min(100, max(1, span)))
        // A shader rounding at a sample-count boundary could change the
        // number of taps. Defer ambiguous spans to the reference pipeline.
        if span >= 1.5 && span < 100.01 && abs(span.rounded() - span) < 0.001 { return nil }
        let center = Int((span * 0.5).rounded(.up)) + 1
        var weights = [Float](repeating: 0, count: 2*center + 2)
        weights[center] = 1
        for i in 1..<n {
            let offset = direction * span * (Float(i) / Float(n-1) - 0.5)
            let low = offset.rounded(.down)
            let j = center + Int(low)
            let fraction = offset - low
            weights[j] += 1 - fraction
            weights[j+1] += fraction
        }
        var taps = [SIMD4<Float>]()
        var j = 0
        while j + 1 < weights.count {
            if weights[j] == 0 { j += 1; continue }
            let weight = weights[j] + weights[j+1]
            taps.append(SIMD4(Float(j-center) + weights[j+1] / weight, weight / Float(n), 0, 0))
            j += 2
        }
        return taps
    }
}
