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
        static let rest = Pose(travel: 0, turn: 0, size: 0)
        static let entry = Pose(travel: 1, turn: 1, size: 1)
    }

    /// Spread is the fraction of the entire move reserved for offsetting starts.
    /// The residual time always includes the final unit's complete settle.
    func pose(progress value: Double, rank: Int, last: Int) -> Pose {
        let p = value.isFinite ? min(1, max(0, value / 100)) : 1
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
