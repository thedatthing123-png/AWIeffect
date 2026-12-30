import Foundation

extension EaseCurve {
    /// A repeat discontinuity is a cut in source time. Differencing across the cut
    /// makes an ordinary forward loop look like a very fast reverse ramp.
    func cyclicSlope(at x: Double, reversed: Bool) -> Double? {
        guard kind == .cycleRepeat || kind == .cyclePingPong, x.isFinite else { return nil }
        var u = reversed ? 1 - x : x
        var scale = 1.0
        if let window {
            var base = self; base.window = nil
            guard window.start.isFinite, window.end.isFinite else { return nil }
            let width = window.end - window.start
            let span = base.progress(window.end) - base.progress(window.start)
            if abs(span) <= 1e-9 { return 1 }
            scale = width / span
            u = window.start + width * u
        }
        guard (0...1).contains(u), scale.isFinite else { return 0 }
        let cycles = min(1000, max(1, a.isFinite ? a : 3)).rounded()
        let legs = kind == .cycleRepeat ? cycles : 2 * cycles - 1
        let phase = u * legs, leg = min(legs - 1, floor(phase))
        let blend = min(1, max(0, b.isFinite ? b : 1))
        let direction = kind == .cyclePingPong && Int(leg) % 2 != 0 ? -1.0 : 1.0
        return direction * scale * legs * (1 - blend + blend * .pi / 2 * sin(.pi * (phase - leg)))
    }
}

/// A speed handle changes the source curve's slope on both sides of the same key, not a second speed track.
enum RemapSpeedEditing {
    enum Side: String, CaseIterable { case incoming = "In", both = "Linked", outgoing = "Out" }

    /// A graph samples the source track itself. Never differentiate across a cut or a
    /// jump. Binary search keeps dense key lists inexpensive while dragging.
    static func rate(atTime time: Double, in source: Animated<Double>, side: Side) -> Double {
        let keys = source.keyframes
        guard keys.count > 1, time.isFinite else { return 0 }
        var a = 0, b = keys.count - 1
        while b - a > 1 {
            let mid = (a + b) / 2
            if keys[mid].time <= time { a = mid } else { b = mid }
        }
        if abs(time - keys[a].time) < keyframeTimeEpsilon { return rate(source, at: a, side: side) ?? 0 }
        if abs(time - keys[b].time) < keyframeTimeEpsilon { return rate(source, at: b, side: side) ?? 0 }
        guard time > keys[a].time, time < keys[b].time,
              keys[a].interpolation != .hold,
              !(keys[a].interpolation == .bezier && keys[a].curve?.kind == .steps) else { return 0 }
        let duration = keys[b].time - keys[a].time
        if keys[a].interpolation == .bezier,
           let slope = keys[a].curve?.cyclicSlope(at: (time - keys[a].time) / duration,
                                                  reversed: keys[a].reversedSegment == true) {
            return slope * (keys[b].value - keys[a].value) / duration
        }
        let left = max(keys[a].time, time - 1.0 / 600)
        let right = min(keys[b].time, time + 1.0 / 600)
        let slope = (source.value(at: right) - source.value(at: left)) / (right - left)
        return slope.isFinite ? slope : 0
    }

    /// Sample just one side of a contact. A hold is a deliberate jump, not a huge
    /// sinusoidal velocity spike from differencing across the discontinuity.
    static func rate(_ source: Animated<Double>, at k: Int, side: Side) -> Double? {
        let keys = source.keyframes
        guard keys.indices.contains(k) else { return nil }
        if side == .both {
            let rates = [rate(source, at: k, side: .incoming), rate(source, at: k, side: .outgoing)].compactMap { $0 }
            return rates.isEmpty ? nil : rates.reduce(0, +) / Double(rates.count)
        }
        let i = side == .incoming ? k - 1 : k
        guard i >= 0, i + 1 < keys.count else { return nil }
        let left = keys[i], right = keys[i + 1]
        let duration = right.time - left.time
        guard duration > 1e-8 else { return nil }
        if left.interpolation == .hold || (left.interpolation == .bezier && left.curve?.kind == .steps) { return 0 }
        if left.interpolation == .bezier,
           let slope = left.curve?.cyclicSlope(at: side == .incoming ? 1 : 0, reversed: left.reversedSegment == true) {
            return slope * (right.value - left.value) / duration
        }
        let dt = min(1.0 / 600, duration * 0.0005)
        let t = keys[k].time
        let slope = side == .incoming ? (keys[k].value - source.value(at: t - dt)) / dt
                                      : (source.value(at: t + dt) - keys[k].value) / dt
        return slope.isFinite ? slope : nil
    }

    static func settingRate(_ raw: Double, at k: Int, in source: Animated<Double>, side: Side = .both) -> Animated<Double> {
        guard raw.isFinite, source.keyframes.indices.contains(k) else { return source }
        var a = source
        let rate = min(64, max(-64, raw))
        if side != .incoming, k + 1 < a.keyframes.count {
            let dt = a.keyframes[k + 1].time - a.keyframes[k].time
            if dt > 1e-8 {
                let dv = a.keyframes[k + 1].value - a.keyframes[k].value
                if abs(dv) > 1e-9, a.keyframes[k].interpolation != .hold {
                    if a.keyframes[k].interpolation == .linear { a.keyframes[k + 1].easeIn = .linearIn }
                    a.keyframes[k].interpolation = .bezier
                    a.keyframes[k].curve = nil
                    a.keyframes[k].reversedSegment = nil
                    a.keyframes[k].easeOut = EaseHandle(x: 1.0 / 3, y: rate * dt / (3 * dv))
                }
            }
        }
        if side != .outgoing, k > 0 {
            let dt = a.keyframes[k].time - a.keyframes[k - 1].time
            if dt > 1e-8 {
                let dv = a.keyframes[k].value - a.keyframes[k - 1].value
                if abs(dv) > 1e-9, a.keyframes[k - 1].interpolation != .hold {
                    if a.keyframes[k - 1].interpolation == .linear { a.keyframes[k - 1].easeOut = .linearOut }
                    a.keyframes[k - 1].interpolation = .bezier
                    a.keyframes[k - 1].curve = nil
                    a.keyframes[k - 1].reversedSegment = nil
                    a.keyframes[k].easeIn = EaseHandle(x: 2.0 / 3, y: 1 - rate * dt / (3 * dv))
                }
            }
        }
        return a
    }
}

@MainActor extension EditorState {
    @discardableResult func addSourceTimeKey() -> UUID? {
        guard let l = selectedLayer, l.supportsSourceTiming else { return nil }
        let time = project.snapToFrame(min(l.outPoint, max(l.inPoint, currentTime)))
        beginEdit("Add Remap Key")
        if l.timeRemap == nil { enableTimeRemap() }
        mutate("Add Remap Key") { p in if let i = selectedIndex { p.layers[i].timeRemap?.insertSampledKey(at: time) } }
        endEdit(); AudioPreview.shared.invalidate()
        return selectedLayer?.timeRemap?.keyframes.first { abs($0.time - time) < keyframeTimeEpsilon }?.id
    }
    func setSourceKeyRate(_ rate: Double, side: RemapSpeedEditing.Side = .both) {
        let snapshot = live.project ?? project
        guard rate.isFinite, let id = selectedLayerID, let l = snapshot.layers.first(where: { $0.id == id }), l.supportsSourceTiming else { return }
        beginEdit("Remap Speed")
        if l.timeRemap == nil { enableTimeRemap() }
        let time = project.snapToFrame(min(l.outPoint, max(l.inPoint, currentTime)))
        coalescedEdit("Remap Speed") { l in
            guard var a = l.timeRemap else { return }
            a.insertSampledKey(at: time)
            guard let i = a.keyframes.firstIndex(where: { abs($0.time - time) < keyframeTimeEpsilon }) else { return }
            l.timeRemap = RemapSpeedEditing.settingRate(rate, at: i, in: a, side: side)
        }
        AudioPreview.shared.invalidate()
    }
}
