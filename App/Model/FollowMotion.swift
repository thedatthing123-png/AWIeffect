import Foundation

struct FollowMotion: Codable, Equatable {
    var mix = 0.65
    var frequency = 3.0
    var damping = 0.65
    var limit = 100.0
    var sway: Double? = nil
    var swayFrequency: Double? = nil

    var hasSway: Bool { (sway ?? 0) > 0 }

    private func wave(at time: Double, from start: Double) -> Double {
        guard let sway, sway.isFinite, sway > 0, time >= start,
              time.isFinite, start.isFinite else { return 0 }
        let hz = min(4, max(0.1, swayFrequency ?? 0.75))
        let elapsed = time - start
        return sway * sin(elapsed * hz * 2 * .pi)
    }

    func rotationOffset(at time: Double, from start: Double, target: (Double) -> Double) -> Double {
        offset(at: time, from: start) { Vec2(target($0), 0) }.x + wave(at: time, from: start)
    }

    /// A bounded, fixed-step history keeps the result independent of scrub order.
    func offset(at time: Double, from start: Double, target: (Double) -> Vec2) -> Vec2 {
        guard time.isFinite, start.isFinite, time > start, mix.isFinite, mix > 0 else { return .zero }
        let step = 1.0 / 120
        let omega = 2 * Double.pi * min(8, max(0.75, frequency.isFinite ? frequency : 3))
        let friction = 2 * omega * min(2, max(0.1, damping.isFinite ? damping : 0.65))
        let initial = max(start, (time / step).rounded(.down) * step - 72 * step)
        var position = target(initial), velocity = Vec2.zero
        var t = initial
        for _ in 0..<74 where t < time - 1e-10 {
            let dt = min(step, time - t)
            t += dt
            velocity = velocity + ((target(t) - position) * (omega * omega) - velocity * friction) * dt
            position = position + velocity * dt
        }
        let delta = (position - target(time)) * min(1, mix)
        let magnitude = hypot(delta.x, delta.y)
        guard magnitude.isFinite, magnitude > 0 else { return .zero }
        return delta * min(1, (limit.isFinite ? max(0, limit) : 100) / magnitude)
    }

    func position(_ track: Animated<Vec2>, at time: Double, anchor: Double = 0) -> Vec2 {
        let value = track.value(at: time)
        let lag = track.keyframes.count > 1
            ? offset(at: time, from: max(anchor, track.keyframes.first?.time ?? anchor)) { track.value(at: $0) }
            : .zero
        return value + lag + Vec2(0, wave(at: time, from: anchor))
    }

    func depth(_ track: Animated<Double>, at time: Double) -> Double {
        let value = track.value(at: time)
        guard track.keyframes.count > 1, let start = track.keyframes.first?.time else { return value }
        return value + offset(at: time, from: start) { Vec2(track.value(at: $0), 0) }.x
    }

    static func bake<Value: Interpolatable>(_ track: Animated<Value>, from start: Double, to end: Double, fps: Double,
                                            value: (Double) -> Value) -> Animated<Value>? {
        guard fps.isFinite, fps > 0, (end - start).isFinite, end > start,
              (end - start) * fps <= 3600 else { return nil }
        let steps = Int(((end - start) * fps).rounded(.up))
        var result = track
        result.keyframes.removeAll { $0.time >= start - keyframeTimeEpsilon && $0.time <= end + keyframeTimeEpsilon }
        for index in 0...steps {
            let t = min(end, start + Double(index) / fps)
            result.insertKeyframe(Keyframe(time: t, value: value(t)))
        }
        return result
    }
}
