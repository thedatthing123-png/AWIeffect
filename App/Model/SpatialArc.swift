import Foundation

/// A coupled AE spatial segment has one distance clock for all three axes.
/// Store relative geometry so reparenting and moving an entire path do not
/// shift the timing. Only curved segments with depth need this payload.
final class SpatialArc: Equatable, Codable {
    let delta: SIMD3<Double>
    let outgoing: SIMD3<Double>
    let incoming: SIMD3<Double>
    private let lengths: [Double]

    init(_ delta: SIMD3<Double>, _ outgoing: SIMD3<Double>, _ incoming: SIMD3<Double>) {
        self.delta = delta
        self.outgoing = outgoing
        self.incoming = incoming
        // Reconstruct once on import / decode. Frame evaluation does a binary
        // search without allocating arrays or solving separate XY and Z paths.
        var table = [0.0]
        let steps = 64
        table.reserveCapacity(steps + 1)
        var previous = SIMD3<Double>.zero
        let second = delta + incoming
        for i in 1...steps {
            let t = Double(i) / Double(steps)
            let u = 1 - t
            var p = outgoing * (3 * u * u * t)
            p += second * (3 * u * t * t)
            p += delta * (t * t * t)
            let d = p - previous
            let distance = sqrt(d.x * d.x + d.y * d.y + d.z * d.z)
            table.append(table[i - 1] + distance)
            previous = p
        }
        lengths = table
    }

    private enum CodingKeys: CodingKey { case delta, outgoing, incoming }
    convenience init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(c.decode(SIMD3<Double>.self, forKey: .delta),
                      c.decode(SIMD3<Double>.self, forKey: .outgoing),
                      c.decode(SIMD3<Double>.self, forKey: .incoming))
    }

    static func == (a: SpatialArc, b: SpatialArc) -> Bool {
        a === b || (a.delta == b.delta && a.outgoing == b.outgoing && a.incoming == b.incoming)
    }

    func parameter(_ fraction: Double, reversed: Bool) -> Double {
        guard fraction > 0, fraction < 1, let total = lengths.last, total > 0, total.isFinite else { return fraction }
        let distance = (reversed ? 1 - fraction : fraction) * total
        var lo = 0, hi = lengths.count - 1
        while hi - lo > 1 {
            let mid = (lo + hi) / 2
            if lengths[mid] < distance { lo = mid } else { hi = mid }
        }
        let span = lengths[hi] - lengths[lo]
        let progress = span > 0 ? (distance - lengths[lo]) / span : 0
        let t = (Double(lo) + progress) / Double(lengths.count - 1)
        return reversed ? 1 - t : t
    }
}
