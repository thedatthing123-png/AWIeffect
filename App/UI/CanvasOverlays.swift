import SwiftUI
import simd

// MARK: - R2 canvas overlays: guides, camera point of interest, light gizmo, IK bones, marquee

/// User guides: thin lines across the comp; each has a 44 pt tab on the comp edge to drag it (drag off to delete).
struct GuidesOverlay: View {
    @ObservedObject var state: EditorState
    let fit: CGRect
    @State private var dragging: UUID?

    private var scale: CGFloat { fit.width / CGFloat(max(state.project.width, 1)) }

    var body: some View {
        if state.showGuides, !state.guides.isEmpty {
            ZStack {
                Canvas { ctx, _ in
                    for g in state.guides {
                        var p = Path()
                        if g.vertical {
                            let x = fit.minX + CGFloat(g.value) * scale
                            p.move(to: CGPoint(x: x, y: fit.minY)); p.addLine(to: CGPoint(x: x, y: fit.maxY))
                        } else {
                            let y = fit.minY + CGFloat(g.value) * scale
                            p.move(to: CGPoint(x: fit.minX, y: y)); p.addLine(to: CGPoint(x: fit.maxX, y: y))
                        }
                        ctx.stroke(p, with: .color(Color.cyan.opacity(g.id == dragging ? 1 : 0.7)), lineWidth: 1)
                    }
                }
                .allowsHitTesting(false)
                ForEach(state.guides) { g in
                    let at = g.vertical ? CGPoint(x: fit.minX + CGFloat(g.value) * scale, y: fit.minY + 11)
                                        : CGPoint(x: fit.minX + 11, y: fit.minY + CGFloat(g.value) * scale)
                    Capsule().fill(Color.cyan)
                        .frame(width: g.vertical ? 8 : 20, height: g.vertical ? 20 : 8)
                        .frame(width: 44, height: 44).contentShape(Rectangle())
                        .position(at)
                        .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .named("guides"))
                            .onChanged { v in
                                if dragging == nil { dragging = g.id; state.beginEdit("Move Guide") }
                                let value = g.vertical ? Double((v.location.x - fit.minX) / scale) : Double((v.location.y - fit.minY) / scale)
                                state.moveGuide(g.id, to: value)
                            }
                            .onEnded { _ in state.finishGuideDrag(g.id); dragging = nil })
                        .accessibilityLabel(g.vertical ? "Vertical guide" : "Horizontal guide")
                }
            }
            .coordinateSpace(name: "guides")
        }
    }
}

/// Horizontal cross-section of the light's finite reach at a receiving plane.
enum LightReachGeometry {
    static func section(radius: Double, lightZ: Double, planeZ: Double) -> Double? {
        let distance = abs(lightZ - planeZ)
        guard radius.isFinite, distance.isFinite, radius > 0, distance < radius else { return nil }
        let ratio = distance / radius
        return radius * sqrt(max(0, 1 - ratio * ratio))
    }
}

/// A 3D camera's or light's aim on the canvas: where it points on the z = 0 plane (drag it to re-aim), a line from
/// the light, and a spot light's cone. Cameras show it in free view (in camera view the aim is the frame centre).
struct AimGizmoOverlay: View {
    @ObservedObject var state: EditorState
    let fit: CGRect
    @State private var dragging = false
    @State private var movingLight = false
    @State private var dragOffset: CGSize = .zero
    @GestureState private var lightTouched = false

    private var scale: CGFloat { fit.width / CGFloat(max(state.project.width, 1)) }
    private func screen(_ p: Vec2) -> CGPoint { CGPoint(x: fit.minX + CGFloat(p.x) * scale, y: fit.minY + CGFloat(p.y) * scale) }
    private func comp(_ p: CGPoint) -> Vec2 { Vec2(Double((p.x - fit.minX) / scale), Double((p.y - fit.minY) / scale)) }

    var body: some View {
        let t = state.currentTime
        let snapshot = state.live.project ?? state.project
        let view = state.canvasViewProject(snapshot)
        let subject = state.panel == .relight ? state.relightLightID : state.selectedLayerID
        if let l = view.layers.first(where: { $0.id == subject }), l.content == .light || (l.content == .camera && EditorState.cameraIs3D(l) && !state.cameraView) {
            // A copy at depth 0 projects plane points (the aim) through the same view.
            let plane: Layer = { var d = l; d.transform.positionZ = Animated(0); return d }()
            let placed = Renderer.resolveParenting(view, time: t)
            let camera = Renderer.activeCamera(placed, time: t)
            let cameraView = camera.view
            let world = placed.layers.first(where: { $0.id == l.id }) ?? l
            let position = world.transform.position.value(at: t)
            let lightZ = world.transform.positionZ.value(at: t)
            let receives = placed.layers.filter { $0.id != l.id && $0.isActive(at: t) && ($0.receivesLight || $0.activeRelight != nil) && EditorState.isLightingArtwork($0) }
            let receiver = receives.first(where: { $0.id == state.selectedLayerID })
                ?? receives.min(by: { abs($0.transform.positionZ.value(at: t) - lightZ) < abs($1.transform.positionZ.value(at: t) - lightZ) })
            let receiverZ = receiver.map { $0.is3D || $0.activeRelight != nil ? $0.transform.positionZ.value(at: t) : 0 } ?? 0
            let type = l.light?.type
            let physical = type == .point || type == .spot
            let lightPlane: Layer = {
                var copy = l
                copy.is3D = true
                return copy
            }()
            let matrix = physical ? LayerPlacement.positionMatrix(lightPlane, project: view, time: t) : matrix_identity_double3x3
            let inverse = abs(matrix.determinant) > 1e-10 ? matrix.inverse : nil
            let project: (Double, Double, Double) -> CGPoint? = { x, y, z in
                let v = cameraView * SIMD4(x, y, z, 1)
                guard v.z > max(1, abs(camera.zoom) * 0.01), v.z.isFinite else { return nil }
                let point = Vec2(camera.center.x + camera.zoom * v.x / v.z, camera.center.y + camera.zoom * v.y / v.z)
                guard point.x.isFinite, point.y.isFinite else { return nil }
                return screen(point)
            }
            let hit = Aim.planeHit(world, time: t)
            let hitScreen = hit.flatMap { project($0.x, $0.y, 0) }
            let source = l.content == .light && type != .ambient ? project(position.x, position.y, lightZ) : nil
            let aims = l.content == .camera || type == .spot || type == .parallel
            let radius = l.light?.falloffRadius.value(at: t) ?? 0
            let onPlane = physical ? LightReachGeometry.section(radius: radius, lightZ: lightZ, planeZ: receiverZ) : nil
            ZStack {
                Canvas { ctx, size in
                    if let r = onPlane {
                        let outline = (0...40).map { index -> CGPoint? in
                            let theta = Double(index) * .pi / 20
                            return project(position.x + r * cos(theta), position.y + r * sin(theta), receiverZ)
                        }
                        ctx.stroke(ViewportStroke.path(outline, in: size), with: .color(Theme.playhead),
                                   style: StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
                    }
                    if let s = source, CGRect(origin: .zero, size: size).insetBy(dx: -12, dy: -12).contains(s) {
                        let r: CGFloat = 9
                        ctx.fill(Path(ellipseIn: CGRect(x: s.x - r, y: s.y - r, width: r * 2, height: r * 2)), with: .color(Theme.warning))
                        ctx.stroke(Path(ellipseIn: CGRect(x: s.x - r, y: s.y - r, width: r * 2, height: r * 2)), with: .color(.black), lineWidth: 1.5)
                        if aims, let h = hitScreen {
                            ctx.stroke(ViewportStroke.path([s, h], in: size), with: .color(Theme.warning), style: StrokeStyle(lineWidth: 1.5, dash: [5, 3]))
                        }
                    }
                    // Spot cone where it lands (approximate: radius = distance × tan(cone / 2)).
                    if l.content == .light, l.light?.type == .spot, let o = l.light, let h = hitScreen, let hp = hit {
                        let dist = simd_length(SIMD3(hp.x - position.x, hp.y - position.y, -lightZ))
                        let r = dist * tan(o.coneAngle.value(at: t) / 2 * .pi / 180)
                        if r.isFinite, r > 0, r < 100_000, h.x.isFinite {
                            let outline = (0...32).map { index -> CGPoint? in
                                let theta = Double(index) * .pi / 16
                                return project(hp.x + r * cos(theta), hp.y + r * sin(theta), 0)
                            }
                            ctx.stroke(ViewportStroke.path(outline, in: size), with: .color(Theme.warning.opacity(0.6)),
                                       style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                        }
                    }
                }
                .allowsHitTesting(false)
                if physical, !l.isLocked, let source, let inverse {
                    Color.clear.frame(width: 44, height: 44).contentShape(Rectangle())
                        .position(source)
                        .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .named("aimGizmo"))
                            .updating($lightTouched) { _, active, _ in active = true }
                            .onChanged { value in
                                if !movingLight {
                                    dragOffset = CGSize(width: source.x - value.startLocation.x, height: source.y - value.startLocation.y)
                                    movingLight = true
                                    state.beginPanelGesture("Move Light")
                                }
                                let point = comp(CGPoint(x: value.location.x + dragOffset.width, y: value.location.y + dragOffset.height))
                                guard let local = LayerPlacement.projected(point, by: inverse) else { return }
                                state.editSpatialLight(l.id, label: "Move Light") { $0.transform.position.set(local, at: $1) }
                            }
                            .onEnded { _ in finishLightMove() })
                        .accessibilityLabel("Move Light Position")
                }
                if aims, !l.isLocked, let h = hitScreen {
                    ZStack {
                        Circle().stroke(Theme.warning, lineWidth: 2).frame(width: 18, height: 18)
                        Rectangle().fill(Theme.warning).frame(width: 2, height: 26)
                        Rectangle().fill(Theme.warning).frame(width: 26, height: 2)
                    }
                    .frame(width: 44, height: 44).contentShape(Rectangle())
                    .position(h)
                    .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .named("aimGizmo"))
                        .onChanged { v in
                            if !dragging { dragging = true; state.beginEdit(l.content == .camera ? "Point of Interest" : "Aim Light"); state.beginLiveGesture() }
                            if l.content == .camera {
                                guard let target = MotionPathMath.value(plane, at: comp(v.location), project: view, time: t) else { return }
                                state.aimSelected(atComp: target)
                            } else {
                                let pixel = comp(v.location)
                                let direction = camera.world * SIMD4((pixel.x - camera.center.x) / camera.zoom,
                                                                      (pixel.y - camera.center.y) / camera.zoom, 1, 0)
                                guard abs(direction.z) > 1e-6 else { return }
                                let ray = camera.world.columns.3
                                let target = ray + direction * (-ray.z / direction.z)
                                if let angle = Aim.angles(from: SIMD3(position.x, position.y, lightZ),
                                                          to: SIMD3(target.x, target.y, 0),
                                                          rotationZ: world.transform.rotation.value(at: t)) {
                                    state.editSpatialLight(l.id, label: "Aim Light") { layer, time in
                                        layer.transform.rotationX.set(angle.x, at: time)
                                        layer.transform.rotationY.set(angle.y, at: time)
                                    }
                                }
                            }
                        }
                        .onEnded { _ in dragging = false; state.endLiveGesture(); state.endEdit() })
                    .accessibilityLabel(l.content == .camera ? "Camera point of interest" : "Light aim")
                }
            }
            .coordinateSpace(name: "aimGizmo")
            .onChange(of: lightTouched) { _, active in if !active { finishLightMove() } }
            .onDisappear { finishLightMove() }
        }
    }

    private func finishLightMove() {
        guard movingLight else { return }
        movingLight = false
        dragOffset = .zero
        state.endPanelGesture()
    }
}

/// IK bones while the Rig panel is open: upper joint → elbow / knee → controller, for every rig.
struct BoneOverlay: View {
    @ObservedObject var state: EditorState
    let fit: CGRect

    var body: some View {
        let s = fit.width / CGFloat(max(state.project.width, 1))
        // Read the editor on the main actor; the Canvas drawing closure isn't main-actor isolated.
        let t = state.currentTime
        let geometry = state.rigGeometry
        let view = geometry.view
        let resolved = geometry.world
        let matrices = geometry.matrices
        let camera = Renderer.activeCamera(resolved,time: t)
        let selectedID = state.selectedLayerID
        let fit = self.fit
        Canvas { ctx, _ in
            let layers = Dictionary(resolved.layers.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            func joint(_ id: UUID, spaceID: UUID?) -> CGPoint? {
                guard let l = layers[id] else { return nil }
                let matrix: simd_double3x3
                if let spaceID, let art = layers[spaceID],
                   let projected = matrices[l.id] { matrix = projected }
                else { matrix = Renderer.placementMatrix(l, camera: camera, time: t, renderScale: 1) }
                guard let p = LayerPlacement.projected(l.transform.anchor.value(at: t), by: matrix) else { return nil }
                return CGPoint(x: fit.minX + CGFloat(p.x) * s, y: fit.minY + CGFloat(p.y) * s)
            }
            func reachedWrist(_ id: UUID, localTip: Vec2, spaceID: UUID?) -> CGPoint? {
                guard let l = layers[id] else { return nil }
                let matrix: simd_double3x3
                if let spaceID, let art = layers[spaceID],
                   let projected = matrices[l.id] {
                    matrix = projected
                } else {
                    matrix = Renderer.placementMatrix(l, camera: camera, time: t, renderScale: 1)
                }
                guard let p = LayerPlacement.projected(localTip, by: matrix) else { return nil }
                return CGPoint(x: fit.minX + CGFloat(p.x) * s, y: fit.minY + CGFloat(p.y) * s)
            }
            for l in view.layers {
                guard let rig = l.ik, let target = joint(rig.controllerID, spaceID: rig.spaceID) else { continue }
                let ids = rig.chainIDs ?? [rig.upperID, l.id]
                let joints = ids.compactMap { joint($0, spaceID: rig.spaceID) }
                guard joints.count == ids.count, let first = joints.first else { continue }
                let localTip = rig.restTip ?? l.bone?.tip ?? Vec2(0, Renderer.layerHalfSize(l, time: t).y)
                let wrist = reachedWrist(l.id, localTip: localTip, spaceID: rig.spaceID) ?? target
                let on = ids.contains(selectedID ?? UUID()) || rig.controllerID == selectedID
                // Visualize every joint in the solved hierarchy, never skip the middle bones.
                var bone = Path()
                bone.move(to: first)
                for point in joints.dropFirst() { bone.addLine(to: point) }
                bone.addLine(to: wrist)
                ctx.stroke(bone, with: .color(.black.opacity(0.6)),
                           style: StrokeStyle(lineWidth: 6, lineCap: .round, lineJoin: .round))
                ctx.stroke(bone, with: .color(on ? Theme.accentGlow : .white),
                           style: StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round))
                if hypot(wrist.x - target.x, wrist.y - target.y) > 2 {
                    var gap = Path()
                    gap.move(to: wrist)
                    gap.addLine(to: target)
                    ctx.stroke(gap, with: .color(Theme.warning),
                               style: StrokeStyle(lineWidth: 1.5, dash: [4, 4]))
                }
                let markers = joints + [wrist, target]
                for (k, point) in markers.enumerated() {
                    let isTarget = k == markers.count - 1
                    let radius: CGFloat = isTarget ? 8 : 6
                    let dot = Path(ellipseIn: CGRect(x: point.x - radius, y: point.y - radius,
                                                       width: radius * 2, height: radius * 2))
                    ctx.fill(dot, with: .color(isTarget ? Theme.warning : .white))
                    ctx.stroke(dot, with: .color(.black), lineWidth: 1.5)
                }
            }
        }
        .allowsHitTesting(false)
    }
}

/// Rubber band while drag-selecting on an empty canvas.
struct MarqueeOverlay: View {
    let rect: CGRect
    var body: some View {
        Rectangle().fill(Theme.accent.opacity(0.12))
            .overlay(Rectangle().stroke(Theme.accentGlow, style: StrokeStyle(lineWidth: 1.5, dash: [5, 3])))
            .frame(width: rect.width, height: rect.height)
            .position(x: rect.midX, y: rect.midY)
            .allowsHitTesting(false)
    }
}


/// Joint selection for image-piece rigs as well as drawn skeleton bones. A tap
/// chooses the joint without grabbing the scene; posing remains on the shared
/// X/Y pad or its existing controller handle.
private struct RigTapJoint: Identifiable {
    var id: UUID
    var name: String
    var at: Vec2
}

struct RigJointSelectionOverlay: View {
    @ObservedObject var state: EditorState
    let fit: CGRect

    var body: some View {
        let scale = fit.width / CGFloat(max(1, state.project.width))
        let points = jointPoints()
        return ForEach(points) { joint in
            Circle()
                .fill(Color.clear)
                .contentShape(Circle())
                .frame(width: 44, height: 44)
                .position(x: fit.minX + CGFloat(joint.at.x) * scale,
                          y: fit.minY + CGFloat(joint.at.y) * scale)
                .onTapGesture { state.select(joint.id) }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Select rig joint \(joint.name)")
        }
    }

    private func jointPoints() -> [RigTapJoint] {
        let source = state.live.project ?? state.project
        let geometry = state.rigGeometry
        let view = geometry.view
        let time = state.currentTime
        let posed = geometry.posed
        let resolved = geometry.world
        let world = Dictionary(resolved.layers.map { ($0.id, $0) },
                               uniquingKeysWith: { first, _ in first })
        let camera = Renderer.activeCamera(view, time: time)
        var ids: [UUID] = []
        var spaces: [UUID: UUID] = [:]
        for layer in view.layers {
            guard let rig = layer.ik else { continue }
            for id in (rig.chainIDs ?? [rig.upperID, layer.id]) {
                if !ids.contains(id) { ids.append(id) }
                if let spaceID = rig.spaceID { spaces[id] = spaceID }
            }
        }
        return ids.compactMap { id in
            guard let layer = world[id], !layer.isLocked else { return nil }
            let matrix: simd_double3x3
            if let spaceID = spaces[id], let art = world[spaceID],
               let placed = EditorState.bonePlacement(layer, artwork: art,
                    project: posed, time: time, camera: camera) {
                matrix = placed
            } else {
                matrix = Renderer.placementMatrix(layer, camera: camera, time: time,
                                                  renderScale: 1)
            }
            guard let position = LayerPlacement.projected(
                layer.transform.anchor.value(at: time), by: matrix) else { return nil }
            return RigTapJoint(id: id, name: layer.name, at: position)
        }
    }
}

/// A rest endpoint is a canvas handle, not another tool drawer. Draft changes do not touch the project.
struct RigEndpointOverlay: View {
    @ObservedObject var state: EditorState
    let fit: CGRect
    @State private var dragStart: Vec2?
    @GestureState private var dragging = false

    var body: some View {
        if let layer = state.selectedLayer, state.selectedIKLayer == nil, state.ikDraftController == nil,
           state.ikDraftUpper != nil,
           let placement = state.displayPlacement(of: layer.id),
           let tip = LayerPlacement.projected(state.ikRestTip(for: layer), by: placement) {
            let scale = fit.width / CGFloat(max(1, state.project.width))
            let point = CGPoint(x: fit.minX + CGFloat(tip.x) * scale, y: fit.minY + CGFloat(tip.y) * scale)
            ZStack {
                Circle().fill(Theme.warning).frame(width: 14, height: 14)
                Circle().stroke(.black, lineWidth: 2).frame(width: 18, height: 18)
                Image(systemName: "plus").font(.system(size: 24, weight: .light)).foregroundStyle(Theme.warning)
            }
            .frame(width: 44, height: 44).contentShape(Rectangle())
            .position(point)
            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .updating($dragging) { _, active, _ in active = true }
                .onChanged { value in
                    if dragStart == nil { dragStart = tip }
                    guard let start = dragStart else { return }
                    let canvas = start + Vec2(Double(value.translation.width / scale), Double(value.translation.height / scale))
                    guard let local = state.layerLocal(fromComp: canvas), local.x.isFinite, local.y.isFinite else { return }
                    state.ikDraftTip = (layer.id, local)
                }
                .onEnded { _ in dragStart = nil })
            .onChange(of: dragging) { _, active in if !active { dragStart = nil } }
            .onChange(of: layer.id) { _, _ in dragStart = nil }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Limb end joint")
            .accessibilityValue(String(format: "%.1f, %.1f", state.ikRestTip(for: layer).x, state.ikRestTip(for: layer).y))
            .accessibilityHint("Drag onto the wrist or ankle before making IK")
        }
    }
}


/// During bind, show where the selected end artwork will move BEFORE its anchor is snapped
/// to the authored wrist/ankle. This is a noninteractive preview, not a document edit.
struct RigAttachmentPreviewOverlay: View {
    @ObservedObject var state: EditorState
    let fit: CGRect

    var body: some View {
        let t = state.currentTime
        let scale = fit.width / CGFloat(max(1, state.project.width))
        let lower = state.selectedIKLayer ?? state.selectedLayer
        let predictedWrist: Vec2? = lower.flatMap { layer in
            if layer.ik != nil {
                if let tip = layer.ik?.restTip, let matrix = state.displayPlacement(of: layer.id),
                   let projected = LayerPlacement.projected(tip, by: matrix) { return projected }
                return state.reachedIKWrist(owner: layer, in: state.project, at: t)
            }
            guard state.ikDraftUpper != nil,
                  let matrix = state.displayPlacement(of: layer.id) else { return nil }
            return LayerPlacement.projected(state.ikRestTip(for: layer), by: matrix)
        }
        if let handID = state.ikDraftHand,
           let hand = state.project.layers.first(where: { $0.id == handID }),
           let handMatrix = state.displayPlacement(of: handID),
           let wrist = predictedWrist,
           let pivot = LayerPlacement.projected(hand.transform.anchor.value(at: t), by: handMatrix) {
            let offset = wrist - pivot
            let half = Renderer.layerHalfSize(hand, time: t)
            let corners = [Vec2(-half.x, -half.y), Vec2(half.x, -half.y),
                           Vec2(half.x, half.y), Vec2(-half.x, half.y)]
                .compactMap { LayerPlacement.projected($0, by: handMatrix) }
                .map { point in CGPoint(x: fit.minX + CGFloat(point.x + offset.x) * scale,
                                       y: fit.minY + CGFloat(point.y + offset.y) * scale) }
            let a = CGPoint(x: fit.minX + CGFloat(pivot.x) * scale, y: fit.minY + CGFloat(pivot.y) * scale)
            let b = CGPoint(x: fit.minX + CGFloat(wrist.x) * scale, y: fit.minY + CGFloat(wrist.y) * scale)
            ZStack {
                Path { p in p.move(to: a); p.addLine(to: b) }
                    .stroke(Theme.warning, style: StrokeStyle(lineWidth: 2, dash: [5, 4]))
                if corners.count == 4 {
                    Path { p in p.addLines(corners); p.closeSubpath() }
                        .fill(Theme.warning.opacity(0.12))
                        .overlay {
                            Path { p in p.addLines(corners); p.closeSubpath() }
                                .stroke(Theme.warning, style: StrokeStyle(lineWidth: 2, dash: [5, 4]))
                        }
                }
            }
            .allowsHitTesting(false)
            .accessibilityLabel("Preview end artwork snapped to wrist")
        }
    }
}

/// Targets stay on the character while the Rig panel is open. Only targets have hit areas; bones remain visual.
struct RigControllersOverlay: View {
    @ObservedObject var state: EditorState
    let fit: CGRect

    var body: some View {
        let source = state.live.project ?? state.project
        let geometry = state.rigGeometry
        let view = geometry.view
        let time = state.currentTime
        let posed = geometry.posed
        let resolved = geometry.world
        let camera = Renderer.activeCamera(view, time: time)
        let world = Dictionary(resolved.layers.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let ids = Set(source.layers.compactMap { $0.ik?.controllerID })
        let spaces = Dictionary(source.layers.compactMap { layer -> (UUID, UUID)? in
            guard let ik = layer.ik, let space = ik.spaceID else { return nil }
            return (ik.controllerID, space)
        }, uniquingKeysWith: { first, _ in first })
        func placement(_ layer: Layer) -> simd_double3x3 {
            if let id = spaces[layer.id], let art = world[id],
               let matrix = geometry.matrices[layer.id] { return matrix }
            return Renderer.placementMatrix(layer, camera: camera, time: time, renderScale: 1)
        }
        // Resolve the hierarchy once for the overlay, not once for every hand/foot handle.
        return ForEach(source.layers.filter { ids.contains($0.id) }) { controller in
            if let layer = world[controller.id],
               let point = LayerPlacement.projected(layer.transform.anchor.value(at: time),
                   by: placement(layer)) {
                RigControllerHandle(state: state, controllerID: controller.id, name: controller.name,
                                    point: point, fit: fit)
                    .allowsHitTesting(!controller.isLocked)
            }
        }
    }
}

private struct RigControllerHandle: View {
    @ObservedObject var state: EditorState
    let controllerID: UUID
    let name: String
    let point: Vec2
    let fit: CGRect
    @State private var start: Vec2?
    @GestureState private var dragging = false

    var body: some View {
        let scale = fit.width / CGFloat(max(1, state.project.width))
        Group {
            Circle().stroke(Theme.warning, lineWidth: 2)
                .background(Circle().fill(.black.opacity(0.35)))
                .frame(width: 22, height: 22)
                .frame(width: 44, height: 44).contentShape(Rectangle())
                .position(x: fit.minX + CGFloat(point.x) * scale, y: fit.minY + CGFloat(point.y) * scale)
                .onTapGesture {
                    state.select(controllerID)
                }
                .highPriorityGesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                    .updating($dragging) { _, active, _ in active = true }
                    .onChanged { value in
                        if start == nil {
                            start = point
                            if state.selectedLayerID != controllerID { state.select(controllerID) }
                            state.pause()
                            state.beginEdit("Pose IK")
                            state.beginLiveGesture()
                        }
                        guard let start else { return }
                        let target = start + Vec2(Double(value.translation.width / scale), Double(value.translation.height / scale))
                        state.poseIKController(controllerID, atCanvas: target)
                    }
                    .onEnded { _ in finish() })
                .onChange(of: dragging) { _, active in if !active { finish() } }
                .onDisappear { finish() }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Pose \(name)")
                .accessibilityValue(String(format: "%.1f, %.1f", point.x, point.y))
                .accessibilityHint("Drag the target to pose its connected limb")
        }
    }

    private func finish() {
        guard start != nil else { return }
        start = nil
        state.endLiveGesture()
        state.endEdit()
    }
}
