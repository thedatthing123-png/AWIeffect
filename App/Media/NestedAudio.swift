import AVFoundation

/// One placement per audible occurrence. The library and the layer's own
/// remap, filters and volume keys stay in their original composition clocks.
enum NestedAudio {
    struct Clock: Equatable {
        var offset = 0.0
        var rate = 1.0
        func local(_ root: Double) -> Double { offset + rate * root }
        func root(_ local: Double) -> Double { (local - offset) / rate }

        func clip(_ window: Range<Double>, from start: Double, to end: Double) -> Range<Double>? {
            guard start.isFinite, end.isFinite, rate.isFinite, rate != 0, offset.isFinite, end > start else { return nil }
            let a = max(window.lowerBound, root(rate > 0 ? start : end))
            let b = min(window.upperBound, root(rate > 0 ? end : start))
            return b > a ? a..<b : nil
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
                for key in g.volume.keyframes { include(key.time) }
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
                    guard clips.count < 4096 else { throw limit }
                    clips.append(Placement(layers: scene.project.layers, index: i, scope: scene.scope, range: range,
                                           clock: scene.clock, gains: scene.gains + [Gain(layer, scene.clock)]))
                    if firstOnly { return clips }
                    continue
                }
                guard case .precomp(let id) = layer.content, audible.contains(id), let child = library[id],
                      !scene.path.contains(id), layer.timeFX?.freezeAt == nil else { continue }
                func descend(_ span: Range<Double>, origin: Double, source: Double, rate: Double) throws {
                    let clock = Clock(offset: source + (scene.clock.offset - origin) * rate,
                                      rate: scene.clock.rate * rate)
                    guard let window = clock.clip(span, from: 0, to: child.duration) else { return }
                    scope += 1
                    guard scope <= 8192, scene.path.count <= 12 else { throw limit }
                    stack.append(Scene(project: child, path: scene.path + [id], scope: scope,
                                       range: window, clock: clock, gains: scene.gains + [Gain(layer, scene.clock)]))
                }
                if let remap = layer.timeRemap {
                    // Each linear run owns its source interval. Descending runs
                    // read the leaf backwards. Holds are silent. Eased parent
                    // intervals still require a nonlinear, composed time map.
                    guard !remap.hasActiveExpression, remap.sceneSmoothing == 0 else { continue }
                    for (a, b) in zip(remap.keyframes, remap.keyframes.dropFirst()) {
                        visits += 1
                        guard visits <= 250_000 else { throw limit }
                        if visits % 256 == 0 && (isCancelled() || Task.isCancelled) { throw ExportError.cancelled }
                        guard a.interpolation == .linear, b.value != a.value,
                              let span = scene.clock.clip(range, from: a.time, to: b.time) else { continue }
                        try descend(span, origin: a.time, source: a.value, rate: (b.value - a.value) / (b.time - a.time))
                    }
                } else {
                    try descend(range, origin: layer.inPoint, source: layer.sourceStart, rate: layer.speed)
                }
            }
        }
        return clips
    }
}
