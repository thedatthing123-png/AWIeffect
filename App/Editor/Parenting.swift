import Foundation
import SwiftUI
import simd

/// AE / Alight Motion layer parenting (2D): a child's position is stored in its parent's space, and its rotation and
/// scale add to the parent's. Rendering bakes the chain into plain values per frame (`Renderer.resolveParenting`).
extension Renderer {
    /// Parent's local -> comp affine at `time` (renderScale 1), following the parent's own parents.
    static func parentAffine(_ id: UUID, in p: Project, time: Double, depth: Int = 0) -> (m: simd_double3x3, rot: Double, scale: Vec2)? {
        // Parent chains can be as long as the document permits. The old depth < 16
        // cutoff silently detached long authored skeletons. Detect cycles instead.
        let lookup = Dictionary((p.layers + (p.parentContext ?? [])).map { ($0.id, $0) },
                                uniquingKeysWith: { first, _ in first })
        guard lookup[id] != nil else { return nil }
        var chain: UUID? = id
        var visited = Set<UUID>()
        var matrix = matrix_identity_double3x3
        var rotation = 0.0
        var scale = Vec2(1, 1)
        while let current = chain, let layer = lookup[current] {
            guard visited.insert(current).inserted else { return nil }
            let own = layerMatrix(layer, time: time, renderScale: 1)
            let offsets = transformOffsets(layer, time: time)
            let anchor = layer.transform.sourceChildrenUseOrigin == true ? Vec2.zero : layer.transform.anchor.value(at: time)
            let toAnchor = simd_double3x3(columns: (
                SIMD3(1, 0, 0), SIMD3(0, 1, 0), SIMD3(anchor.x, anchor.y, 1)
            ))
            // Walk child -> parent, multiplying each parent on the left.
            matrix = own * toAnchor * matrix
            rotation += layer.transform.rotation.value(at: time) + offsets.dr
            let raw = layer.transform.scale.value(at: time)
            let localScale = Vec2(raw.x * offsets.ds,raw.y * offsets.sy) * 0.01
            scale = Vec2(scale.x * localScale.x, scale.y * localScale.y)
            chain = layer.parentID
        }
        return (matrix, rotation, scale)
    }

    /// One lookup and one evaluation per node for frame-wide consumers such as skinning.
    static func parentAffineMap(_ p: Project,time: Double) -> [UUID:(m: simd_double3x3,rot: Double,scale: Vec2,z: Double)] {
        let nodes = Dictionary((p.layers+(p.parentContext ?? [])).map { ($0.id,$0) },uniquingKeysWith: { a,_ in a })
        var frames: [UUID:(m: simd_double3x3,rot: Double,scale: Vec2,z: Double)] = [:]
        var invalid = Set<UUID>()
        for id in nodes.keys where frames[id] == nil && !invalid.contains(id) {
            var path: [Layer] = [],seen = Set<UUID>(),cursor: UUID? = id
            while let current = cursor,frames[current] == nil,let node = nodes[current] {
                if invalid.contains(current) || !seen.insert(current).inserted { invalid.formUnion(path.map(\.id)); break }
                path.append(node); cursor = node.parentID
            }
            guard !invalid.contains(id) else { continue }
            var parent = cursor.flatMap { frames[$0] } ?? (m: matrix_identity_double3x3,rot: 0.0,scale: Vec2(1,1),z: 0.0)
            for layer in path.reversed() {
                let anchor = layer.transform.sourceChildrenUseOrigin == true ? Vec2.zero : layer.transform.anchor.value(at: time)
                let toAnchor = simd_double3x3(columns: (SIMD3(1,0,0),SIMD3(0,1,0),SIMD3(anchor.x,anchor.y,1)))
                let effects = transformOffsets(layer,time: time)
                let raw = layer.transform.scale.value(at: time)
                let scale = Vec2(raw.x * effects.ds,raw.y * effects.sy) * 0.01
                let result = (m: parent.m*layerMatrix(layer,time: time,renderScale: 1)*toAnchor,
                              rot: parent.rot+layer.transform.rotation.value(at: time)+effects.dr,
                              scale: Vec2(parent.scale.x*scale.x,parent.scale.y*scale.y),
                              z: parent.z+layer.transform.positionZ.value(at: time)+effects.dz)
                frames[layer.id] = result; parent = result
            }
        }
        return frames
    }

    /// Bakes parenting into absolute keyframed transforms (each key evaluated at its own time), so time effects like
    /// echo see the parent's motion too.
    static func resolveParentingAnimated(_ p: Project) -> Project {
        guard p.layers.contains(where: { $0.parentID != nil }) else { return p }
        var q = p
        EditorState.unparentKeepingWorld(&q) { _ in true }
        // Reuse the same inherited-motion bake used by Unparent, including ancestors and Z.
        for i in q.layers.indices where p.layers[i].parentID != nil && parentChainMoves(p.layers[i], in: p) {
            let baked = detachedMotion(p.layers[i], in: p).transform
            q.layers[i].transform.position = baked.position
            q.layers[i].transform.rotation = baked.rotation
            q.layers[i].transform.scale = baked.scale
            q.layers[i].transform.positionZ = baked.positionZ
        }
        return q
    }

    /// Bakes parenting into absolute transform values for this frame.
    static func resolveParenting(_ raw: Project, time: Double, meshSource: Project? = nil) -> Project {
        // IK poses limbs first; parenting then carries the lower limbs along.
        // Pose all bones before generating skin deformation from their evaluated joints.
        // The skin lives only in this render snapshot; original animation keys stay untouched.
        var driven = raw
        for index in driven.layers.indices {
            let transform = driven.layers[index].transform
            guard let follow = transform.positionFollow else { continue }
            var resolved = transform.position
            resolved.set(follow.position(transform.position, at: time, anchor: driven.layers[index].inPoint), at: time)
            driven.layers[index].transform.position = resolved
            if transform.autoOrient {
                let anchor = driven.layers[index].inPoint
                if let heading = AutoOrient.angle(transform.position, at: time, sample: {
                    follow.position(transform.position, at: $0, anchor: anchor)
                }) {
                    driven.layers[index].transform.rotation = Animated(transform.rotation.value(at: time) + heading)
                    driven.layers[index].transform.autoOrient = false
                }
            }
            if driven.layers[index].content == .camera, transform.positionZ.keyframes.count > 1 {
                driven.layers[index].transform.positionZ.set(follow.depth(transform.positionZ, at: time), at: time)
            }
            driven.layers[index].transform.positionFollow = nil
        }
        var p = BoneSkinRuntime.apply(to: AutoOrient.apply(IKSolver.apply(driven, time: time), time: time), at: time)
        ArtworkRigAttachments.apply(to: &p, time: time)
        BoneMeshEvaluation.prepare(&p,source: meshSource ?? raw,time: time)
        // This is a frame snapshot. Nested groups/mattes encode it again; retaining live IK constraints would
        // solve already-world-space rotations as local FK values a second time. The editable raw project stays intact.
        for i in p.layers.indices where p.layers[i].ik != nil { p.layers[i].ik = nil }
        let faceLens = p.layers.contains { $0.is3D && $0.transform.sourceFacesCamera == true && $0.transform.sourceParentPose == nil }
        let hasParent = p.layers.contains { $0.parentID != nil }
        guard hasParent || faceLens else { return p }
        var lens: SIMD4<Double>?
        var spatial = hasParent ? sourceParentFrames(p, time: time) : [:]
        if faceLens {
            // Resolve the lens once before posing billboards. A camera bound to
            // a billboard uses the un-aimed mount, avoiding circular evaluation.
            var eye = activeCamera(p, time: time).world[3]
            if let camera = p.layers.first(where: { $0.content == .camera && $0.isActive(at: time) }),
               let id = camera.parentID, let parent = spatial[id] {
                eye = parent * eye
            }
            lens = eye
            if !spatial.isEmpty { spatial = sourceParentFrames(p, time: time, lens: eye) }
            for i in p.layers.indices where p.layers[i].is3D && p.layers[i].parentID == nil &&
                    p.layers[i].transform.sourceFacesCamera == true && p.layers[i].transform.sourceParentPose == nil {
                if let pose = sourceWorld(p.layers[i], parent: matrix_identity_double4x4, time: time, lens: eye) {
                    p.layers[i].transform.sourceParentPose = SourceParentPose(pose)
                }
            }
        }
        guard hasParent else { return p }
        var q = p
        let frames = parentAffineMap(p,time: time)
        for i in q.layers.indices {
            guard let pid = q.layers[i].parentID, let a = frames[pid] else { continue }
            var t = q.layers[i].transform
            if q.layers[i].is3D, let parent = spatial[pid],
               let pose = sourceWorld(p.layers[i], parent: parent, time: time, lens: lens) {
                t.sourceParentPose = SourceParentPose(pose)
                t.position = Animated(Vec2(pose[3].x, pose[3].y))
                t.positionZ = Animated(pose[3].z)
                q.layers[i].transform = t
                if let target = p.layers[i].camera?.pointOfInterest?.value(at: time) {
                    let z = p.layers[i].camera?.pointOfInterestZ?.value(at: time) ?? 0
                    let aim = parent * SIMD4(target.x, target.y, z, 1)
                    q.layers[i].camera?.pointOfInterest = Animated(Vec2(aim.x, aim.y))
                    q.layers[i].camera?.pointOfInterestZ = Animated(aim.z)
                }
                if let target = p.layers[i].light?.pointOfInterest?.value(at: time) {
                    let z = p.layers[i].light?.pointOfInterestZ?.value(at: time) ?? 0
                    let aim = parent * SIMD4(target.x, target.y, z, 1)
                    q.layers[i].light?.pointOfInterest = Animated(Vec2(aim.x, aim.y))
                    q.layers[i].light?.pointOfInterestZ = Animated(aim.z)
                }
                q.layers[i].parentID = nil
                continue
            }
            let local = t.position.value(at: time)
            let w = a.m * SIMD3(local.x, local.y, 1)
            t.position = Animated(Vec2(w.x, w.y))
            t.rotation = Animated(t.rotation.value(at: time) + a.rot)
            let sc = t.scale.value(at: time)
            t.scale = Animated(Vec2(sc.x * a.scale.x, sc.y * a.scale.y))
            // Depth adds up the chain too (a null's Z carries everything linked to it).
            t.positionZ = Animated(t.positionZ.value(at: time) + a.z)
            q.layers[i].transform = t
            if let target = q.layers[i].light?.pointOfInterest?.value(at: time) {
                let worldTarget = a.m * SIMD3(target.x, target.y, 1)
                q.layers[i].light?.pointOfInterest = Animated(Vec2(worldTarget.x, worldTarget.y))
                let z = q.layers[i].light?.pointOfInterestZ?.value(at: time) ?? 0
                q.layers[i].light?.pointOfInterestZ = Animated(z + a.z)
            }
            if let target = q.layers[i].camera?.pointOfInterest?.value(at: time) {
                let worldTarget = a.m * SIMD3(target.x, target.y, 1)
                q.layers[i].camera?.pointOfInterest = Animated(Vec2(worldTarget.x, worldTarget.y))
                let z = q.layers[i].camera?.pointOfInterestZ?.value(at: time) ?? 0
                q.layers[i].camera?.pointOfInterestZ = Animated(z + a.z)
            }
            q.layers[i].parentID = nil
        }
        return q
    }

    /// Sum of Z positions along a parent chain (starting at `id`).
    static func chainZ(_ id: UUID?, in p: Project, time: Double) -> Double {
        var z = 0.0, walk = id, visited = Set<UUID>()
        let nodes = Dictionary((p.layers+(p.parentContext ?? [])).map { ($0.id,$0) },uniquingKeysWith: { a,_ in a })
        while let current = walk,visited.insert(current).inserted,let parent = nodes[current] {
            z += parent.transform.positionZ.value(at: time) + transformOffsets(parent,time:time).dz
            walk = parent.parentID
        }
        return z
    }
}

extension EditorState {
    func canParent(to id: UUID) -> Bool {
        guard let child = selectedLayerID, project.layers.contains(where: { $0.id == id }) else { return false }
        var walk: UUID? = id, visited = Set<UUID>()
        while let current = walk {
            if current == child || !visited.insert(current).inserted { return false }
            walk = project.layers.first(where: { $0.id == current })?.parentID
        }
        return true
    }

    /// Links (or unlinks with nil) the selected layer to a parent, converting its transform so it doesn't jump.
    func setParent(_ parent: UUID?) {
        guard let i = selectedIndex else { return }
        let original = project.layers[i]
        guard parent != original.id, parent == nil || project.layers.contains(where: { $0.id == parent }) else { return }
        let hasBone = original.artworkRigBoneID != nil && original.parentID != nil
        if hasBone && parent == original.parentID { return }
        // No cycles.
        var walk = parent
        var guardCount = 0
        while let w = walk, guardCount < 32 {
            if w == original.id { return }
            walk = project.layers.first { $0.id == w }?.parentID
            guardCount += 1
        }
        guard walk == nil else { return }
        let child = hasBone ? Renderer.detachedMotion(original, in: project) : original
        if parent == nil, hasBone || Renderer.parentChainMoves(child, in: project) {
            var detached = hasBone ? child : Renderer.detachedMotion(child, in: project)
            detached.artworkRigBoneID = nil
            mutate("Unparent") { $0.layers[i] = detached }
            return
        }
        let now = currentTime
        mutate(parent == nil ? "Unparent" : "Parent Layer") { p in
            var tr = child.transform
            func convert<V: Interpolatable>(_ a: Animated<V>, _ f: (V, Double) -> V) -> Animated<V> {
                var out = a
                out.staticValue = f(a.staticValue, now)
                out.keyframes = a.keyframes.map { var k = $0; k.value = f(k.value, k.time); return k }
                return out
            }
            // Old parent space -> comp.
            if let old = child.parentID {
                tr.position = convert(tr.position) { v, t in
                    guard let a = Renderer.parentAffine(old, in: p, time: t) else { return v }
                    let w = a.m * SIMD3(v.x, v.y, 1); return Vec2(w.x, w.y)
                }
                tr.rotation = convert(tr.rotation) { v, t in v + (Renderer.parentAffine(old, in: p, time: t)?.rot ?? 0) }
                tr.scale = convert(tr.scale) { v, t in let s = Renderer.parentAffine(old, in: p, time: t)?.scale ?? Vec2(1, 1); return Vec2(v.x * s.x, v.y * s.y) }
            }
            // Comp -> new parent space.
            if let new = parent {
                tr.position = convert(tr.position) { v, t in
                    guard let a = Renderer.parentAffine(new, in: p, time: t) else { return v }
                    let l = a.m.inverse * SIMD3(v.x, v.y, 1); return Vec2(l.x, l.y)
                }
                tr.rotation = convert(tr.rotation) { v, t in v - (Renderer.parentAffine(new, in: p, time: t)?.rot ?? 0) }
                tr.scale = convert(tr.scale) { v, t in
                    let s = Renderer.parentAffine(new, in: p, time: t)?.scale ?? Vec2(1, 1)
                    return Vec2(v.x / max(abs(s.x), 1e-6) * (s.x < 0 ? -1 : 1), v.y / max(abs(s.y), 1e-6) * (s.y < 0 ? -1 : 1))
                }
            }
            // Depth: keep the layer where it is in Z when linking / unlinking.
            let oldZ = child.parentID, newZ = parent
            tr.positionZ = convert(tr.positionZ) { v, t in
                v + Renderer.chainZ(oldZ, in: p, time: t) - Renderer.chainZ(newZ, in: p, time: t)
            }
            p.layers[i].transform = tr
            p.layers[i].parentID = parent
            p.layers[i].artworkRigBoneID = nil
        }
    }

    /// Removes parent links for `ids` (or links pointing at them / across a boundary) keeping every keyframe's world placement.
    nonisolated static func unparentKeepingWorld(_ p: inout Project, where shouldUnlink: (Layer) -> Bool) {
        let snapshot = p
        for i in p.layers.indices where p.layers[i].parentID != nil && shouldUnlink(p.layers[i]) {
            guard let old = p.layers[i].parentID else { continue }
            var tr = p.layers[i].transform
            func convert<V: Interpolatable>(_ a: Animated<V>, _ f: (V, Double) -> V) -> Animated<V> {
                var out = a
                out.staticValue = f(a.staticValue, 0)
                out.keyframes = a.keyframes.map { var k = $0; k.value = f(k.value, k.time); return k }
                return out
            }
            tr.position = convert(tr.position) { v, t in
                guard let a = Renderer.parentAffine(old, in: snapshot, time: t) else { return v }
                let w = a.m * SIMD3(v.x, v.y, 1); return Vec2(w.x, w.y)
            }
            tr.rotation = convert(tr.rotation) { v, t in v + (Renderer.parentAffine(old, in: snapshot, time: t)?.rot ?? 0) }
            tr.scale = convert(tr.scale) { v, t in let s = Renderer.parentAffine(old, in: snapshot, time: t)?.scale ?? Vec2(1, 1); return Vec2(v.x * s.x, v.y * s.y) }
            tr.positionZ = convert(tr.positionZ) { v, t in v + Renderer.chainZ(old, in: snapshot, time: t) }
            p.layers[i].transform = tr
            p.layers[i].parentID = nil
        }
    }

    /// The comp as displayed (parenting baked) for hit-testing and handles.
    var displayProject: Project { Renderer.resolveParenting(project, time: currentTime) }
}

/// Pick-whip list: choose the parent for the selected layer.
struct ParentPicker: View {
    @ObservedObject var state: EditorState
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Button { state.setParent(nil); dismiss() } label: {
                    Label("None", systemImage: "link.badge.plus").foregroundStyle(Theme.text)
                }
                ForEach(state.project.layers.filter { state.canParent(to: $0.id) && $0.content != .camera && !$0.isAudioOnly }) { l in
                    Button { state.setParent(l.id); dismiss() } label: {
                        HStack {
                            Image(systemName: l.content.symbol).foregroundStyle(Theme.tagColor(l.tag))
                            Text(l.name).foregroundStyle(Theme.text)
                            Spacer()
                            if state.selectedLayer?.parentID == l.id { Image(systemName: "checkmark").foregroundStyle(Theme.accentGlow) }
                        }
                    }
                }
            }
            .scrollContentBackground(.hidden).background(Theme.shell)
            .navigationTitle("Parent To").navigationBarTitleDisplayMode(.inline)
        }
        .presentationDetents([.medium])
    }
}


extension EditorState {
    /// Starts "tap the layer to link to": hides the panel, highlights the other layers on the canvas.
    func beginLinkPick() {
        guard selectedLayerID != nil else { return }
        linkPicking = true
        panel = .none
    }

    func endLinkPick(parent: UUID?) {
        linkPicking = false
        if let handler = layerPickHandler {
            // Tap-a-layer pick for another tool (IK, camera focus): hand the layer over and go back to that tool.
            layerPickHandler = nil
            if let parent, parent != selectedLayerID { handler(parent) }
            panel = layerPickReturnPanel
            return
        }
        if let parent, parent != selectedLayerID { setParent(parent) }
        panel = .transform
    }

    /// Starts a canvas tap-a-layer pick that calls `handler` with the tapped layer (nil = tapped nothing).
    func beginLayerPick(returnTo panel: ToolPanel, prompt: String = "Tap a layer", _ handler: @escaping (UUID?) -> Void) {
        guard selectedLayerID != nil else { return }
        layerPickHandler = handler
        layerPickPrompt = prompt
        layerPickReturnPanel = panel
        linkPicking = true
        self.panel = .none
    }

    /// Which layers a canvas pick may choose (parenting excludes loops; other picks take any visual layer).
    func layerPickAllows(_ id: UUID) -> Bool {
        layerPickHandler != nil ? id != selectedLayerID : canParent(to: id)
    }
}

/// Outlines of every layer you can link to, while Link mode is on.
struct LinkPickOverlay: View {
    @ObservedObject var state: EditorState
    let fit: CGRect

    var body: some View {
        Canvas { ctx, size in
            let p = state.displayProject
            for l in p.layers where state.layerPickAllows(l.id) && l.isActive(at: state.currentTime) && !l.isAudioOnly
                && l.content != .camera && l.content != .light {
                guard let handles = CanvasHandles.handles(l, project: p, time: state.currentTime, fit: fit) else { continue }
                let corners = handles.corners
                let nearby = CGRect(origin: .zero, size: size).insetBy(dx: -size.width, dy: -size.height)
                if corners.allSatisfy(nearby.contains) {
                    var fill = Path()
                    fill.addLines(corners)
                    fill.closeSubpath()
                    ctx.fill(fill, with: .color(Theme.accent.opacity(0.18)))
                }
                let outline = ViewportStroke.path((corners + [corners[0]]).map(Optional.some), in: size)
                ctx.stroke(outline, with: .color(Theme.accentGlow), style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
            }
        }
        .allowsHitTesting(false)
    }
}
