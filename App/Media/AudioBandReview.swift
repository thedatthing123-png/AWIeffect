/// Low-cost analysis of the 16 kHz mono assistant mix. Values are linear amplitudes.
struct AudioBandReview {
    let time: Double
    let peak: Double
    let bass: Double
    let middle: Double
    let high: Double

    static func measure(samples: [Float], rate: Int, cancelled: () -> Bool = { false }) -> [Self] {
        guard rate == 16_000, !samples.isEmpty else { return [] }
        let width = max(rate / 20, (samples.count + 119) / 120)
        var rows: [Self] = []
        var previous = 0.0, low = 0.0, lowMid = 0.0
        // Bilinear one-pole low passes at 200 Hz and 3 kHz. Preserve filter
        // history between buckets to avoid artificial transients at each edge.
        for start in stride(from: 0, to: samples.count, by: width) {
            if cancelled() { return [] }
            let end = min(samples.count, start + width)
            var peak = 0.0, bass = 0.0, middle = 0.0, high = 0.0
            for i in start..<end {
                let x = samples[i].isFinite ? Double(samples[i]) : 0
                low = 0.03780475 * (x + previous) + 0.92439050 * low
                lowMid = 0.40054382 * (x + previous) + 0.19891236 * lowMid
                previous = x
                peak = max(peak, abs(x))
                bass += low * low
                middle += (lowMid - low) * (lowMid - low)
                high += (x - lowMid) * (x - lowMid)
            }
            let count = Double(end - start)
            rows.append(Self(time: Double(start) / Double(rate), peak: peak,
                             bass: (bass / count).squareRoot(), middle: (middle / count).squareRoot(),
                             high: (high / count).squareRoot()))
        }
        return rows
    }
}
