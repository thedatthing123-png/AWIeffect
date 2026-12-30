import Foundation

struct PuppetPinGroup: Codable, Equatable, Identifiable {
    var id = UUID()
    var name: String
    var pins: [Int]
    var driver: Int? = nil
    var root: Int? = nil
    var motion: FollowMotion? = nil
    var origin: Double? = nil
    var phase: Double? = nil
    var bypassed: Bool? = nil
    var weights: [Int: Double]? = nil

    func influence(of pin: Int) -> Double {
        let weight = weights?[pin] ?? 100
        return weight.isFinite ? min(1, max(0, weight / 100)) : 1
    }

    mutating func removePin(_ index: Int) {
        func remap(_ pin: Int) -> Int? { pin == index ? nil : (pin > index ? pin - 1 : pin) }
        pins = pins.compactMap(remap)
        driver = driver.flatMap(remap)
        root = root.flatMap(remap)
        if let weights {
            self.weights = weights.reduce(into: [:]) { updated, entry in
                if let pin = remap(entry.key) { updated[pin] = entry.value }
            }
        }
    }
}

enum BoneFollowDriver: String, CaseIterable, Codable {
    case combined = "Bone + Parent"
    case own = "Bone"
    case parent = "Parent Chain"
    case controller = "Rig Control"
}

struct FollowMotionWindow: Codable, Equatable {
    var start: Double
    var end: Double
    var transition = 0.15

    func retimed(_ operation: AnimationTraversal.Operation) -> Self {
        switch operation {
        case .shift(let delta): return Self(start: start + delta, end: end + delta, transition: transition)
        case .scaleTime(let origin, let scale) where scale > 0:
            return Self(start: origin + (start - origin) * scale, end: origin + (end - origin) * scale,
                        transition: transition * scale)
        case .reverse(let sum): return Self(start: sum - end, end: sum - start, transition: transition)
        default: return self
        }
    }

    func weight(at time: Double) -> Double {
        guard time >= start, time <= end else { return 0 }
        guard transition > 0 else { return 1 }
        let u = min(1, min(time - start, end - time) / min(transition, max(0.001, (end - start) / 2)))
        return u * u * (3 - 2 * u)
    }
}

struct FollowMotion: Codable, Equatable {
    var mix = 0.65
    var frequency = 3.0
    var damping = 0.65
    var limit = 100.0
    var sway: Double? = nil
    var swayFrequency: Double? = nil
    var window: FollowMotionWindow? = nil
    var alongPath: Bool? = nil
    var swayDirection: Double? = nil
    var bias: Vec2? = nil

    var hasSway: Bool { (sway ?? 0) > 0 }

    private func wave(at time: Double, from start: Double, phase: Double = 0) -> Double {
        guard let sway, sway.isFinite, sway > 0, time >= start,
              time.isFinite, start.isFinite else { return 0 }
        let hz = min(4, max(0.1, swayFrequency ?? 0.75))
        let elapsed = time - start
        return sway * sin(elapsed * hz * 2 * .pi + phase)
    }

    func rotationOffset(at time: Double, from start: Double, target: (Double) -> Double) -> Double {
        let weight = window?.weight(at: time) ?? 1
        guard weight > 0 else { return 0 }
        let reset = max(start, window?.start ?? start)
        let lag = offset(at: time, from: reset) { Vec2(target($0), 0) }.x
        return (lag + wave(at: time, from: reset)) * weight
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
        let weight = window?.weight(at: time) ?? 1
        guard weight > 0 else { return value }
        let reset = max(anchor, window?.start ?? anchor)
        var lag = track.keyframes.count > 1
            ? offset(at: time, from: max(reset, track.keyframes.first?.time ?? reset)) { track.value(at: $0) }
            : .zero
        if alongPath == true, lag != .zero {
            let span = 1.0 / 120
            let delta = track.value(at: time + span) - track.value(at: time - span)
            let magnitude = hypot(delta.x, delta.y)
            if magnitude > 1e-6 {
                let tangent = delta * (1 / magnitude)
                lag = tangent * (lag.x * tangent.x + lag.y * tangent.y)
            }
        }
        return value + (lag + Vec2(0, wave(at: time, from: reset))) * weight
    }

    /// Group lag is driven by authored motion only. A group never samples another group's output.
    func groupOffset(at time: Double, from start: Double, driver: Animated<Vec2>?, phase: Double) -> Vec2 {
        let weight = window?.weight(at: time) ?? 1
        guard time.isFinite, start.isFinite, time >= start, weight > 0 else { return .zero }
        let reset = max(start, window?.start ?? start)
        let spring = driver.map { track in
            track.keyframes.count > 1
                ? offset(at: time, from: max(reset, track.keyframes.first?.time ?? reset)) { track.value(at: $0) }
                : .zero
        } ?? .zero
        let angle = (swayDirection ?? 90) * .pi / 180
        let oscillation = Vec2(cos(angle), sin(angle)) * wave(at: time, from: reset, phase: phase)
        let drift = (bias ?? .zero) * (1 - exp(-max(0, time - reset) * 5))
        let delta = (spring + oscillation + drift) * weight
        let length = hypot(delta.x, delta.y)
        guard length.isFinite, length > 0, limit.isFinite else { return .zero }
        return delta * min(1, max(0, limit) / length)
    }

    func depth(_ track: Animated<Double>, at time: Double) -> Double {
        let value = track.value(at: time)
        let weight = window?.weight(at: time) ?? 1
        guard weight > 0, track.keyframes.count > 1, let start = track.keyframes.first?.time else { return value }
        return value + weight * offset(at: time, from: max(window?.start ?? start, start)) { Vec2(track.value(at: $0), 0) }.x
    }

    static func bake<Value: Interpolatable>(_ track: Animated<Value>, from start: Double, to end: Double, fps: Double,
                                            value: (Double) -> Value) -> Animated<Value>? {
        guard fps.isFinite, fps > 0, (end - start).isFinite, end > start,
              (end - start) * fps <= 3600 else { return nil }
        let steps = Int(((end - start) * fps).rounded(.up))
        var result = track
        // Samples are monotonic. Appending avoids a quadratic search through
        // thousands of keys for every joint in a branch.
        result.keyframes = track.keyframes.filter { $0.time < start - keyframeTimeEpsilon }
        if !result.keyframes.isEmpty { result.keyframes[result.keyframes.count - 1].spatialArc = nil }
        let leading = result.keyframes.count
        result.keyframes.reserveCapacity(track.keyframes.count + steps + 1)
        for index in 0...steps {
            if index.isMultiple(of: 64), Task.isCancelled { return nil }
            let t = min(end, start + Double(index) / fps)
            if result.keyframes.count > leading, let previous = result.keyframes.last, abs(previous.time - t) < keyframeTimeEpsilon {
                result.keyframes.removeLast()
            }
            result.keyframes.append(Keyframe(time: t, value: value(t)))
        }
        result.keyframes.append(contentsOf: track.keyframes.filter { $0.time > end + keyframeTimeEpsilon })
        return result
    }
}
