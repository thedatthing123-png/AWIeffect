import AVFoundation

/// One placement per audible occurrence. The library and the layer's own
/// remap, filters and volume keys stay in their original composition clocks.
enum NestedAudio {
    struct Clock: Equatable, Encodable {
        /// A single monotonic portion of a keyed curve. Fold adjacent constant
        /// speeds into the affine transform immediately preceding the next curve.
        struct Leg: Equatable, Encodable {
            let offset, rate: Double
            let map: Animated<Double>
            let start, end, from, to: Double

            // At a Repeat reset the outgoing pass reaches its own end and
            // the incoming pass begins at the opposite side of the jump.
            func sample(_ time: Double) -> Double {
                if time <= start { return from }
                if time >= end { return to }
                return map.value(at: time)
            }

            func inverse(_ value: Double) -> Double {
                let up = to > from
                if up ? value <= from : value >= from { return start }
                if up ? value >= to : value <= to { return end }
                var lo = start, hi = end
                for _ in 0..<48 {
                    let mid = lo + (hi - lo) / 2
                    if (map.value(at: mid) < value) == up { lo = mid } else { hi = mid }
                }
                return lo + (hi - lo) / 2
            }
        }

        var offset = 0.0
        var rate = 1.0
        var legs: [Leg] = []
        var curved: Bool { !legs.isEmpty }
        var backwards: Bool {
            legs.reduce(rate < 0) { reversed, leg in
                reversed != ((leg.rate < 0) != (leg.to < leg.from))
            }
        }
        func local(_ root: Double, forPCM: Bool = false) -> Double {
            var t = root
            for leg in legs {
                let input = leg.offset + leg.rate * t
                // Clipping needs one-sided limits. An actual sample exactly
                // on a reversed reset, or rounded just before a turn, follows
                // the original picture curve at that sample's precise time.
                if forPCM, input <= leg.start || input >= leg.end,
                   let kind = leg.map.keyframes.first?.curve?.kind {
                    switch kind {
                    case .cycleRepeat, .cyclePingPong, .bounceIn, .bounceOut:
                        t = leg.map.value(at: input)
                        continue
                    default: break
                    }
                }
                t = leg.sample(input)
            }
            return offset + rate * t
        }
        func root(_ local: Double) -> Double {
            var t = (local - offset) / rate
            for leg in legs.reversed() { t = (leg.inverse(t) - leg.offset) / leg.rate }
            return t
        }

        func clip(_ window: Range<Double>, from start: Double, to end: Double) -> Range<Double>? {
            guard start.isFinite, end.isFinite, rate.isFinite, rate != 0, offset.isFinite, end > start else { return nil }
            let reverse = backwards
            if curved {
                // Disjoint cues never need a numerical inverse.
                let first = local(window.lowerBound), last = local(window.upperBound)
                guard first != last, min(first, last) < end, max(first, last) > start else { return nil }
            }
            let a = max(window.lowerBound, root(reverse ? end : start))
            let b = min(window.upperBound, root(reverse ? start : end))
            return b > a ? a..<b : nil
        }

        /// Visit monotonic runs without allocating a Clock for every pass at once.
        /// Only Repeat needs distinct one-sided source times at a shared boundary.
        func eased(_ a: Keyframe<Double>, _ b: Keyframe<Double>, visit: (Clock) throws -> Void) rethrows {
            guard a.time.isFinite, b.time.isFinite, b.time > a.time, a.value.isFinite, b.value.isFinite else { return }
            var times = [a.time, b.time]
            var resets: [Double: (before: Double, after: Double)] = [:]
            if let curve = a.curve {
                switch curve.kind {
                case .steps, .backIn, .backOut, .backInOut,
                     .elasticIn, .elasticOut, .spring, .overshoot: return
                case .swing where curve.a > 1 / (2 * Double.pi): return
                case .cycleRepeat, .cyclePingPong, .bounceIn, .bounceOut:
                    guard a.value != b.value else { return }
                    let bounce = curve.kind == .bounceIn || curve.kind == .bounceOut
                    // EaseCurve.bounce converts its parameter to Int before clamping.
                    if bounce && (Int(exactly: curve.a.rounded()) == nil || !curve.b.isFinite) { return }
                    let first = curve.window?.start ?? 0, last = curve.window?.end ?? 1
                    guard first.isFinite, last.isFinite else { return }
                    var base = curve
                    base.window = nil
                    let origin = base.progress(first), scale = base.progress(last) - origin
                    // A window between identical values uses linear progress in EaseCurve.
                    guard abs(scale) > 1e-9 else { break }
                    let reversed = a.reversedSegment == true
                    func cut(_ x: Double, reset: Bool = false) {
                        let u = (x - first) / (last - first)
                        guard u >= 0, u <= 1 else { return }
                        let fraction = reversed ? 1 - u : u
                        let t = fraction == 0 ? a.time : fraction == 1 ? b.time : a.time + (b.time - a.time) * fraction
                        if t > a.time && t < b.time { times.append(t) }
                        if reset {
                            func value(_ raw: Double) -> Double {
                                let f = (raw - origin) / scale
                                return Animated<Double>.blend(a, b, reversed ? 1 - f : f)
                            }
                            let forward = (last > first) != reversed
                            resets[t] = (value(forward ? 1 : 0), value(forward ? 0 : 1))
                        }
                    }
                    // A trimmed window can extend beyond the curve's clamped domain.
                    cut(0)
                    cut(1)
                    if bounce {
                        // EaseCurve.bounce starts at rest. Each rebound takes
                        // 2*r^k drop times, reversing at impact and halfway up.
                        let n = min(12, max(1, Int(curve.a.rounded())))
                        let r = min(0.95, max(0.05, curve.b))
                        var total = 1.0
                        for k in 1...n { total += 2 * pow(r, Double(k)) }
                        let drop = 1 / total
                        var impact = drop
                        for k in 1...n {
                            let half = drop * pow(r, Double(k))
                            let top = impact + half
                            cut(curve.kind == .bounceIn ? 1 - impact : impact)
                            cut(curve.kind == .bounceIn ? 1 - top : top)
                            impact += 2 * half
                        }
                    } else {
                        let count = Int(min(1000, max(1, curve.a.isFinite ? curve.a : 3)).rounded())
                        let repeating = curve.kind == .cycleRepeat
                        let passes = repeating ? count : 2 * count - 1
                        for i in 1..<passes { cut(Double(i) / Double(passes), reset: repeating) }
                    }
                default: break
                }
            } else {
                let x1 = a.easeOut.x, x2 = b.easeIn.x
                guard (0...1).contains(x1), (0...1).contains(x2) else { return }
                let delta = b.value - a.value
                var c1 = delta * a.easeOut.y, c2 = delta * b.easeIn.y
                if delta == 0, let controls = a.returnControls, controls.count == 2,
                   a.easeOut.y == 0, b.easeIn.y == 1 {
                    c1 = controls[0]
                    c2 = controls[1]
                }
                let q = 3 * c1 - 3 * c2 + delta, s = 2 * (c2 - 2 * c1)
                var roots: [Double] = []
                if q == 0 {
                    if s != 0 { roots = [-c1 / s] }
                } else {
                    let discriminant = s * s - 4 * q * c1
                    if discriminant > 0 {
                        let d = discriminant.squareRoot()
                        let half = -0.5 * (s + (s < 0 ? -d : d))
                        roots = [half / q, c1 / half]
                    }
                }
                for u in roots where u > 0 && u < 1 {
                    times.append(a.time + (b.time - a.time) * BezierTiming.bezier(u, 0, x1, x2, 1))
                }
            }
            times.sort()
            var map = Animated(a.value)
            map.keyframes = [a, b]
            for (lo, hi) in zip(times, times.dropFirst()) where hi > lo {
                let from = resets[lo]?.after ?? map.value(at: lo)
                let to = resets[hi]?.before ?? map.value(at: hi)
                guard from.isFinite, to.isFinite, to != from else { continue }
                let leg = Leg(offset: offset, rate: rate, map: map, start: lo, end: hi, from: from, to: to)
                try visit(Clock(legs: legs + [leg]))
            }
        }
    }

    struct Gain: Equatable {
        let clock: Clock
        let start, end: Double
        let volume: Animated<Double>
        let fadeIn, fadeOut: Double
        let shape: LayerAudioFX.FadeShape

        init(_ layer: Layer, _ clock: Clock) {
            self.clock = clock
            start = layer.inPoint
            end = layer.outPoint
            volume = layer.volume
            fadeIn = layer.audioFX?.fadeIn ?? 0
            fadeOut = layer.audioFX?.fadeOut ?? 0
            shape = layer.audioFX?.fadeShape ?? .smooth
        }

        var animated: Bool { volume.isAnimated || fadeIn > 0 || fadeOut > 0 }

        func value(at time: Double) -> Double {
            let t = clock.local(time)
            var gain = max(0, volume.value(at: t)) / 100
            if fadeIn > 0 { gain *= shape.gain((t - start) / fadeIn) }
            if fadeOut > 0 { gain *= shape.gain((end - t) / fadeOut) }
            return gain
        }
    }

    struct Placement {
        // Share the original array. Copying every Layer for every occurrence
        // would retain thousands of large visual records during preview setup.
        let layers: [Layer]
        let index: Int
        var layer: Layer { layers[index] }
        let scope: Int
        let range: Range<Double>
        let clock: Clock
        let gains: [Gain]

        var automated: Bool { gains.contains(where: \.animated) || layer.audioFX?.duckUnder != nil }

        func gain(at time: Double) -> Float {
            let value = gains.reduce(1.0) { $0 * $1.value(at: time) }
            return value.isFinite ? Float(min(2, value)) : 0
        }

        /// The asset may have a delayed audio track. Intersect in source
        /// time, moving the cue by the corresponding amount of project time.
        func slice(retimed: Bool, available: Range<Double>) -> (start: Double, source: Double, length: Double, speed: Double)? {
            if clock.curved {
                // The scratch PCM already occupies exactly the visible root-time interval.
                guard retimed, available.upperBound > available.lowerBound else { return nil }
                return (range.lowerBound, available.lowerBound, available.upperBound - available.lowerBound, 1)
            }
            let l = layer
            let local = clock.local(range.lowerBound)
            guard retimed || clock.rate > 0 else { return nil }
            let baked = clock.rate < 0 ? l.outPoint - local : local - l.inPoint
            let first = retimed ? baked : l.sourceTime(at: local)
            let speed = abs(clock.rate) * (retimed ? 1 : l.speed)
            guard first.isFinite, speed.isFinite, speed > 0 else { return nil }
            let source = max(available.lowerBound, first)
            let end = min(available.upperBound, first + (range.upperBound - range.lowerBound) * speed)
            guard end > source else { return nil }
            return (range.lowerBound + (source - first) / speed, source, end - source, speed)
        }

        /// Preserve exact key/fade boundaries. A trim partway through a fade
        /// samples its current value instead of restarting it at the new in point.
        func apply(to params: AVMutableAudioMixInputParameters, duck: [Float], end: Double,
                   isCancelled: () -> Bool) throws {
            let start = range.lowerBound, stop = min(range.upperBound, end)
            guard stop > start else { return }
            var boundaries: Set<Double> = [start, stop]
            for g in gains where g.animated {
                func include(_ local: Double) {
                    let t = g.clock.root(local)
                    if t > start && t < stop { boundaries.insert(t) }
                }
                for (i, key) in g.volume.keyframes.enumerated() {
                    if i % 256 == 0 && (isCancelled() || Task.isCancelled) { throw ExportError.cancelled }
                    include(key.time)
                }
                include(g.start + g.fadeIn)
                include(g.end - g.fadeOut)
            }
            func volume(_ t: Double) -> Float {
                let level = gain(at: t)
                guard !duck.isEmpty else { return level }
                let x = min(Double(duck.count - 1), max(0, t / AudioDucking.window))
                let i = Int(x)
                return level * (duck[i] + (duck[min(i + 1, duck.count - 1)] - duck[i]) * Float(x - Double(i)))
            }
            params.setVolume(volume(start), at: .zero)
            let times = boundaries.sorted()
            for (a, b) in zip(times, times.dropFirst()) {
                if isCancelled() || Task.isCancelled { throw ExportError.cancelled }
                let moving = !duck.isEmpty || gains.contains { g in
                    let t = g.clock.local((a + b) / 2)
                    if t < g.start + g.fadeIn || t > g.end - g.fadeOut { return true }
                    guard let first = g.volume.keyframes.first, let last = g.volume.keyframes.last else { return false }
                    return first.time < t && t < last.time
                }
                // Products of linear volume ramps need intermediate samples too.
                let n = moving ? Int(min(1_000_000, max(8, ceil((b - a) * 50)))) : 1
                var t = a
                for j in 1...n {
                    if j % 256 == 0 && (isCancelled() || Task.isCancelled) { throw ExportError.cancelled }
                    let next = j == n ? b : a + (b - a) * Double(j) / Double(n)
                    let first = CMTime(seconds: t, preferredTimescale: 48000)
                    let last = CMTime(seconds: next, preferredTimescale: 48000)
                    if last > first {
                        // Approach the key from the left to preserve a hold discontinuity.
                        let left = j == n ? max(t, next - 0.01 / 48000) : next
                        params.setVolumeRamp(fromStartVolume: volume(t), toEndVolume: volume(left),
                                             timeRange: CMTimeRange(start: first, end: last))
                    }
                    t = next
                }
            }
        }
    }

    private struct Scene {
        let project: Project
        let path: [UUID]
        let scope: Int
        let range: Range<Double>
        let clock: Clock
        let gains: [Gain]
    }

    static func hasAudio(_ project: Project) -> Bool {
        // An over-budget graph needs the same explicit error as export.
        (try? placements(project, firstOnly: true).isEmpty) != true
    }

    /// Match the renderer's flat library and first-match rule. A visited
    /// set for the entire project would mute valid repeated instances.
    static func placements(_ project: Project, firstOnly: Bool = false,
                           isCancelled: () -> Bool = { false }) throws -> [Placement] {
        guard project.duration.isFinite, project.duration > 0 else { return [] }
        var library: [UUID: Project] = [:]
        for comp in project.precomps where library[comp.id] == nil { library[comp.id] = comp }
        // A repeated visual-only subtree can have exponentially many paths.
        // Mark the ancestors of sound once before expanding placements.
        var audible = Set<UUID>()
        var parents: [UUID: [UUID]] = [:]
        for (id, child) in library {
            if isCancelled() || Task.isCancelled { throw ExportError.cancelled }
            for layer in child.layers where layer.isVisible {
                if layer.hasAudio { audible.insert(id); break }
                if case .precomp(let nested) = layer.content { parents[nested, default: []].append(id) }
            }
        }
        var frontier = Array(audible)
        while let id = frontier.popLast() {
            for parent in parents[id] ?? [] where audible.insert(parent).inserted { frontier.append(parent) }
        }
        var stack = [Scene(project: project, path: [project.id], scope: 0, range: 0..<project.duration,
                           clock: Clock(), gains: [])]
        var clips: [Placement] = []
        var scope = 0, visits = 0
        let limit = ExportError.writer("Too many nested audio instances. Pre-render a section before mixing.")
        while let scene = stack.popLast() {
            for (i, layer) in scene.project.layers.enumerated() {
                if isCancelled() || Task.isCancelled { throw ExportError.cancelled }
                visits += 1
                guard visits <= 250_000 else { throw limit }
                guard layer.isVisible,
                      let range = scene.clock.clip(scene.range, from: layer.inPoint, to: layer.outPoint) else { continue }
                if layer.hasAudio {
                    if scene.clock.curved && (range.upperBound * 48000).rounded() <= (range.lowerBound * 48000).rounded() {
                        continue
                    }
                    guard clips.count < 4096 else { throw limit }
                    clips.append(Placement(layers: scene.project.layers, index: i, scope: scene.scope, range: range,
                                           clock: scene.clock, gains: scene.gains + [Gain(layer, scene.clock)]))
                    if firstOnly { return clips }
                    continue
                }
                guard case .precomp(let id) = layer.content, audible.contains(id), let child = library[id],
                      !scene.path.contains(id), layer.timeFX?.freezeAt == nil else { continue }
                func appendChild(_ clock: Clock, _ span: Range<Double>) throws {
                    guard let window = clock.clip(span, from: 0, to: child.duration) else { return }
                    if clock.curved && (window.lowerBound * 48000).rounded() == (window.upperBound * 48000).rounded() {
                        return
                    }
                    scope += 1
                    guard scope <= 8192, scene.path.count <= 12 else { throw limit }
                    stack.append(Scene(project: child, path: scene.path + [id], scope: scope,
                                       range: window, clock: clock, gains: scene.gains + [Gain(layer, scene.clock)]))
                }
                func descend(_ span: Range<Double>, origin: Double, source: Double, rate: Double) throws {
                    var clock = scene.clock
                    clock.offset = source + (clock.offset - origin) * rate
                    clock.rate *= rate
                    try appendChild(clock, span)
                }
                if let remap = layer.timeRemap {
                    // Holds are silent. A curved run is rendered in root time,
                    // without splitting its PCM into short AVComposition tracks.
                    guard !remap.hasActiveExpression, remap.sceneSmoothing == 0 else { continue }
                    for (a, b) in zip(remap.keyframes, remap.keyframes.dropFirst()) {
                        visits += 1
                        guard visits <= 250_000 else { throw limit }
                        if visits % 256 == 0 && (isCancelled() || Task.isCancelled) { throw ExportError.cancelled }
                        guard a.interpolation != .hold,
                              let span = scene.clock.clip(range, from: a.time, to: b.time) else { continue }
                        if a.interpolation == .bezier {
                            try scene.clock.eased(a, b) { clock in
                                visits += 1
                                guard visits <= 250_000 else { throw limit }
                                if visits % 64 == 0 && (isCancelled() || Task.isCancelled) { throw ExportError.cancelled }
                                try appendChild(clock, span)
                            }
                        } else if b.value != a.value {
                            try descend(span, origin: a.time, source: a.value, rate: (b.value - a.value) / (b.time - a.time))
                        }
                    }
                } else {
                    try descend(range, origin: layer.inPoint, source: layer.sourceStart, rate: layer.speed)
                }
            }
        }
        return clips
    }
}
