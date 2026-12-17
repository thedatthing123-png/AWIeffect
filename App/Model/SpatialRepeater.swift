import Foundation
import simd

/// The source stays a single editable layer. Instances are sampled in its local
/// coordinates and leave no generated children, animation keys or asset records.
struct SpatialRepeater: Codable, Equatable {
    enum Layout: String, Codable, CaseIterable { case grid, path }
    static let maximumSources = 4
    static let maximumSide = 2048
    static let maximumInstances = 25

    var enabled = true
    var layout = Layout.grid
    var columns = 3
    var rows = 3
    var alignToPath = false
    var pitchX = Animated(120.0)
    var pitchY = Animated(120.0)
    var depthStep = Animated(0.0)
    var bend = Animated(-90.0)
    var scale = Animated(100.0)
    var pivotX = Animated(0.0)
    var pivotY = Animated(0.0)
    var field = Animated(50.0)
    var width = Animated(45.0)
    var lift = Animated(0.0)
    var tiltX = Animated(0.0)
    var tiltY = Animated(28.0)
    var variation = Animated(0.0)
    var seed = 1

    var across: Int { min(layout == .grid ? 5 : Self.maximumInstances, max(1, columns)) }
    var down: Int { layout == .grid ? min(5, max(1, rows)) : 1 }
    var count: Int { across * down }

    static func fitted(to layer: Layer, in project: Project, time: Double) -> Self {
        var result = Self()
        let hs = Renderer.layerHalfSize(layer, time: time)
        let size = layer.transform.scale.value(at: time)
        let w = max(1, hs.x * 2), h = max(1, hs.y * 2)
        let factor = min(1, Double(project.width) * 25 / max(1, w * abs(size.x)),
                         Double(project.height) * 25 / max(1, h * abs(size.y)))
        result.scale = Animated(max(1, factor * 100))
        result.pitchX = Animated(min(12000, w * factor * 1.16))
        result.pitchY = Animated(min(12000, h * factor * 1.16))
        result.bend = Animated(-h * factor)
        return result
    }

    mutating func traverse(_ visit: inout AnimationTraversal) {
        visit.apply(&pitchX)
        visit.apply(&pitchY)
        visit.apply(&depthStep)
        visit.apply(&bend)
        visit.apply(&scale)
        visit.apply(&pivotX)
        visit.apply(&pivotY)
        visit.apply(&field)
        visit.apply(&width)
        visit.apply(&lift)
        visit.apply(&tiltX)
        visit.apply(&tiltY)
        visit.apply(&variation)
    }

    private func signedNoise(_ index: Int) -> Double {
        var x = UInt32(truncatingIfNeeded: seed) &+ UInt32(index + 1) &* 0x9e3779b9
        x = (x ^ (x >> 16)) &* 0x7feb352d
        x = (x ^ (x >> 15)) &* 0x846ca68b
        return Double(x ^ (x >> 16)) / Double(UInt32.max) * 2 - 1
    }

    /// Equally spaced samples of a quadratic guide through the original anchor.
    /// The arc-length table is independent of frame order, device and zoom.
    private static func pathParameters(span: Double, bow: Double, count: Int) -> [Double] {
        guard count > 1 else { return [0] }
        var lengths = [0.0]
        for i in 1...32 {
            let mid = (Double(i) - 0.5) / 32 - 0.5
            lengths.append(lengths[i - 1] + hypot(span, 8 * mid * bow) / 32)
        }
        var segment = 1
        return (0..<count).map { i -> Double in
            let fraction = Double(i) / Double(count - 1)
            guard lengths[32] > 1e-8 else { return fraction - 0.5 }
            let target = fraction * lengths[32]
            while segment < 32 && lengths[segment] < target { segment += 1 }
            let delta = lengths[segment] - lengths[segment - 1]
            let part = (target - lengths[segment - 1]) / max(1e-12, delta)
            return (Double(segment - 1) + part) / 32 - 0.5
        }
    }

    func localTransforms(time: Double, halfSize: Vec2) -> [simd_double4x4] {
        func value(_ track: Animated<Double>, _ lower: Double = -12000, _ upper: Double = 12000) -> Double {
            let v = track.value(at: time)
            return v.isFinite ? min(upper, max(lower, v)) : 0
        }
        let dx = value(pitchX), dy = value(pitchY), dz = value(depthStep)
        let bow = value(bend), span = Double(across - 1)
        let hinge = SIMD3(halfSize.x * value(pivotX, -200, 200) / 100,
                          halfSize.y * value(pivotY, -200, 200) / 100, 0)
        let gain = value(scale, 1, 500) / 100, jitter = value(variation, 0, 90) / 100
        let phase = value(field, -100, 200) / 100, falloff = value(width, 1, 200) / 100
        let rise = value(lift), twist = value(tiltX), turn = value(tiltY)
        let path = layout == .path ? Self.pathParameters(span: hypot(dx, dz) * span, bow: bow, count: across) : []
        var transforms: [simd_double4x4] = []
        transforms.reserveCapacity(count)
        for index in 0..<count {
            let x = Double(index % across) - Double(across - 1) / 2
            let y = Double(index / across) - Double(down - 1) / 2
            let extent = Double(across + down - 2)
            let station = extent == 0 ? 0.5 : 0.5 + (x + y) / extent
            let t = max(0, 1 - abs(station - phase) / max(0.01, falloff))
            let weight = t * t * (3 - 2 * t)
            var offset = SIMD3(x * dx, y * dy, (x + y) * dz)
            var alignment = matrix_identity_double4x4
            if layout == .path {
                let u = path[index]
                offset = SIMD3(dx * span * u, 4 * u * u * bow, dz * span * u)
                let tangent = SIMD3(dx * span, 8 * u * bow, dz * span)
                if alignToPath && simd_length_squared(tangent) > 1e-10 {
                    let yaw = -atan2(tangent.z, hypot(tangent.x, tangent.y)) * 180 / Double.pi
                    let roll = atan2(tangent.y, tangent.x) * 180 / Double.pi
                    alignment = CameraState.rotation(x: 0, y: yaw, z: roll)
                }
            }
            offset.z += rise * weight
            let k = max(0.001, gain * (1 + jitter * signedNoise(index)))
            let size = simd_double4x4(diagonal: SIMD4(k, k, k, 1))
            let rotation = CameraState.rotation(x: twist * weight, y: turn * weight, z: 0)
            let fold = CameraState.translation(hinge) * rotation * CameraState.translation(-hinge)
            transforms.append(CameraState.translation(offset) * alignment * size * fold)
        }
        return transforms
    }
}

extension Layer {
    var supportsSpatialRepeater: Bool {
        guard !isNull, !isGroup, text?.text3D == nil, boneMesh == nil, activeRelight == nil else { return false }
        switch content {
        case .solid, .shape, .image, .video, .text, .precomp: return true
        default: return false
        }
    }

    func canRenderSpatialRepeater(at time: Double) -> Bool {
        guard is3D, spatialRepeater?.enabled == true, supportsSpatialRepeater,
              extrude.value(at: time) <= 0.5, maskBelow == .none, trackMatte == .none,
              !clipToBelow, (timeFX?.echoCount ?? 0) == 0 else { return false }
        // These effects read the backdrop or other layers in comp space. A
        // shared plate would bake a different placement into every copy.
        return !effects.contains { e in
            e.isEnabled && (MotionTrail.isVisible(e) || EffectRegistry.layerRefIDs.contains(e.typeID)
                || ImportedEffectRenderers.backdropTypes.contains(e.typeID)
                || e.typeID == LandmarkMorph.id || e.typeID == ImportedEffectRenderers.setMatteID
                || (e.typeID == "ae.motionTile" && !e.bool("manualOutput")))
        }
    }
}

/// Small render queue entries, never full Layer clones. Pose is the transform
/// before the source anchor subtraction, just as for a resolved 3D parent.
struct SpatialDraw {
    let source: Int
    let pose: SourceParentPose?
    let depth: Double
    var finalUse = false
    var density = 1.0

    static func placed(_ layer: Layer, pose: SourceParentPose?) -> Layer {
        guard let pose else { return layer }
        var instance = layer
        instance.transform.sourceParentPose = pose
        return instance
    }

    /// Reject only if an entire expanded card lies outside one target edge.
    /// Preserve partially clipped cards, including margins across the near plane.
    static func intersects(_ matrix: simd_double3x3, extent: Vec2, aa: Double, width: Int, height: Int) -> Bool {
        var left = true, top = true, right = true, bottom = true
        let x = extent.x + 2 * aa, y = extent.y + 2 * aa
        for a in [-x, x] {
            for b in [-y, y] {
                let p = matrix * SIMD3(a, b, 1)
                guard p.z > 1e-6 else { return true }
                left = left && p.x <= 0
                top = top && p.y <= 0
                right = right && p.x >= Double(width) * p.z
                bottom = bottom && p.y >= Double(height) * p.z
            }
        }
        return !(left || top || right || bottom)
    }

    // Select the budget in timeline order so orbiting past another array
    // never transfers a render slot from one source to another.
    static func sources(in layers: [Layer], time: Double) -> Set<UUID> {
        var ids = Set<UUID>()
        for layer in layers where layer.spatialRepeater?.enabled == true && layer.isActive(at: time) {
            if layer.canRenderSpatialRepeater(at: layer.timeFX?.localTime(time) ?? time) {
                ids.insert(layer.id)
                if ids.count == SpatialRepeater.maximumSources { break }
            }
        }
        return ids
    }

    static func queue(_ ordered: [Layer], sources: Set<UUID>, camera: CameraState,
                      time: Double, renderScale: Double, bins: [UUID: Int]? = nil) -> [Self]? {
        guard !sources.isEmpty else { return nil }
        var slots: [Self] = []
        let view = camera.view
        for (index, layer) in ordered.enumerated() {
            let localTime = layer.timeFX?.localTime(time) ?? time
            guard sources.contains(layer.id), let repeatData = layer.spatialRepeater else {
                let depth = layer.is3D ? Renderer.layerDepth(layer, camera: camera, time: time)
                    : camera.zoom + layer.transform.positionZ.value(at: time)
                slots.append(Self(source: index, pose: nil, depth: depth.isFinite ? depth : 0))
                continue
            }
            let tr = layer.transform, anchor = tr.anchor.value(at: localTime)
            let az = tr.sourceDepth?.anchor.value(at: localTime) ?? 0
            let base = Renderer.layerWorld(layer, time: localTime) * CameraState.translation(SIMD3(anchor.x, anchor.y, az))
            let half = Renderer.layerHalfSize(layer, time: localTime)
            let start = slots.count
            var density = 0.05
            for local in repeatData.localTransforms(time: localTime, halfSize: half) {
                let world = base * local
                let mv = view * world
                let depth = (mv * SIMD4(0, 0, -az, 1)).z
                guard depth.isFinite else { continue }
                let size = max(simd_length(mv[0]), simd_length(mv[1]))
                // The renderer culls the entire card if any corner is behind
                // the lens. Such cards must not choose the shared raster size.
                let centerDepth = (mv * SIMD4(-anchor.x, -anchor.y, -az, 1)).z
                let minDepth = centerDepth - abs(mv[0].z * half.x) - abs(mv[1].z * half.y)
                if minDepth > 0.001, depth > 0.001 {
                    let projected = camera.zoom * renderScale * size / depth
                    if projected.isFinite { density = max(density, min(1.5, projected)) }
                }
                slots.append(Self(source: index, pose: SourceParentPose(world), depth: depth))
            }
            for i in start..<slots.count { slots[i].density = density }
        }
        // Preserve the timeline's order for coplanar artwork. A sibling
        // between two cards must draw after the far card and before the near one.
        if let bins {
            let order = ordered.map { bins[$0.id] ?? -1 }
            slots.sort { a, b in
                let x = order[a.source], y = order[b.source]
                return x == y ? a.depth > b.depth : x < y
            }
        } else {
            slots.sort { $0.depth > $1.depth }
        }
        var seen = Set<Int>()
        for i in slots.indices.reversed() where slots[i].pose != nil {
            slots[i].finalUse = seen.insert(slots[i].source).inserted
        }
        return slots
    }
}
