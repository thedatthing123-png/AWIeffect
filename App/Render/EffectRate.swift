import Foundation

/// The integral of a rate curve. Each sample depends only on the authored
/// curve and requested time, so seeking and export share the same phase.
enum EffectRate {
    static func phase(_ effect: EffectInstance, key: String, time: Double,
                      range: ClosedRange<Double>, fallback: Double = 0, origin: Double = 0) -> Double {
        guard time.isFinite, origin.isFinite else { return 0 }
        let setting = effect.value(key)
        func rate(_ t: Double) -> Double {
            min(range.upperBound, max(range.lowerBound, setting?.number(at: t) ?? fallback))
        }
        guard case .number(let animation)? = setting, animation.keyframes.count > 1, time != origin else {
            return (time - origin) * rate(time)
        }
        let start = min(origin, time), end = max(origin, time)
        var cursor = start, total = 0.0
        func integrate(to upper: Double, index: Int) -> Double {
            let span = upper - cursor
            let keys = animation.keyframes
            guard index >= 0, index + 1 < keys.count else { return span * rate(cursor + span * 0.5) }
            let a = keys[index], b = keys[index + 1]
            if a.interpolation == .hold { return span * rate(cursor + span * 0.5) }
            if a.interpolation == .bezier, let curve = a.curve, curve.window == nil,
               range.contains(a.value), range.contains(b.value), b.time > a.time {
                let length = b.time - a.time
                let x0 = (cursor - a.time) / length, x1 = (upper - a.time) / length
                func area(_ x: Double) -> Double {
                    // All repeated sweeps have mean 1/2. Integrate the last,
                    // incomplete sweep analytically, even for a thousand cycles.
                    let count = min(1000, max(1, curve.a.isFinite ? curve.a : 3)).rounded()
                    let legs = curve.kind == .cycleRepeat ? count : 2 * count - 1
                    let phase = min(1, max(0, x)) * legs, leg = floor(phase)
                    let f = phase - leg
                    let smooth = min(1, max(0, curve.b.isFinite ? curve.b : 1))
                    let cosine = 0.5 * (f - sin(.pi * f) / .pi)
                    let rise = (1 - smooth) * f * f * 0.5 + smooth * cosine
                    let down = curve.kind == .cyclePingPong && Int(leg) % 2 != 0
                    return (leg * 0.5 + (down ? f - rise : rise)) / legs
                }
                if curve.kind == .cycleRepeat || curve.kind == .cyclePingPong {
                    let integral = a.reversedSegment == true
                        ? x1 - x0 - (area(1 - x0) - area(1 - x1)) : area(x1) - area(x0)
                    return span * a.value + (b.value - a.value) * integral * length
                }
                if curve.kind == .steps {
                    // A staircase is a sum of unit jumps. Its area is the
                    // total time spent above each edge, not four sparse samples.
                    let count = min(32, max(2, (curve.a.isFinite ? curve.a : 4).rounded()))
                    let offset = min(0.9, max(-0.9, curve.b.isFinite ? curve.b : 0))
                    let backwards = a.reversedSegment == true
                    let left = backwards ? 1 - x1 : x0, right = backwards ? 1 - x0 : x1
                    var sum = 0.0
                    for j in 1..<Int(count) {
                        let edge = (Double(j) - offset) / count
                        sum += max(0, right - max(left, edge))
                    }
                    let weight = backwards ? x1 - x0 - sum / count : sum / count
                    return span * a.value + (b.value - a.value) * weight * length
                }
            }
            // Four-point Gauss–Legendre. Interior samples also preserve hold
            // keys without sampling the value jump on a segment boundary.
            let half = (upper - cursor) / 2
            let mid = cursor + half
            return half * (0.6521451549 * (rate(mid - 0.3399810436 * half) + rate(mid + 0.3399810436 * half))
                         + 0.3478548451 * (rate(mid - 0.8611363116 * half) + rate(mid + 0.8611363116 * half)))
        }
        var index = -1
        for (i, key) in animation.keyframes.enumerated() {
            if key.time <= cursor { index = i; continue }
            if key.time >= end { break }
            total += integrate(to: key.time, index: index)
            cursor = key.time
            index = i
        }
        total += integrate(to: end, index: index)
        return time < origin ? -total : total
    }
}
