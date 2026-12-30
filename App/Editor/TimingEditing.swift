import Foundation

extension Layer {
    var supportsSourceTiming: Bool {
        if isMedia || isGIFImage { return true }
        if case .precomp = content { return true }
        return false
    }

    /// For finite clips the current trim can occupy as little as one project
    /// frame. A looping GIF has no media end, only a precision bound so its
    /// hundredth-second clock can still resolve adjacent ticks.
    func maximumPlaybackRate(frameDuration: Double) -> Double {
        let span = max(0, outPoint - inPoint)
        guard span.isFinite, frameDuration.isFinite, frameDuration > 0 else { return 1 }
        if isGIFImage { return max(1, 0x1p52 / (100 * max(1, span))) }
        let sourceSpan = span * (abs(speed) > 1e-8 ? abs(speed) : 1)
        let rate = sourceSpan / frameDuration
        return rate.isFinite ? max(0.05, rate) : 1
    }

    /// Signed source seconds per composition second, including reversed/remapped segments.
    func playbackRate(at time: Double, step: Double = 1.0 / 600) -> Double {
        let h = max(1e-6, step)
        let a = max(inPoint, time - h), b = min(outPoint, time + h)
        guard b > a else { return 0 }
        return (sourceTime(at: timeFX?.localTime(b) ?? b) - sourceTime(at: timeFX?.localTime(a) ?? a)) / (b - a)
    }
}

extension EditorState {
    /// The clip length controls the number of GIF repeats, not its source speed.
    func setGIFDuration(_ seconds: Double) {
        let snapshot = live.project ?? project
        guard seconds.isFinite, seconds > 0, let i = selectedIndex, snapshot.layers.indices.contains(i) else { return }
        let layer = snapshot.layers[i]
        guard layer.isGIFImage, !layer.isLocked, layer.timeRemap == nil else { return }
        let end = max(layer.inPoint + snapshot.frameDuration, snapshot.snapToFrame(layer.inPoint + seconds))
        guard end.isFinite, abs(end - layer.outPoint) > 1e-8 else { return }
        mutate("GIF Duration") { $0.layers[i].outPoint = end }
    }

    /// GIF speed leaves the visible span and transform keys alone. Other
    /// layers stretch their complete animation inventory around the clip start.
    func setLayerSpeed(_ requested: Double) {
        let snapshot = live.project ?? project
        guard requested.isFinite, requested >= 0.05,
              let i = selectedIndex, snapshot.layers.indices.contains(i), snapshot.layers[i].timeRemap == nil else { return }
        let layer = snapshot.layers[i]
        let magnitude = min(requested, layer.maximumPlaybackRate(frameDuration: snapshot.frameDuration))
        guard !layer.isLocked, layer.speed.isFinite, magnitude != abs(layer.speed) else { return }
        if layer.isGIFImage {
            mutate("GIF Speed") { $0.layers[i].speed = layer.speed < 0 ? -magnitude : magnitude }
            return
        }
        let factor = (abs(layer.speed) > 1e-8 ? abs(layer.speed) : 1) / magnitude
        let members = layer.isGroup ? Self.descendantIDs(of: layer.id, in: snapshot) : []
        mutate("Change Speed") { p in
            for index in p.layers.indices where index == i || members.contains(p.layers[index].id) {
                var visit = AnimationTraversal(operation: .scaleTime(layer.inPoint, factor))
                p.layers[index].traverseAnimations(&visit)
                p.layers[index].outPoint = layer.inPoint + (p.layers[index].outPoint - layer.inPoint) * factor
                if index != i {
                    p.layers[index].inPoint = layer.inPoint + (p.layers[index].inPoint - layer.inPoint) * factor
                    p.layers[index].speed /= factor
                }
            }
            p.layers[i].speed = layer.speed < 0 ? -magnitude : magnitude
        }
        AudioPreview.shared.invalidate()
    }

    func reversePlayback() {
        guard let i = selectedIndex, project.layers[i].supportsSourceTiming, !project.layers[i].isLocked else { return }
        mutate("Reverse Playback") { p in
            let layer = p.layers[i]
            if layer.timeRemap != nil { p.layers[i].timeRemap?.reverseKeys(around: layer.inPoint + layer.outPoint) }
            else {
                // The out point is exclusive. At an exact GIF loop boundary
                // sampling there would repeat frame zero before going backward.
                let last = layer.isGIFImage ? max(layer.inPoint, layer.outPoint - p.frameDuration) : layer.outPoint
                p.layers[i].sourceStart = layer.sourceTime(at: last)
                p.layers[i].speed = -layer.speed
            }
        }
        AudioPreview.shared.invalidate()
    }

    /// Disabling an arbitrary remap restores its start frame and average playback rate.
    func disableTimeRemap() {
        guard let i = selectedIndex, let remap = project.layers[i].timeRemap else { return }
        mutate("Disable Time Remap") { p in
            let layer = p.layers[i], duration = max(p.frameDuration, layer.outPoint - layer.inPoint)
            p.layers[i].sourceStart = remap.value(at: layer.inPoint)
            p.layers[i].speed = (remap.value(at: layer.outPoint) - remap.value(at: layer.inPoint)) / duration
            p.layers[i].timeRemap = nil
        }
        AudioPreview.shared.invalidate()
    }

    func setRemapValue(_ value: Double) {
        guard value.isFinite, selectedLayer?.timeRemap != nil else { return }
        let time = currentTime
        coalescedEdit("Source Time") {
            $0.timeRemap?.insertSampledKey(at: time)
            let seconds = $0.isGIFImage ? value : max(0, value)
            $0.timeRemap?.set(seconds, at: time)
        }
        AudioPreview.shared.invalidate()
    }

    func toggleRemapKey() {
        guard let i = selectedIndex, project.layers[i].timeRemap != nil else { return }
        let time = currentTime
        mutate("Time Remap Keyframe") { p in
            if p.layers[i].timeRemap?.hasKeyframe(at: time) == true { p.layers[i].timeRemap?.toggleKeyframe(at: time) }
            else { p.layers[i].timeRemap?.insertSampledKey(at: time) }
        }
        AudioPreview.shared.invalidate()
    }
}
