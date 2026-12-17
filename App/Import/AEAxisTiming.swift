import Foundation

extension AEPImporter {
    /// AE can serialize a combined fallback beside authored X/Y channels.
    /// Bit 11 of the leader's tdsb selects the active channels. Older
    /// streams without that flag record fall back to agreement at the keys.
    static func separatedPosition(_ group: AEProp, combined: AEValue?, timebase: Double,
                                  layerStart: Double) -> Animated<Vec2>? {
        func axis(_ name: String) -> AEValue? {
            guard case .value(let chunk)? = group.find(name)?.kind else { return nil }
            return readValue(chunk, timebase: timebase, layerStart: layerStart)
        }
        var declared = false
        if case .value(let leader)? = group.find("ADBE Position")?.kind,
           let flags = leader.child("tdsb"), flags.data.count >= 4 {
            guard flags.u32(0) & 0x800 != 0 else { return nil }
            declared = true
        }
        guard let x = axis("ADBE Position_0"), let y = axis("ADBE Position_1") else { return nil }
        if let combined, !declared {
            guard !x.keys.isEmpty || !y.keys.isEmpty,
                  !combined.expressionEnabled || (combined.expression ?? "").isEmpty else { return nil }
        }
        let ax: Animated<Double> = animated(x, fallback: 0)
        let ay: Animated<Double> = animated(y, fallback: 0)
        if let combined, !declared {
            for key in combined.keys {
                guard key.value.count >= 2,
                      abs(ax.value(at: key.time) - key.value[0]) < 0.01,
                      abs(ay.value(at: key.time) - key.value[1]) < 0.01 else { return nil }
            }
        }
        return combinedAxes(ax, ay)
    }

    /// Merge keys for the position pad without restarting the other axis at
    /// each intermediate key. A window samples the original time curve.
    static func combinedAxes(_ x: Animated<Double>, _ y: Animated<Double>) -> Animated<Vec2> {
        var track = Animated(Vec2(x.staticValue, y.staticValue))
        let times = Set(x.keyframeTimes + y.keyframeTimes).sorted()
        track.keyframes = times.map { t in
            Keyframe(time: t, value: Vec2(x.value(at: t), y.value(at: t)))
        }
        guard times.count > 1 else { return track }

        func span(_ keys: [Keyframe<Double>], _ index: inout Int, _ start: Double, _ end: Double) -> AxisTiming.Span? {
            while index + 1 < keys.count && keys[index + 1].time <= start { index += 1 }
            guard index + 1 < keys.count, start >= keys[index].time else { return nil }
            let a = keys[index], b = keys[index + 1]
            guard a.value != b.value, b.time > a.time else { return nil }
            switch a.interpolation {
            case .linear: return .linear
            case .hold: return a.reversedSegment == true ? .incomingHold : .hold
            case .bezier:
                let p = a.easeOut, q = b.easeIn
                if start == a.time && end == b.time { return .cubic(p, q) }
                let left = (start - a.time) / (b.time - a.time)
                let right = (end - a.time) / (b.time - a.time)
                let low = BezierTiming.progress(x: left, p1: p, p2: q)
                let high = BezierTiming.progress(x: right, p1: p, p2: q)
                return .window(p, q, left, right, low, high, b.value - a.value)
            }
        }

        var ix = 0, iy = 0
        for i in 0..<(times.count - 1) {
            let sx = span(x.keyframes, &ix, times[i], times[i + 1])
            let sy = span(y.keyframes, &iy, times[i], times[i + 1])
            // Keep the ordinary graph editable for a shared timing curve.
            if let sx, let sy, sx != sy {
                track.keyframes[i].axisTiming = AxisTiming(sx, sy)
                continue
            }
            switch sx ?? sy ?? .linear {
            case .linear: break
            case .hold, .incomingHold:
                track.keyframes[i].interpolation = .hold
                if (sx ?? sy) == .incomingHold { track.keyframes[i].reversedSegment = true }
            case .cubic(let p, let q):
                track.keyframes[i].interpolation = .bezier
                track.keyframes[i].easeOut = p
                track.keyframes[i + 1].easeIn = q
            case .window:
                track.keyframes[i].axisTiming = AxisTiming(sx ?? .linear, sy ?? .linear)
            }
        }
        return track
    }

    /// Scale curves encode velocity in signed fractions per second. Compute
    /// the handles before conversion to percent, separately on each axis.
    static func scaleTrack(_ source: AEValue) -> Animated<Vec2> {
        vectorTrack(source, multiplier: 100, fallback: Vec2(100, 100))
    }

    static func scaleDepthTrack(_ source: AEValue) -> Animated<Double> {
        var scalar = source
        scalar.staticValue = [source.staticValue.indices.contains(2) ? source.staticValue[2] : 1]
        scalar.keys = source.keys.compactMap { original in
            guard original.value.indices.contains(2) else { return nil }
            var key = original
            key.value = [original.value[2]]
            if let ease = original.zEase {
                (key.inSpeed, key.inInfluence, key.outSpeed, key.outInfluence) = ease
            }
            return key
        }
        return animated(scalar, fallback: 100) { [$0[0] * 100] }
    }

    /// Vector-group scale already uses percent, and shape sizes use pixels.
    static func vectorTrack(_ source: AEValue, multiplier: Double = 1, fallback: Vec2) -> Animated<Vec2> {
        func axis(_ index: Int) -> Animated<Double> {
            var scalar = source
            let defaultValue = index == 0 ? fallback.x : fallback.y
            scalar.staticValue = [source.staticValue.indices.contains(index) ? source.staticValue[index] : defaultValue / multiplier]
            scalar.keys = source.keys.compactMap { original in
                guard original.value.indices.contains(index) else { return nil }
                var key = original
                key.value = [original.value[index]]
                if index == 1, let ease = original.yEase {
                    (key.inSpeed, key.inInfluence, key.outSpeed, key.outInfluence) = ease
                }
                return key
            }
            return animated(scalar, fallback: defaultValue) { [$0[0] * multiplier] }
        }
        var result = combinedAxes(axis(0), axis(1))
        result.expression = source.expression
        result.expressionEnabled = source.expressionEnabled
        return result
    }
}
