import Foundation

/// Pure time-domain responses. No random state or frame clock, including at shutter subsamples.
enum MotionResponse {
    static func ease(_ value: Double) -> Double {
        let x = min(1, max(0, value))
        return x * x * x * (10 + x * (-15 + 6 * x))
    }

    /// Hit is the exact peak. The last part of the envelope lands at zero with zero velocity.
    static func recoil(seconds: Double, attack: Double, release: Double, frequency: Double,
                       damping: Double) -> Double {
        guard seconds.isFinite, seconds < release, seconds >= -attack else { return 0 }
        if seconds < 0 { return ease(1 + seconds / max(0.0001, attack)) }
        let u = seconds / max(0.0001, release)
        let decay = max(0, damping) * u
        let ring = cos(seconds * frequency * 2 * Double.pi)
        return ring * (1 + decay) * exp(-decay) * (1 - ease((u - 0.6) / 0.4))
    }

    /// Independent attack and release curves in a shared event. A shifted channel can overlap
    /// the next event without wrapping the current pulse across the interval boundary.
    static func pulse(phase: Double, width: Double, attackShare: Double) -> Double {
        guard phase >= 0, phase < width else { return 0 }
        let u = phase / max(width, 0.0001)
        let a = min(0.95, max(0.05, attackShare))
        return u < a ? ease(u / a) : ease((1 - u) / (1 - a))
    }

    static func jitter(phase: Double, seed: Double, channel: Double, travel: Double) -> Double {
        let k = floor(phase)
        func sample(_ n: Double) -> Double {
            let v = sin(n * 12.9898 + seed * 78.233 + channel * 37.719) * 43758.5453
            return (v - floor(v)) * 2 - 1
        }
        let a = sample(k)
        guard travel > 0 else { return a }
        return a + (sample(k + 1) - a) * ease((phase - k) / travel)
    }
}
