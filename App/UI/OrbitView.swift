import SwiftUI
import simd

/// Editor viewport mode: the normal comp view, or a free 3D orbit view of the whole scene (like Blender's viewport).
enum ViewMode: String {
    case comp, orbit

    func overlayRect(base: CGRect, zoom: CGFloat, pan: CGSize) -> CGRect {
        guard self == .comp else { return base }
        return CGRect(x: base.midX - base.width * zoom / 2 + pan.width,
                      y: base.midY - base.height * zoom / 2 + pan.height,
                      width: base.width * zoom, height: base.height * zoom)
    }
}

extension EditorState {
    /// An active shot camera takes precedence over the stored free-view mode.
    /// Explicitly choosing Orbit must work even while looking through that camera.
    func chooseViewport(_ mode: ViewMode) {
        if mode == .orbit { cameraView = false }
        viewMode = mode
    }
}

/// Orbit "editor camera" around the comp center. `distance` is in multiples of the comp's default camera distance.
struct OrbitCamera: Equatable {
    var yaw = -35.0
    var pitch = -22.0
    var distance = 1.6
    var pan = Vec2.zero
    var targetZ = 0.0

    static let home = OrbitCamera()

    /// Move the pivot along the camera's right and down axes. In Side and
    /// Top views those axes run through depth, outside the composition plane.
    mutating func pan(from start: OrbitCamera, translation: CGPoint, width: Int, fit: CGRect) {
        guard fit.width > 0, fit.width.isFinite, translation.x.isFinite, translation.y.isFinite else { return }
        let units = distance * Double(width) / Double(fit.width)
        let rotation = CameraState.rotation(x: pitch, y: yaw, z: 0)
        let offset = rotation * SIMD4(Double(translation.x) * units, Double(translation.y) * units, 0, 0)
        pan = start.pan - Vec2(offset.x, offset.y)
        targetZ = start.targetZ - offset.z
    }
}

/// Re-reads a value on every playback tick without invalidating the rest of the editor.
struct ClockReader<Content: View>: View {
    @ObservedObject var clock: PlayClock
    @ViewBuilder let content: (Double) -> Content
    var body: some View { content(clock.time) }
}

/// Re-renders only its content while a canvas gesture is live.
struct LiveReader<Content: View>: View {
    @ObservedObject var live: LiveCanvas
    @ViewBuilder let content: (Project?) -> Content
    var body: some View { content(live.project) }
}

enum OrbitView {
    // View-only layers must retain identity across playback ticks; fresh UUIDs invalidate the RAM cache.
    private static func syntheticID(_ project: UUID, salt: UInt8) -> UUID {
        var bytes = project.uuid
        bytes.0 ^= 0xA7; bytes.15 ^= salt
        return UUID(uuid: bytes)
    }
    /// Camera world position + rotation for the orbit.
    static func eye(_ p: Project, orbit o: OrbitCamera) -> (pos: SIMD3<Double>, rx: Double, ry: Double) {
        let d = CameraState.defaultZoom(p) * o.distance
        let target = SIMD3(Double(p.width) / 2 + o.pan.x, Double(p.height) / 2 + o.pan.y, o.targetZ)
        let R = CameraState.rotation(x: o.pitch, y: o.yaw, z: 0)
        let back = R * SIMD4(0, 0, -d, 0)
        return (target + SIMD3(back.x, back.y, back.z), o.pitch, o.yaw)
    }

    /// Overlay projection needs only the editor camera. Building a render
    /// scene here would copy every layer for the grid and again for the gizmo.
    static func camera(_ project: Project, orbit: OrbitCamera) -> CameraState {
        let e = eye(project, orbit: orbit)
        let world = CameraState.translation(e.pos) * CameraState.rotation(x: e.rx, y: e.ry, z: 0)
        return CameraState(world: world, zoom: CameraState.defaultZoom(project),
                           center: SIMD2(Double(project.width) / 2, Double(project.height) / 2), options: nil)
    }

    /// The comp as seen from the orbit camera: every visual layer becomes a plane in space; the comp's own cameras
    /// stay out of the way (they're drawn as gizmos by `OrbitGrid`).
    static func scene(_ p: Project, orbit o: OrbitCamera, time: Double) -> Project {
        var s = p
        for i in s.layers.indices {
            switch s.layers[i].content {
            case .audio: break
            // Keep the shot camera in the transform hierarchy. Removing it
            // disconnects camera-parented artwork when switching to Orbit.
            case .camera, .adjustment: s.layers[i].isVisible = false
            default: s.layers[i].is3D = true
            }
        }
        // The comp's background becomes a card in space instead of a flat screen fill.
        if s.background.a > 0 {
            var bg = s.makeLayer(name: "Background", content: .solid, size: Vec2(Double(p.width), Double(p.height)))
            bg.id = syntheticID(p.id, salt: 1)
            bg.fill = Animated(s.background)
            bg.is3D = true
            bg.transform.positionZ = Animated(1)
            bg.inPoint = 0; bg.outPoint = max(p.duration, 1) + 1
            s.layers.append(bg)
        }
        s.background = RGBA(0, 0, 0, 0)
        let e = eye(p, orbit: o)
        var cam = s.makeLayer(name: "Orbit View", content: .camera, size: Vec2(1, 1))
        cam.id = syntheticID(p.id, salt: 2)
        cam.inPoint = 0; cam.outPoint = max(p.duration, 1) + 1
        cam.transform.position = Animated(Vec2(e.pos.x, e.pos.y))
        cam.transform.positionZ = Animated(e.pos.z)
        cam.transform.rotationX = Animated(e.rx)
        cam.transform.rotationY = Animated(e.ry)
        let z = CameraState.defaultZoom(p)
        cam.camera = CameraOptions(zoom: Animated(z), focusDistance: Animated(z))
        s.layers.insert(cam, at: 0)
        return s
    }
}

/// Corner rays of the active shot. Both the free-view frame and the orbit
/// wireframe use this lens, including its parent pose at the current playhead.
struct ShotFrustum {
    let eye: SIMD3<Double>
    let directions: [SIMD3<Double>]
    private let near: Double

    init?(project: Project, time: Double) {
        guard let shot = project.layers.first(where: { $0.content == .camera && $0.isActive(at: time) }) else { return nil }
        let tr = shot.transform
        let needsPose = shot.parentID != nil || tr.positionFollow != nil || tr.autoOrient
        let posed = needsPose ? Renderer.resolveParenting(project, time: time) : project
        let camera = Renderer.activeCamera(posed, time: time)
        guard camera.zoom.isFinite, camera.zoom > 0.0001 else { return nil }
        let half = camera.center / camera.zoom
        let corners = [SIMD2(-half.x, -half.y), SIMD2(half.x, -half.y),
                       SIMD2(half.x, half.y), SIMD2(-half.x, half.y)]
        let origin = camera.world.columns.3
        if camera.options?.affects2D == true {
            // Invert the scale/roll used for flat layers, then account for
            // the camera-to-plane distance when intersecting the rays below.
            guard abs(camera.view2D.determinant) > 1e-10 else { return nil }
            let inverse = camera.view2D.inverse
            let center = inverse * SIMD3(camera.center.x, camera.center.y, 1)
            eye = SIMD3(center.x, center.y, origin.z)
            directions = corners.map { corner in
                let axis = inverse * SIMD3(corner.x, corner.y, 0)
                return SIMD3(axis.x, axis.y, 1)
            }
            near = max(1, camera.zoom * 0.01)
        } else {
            eye = SIMD3(origin.x, origin.y, origin.z)
            directions = corners.map { corner in
                let axis = camera.world * SIMD4(corner.x, corner.y, 1, 0)
                return SIMD3(axis.x, axis.y, axis.z)
            }
            near = 0.001
        }
        guard simd_length_squared(eye).isFinite,
              directions.allSatisfy({ simd_length_squared($0).isFinite }) else { return nil }
    }

    /// Only a complete forward intersection forms a finite frame on the artwork plane.
    var artworkFrame: [Vec2]? {
        var points: [Vec2] = []
        for ray in directions {
            guard abs(ray.z) > 1e-9 else { return nil }
            let distance = -eye.z / ray.z
            guard distance.isFinite, distance > near else { return nil }
            let p = eye + ray * distance
            guard p.x.isFinite, p.y.isFinite else { return nil }
            points.append(Vec2(p.x, p.y))
        }
        return points
    }
}

/// Floor grid, comp frame and the real camera, projected through the orbit camera.
struct OrbitGrid: View {
    let project: Project
    let orbit: OrbitCamera
    let time: Double
    let fit: CGRect

    var body: some View {
        Canvas { ctx, size in
            let projector = OrbitProjector(project: project, orbit: orbit, time: time, fit: fit)
            func line(_ a: SIMD3<Double>, _ b: SIMD3<Double>, _ color: Color, _ w: CGFloat) {
                ctx.stroke(projector.segment(a, b, in: size), with: .color(color), lineWidth: w)
            }
            let W = Double(project.width), H = Double(project.height)
            let step = max(W, H) / 8
            let floorY = H
            for k in -8...16 {
                let x = Double(k) * step
                line(SIMD3(x, floorY, -max(W, H)), SIMD3(x, floorY, 2 * max(W, H)), .white.opacity(k == 4 ? 0.35 : 0.12), 1)
                let z = Double(k) * step - max(W, H) * 0.5
                line(SIMD3(-W, floorY, z), SIMD3(2 * W, floorY, z), .white.opacity(0.12), 1)
            }
            // Comp frame at z = 0.
            let c = [SIMD3(0, 0, 0.0), SIMD3(W, 0, 0), SIMD3(W, H, 0), SIMD3(0, H, 0)]
            for i in 0..<4 { line(c[i], c[(i + 1) % 4], Theme.accentGlow, 1.5) }
            guard let shot = ShotFrustum(project: project, time: time) else { return }
            let length = CameraState.defaultZoom(project) * 0.12
            let rim = shot.directions.map { shot.eye + $0 * length }
            for i in rim.indices {
                line(shot.eye, rim[i], Theme.warning, 1.5)
                line(rim[i], rim[(i + 1) % rim.count], Theme.warning, 1)
            }
            if let p = projector.point(shot.eye), CGRect(origin: .zero, size: size).insetBy(dx: -5, dy: -5).contains(p) {
                ctx.fill(Path(ellipseIn: CGRect(x: p.x - 5, y: p.y - 5, width: 10, height: 10)), with: .color(Theme.warning))
            }
        }
    }
}

/// 2D / 3D switch for the viewport top bar.
struct ViewModeSwitch: View {
    @ObservedObject var state: EditorState
    var body: some View {
        HStack(spacing: 0) {
            ForEach([ViewMode.comp, .orbit], id: \.self) { m in
                Button {
                    withAnimation(.easeOut(duration: 0.2)) { state.chooseViewport(m) }
                    if m == .orbit { UISelectionFeedbackGenerator().selectionChanged() }
                } label: {
                    Text(m == .comp ? "2D" : "3D").font(.system(size: 12, weight: .bold))
                        .frame(width: 34, height: 26)
                        .background(Capsule().fill(state.canvasMode == m ? Theme.accent : .clear))
                        .foregroundStyle(state.canvasMode == m ? Color.white : Theme.textDim)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(m == .comp ? "2D view" : "3D view")
                .accessibilityAddTraits(state.canvasMode == m ? .isSelected : [])
            }
            if state.canvasMode == .orbit {
                Button { withAnimation { state.orbit = .home } } label: {
                    Image(systemName: "scope").font(.system(size: 12, weight: .bold)).frame(width: 28, height: 26)
                }
                .buttonStyle(.plain).foregroundStyle(Theme.text)
                .accessibilityLabel("Reset 3D view")
            }
        }
        .padding(2)
        .background(Capsule().fill(Theme.raised))
    }
}
