import Foundation
import simd

extension EditorState {
    /// Preserve framing by orbiting the eye and its basis together. For a
    /// free camera, Z-roll tilts the orbit axis. Two-node cameras already
    /// compute the basis from their aim point, so only the eye is keyed.
    @discardableResult
    func keySceneOrbit(around targetID: UUID?, degrees: Double, duration: Double) -> Bool {
        guard let camera = activeCameraLayer, Self.cameraIs3D(camera), !camera.isLocked,
              degrees.isFinite, (0.01...360).contains(abs(degrees)), duration.isFinite, duration > 0 else { return false }
        let start = currentTime
        let step = project.frameDuration
        guard step.isFinite, step > 0, start.isFinite else { return false }
        let frames = (duration / step).rounded()
        // Keep every key on the same frame lattice, including playback
        // requests that arrive between frames. Do not silently truncate at
        // the composition out-point or alias a full revolution to a still.
        let end = start + frames * step
        guard frames.isFinite, frames >= max(1, ceil(abs(degrees) / 90)) else {
            recoveryNotice = "Give the orbit more frames or reduce the turn angle."
            return false
        }
        guard end > start, step.isFinite, step > 0, end <= camera.outPoint - step + 1e-6 else {
            recoveryNotice = "Shorten the orbit so it fits the active camera."
            return false
        }
        guard let cameraIndex = project.layers.firstIndex(where: { $0.id == camera.id }),
              end <= project.duration - step + 1e-6,
              !project.layers[..<cameraIndex].contains(where: {
                  $0.content == .camera && $0.isVisible && $0.inPoint <= end && $0.outPoint > start
              }) else {
            recoveryNotice = "The orbit crosses a camera cut or the end of the composition. Shorten the move."
            return false
        }
        let t = camera.transform
        guard camera.parentID == nil, t.sourceOrientation == nil, !t.autoOrient,
              t.positionFollow == nil, t.motionPathSource == nil else {
            recoveryNotice = "Use a free camera or an unparented point-of-interest camera for this orbit."
            return false
        }
        func occupied<V: Interpolatable>(_ track: Animated<V>) -> Bool {
            track.hasActiveExpression || track.keyframes.contains { $0.time > start + 1e-6 && $0.time <= end + 1e-6 }
        }
        guard !occupied(t.position), !occupied(t.positionZ), !occupied(t.rotationY),
              !occupied(t.rotation), !occupied(t.rotationX) else {
            recoveryNotice = "Place the orbit in a clear section of the camera track. Existing keys and expressions were kept."
            return false
        }
        let pivot: SIMD3<Double>
        let twoNode = camera.camera?.pointOfInterest != nil
        if let aim = camera.camera?.pointOfInterest {
            let depth = camera.camera?.pointOfInterestZ ?? Animated(0)
            guard !aim.isAnimated, !depth.isAnimated, !aim.hasActiveExpression, !depth.hasActiveExpression else {
                recoveryNotice = "Choose a fixed point of interest for this orbit."
                return false
            }
            let xy = aim.value(at: start)
            pivot = SIMD3(xy.x, xy.y, depth.value(at: start))
        } else if let targetID {
            let scene = Renderer.resolveParenting(project, time: start)
            guard let target = scene.layers.first(where: { $0.id == targetID }), target.is3D, Self.isSceneArtwork(target) else { return false }
            let xy = target.transform.position.value(at: start)
            let offset = Renderer.transformOffsets(target, time: start)
            pivot = SIMD3(xy.x + offset.dx, xy.y + offset.dy, target.transform.positionZ.value(at: start) + offset.dz)
        } else {
            pivot = SIMD3(Double(project.width) * 0.5, Double(project.height) * 0.5, 0)
        }
        let xy = t.position.value(at: start)
        let offset = Renderer.transformOffsets(camera, time: start)
        let shift = SIMD3(offset.dx, offset.dy, offset.dz)
        let eye = SIMD3(xy.x, xy.y, t.positionZ.value(at: start)) + shift
        let roll = twoNode ? 0 : t.rotation.value(at: start)
        let yaw = t.rotationY.value(at: start)
        let axis = CameraState.rotation(x: 0, y: 0, z: roll)
        let relative = axis.transpose * SIMD4(eye - pivot, 0)
        let radius = hypot(relative.x, relative.z)
        guard radius.isFinite, radius > 0.001, yaw.isFinite else {
            recoveryNotice = "The camera is on the orbit axis. Move the camera away from the pivot first."
            return false
        }
        // About 2.5 degrees per chord at peak velocity. Use frame-aligned
        // keys on short shots and no more than one key per display frame.
        let count = Int(min(frames, max(4, ceil(abs(degrees) * 0.6))))
        var tracks = t
        func put<V: Interpolatable>(_ track: inout Animated<V>, _ value: V, at time: Double) {
            var key = Keyframe(time: time, value: value, interpolation: .linear)
            if let index = track.keyframeIndex(at: time) {
                let original = track.keyframes[index]
                key.id = original.id
                key.easeIn = original.easeIn
                key.spatialIn = original.spatialIn
            }
            track.insertKeyframe(key)
        }
        for i in 0...count {
            let j = (Double(i) * frames / Double(count)).rounded()
            let u = j / frames
            let angle = degrees * u * u * (3 - 2 * u)
            let turn = CameraState.rotation(x: 0, y: angle, z: 0)
            let v = axis * (turn * relative)
            let position = pivot + SIMD3(v.x, v.y, v.z) - shift
            let time = i == count ? end : start + j * step
            guard position.x.isFinite, position.y.isFinite, position.z.isFinite else { return false }
            put(&tracks.position, Vec2(position.x, position.y), at: time)
            put(&tracks.positionZ, position.z, at: time)
            if !twoNode { put(&tracks.rotationY, yaw + angle, at: time) }
        }
        mutate("Orbit Camera") { p in
            guard let i = p.layers.firstIndex(where: { $0.id == camera.id }) else { return }
            p.layers[i].transform = tracks
        }
        cameraView = true
        return true
    }
}
