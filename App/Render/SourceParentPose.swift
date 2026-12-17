import Foundation
import simd

/// One render-time sample. Keeping this out of the authored transform avoids
/// decomposing a scaled hierarchy into lossy Euler angles, or storing matrices in saves.
final class SourceParentPose: Equatable {
    let world: simd_double4x4
    init(_ world: simd_double4x4) { self.world = world }

    static func == (lhs: SourceParentPose, rhs: SourceParentPose) -> Bool {
        lhs === rhs || (0..<4).allSatisfy { lhs.world[$0] == rhs.world[$0] }
    }
}

extension Renderer {
    /// Static XY pivots are folded into child keys during import. Animated
    /// pivots and source Z stay independent until sampling the parent frame.
    /// Walk each chain once, including controllers from a containing group.
    static func sourceParentFrames(_ p: Project, time: Double, lens: SIMD4<Double>? = nil) -> [UUID: simd_double4x4] {
        guard p.importedFormat == .afterEffects,
              p.layers.contains(where: { $0.is3D && $0.parentID != nil }) else { return [:] }
        let nodes = Dictionary((p.layers + (p.parentContext ?? [])).map { ($0.id, $0) },
                               uniquingKeysWith: { first, _ in first })
        var frames: [UUID: simd_double4x4] = [:]
        var invalid = Set<UUID>()
        for child in p.layers where child.is3D {
            guard let parentID = child.parentID, frames[parentID] == nil else { continue }
            var path: [UUID] = [], seen = Set<UUID>(), cursor: UUID? = parentID
            while let id = cursor, frames[id] == nil {
                guard !invalid.contains(id), seen.insert(id).inserted, let node = nodes[id] else {
                    invalid.formUnion(path)
                    break
                }
                path.append(id)
                cursor = node.parentID
            }
            guard !invalid.contains(parentID) else { continue }
            var matrix = cursor.flatMap { frames[$0] } ?? matrix_identity_double4x4
            for id in path.reversed() {
                guard let node = nodes[id], let pose = sourceWorld(node, parent: matrix, time: time, lens: lens) else {
                    invalid.insert(id)
                    break
                }
                let anchorZ = node.transform.sourceDepth?.anchor.value(at: time) ?? 0
                let anchor = node.transform.sourceChildrenUseOrigin == true ? node.transform.anchor.value(at: time) : Vec2.zero
                matrix = pose * CameraState.translation(SIMD3(-anchor.x, -anchor.y, -anchorZ))
                frames[id] = matrix
            }
        }
        return frames
    }

    static func sourceWorld(_ layer: Layer, parent: simd_double4x4, time: Double, lens: SIMD4<Double>? = nil) -> simd_double4x4? {
        let tr = layer.transform, fx = transformOffsets(layer, time: time)
        let pos = tr.position.value(at: time)
        let origin = SIMD3(pos.x + fx.dx, pos.y + fx.dy, tr.positionZ.value(at: time) + fx.dz)
        var pose = parent * CameraState.translation(origin)
        if let camera = layer.camera {
            pose = pose * CameraState.aimBasis(origin, target: camera.pointOfInterest?.value(at: time),
                                               z: camera.pointOfInterestZ?.value(at: time) ?? 0)
        } else if layer.content == .light {
            pose = pose * CameraState.lightBasis(layer, at: time)
        } else if tr.sourceFacesCamera == true, let lens, abs(parent.determinant) > 1e-12 {
            let eye = parent.inverse * lens
            pose = pose * CameraState.aimBasis(SIMD3(eye.x, eye.y, eye.z),
                                              target: Vec2(origin.x, origin.y), z: origin.z)
        }
        pose = pose * CameraState.layerRotation(tr, at: time, roll: fx.dr)
        if layer.content == .camera || layer.content == .light {
            // Parent scale moves the mount, but must not distort the lens
            // or change a spotlight's power. Preserve its aim and roll.
            let f = SIMD3(pose[2].x, pose[2].y, pose[2].z)
            let down = SIMD3(pose[1].x, pose[1].y, pose[1].z)
            let right = simd_cross(down, f)
            guard simd_length_squared(f) > 1e-12, simd_length_squared(right) > 1e-12 else { return nil }
            let z = simd_normalize(f), x = simd_normalize(right)
            pose[0] = SIMD4(x, 0)
            pose[1] = SIMD4(simd_cross(z, x), 0)
            pose[2] = SIMD4(z, 0)
        } else {
            let scale = tr.scale.value(at: time)
            pose[0] *= scale.x * fx.ds / 100
            pose[1] *= scale.y * fx.sy / 100
            pose[2] *= (tr.sourceDepth?.scale.value(at: time) ?? 100) / 100
        }
        for i in 0..<4 {
            let v = pose[i]
            guard v.x.isFinite, v.y.isFinite, v.z.isFinite, v.w.isFinite else { return nil }
        }
        return pose
    }
}
