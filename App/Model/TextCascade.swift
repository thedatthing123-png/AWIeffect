import Foundation

/// A single time curve sends a pose through the ordered units of a title.
/// No previous-frame state: playback, backwards scrubbing and export agree.
struct TextCascade: Codable, Equatable {
    var progress = Animated(0.0)
    var unit: TextUnit = .charactersExcludingSpaces
    var order: TextStagger.Order = .forward
    var seed = 1
    var spread = 62.0
    var bounce = 25.0
    var settle = 46.0
    var exit = false
    // Missing on existing projects and on the original dramatic preset.
    // Progress keys remain the one clock when a title is moved, stretched or reused.
    var timing: Timing? = nil

    struct Timing: Codable, Equatable {
        var pinEnd = false
        var distribution = TextStagger.Curve.linear
        var response = Response.glide
        var frequency = 1.5
        var damping = 4.0
        var visualOrder = false
        var opacitySpan = 0.72
        var scaleSpan = 1.0
        var rotationSpan = 1.0

        enum Response: String, Codable, CaseIterable {
            case glide = "Glide", smooth = "Smooth", straight = "Linear"

            func remaining(_ u: Double) -> Double {
                let x = min(1, max(0, u))
                switch self {
                case .straight: return 1 - x
                case .smooth: return (1 - x) * (1 - x) * (1 + 2 * x)
                case .glide: return (1 - x) * (1 - x) * (1 - x) * (1 + 3 * x)
                }
            }
        }
    }

    struct Window: Equatable {
        var start: Double
        var spacing: Double
        var travel: Double
        var end: Double { start + spacing + travel }
    }

    /// Seconds in the linear master clock. The graph is still a deliberate time warp.
    var window: Window? {
        guard let a = progress.keyframes.first, let b = progress.keyframes.last,
              a.time.isFinite, b.time.isFinite, b.time - a.time > 1e-8 else { return nil }
        let span = b.time - a.time
        let gap = min(timing == nil ? 0.94 : 1, max(0, spread / 100)) * span
        return Window(start: a.time, spacing: gap, travel: max(0, span - gap))
    }

    enum Handle: CaseIterable { case start, spacing, land }

    /// Retime the existing progress track, preserving IDs, custom eases and intermediate
    /// keys. The first and last keys are always the absolute reference for this edit.
    mutating func set(_ handle: Handle, seconds: Double, limits: ClosedRange<Double>, frame: Double) {
        guard let old = window, seconds.isFinite, let timing, frame.isFinite,
              frame > 0, limits.upperBound > limits.lowerBound else { return }
        let span = old.spacing + old.travel
        let minTravel = min(frame, span)
        var next = old
        switch handle {
        case .start:
            if timing.pinEnd {
                next.start = max(limits.lowerBound, min(old.end - old.spacing - minTravel, seconds))
                next.travel = old.end - next.start - old.spacing
            } else {
                next.start = max(limits.lowerBound, min(limits.upperBound - span, seconds))
            }
        case .spacing:
            let available = timing.pinEnd ? span - minTravel : limits.upperBound - old.start - old.travel
            next.spacing = max(0, min(available, seconds))
            if timing.pinEnd { next.travel = span - next.spacing }
        case .land:
            next.travel = max(minTravel, min(seconds - old.start - old.spacing,
                                              limits.upperBound - old.start - old.spacing))
        }
        let duration = next.spacing + next.travel
        guard next.start >= limits.lowerBound - 1e-8, next.travel > 0,
              next.end <= limits.upperBound + 1e-8, duration.isFinite else { return }
        var keys = progress.keyframes
        for i in keys.indices {
            keys[i].time = next.start + ((keys[i].time - old.start) / span) * duration
            if i > 0, keys[i].time - keys[i - 1].time < keyframeTimeEpsilon { return }
        }
        progress.keyframes = keys
        spread = 100 * next.spacing / duration
    }

    static func editorial(start: Double, limit: Double, fontSize: Double, count: Int,
                          targets: [UInt32]? = nil) -> TextAnimator {
        let available = max(0, limit - start)
        let travel = min(0.30, available)
        let stagger = min(max(0, available - travel), 0.025 * Double(max(1, count) - 1))
        var a = TextAnimator(name: "Cascade II")
        a.properties.position = Animated(Vec2(0, 0.32 * max(1, fontSize)))
        a.properties.opacity = Animated(0.0)
        a.selector.targetIDs = targets
        var motion = TextCascade()
        motion.timing = Timing()
        motion.bounce = 0
        motion.spread = 100 * stagger / max(1e-8, travel + stagger)
        motion.progress.insertKeyframe(Keyframe(time: start, value: 0))
        motion.progress.insertKeyframe(Keyframe(time: start + stagger + travel, value: 100))
        a.cascade = motion
        return a
    }

    static func make(start: Double, end: Double, targets: [UInt32]? = nil) -> TextAnimator {
        var a = TextAnimator(name: "Cascade")
        a.properties.position = Animated(Vec2(500, 500))
        a.properties.scale = Animated(Vec2.zero)
        a.properties.rotation = Animated(180.0)
        a.selector.targetIDs = targets
        var motion = TextCascade()
        motion.progress.insertKeyframe(Keyframe(time: start, value: 0))
        motion.progress.insertKeyframe(Keyframe(time: end, value: 100))
        a.cascade = motion
        return a
    }

    struct Pose {
        let travel: Double
        let turn: Double
        let size: Double
        var fade: Double? = nil
        var isRest: Bool { travel == 0 && turn == 0 && size == 0 && (fade ?? 0) == 0 }
        static let rest = Pose(travel: 0, turn: 0, size: 0)
        static let entry = Pose(travel: 1, turn: 1, size: 1)
    }

    /// Spread is the fraction of the entire move reserved for offsetting starts.
    /// The residual time always includes the final unit's complete settle.
    func pose(progress value: Double, rank: Int, last: Int) -> Pose {
        let p = value.isFinite ? min(1, max(0, value / 100)) : 1
        if let timing {
            let delay = last > 0 ? min(1, max(0, spread / 100)) : 0
            let q = min(1, max(0, Double(rank) / Double(max(1, last))))
            let start = delay * timing.distribution.progress(q)
            let u = p >= 1 ? 1 : (p - start) / max(1e-8, 1 - delay)
            let t = exit ? 1 - u : u
            if t <= 0 { return .entry }
            if t >= 1 { return .rest }
            let strength = min(0.80, max(0, bounce / 100))
            let tail = min(0.8, max(0, settle / 100)) * min(1, strength * 20)
            func response(_ x: Double, amplitude: Double) -> Double {
                if x >= 1 { return 0 }
                let y = timing.response.remaining(x / (1 - tail))
                guard tail > 0 else { return y }
                // A finite, smoothly windowed spring. The oscillation starts slightly
                // before contact so approach and rebound share a continuous slope.
                let v = max(0, (x - (1 - tail) * 0.80) / (1 - (1 - tail) * 0.80))
                let envelope = sin(.pi * v)
                let wave = sin(2 * .pi * min(5, max(0.25, timing.frequency)) * v)
                let decay = exp(-min(12, max(0, timing.damping)) * v)
                return y - amplitude * strength * envelope * envelope * wave * decay
            }
            return Pose(travel: response(t, amplitude: 0.4),
                        turn: response(t / max(0.05, timing.rotationSpan), amplitude: 0.65),
                        size: response(t / max(0.05, timing.scaleSpan), amplitude: 1),
                        fade: Timing.Response.smooth.remaining(t / max(0.05, timing.opacitySpan)))
        }
        let delay = last > 0 ? min(0.94, max(0, spread / 100)) : 0
        let start = delay * Double(rank) / Double(max(1, last))
        let u = (p - start) / (1 - delay)
        let t = exit ? 1 - u : u
        if t <= 0 { return .entry }
        if t >= 1 { return .rest }

        func smooth(_ x: Double) -> Double {
            let v = min(1, max(0, x))
            return v*v*(3-2*v)
        }
        let power = min(0.8, max(0, bounce / 100))
        let tail = min(0.8, max(0, settle / 100)) * min(1, power * 20)
        let landing = 1 - tail
        let approach = 1 - smooth(t / landing)
        if tail == 0 { return Pose(travel: approach, turn: approach, size: approach) }
        // Separate travel, spin and scale responses. Applying the size rebound
        // to a 500px offset would push letters far past the neighboring line.
        let phase = (t - landing) / max(0.001, tail)
        let kick = smooth((phase + 0.5) / 0.65) - 1.22 * smooth((phase - 0.15) / 0.5)
                 + 0.22 * smooth((phase - 0.65) / 0.35)
        let wave = power * kick * smooth(t / landing)
        return Pose(travel: approach - 0.20 * wave, turn: approach - 0.36 * wave, size: approach - wave)
    }
}
