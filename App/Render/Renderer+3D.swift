import Foundation
import simd

/// AE-style 2.5D: 3D layers are planes in a world seen through the active camera.
/// Coordinates follow AE: x right, y down, z away from the viewer; the default camera sits at
/// (comp center, −zoom) looking down +z, so a layer at z = 0 shows at 100% size.
struct CameraState {
    var world: simd_double4x4       // camera -> world
    var zoom: Double
    var center: SIMD2<Double>       // comp center (principal point)
    var options: CameraOptions?
    /// 2D camera (comp px -> comp px) applied to 2D layers; identity when the camera is 3D-only.
    var view2D = matrix_identity_double3x3
    var projects2DDepth = false

    var view: simd_double4x4 { world.inverse }

    static func defaultCamera(for p: Project) -> CameraState {
        let zoom = defaultZoom(p)
        let c = SIMD2(Double(p.width) / 2, Double(p.height) / 2)
        return CameraState(world: translation(SIMD3(c.x, c.y, -zoom)), zoom: zoom, center: c, options: nil, projects2DDepth: true)
    }

    /// AEP's square-pixel default is a 50 mm lens on a 36 mm gate.
    /// Preserve the existing framing of native and AM projects.
    static func defaultZoom(_ p: Project) -> Double {
        if p.importedFormat == .afterEffects { return Double(p.width) / 0.72 }
        return Double(p.width) * 1.3733
    }

    static func translation(_ t: SIMD3<Double>) -> simd_double4x4 {
        simd_double4x4(columns: (SIMD4(1, 0, 0, 0), SIMD4(0, 1, 0, 0), SIMD4(0, 0, 1, 0), SIMD4(t.x, t.y, t.z, 1)))
    }

    static func aimBasis(_ origin: SIMD3<Double>, target: Vec2?, z: Double) -> simd_double4x4 {
        guard let target else { return matrix_identity_double4x4 }
        let vector = SIMD3(target.x, target.y, z) - origin
        let length2 = simd_length_squared(vector)
        guard length2.isFinite, length2 > 1e-10 else { return matrix_identity_double4x4 }
        let forward = simd_normalize(vector)
        // Preserve azimuth through near-vertical sweeps. Only the exact pole
        // has no horizontal direction, where AE uses a pure X quarter-turn.
        let horizontal = SIMD3<Double>(forward.z, 0, -forward.x)
        let right = simd_length_squared(horizontal) > 1e-24
            ? simd_normalize(horizontal) : SIMD3<Double>(1, 0, 0)
        let down = simd_cross(forward, right)
        return simd_double4x4(columns: (SIMD4(right, 0), SIMD4(down, 0), SIMD4(forward, 0), SIMD4(0, 0, 0, 1)))
    }

    static func lightBasis(_ layer: Layer, at time: Double) -> simd_double4x4 {
        guard let o = layer.light, o.type == .spot || o.type == .parallel,
              let target = o.pointOfInterest?.value(at: time) else { return matrix_identity_double4x4 }
        let position = layer.transform.position.value(at: time)
        let origin = SIMD3(position.x, position.y, layer.transform.positionZ.value(at: time))
        return aimBasis(origin, target: target, z: o.pointOfInterestZ?.value(at: time) ?? 0)
    }

    static func rotation(x: Double, y: Double, z: Double) -> simd_double4x4 {
        let rx = x * .pi / 180, ry = y * .pi / 180, rz = z * .pi / 180
        let X = simd_double4x4(columns: (SIMD4(1, 0, 0, 0), SIMD4(0, cos(rx), sin(rx), 0), SIMD4(0, -sin(rx), cos(rx), 0), SIMD4(0, 0, 0, 1)))
        let Y = simd_double4x4(columns: (SIMD4(cos(ry), 0, -sin(ry), 0), SIMD4(0, 1, 0, 0), SIMD4(sin(ry), 0, cos(ry), 0), SIMD4(0, 0, 0, 1)))
        let Z = simd_double4x4(columns: (SIMD4(cos(rz), sin(rz), 0, 0), SIMD4(-sin(rz), cos(rz), 0, 0), SIMD4(0, 0, 1, 0), SIMD4(0, 0, 0, 1)))
        // Native AWI projects retain their existing world-axis convention.
        return Z * Y * X
    }

    /// AEP angles turn around local axes. In column-vector convention the
    /// two groups compose as (Ox Oy Oz) (Rx Ry Rz), after the aim basis.
    static func layerRotation(_ tr: LayerTransform, at time: Double, roll: Double = 0) -> simd_double4x4 {
        let r = SIMD3(tr.rotationX.value(at: time), tr.rotationY.value(at: time), tr.rotation.value(at: time) + roll)
        let rotation = composedRotation(tr.sourceOrientation, at: time, angles: r)
        guard tr.autoOrient, tr.sourcePath3D == true else { return rotation }
        return sourcePathBasis(tr, at: time) * rotation
    }

    // Evaluate the tangent from the same spatial and temporal curves used to
    // position the layer. No frame history, so stills and backward seeks agree.
    static func sourcePathBasis(_ tr: LayerTransform, at time: Double) -> simd_double4x4 {
        let xy = tr.position.keyframes, z = tr.positionZ.keyframes
        let lo = min(xy.first?.time ?? .infinity, z.first?.time ?? .infinity)
        let hi = max(xy.last?.time ?? -.infinity, z.last?.time ?? -.infinity)
        guard lo.isFinite, hi.isFinite, hi > lo, time.isFinite else { return matrix_identity_double4x4 }
        let t = min(hi, max(lo, time))
        func position(_ at: Double) -> SIMD3<Double> {
            let v = tr.position.value(at: at)
            return SIMD3(v.x, v.y, tr.positionZ.value(at: at))
        }
        var window = 1.0 / 240
        for _ in 0..<24 {
            let tangent = position(min(hi, t + window)) - position(max(lo, t - window))
            if simd_length_squared(tangent) > 1e-10 {
                return aimBasis(.zero, target: Vec2(tangent.x, tangent.y), z: tangent.z)
            }
            if window >= hi - lo { break }
            window *= 2
        }
        return matrix_identity_double4x4
    }

    static func composedRotation(_ source: SourceOrientation?, at time: Double, angles r: SIMD3<Double>) -> simd_double4x4 {
        guard let basis = source else { return rotation(x: r.x, y: r.y, z: r.z) }
        // Transposing a rotation with negated angles reverses its factor order.
        let turn = rotation(x: -r.x, y: -r.y, z: -r.z).transpose
        if let pose = orientationArc(basis, at: time) { return pose * turn }
        let rx = basis.x.value(at: time), ry = basis.y.value(at: time), rz = basis.z.value(at: time)
        if rx == 0 && ry == 0 && rz == 0 { return turn }
        return rotation(x: -rx, y: -ry, z: -rz).transpose * turn
    }

    /// AE Orientation describes a destination. Synchronized channels take
    /// one shortest arc. Independent graph edits revert to per-axis motion.
    private static func orientationArc(_ basis: SourceOrientation, at time: Double) -> simd_double4x4? {
        let x = basis.x.keyframes, y = basis.y.keyframes, z = basis.z.keyframes
        guard x.count > 1, x.count == y.count, x.count == z.count,
              time > x[0].time, time < x[x.count - 1].time,
              basis.x.sceneSmoothing == 0, basis.y.sceneSmoothing == 0, basis.z.sceneSmoothing == 0 else { return nil }
        var lo = 0, hi = x.count - 1
        while hi - lo > 1 {
            let mid = (lo + hi) / 2
            if x[mid].time <= time { lo = mid } else { hi = mid }
        }
        let a = x[lo], b = x[hi]
        func follows(_ axis: [Keyframe<Double>]) -> Bool {
            let start = axis[lo], end = axis[hi]
            return start.time == a.time && end.time == b.time && start.interpolation == a.interpolation
                && start.curve == a.curve && start.reversedSegment == a.reversedSegment
                && start.easeOut == a.easeOut && end.easeIn == b.easeIn
        }
        guard time > a.time, b.time > a.time, a.interpolation != .hold, follows(y), follows(z) else { return nil }
        let from = SIMD3(a.value, y[lo].value, z[lo].value)
        let to = SIMD3(b.value, y[hi].value, z[hi].value)
        let delta = to - from
        // Single-axis turns are exact in scalar form. Preserve intentional
        // extra revolutions introduced by editing any of the graph lanes.
        guard abs(delta.x) <= 180, abs(delta.y) <= 180, abs(delta.z) <= 180,
              (delta.x != 0 && delta.y != 0) || (delta.z != 0 && (delta.x != 0 || delta.y != 0)) else { return nil }
        let fraction = (time - a.time) / (b.time - a.time)
        let progress: Double
        if a.interpolation == .linear { progress = fraction }
        else if let curve = a.curve {
            progress = a.reversedSegment == true ? 1 - curve.progress(1 - fraction) : curve.progress(fraction)
        } else {
            progress = BezierTiming.progress(x: fraction, p1: a.easeOut, p2: b.easeIn)
        }
        guard progress.isFinite else { return nil }
        let first = simd_quatd(rotation(x: -from.x, y: -from.y, z: -from.z).transpose)
        let last = simd_quatd(rotation(x: -to.x, y: -to.y, z: -to.z).transpose)
        return simd_double4x4(simd_slerp(first, last, progress))
    }
}

extension Renderer {
    /// Topmost active camera layer, else AE's default camera.
    static func activeCamera(_ p: Project, time: Double) -> CameraState {
        guard let cam = p.layers.first(where: { $0.content == .camera && $0.isActive(at: time) }) else {
            return .defaultCamera(for: p)
        }
        let t = cam.transform
        let pos = t.position.value(at: time)
        let opts = cam.camera ?? CameraOptions()
        let fx = transformOffsets(cam, time: time)
        let origin = SIMD3(pos.x + fx.dx, pos.y + fx.dy, t.positionZ.value(at: time) + fx.dz)
        let aim = CameraState.aimBasis(origin, target: opts.pointOfInterest?.value(at: time),
                                       z: opts.pointOfInterestZ?.value(at: time) ?? 0)
        let world = t.sourceParentPose?.world ?? (CameraState.translation(origin) * aim
            * CameraState.layerRotation(t, at: time, roll: !opts.affects2D && p.importedFormat == .afterEffects ? fx.dr : 0))
        var state = CameraState(world: world, zoom: opts.lensZoom(at: time),
                                center: SIMD2(Double(p.width) / 2, Double(p.height) / 2), options: opts)
        // Older 2D cameras were created at Z=0, before camera depth was used.
        // Preserve their neutral view while explicit depth keys retain dolly behavior.
        if opts.affects2D && !t.positionZ.isAnimated && t.positionZ.staticValue == 0 {
            state.world.columns.3.z = -state.zoom + fx.dz
        }
        if opts.affects2D { state.view2D = view2D(cam, project: p, time: time); state.projects2DDepth = true }
        return state
    }

    /// Scene transform of a 2D camera: what the camera sees fills the frame (move right = scene slides left,
    /// scale up = zoom in, rotate = scene turns the other way). Shakes on the camera layer shake the scene.
    static func view2D(_ cam: Layer, project p: Project, time: Double) -> simd_double3x3 {
        let fx = transformOffsets(cam, time: time)
        let pos = cam.transform.position.value(at: time) + Vec2(fx.dx, fx.dy)
        let raw = cam.transform.scale.value(at: time)
        let sc = Vec2(raw.x * fx.ds / 100, raw.y * fx.sy / 100)
        let r = -(cam.transform.rotation.value(at: time) + fx.dr) * .pi / 180
        let cx = Double(p.width) / 2, cy = Double(p.height) / 2
        guard pos.x.isFinite, pos.y.isFinite, sc.x.isFinite, sc.y.isFinite, r.isFinite, abs(sc.x) > 1e-4, abs(sc.y) > 1e-4 else { return matrix_identity_double3x3 }
        let toCenter = simd_double3x3(columns: (SIMD3(1, 0, 0), SIMD3(0, 1, 0), SIMD3(cx, cy, 1)))
        let scale = simd_double3x3(diagonal: SIMD3(sc.x, sc.y, 1))
        let rot = simd_double3x3(columns: (SIMD3(cos(r), sin(r), 0), SIMD3(-sin(r), cos(r), 0), SIMD3(0, 0, 1)))
        let fromCam = simd_double3x3(columns: (SIMD3(1, 0, 0), SIMD3(0, 1, 0), SIMD3(-pos.x, -pos.y, 1)))
        return toCenter * scale * rot * fromCam
    }

    /// Layer-local -> world (4x4), including AE anchor, scale, 3D rotation and Z position.
    static func layerWorld(_ layer: Layer, time: Double) -> simd_double4x4 {
        let t = layer.transform
        let fx = transformOffsets(layer, time: time)
        let pos = t.position.value(at: time) + Vec2(fx.dx, fx.dy)
        let anc = t.anchor.value(at: time)
        let raw = t.scale.value(at: time)
        let sc = Vec2(raw.x * fx.ds, raw.y * fx.sy)
        let T = CameraState.translation(SIMD3(pos.x, pos.y, t.positionZ.value(at: time) + fx.dz))
        let R = CameraState.layerRotation(t, at: time, roll: fx.dr)
        let sz = (t.sourceDepth?.scale.value(at: time) ?? 100) / 100
        let S = simd_double4x4(diagonal: SIMD4(sc.x / 100, sc.y / 100, sz, 1))
        let az = t.sourceDepth?.anchor.value(at: time) ?? 0
        let A = CameraState.translation(SIMD3(-anc.x, -anc.y, -az))
        if let pose = t.sourceParentPose { return pose.world * A }
        return T * R * S * A
    }

    /// Places a model in the scene: same position, rotation and camera as a flat 3D layer, but with real depth.
    static func modelPlacement(_ layer: Layer, project: Project, camera: CameraState, time: Double) -> ModelScenePlacement {
        // Scene space is y down, z away; SceneKit camera space is y up, z toward the viewer.
        let flip = simd_double4x4(diagonal: SIMD4(1, -1, -1, 1))
        let size = layer.size.value(at: time), sc = layer.transform.scale.value(at: time)
        let fit = max(1e-3, min(size.x, size.y) / 2)
        let depthScale = (abs(sc.x) + abs(sc.y)) / 200
        let local = simd_double4x4(diagonal: SIMD4(fit, fit, fit * depthScale, 1))
        let view = flip * camera.view
        func float(_ m: simd_double4x4) -> simd_float4x4 {
            simd_float4x4(SIMD4<Float>(m.columns.0), SIMD4<Float>(m.columns.1), SIMD4<Float>(m.columns.2), SIMD4<Float>(m.columns.3))
        }
        let height = max(1, camera.center.y * 2)
        return ModelScenePlacement(modelToCamera: float(view * layerWorld(layer, time: time) * local * flip),
                                   fieldOfView: 2 * atan(height / 2 / max(1, abs(camera.zoom))) * 180 / .pi,
                                   lights: layer.receivesLight ? lightsGPU(project, time: time) : [], worldToCamera: float(view))
    }

    /// Homography mapping the layer plane (local x, y) to comp pixels at `renderScale`.
    static func layerHomography(_ layer: Layer, camera: CameraState, time: Double, renderScale: Double, localZ: Double = 0) -> simd_double3x3 {
        var MV: simd_double4x4 = camera.view * layerWorld(layer, time: time)
        // A plane pushed `localZ` along the layer's own normal (extrusion slices).
        if localZ != 0 { MV.columns.3 += MV.columns.2 * localZ }
        // Pinhole projection: [zoom*x + cx*z, zoom*y + cy*z, z], applied to the columns for local x, y and origin
        // (local z = 0 drops the third column).
        let f: Double = camera.zoom * renderScale
        let cx: Double = camera.center.x * renderScale
        let cy: Double = camera.center.y * renderScale
        func project(_ c: SIMD4<Double>) -> SIMD3<Double> {
            let x: Double = f * c.x + cx * c.z
            let y: Double = f * c.y + cy * c.z
            return SIMD3(x, y, c.z)
        }
        return simd_double3x3(columns: (project(MV.columns.0), project(MV.columns.1), project(MV.columns.3)))
    }

    /// Camera-space depth of the layer's anchor (for back-to-front sorting and depth of field).
    static func layerDepth(_ layer: Layer, camera: CameraState, time: Double) -> Double {
        let p = camera.view * layerWorld(layer, time: time) * SIMD4(layer.transform.anchor.value(at: time).x,
                                                                     layer.transform.anchor.value(at: time).y, 0, 1)
        return p.z
    }

    /// Local -> target matrix for any layer (homography for 3D layers, affine otherwise).
    static func placementMatrix(_ layer: Layer, camera: CameraState, time: Double, renderScale: Double) -> simd_double3x3 {
        if layer.is3D { return layerHomography(layer, camera: camera, time: time, renderScale: renderScale) }
        let m = layerMatrix(layer, time: time, renderScale: renderScale)
        guard layer.content != .camera else { return m }
        // Flat layers in a 2D camera still occupy depth planes: perspective makes distant
        // planes smaller and their camera movement slower. The true 3D homography above is unchanged.
        let depth = layer.transform.positionZ.value(at: time) - camera.world.columns.3.z
        let near = max(1, abs(camera.zoom) * 0.01)
        let factor = camera.projects2DDepth ? max(1e-4, camera.zoom / max(near, depth)) : 1
        let center = camera.center
        let perspective = simd_double3x3(columns: (SIMD3(factor, 0, 0), SIMD3(0, factor, 0), SIMD3(center.x * (1 - factor), center.y * (1 - factor), 1)))
        let s = simd_double3x3(diagonal: SIMD3(renderScale, renderScale, 1))
        let si = simd_double3x3(diagonal: SIMD3(1 / max(renderScale, 1e-9), 1 / max(renderScale, 1e-9), 1))
        return s * perspective * camera.view2D * si * m
    }

    /// Target pixels per local pixel near the layer's anchor (projective-aware).
    static func pixelsPerLocal(_ M: simd_double3x3, at p: Vec2) -> Double {
        func proj(_ x: Double, _ y: Double) -> SIMD2<Double> {
            let q = M * SIMD3(x, y, 1)
            return SIMD2(q.x, q.y) / max(q.z, 1e-6)
        }
        let o = proj(p.x, p.y), dx = proj(p.x + 1, p.y) - o, dy = proj(p.x, p.y + 1) - o
        return max(1e-4, min(simd_length(dx), simd_length(dy)))
    }

    /// Native and Alight Motion draw order: Z decides what's in front. A layer with a smaller Z (closer to the viewer)
    /// draws over layers above it in the list; layers at the same depth keep their list order. Projects where
    /// nothing uses Z keep the plain stacking order.
    static func drawOrder(_ layers: [Layer], camera: CameraState, time: Double) -> [Layer] {
        let usesDepth = layers.contains { l in
            l.is3D || abs(l.transform.positionZ.value(at: time)) > 1e-6
        }
        guard usesDepth else { return Array(layers.reversed()) }
        // 2D layers sit at the camera's focus plane plus their own Z.
        let keyed = layers.reversed().enumerated().map { (i, l) -> (Int, Double, Layer) in
            let d = l.is3D ? layerDepth(l, camera: camera, time: time) : camera.zoom + l.transform.positionZ.value(at: time)
            return (i, d.isFinite ? d : 0, l)
        }
        return keyed.sorted { a, b in
            if abs(a.1 - b.1) > 1e-6 { return a.1 > b.1 }
            return a.0 < b.0
        }.map { $0.2 }
    }

    /// AE composites each uninterrupted 3D run separately. A flat overlay is
    /// already a composite boundary, even if its opacity is animated. Control
    /// layers have no pixels and must never cut the run at their position.
    static func compositionBins(_ active: [Layer], time: Double) -> [UUID: Int] {
        var groups: [UUID: Int] = [:]
        var bin = 0
        for layer in active.reversed() {
            if layer.isNull { continue }
            switch layer.content {
            case .camera, .light, .audio: continue
            default: break
            }
            var barrier = !layer.is3D || layer.content == .adjustment
            if !barrier, case .precomp = layer.content {
                barrier = layer.effects.contains { $0.isEnabled } || layer.trackMatte != .none ||
                    layer.masks.contains { $0.mode != .none && $0.path.value(at: time).closed }
            }
            if barrier { bin += 1 }
            groups[layer.id] = bin
            if barrier { bin += 1 }
        }
        return groups
    }

    static func drawOrderAE(_ layers: [Layer], camera: CameraState, time: Double,
                            bins: [UUID: Int]? = nil) -> [Layer] {
        let groups = bins ?? compositionBins(layers, time: time)
        // Depth is evaluated once per layer. Stable ties retain the authored
        // bottom-up order, including degenerate animated transforms.
        let keyed = layers.reversed().map { layer -> (Int, Double, Layer) in
            let d = layer.is3D ? layerDepth(layer, camera: camera, time: time) : 0
            return (groups[layer.id] ?? -1, d.isFinite ? d : 0, layer)
        }
        return keyed.sorted { a, b in
            if a.0 != b.0 { return a.0 < b.0 }
            return a.1 > b.1
        }.map { $0.2 }
    }

    /// Depth-of-field blur sigma (comp px) for a 3D layer.
    static func dofSigma(_ layer: Layer, camera: CameraState, time: Double) -> Double {
        guard layer.is3D, let o = camera.options, o.depthOfField else { return 0 }
        let z = layerDepth(layer, camera: camera, time: time)
        guard z > 1 else { return 0 }
        let f = o.focusDistance.value(at: time)
        return o.aperture.value(at: time) * abs(z - f) / z * o.blurLevel.value(at: time) / 100 * 0.5
    }
}
