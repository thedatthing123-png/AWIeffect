import SwiftUI
import simd

/// Clip before Core Graphics expands a stroke into dashes or builds a stroke outline.
enum ViewportStroke {
    static func path(_ points: [CGPoint?], in size: CGSize) -> Path {
        let bounds = CGRect(origin: .zero, size: size).insetBy(dx: -4, dy: -4)
        guard bounds.width.isFinite, bounds.height.isFinite, !bounds.isEmpty else { return Path() }
        var result = Path()
        var previous: CGPoint?
        var lastEnd: CGPoint?
        for next in points {
            if let previous, let next, let (start, end) = clipped(previous, next, to: bounds) {
                if lastEnd != start { result.move(to: start) }
                result.addLine(to: end)
                lastEnd = end
            } else {
                lastEnd = nil
            }
            previous = next
        }
        return result
    }

    private static func clipped(_ a: CGPoint, _ b: CGPoint, to bounds: CGRect) -> (CGPoint, CGPoint)? {
        let dx = b.x - a.x, dy = b.y - a.y
        guard a.x.isFinite, a.y.isFinite, dx.isFinite, dy.isFinite else { return nil }
        var low: CGFloat = 0, high: CGFloat = 1
        for (direction, distance) in [(-dx, a.x - bounds.minX), (dx, bounds.maxX - a.x),
                                      (-dy, a.y - bounds.minY), (dy, bounds.maxY - a.y)] {
            if direction == 0 {
                if distance < 0 { return nil }
            } else if direction < 0 {
                low = max(low, distance / direction)
            } else {
                high = min(high, distance / direction)
            }
            if low > high { return nil }
        }
        func point(_ t: CGFloat) -> CGPoint {
            CGPoint(x: min(bounds.maxX, max(bounds.minX, a.x + dx * t)),
                    y: min(bounds.maxY, max(bounds.minY, a.y + dy * t)))
        }
        return (point(low), point(high))
    }
}

/// Projects scene points through the 3D view's camera onto the screen.
struct OrbitProjector {
    let camera: CameraState
    private let view: simd_double4x4
    let fit: CGRect
    let scale: Double

    init(project: Project, orbit: OrbitCamera, time _: Double, fit: CGRect) {
        let camera = OrbitView.camera(project, orbit: orbit)
        self.camera = camera
        view = camera.view
        self.fit = fit
        scale = Double(fit.width) / Double(max(1, project.width))
    }

    func point(_ w: SIMD3<Double>) -> CGPoint? {
        let c = view * SIMD4(w, 1)
        guard c.z > 1 else { return nil }
        return screen(c)
    }

    private func screen(_ c: SIMD4<Double>) -> CGPoint? {
        guard c.z.isFinite else { return nil }
        let x = fit.minX + (camera.zoom * c.x / c.z + camera.center.x) * scale
        let y = fit.minY + (camera.zoom * c.y / c.z + camera.center.y) * scale
        guard x.isFinite, y.isFinite else { return nil }
        return CGPoint(x: x, y: y)
    }

    /// Trim at the near plane before perspective division, then clip to
    /// the viewport before constructing a Core Graphics stroke.
    func segment(_ a: SIMD3<Double>, _ b: SIMD3<Double>, in size: CGSize) -> Path {
        var p = view * SIMD4(a, 1), q = view * SIMD4(b, 1)
        guard p.z.isFinite, q.z.isFinite, p.z > 1 || q.z > 1 else { return Path() }
        if p.z < 1 || q.z < 1 {
            let t = (1 - p.z) / (q.z - p.z)
            var clipped = p + (q - p) * t
            clipped.z = 1
            if p.z < 1 { p = clipped } else { q = clipped }
        }
        return ViewportStroke.path([screen(p), screen(q)], in: size)
    }

    func depth(_ w: SIMD3<Double>) -> Double { (view * SIMD4(w, 1)).z }

    func handleReach(at pivot: SIMD3<Double>) -> Double {
        // Use the camera's image plane for scale. In Side view the scene X
        // axis points straight at the lens and has zero projected length.
        70 * max(1, depth(pivot)) / max(1, camera.zoom * scale)
    }
}

/// What the on-object handles change.
enum GizmoMode: String, CaseIterable, Identifiable {
    case move, rotate, scale
    var id: String { rawValue }
    var symbol: String {
        switch self {
        case .move: return "arrow.up.and.down.and.arrow.left.and.right"
        case .rotate: return "arrow.triangle.2.circlepath"
        case .scale: return "arrow.up.left.and.arrow.down.right"
        }
    }
}

extension EditorState {
    /// A layer's pivot in the scene (its anchor point, after position, rotation and depth).
    static func scenePivot(_ l: Layer, time: Double) -> SIMD3<Double> {
        let a = l.transform.anchor.value(at: time)
        let p = Renderer.layerWorld(l, time: time) * SIMD4(a.x, a.y, 0, 1)
        return SIMD3(p.x, p.y, p.z)
    }

    /// Tap in the 3D view: picks the front-most layer under the finger (or clears the selection).
    func orbitSelect(at point: CGPoint, fit: CGRect) {
        let t = currentTime
        let projector = OrbitProjector(project: project, orbit: orbit, time: t, fit: fit)
        let view = project.layers.contains { $0.parentID != nil } ? Renderer.resolveParenting(project, time: t) : project
        var best: (id: UUID, depth: Double)?
        for l in view.layers where l.isActive(at: t) && Self.isSceneArtwork(l) {
            let hs = Renderer.layerHalfSize(l, time: t), W = Renderer.layerWorld(l, time: t)
            // layerWorld already subtracts the anchor. Local bounds stay
            // centered on the artwork even when its pivot lies outside it.
            let corners = [(-hs.x, -hs.y), (hs.x, -hs.y), (hs.x, hs.y), (-hs.x, hs.y)].map { c -> SIMD3<Double> in
                let q = W * SIMD4(c.0, c.1, 0, 1); return SIMD3(q.x, q.y, q.z)
            }
            let screen = corners.compactMap(projector.point)
            guard screen.count == 4, Self.contains(screen, point) else { continue }
            let d = projector.depth(Self.scenePivot(l, time: t))
            if best == nil || d < best!.depth { best = (l.id, d) }
        }
        selectedLayerID = best?.id
    }

    private static func contains(_ poly: [CGPoint], _ p: CGPoint) -> Bool {
        var inside = false
        var j = poly.count - 1
        for i in poly.indices {
            let a = poly[i], b = poly[j]
            if (a.y > p.y) != (b.y > p.y), p.x < (b.x - a.x) * (p.y - a.y) / (b.y - a.y) + a.x { inside.toggle() }
            j = i
        }
        return inside
    }

    /// Moves the 3D view's pivot onto the selected layer.
    func frameSelectedInOrbit() {
        guard let selected = selectedLayer else { orbit = .home; return }
        let scene = Renderer.resolveParenting(project, time: currentTime)
        let l = scene.layers.first { $0.id == selected.id } ?? selected
        let c = Self.scenePivot(l, time: currentTime)
        guard c.x.isFinite, c.y.isFinite, c.z.isFinite else { return }
        orbit.pan = Vec2(c.x - Double(project.width) / 2, c.y - Double(project.height) / 2)
        orbit.targetZ = c.z
    }

    /// Applies a handle drag to the layer as it was when the drag started. Keyframed properties get a key at the playhead.
    func applyGizmo(_ mode: GizmoMode, axis: Int, amount: Double, from start: Layer) {
        let t = currentTime
        mutateLayer { l in
            switch mode {
            case .move:
                if axis == 2 {
                    l.transform.positionZ.set(start.transform.positionZ.value(at: t) + amount, at: t)
                } else {
                    var p = start.transform.position.value(at: t)
                    if axis == 0 { p.x += amount } else { p.y += amount }
                    l.transform.position.set(p, at: t)
                }
            case .rotate:
                switch axis {
                case 0: l.transform.rotationX.set(start.transform.rotationX.value(at: t) + amount, at: t)
                case 1: l.transform.rotationY.set(start.transform.rotationY.value(at: t) + amount, at: t)
                default: l.transform.rotation.set(start.transform.rotation.value(at: t) + amount, at: t)
                }
            case .scale:
                let s = start.transform.scale.value(at: t), k = max(0.01, 1 + amount)
                l.transform.scale.set(Vec2(s.x * k, s.y * k), at: t)
            }
            // Moving something in depth only shows if the layer lives in 3D.
            if mode != .scale, axis == 2 || mode == .rotate { l.is3D = true }
        }
    }
}

/// Move / rotate / scale handles on the selected layer in the 3D view, like Blender's gizmo.
struct OrbitGizmo: View {
    @ObservedObject var state: EditorState
    let project: Project
    let time: Double
    let fit: CGRect
    @Binding var mode: GizmoMode
    @State private var start: Layer?
    @State private var dragAxis: Int?

    private let colors: [Color] = [Color(red: 1, green: 0.32, blue: 0.36), Color(red: 0.42, green: 0.9, blue: 0.4), Color(red: 0.35, green: 0.6, blue: 1)]

    var body: some View {
        if let l = project.layers.first(where: { $0.id == state.selectedLayerID }), !l.isAudioOnly {
            let projector = OrbitProjector(project: project, orbit: state.orbit, time: time, fit: fit)
            let pivot = EditorState.scenePivot(l, time: time)
            if let origin = projector.point(pivot) {
                // Handles stay the same size on screen at any distance.
                let reach = projector.handleReach(at: pivot)
                GeometryReader { geometry in
                    let bounds = CGRect(origin: .zero, size: geometry.size).insetBy(dx: -24, dy: -24)
                    motionPath(l, projector)
                    ForEach(0..<3, id: \.self) { axis in
                        let dir = axisVector(axis)
                        if let tip = projector.point(pivot + dir * reach) {
                            ViewportStroke.path([origin, tip], in: geometry.size)
                                .stroke(colors[axis], lineWidth: 3).allowsHitTesting(false)
                            if bounds.contains(tip) {
                                handle(axis: axis, at: tip, origin: origin, layer: l)
                            }
                        }
                    }
                    if bounds.contains(origin) {
                        Circle().fill(.white).frame(width: 12, height: 12).position(origin).allowsHitTesting(false)
                    }
                }
            }
        }
    }

    /// Where the layer travels over its clip, through depth too, with a dot at each position keyframe.
    @ViewBuilder private func motionPath(_ l: Layer, _ projector: OrbitProjector) -> some View {
        let t = l.transform
        if t.position.isAnimated || t.positionZ.isAnimated {
            let span = max(1e-3, l.outPoint - l.inPoint)
            let points = (0...120).map { k -> CGPoint? in
                projector.point(EditorState.scenePivot(l, time: l.inPoint + span * Double(k) / 120))
            }
            let keys = Set(t.position.keyframeTimes + t.positionZ.keyframeTimes).compactMap { k in
                projector.point(EditorState.scenePivot(l, time: k))
            }
            Canvas { context, size in
                context.stroke(ViewportStroke.path(points, in: size), with: .color(Theme.accentGlow.opacity(0.8)),
                               style: StrokeStyle(lineWidth: 2, dash: [5, 4]))
                // Baked animation may contain thousands of keys. Keep the
                // markers in one drawing pass and discard offscreen points.
                let bounds = CGRect(origin: .zero, size: size).insetBy(dx: -7, dy: -7)
                var markers = Path()
                for p in keys where bounds.contains(p) {
                    markers.move(to: CGPoint(x: p.x, y: p.y - 6))
                    markers.addLine(to: CGPoint(x: p.x + 6, y: p.y))
                    markers.addLine(to: CGPoint(x: p.x, y: p.y + 6))
                    markers.addLine(to: CGPoint(x: p.x - 6, y: p.y))
                    markers.closeSubpath()
                }
                context.fill(markers, with: .color(Theme.keyframe))
            }
            .allowsHitTesting(false)
        }
    }

    private func axisVector(_ axis: Int) -> SIMD3<Double> {
        // Scene axes: x right, y down, z away. The Y handle points up, the way people expect "up".
        [SIMD3(1.0, 0, 0), SIMD3(0.0, -1, 0), SIMD3(0.0, 0, 1)][axis]
    }

    @ViewBuilder private func handle(axis: Int, at tip: CGPoint, origin: CGPoint, layer: Layer) -> some View {
        ZStack {
            Circle().fill(colors[axis]).frame(width: 22, height: 22)
            Image(systemName: mode.symbol).font(.system(size: 10, weight: .bold)).foregroundStyle(.white)
        }
        .frame(width: 44, height: 44).contentShape(Circle())
        .position(tip)
        .accessibilityLabel("\(["X", "Y", "Z"][axis]) \(mode.rawValue) handle")
        .highPriorityGesture(DragGesture(minimumDistance: 1)
            .onChanged { v in
                if start == nil {
                    start = layer
                    dragAxis = axis
                    state.orbitHandleDrag = true
                    state.pause()
                    state.beginEdit("\(mode.rawValue.capitalized) in 3D")
                }
                guard let s = start, axis == dragAxis else { return }
                let screenAxis = CGVector(dx: tip.x - origin.x, dy: tip.y - origin.y)
                let length = max(1, hypot(screenAxis.dx, screenAxis.dy))
                // How far the finger travelled along the handle's direction on screen.
                let along = Double((v.translation.width * screenAxis.dx + v.translation.height * screenAxis.dy) / length)
                switch mode {
                case .move:
                    let projector = OrbitProjector(project: project, orbit: state.orbit, time: time, fit: fit)
                    let pivot = EditorState.scenePivot(s, time: time)
                    let reach = projector.handleReach(at: pivot)
                    let sign = axis == 1 ? -1.0 : 1.0
                    state.applyGizmo(.move, axis: axis, amount: sign * along / Double(length) * reach, from: s)
                case .rotate:
                    // Sideways drag across the handle turns around that axis.
                    let across = Double((v.translation.width * -screenAxis.dy + v.translation.height * screenAxis.dx) / length)
                    state.applyGizmo(.rotate, axis: axis, amount: across * 0.6, from: s)
                case .scale:
                    state.applyGizmo(.scale, axis: axis, amount: along / 150, from: s)
                }
            }
            .onEnded { _ in finishDrag(axis) })
        .onDisappear { finishDrag(axis) }
    }

    private func finishDrag(_ axis: Int) {
        guard start != nil, dragAxis == axis else { return }
        start = nil
        dragAxis = nil
        state.orbitHandleDrag = false
        state.endEdit()
    }
}

/// View presets and handle mode for the 3D view.
struct OrbitToolbar: View {
    @ObservedObject var state: EditorState
    @Binding var mode: GizmoMode

    var body: some View {
        HStack(spacing: 6) {
            ForEach(GizmoMode.allCases) { m in
                Button { mode = m } label: {
                    Image(systemName: m.symbol).font(.system(size: 13, weight: .bold)).frame(width: 34, height: 30)
                        .background(RoundedRectangle(cornerRadius: 8).fill(mode == m ? Theme.accent : Theme.raised))
                        .foregroundStyle(mode == m ? Color.white : Theme.text)
                }
                .accessibilityLabel(m.rawValue.capitalized)
            }
            Spacer(minLength: 0)
            Menu {
                Button("Front") { withAnimation { state.orbit.yaw = 0; state.orbit.pitch = 0 } }
                Button("Side") { withAnimation { state.orbit.yaw = -90; state.orbit.pitch = 0 } }
                Button("Top") { withAnimation { state.orbit.yaw = 0; state.orbit.pitch = -89 } }
                Button("Three-Quarter") { withAnimation { state.orbit.yaw = -35; state.orbit.pitch = -22 } }
                Divider()
                Button("Frame Selected") { withAnimation { state.frameSelectedInOrbit() } }
                Button("Reset View") { withAnimation { state.orbit = .home } }
            } label: {
                Label("View", systemImage: "eye").font(.system(size: 12, weight: .bold)).padding(.horizontal, 10).frame(height: 30)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Theme.raised)).foregroundStyle(Theme.text)
            }
            .accessibilityLabel("3D View Presets")
        }
        .padding(8)
    }
}
