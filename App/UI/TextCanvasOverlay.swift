import SwiftUI
import simd

/// Where the letters of a text layer are on screen right now (animated offsets included).
@MainActor struct TextCanvasGeometry {
    struct Glyph {
        let charIndex: Int
        let id: UInt32
        let quad: [CGPoint]
        let center: CGPoint
        /// Caret line at the letter's left / right edge (top, bottom).
        let left: (CGPoint, CGPoint)
        let right: (CGPoint, CGPoint)
    }

    let M: simd_double3x3
    let fit: CGRect
    let glyphs: [Glyph]
    let ids: [UInt32]
    let charCount: Int
    let hitShape: Path

    init(layer: Layer, project: Project, text: TextData, time: Double, fit: CGRect) {
        self.fit = fit
        let s = Double(fit.width) / Double(max(1, project.width))
        let camera = Renderer.activeCamera(project, time: time)
        let M = Renderer.placementMatrix(layer, camera: camera, time: time, renderScale: s)
        self.M = M
        let lay = TextEngine.shared.layout(text, time: time)
        let beats = project.markers + (project.detectedBeatTimes ?? [])
        let states = TextEngine.glyphStates(text, layout: lay, time: time, beats: beats)
        let ids = layer.text?.resolvedCharIDs ?? text.resolvedCharIDs
        self.ids = ids
        charCount = Array(text.string).count
        func screen(_ v: Vec2) -> CGPoint {
            let q = M * SIMD3(v.x, v.y, 1)
            let z = max(q.z, 1e-6)
            return CGPoint(x: fit.minX + CGFloat(q.x / z), y: fit.minY + CGFloat(q.y / z))
        }
        // Screen points per layer px (for a finger-sized pad around each letter).
        let p0 = screen(.zero), p1 = screen(Vec2(1, 0))
        let ppl = max(0.01, Double(hypot(p1.x - p0.x, p1.y - p0.y)))
        let pad = 10 / ppl
        let em = max(4, text.fontSize)
        var out: [Glyph] = []
        var shape = Path()
        // Use the same guide and animation inputs as the renderer.
        let track = PathTrack.forText(text, layer: layer, time: time)
        let cameraMatrix = text.text3D.map { _ in camera.view * Renderer.layerWorld(layer, time: time) }
        let extrusion = text.text3D?.extrusion.value(at: time) ?? 0
        let frontDepth = text.text3D?.planar != true && extrusion.isFinite ? min(200_000, max(0.01, extrusion)) / 2 : 0
        for (gi, g) in lay.glyphs.enumerated() {
            let st = gi < states.count ? states[gi] : Renderer.GlyphState()
            let off = st.offset.x.isFinite && st.offset.y.isFinite ? st.offset : .zero
            let c = g.center + off
            let hx = max(g.halfSize.x, em * 0.14), hy = max(g.halfSize.y, em * 0.32)
            let id = g.charIndex < ids.count ? ids[g.charIndex] : g.charID
            if let cameraMatrix {
                let pose = track?.pose(for: g, state: st, bounds: lay.bounds)
                let glyphToCamera = cameraMatrix * Renderer.letterMatrix(g, st, pathPose: pose)
                func onFront(_ x: Double, _ y: Double) -> CGPoint? {
                    let p = glyphToCamera * SIMD4(g.center.x - g.origin.x + x, g.center.y - g.origin.y + y, -frontDepth, 1)
                    guard p.x.isFinite, p.y.isFinite, p.z.isFinite, p.z > 0.01 else { return nil }
                    let sx = (camera.center.x + abs(camera.zoom) * p.x / p.z) * s
                    let sy = (camera.center.y + abs(camera.zoom) * p.y / p.z) * s
                    guard sx.isFinite, sy.isFinite else { return nil }
                    return CGPoint(x: fit.minX + CGFloat(sx), y: fit.minY + CGFloat(sy))
                }
                let quad = [onFront(-hx, -hy), onFront(hx, -hy), onFront(hx, hy), onFront(-hx, hy)].compactMap { $0 }
                guard quad.count == 4, let center = onFront(0, 0) else { continue }
                let padded = quad.map { point in
                    let dx = point.x - center.x, dy = point.y - center.y
                    let length = max(1, hypot(dx, dy))
                    return CGPoint(x: point.x + dx / length * 10, y: point.y + dy / length * 10)
                }
                shape.addLines(padded); shape.closeSubpath()
                out.append(Glyph(charIndex: g.charIndex, id: id, quad: quad, center: center,
                                 left: (quad[0], quad[3]), right: (quad[1], quad[2])))
            } else if let H = TextEngine.placement(g, st, layout: lay, track: track, halfSize: Vec2(g.halfSize.x, g.halfSize.y)) {
                let sx = hx / max(g.halfSize.x, 1e-6), sy = hy / max(g.halfSize.y, 1e-6)
                func local(_ x: Double, _ y: Double) -> Vec2 {
                    let q = H * SIMD3(x * g.halfSize.x * sx, y * g.halfSize.y * sy, 1)
                    let z = abs(q.z) > 1e-9 ? q.z : 1e-9
                    return Vec2(q.x / z, q.y / z)
                }
                let corners = [local(-1, -1), local(1, -1), local(1, 1), local(-1, 1)]
                let quad = corners.map(screen)
                // Pad outward from the letter's center in screen space (finger-sized hit area).
                let cs = screen(local(0, 0))
                let padPts: [CGPoint] = quad.map { q in
                    let dx = q.x - cs.x, dy = q.y - cs.y, l = max(1, hypot(dx, dy))
                    return CGPoint(x: q.x + dx / l * 10, y: q.y + dy / l * 10)
                }
                shape.addLines(padPts); shape.closeSubpath()
                out.append(Glyph(charIndex: g.charIndex, id: id, quad: quad, center: cs,
                                 left: (quad[0], quad[3]), right: (quad[1], quad[2])))
            } else {
                let quad = [Vec2(c.x - hx, c.y - hy), Vec2(c.x + hx, c.y - hy), Vec2(c.x + hx, c.y + hy), Vec2(c.x - hx, c.y + hy)].map(screen)
                let padded = [Vec2(c.x - hx - pad, c.y - hy - pad), Vec2(c.x + hx + pad, c.y - hy - pad),
                              Vec2(c.x + hx + pad, c.y + hy + pad), Vec2(c.x - hx - pad, c.y + hy + pad)].map(screen)
                shape.addLines(padded); shape.closeSubpath()
                let baseY = g.origin.y + off.y
                let leftX = (g.isSpace ? c.x - hx : g.origin.x + off.x), rightX = c.x + hx
                out.append(Glyph(charIndex: g.charIndex, id: id, quad: quad, center: screen(c),
                                 left: (screen(Vec2(leftX, baseY - em * 0.8)), screen(Vec2(leftX, baseY + em * 0.2))),
                                 right: (screen(Vec2(rightX, baseY - em * 0.8)), screen(Vec2(rightX, baseY + em * 0.2)))))
            }
        }
        glyphs = out
        hitShape = shape
    }

    /// Layer-local px under a screen point (on the layer plane).
    func toLocal(_ p: CGPoint) -> Vec2 {
        let h = M.inverse * SIMD3(Double(p.x - fit.minX), Double(p.y - fit.minY), 1)
        let z = abs(h.z) > 1e-9 ? h.z : 1e-9
        return Vec2(h.x / z, h.y / z)
    }

    /// Resolve a screen drag on the layer plane, including parent scale and camera
    /// perspective. Negative spacing reverses the visible train, not its authored sign.
    func repeatAngle(from origin: CGPoint, to point: CGPoint, spacing: Double) -> Double? {
        guard abs(M.determinant) > 1e-12, hypot(point.x - origin.x, point.y - origin.y) >= 6 else { return nil }
        let a = M.inverse * SIMD3(Double(origin.x - fit.minX), Double(origin.y - fit.minY), 1)
        let b = M.inverse * SIMD3(Double(point.x - fit.minX), Double(point.y - fit.minY), 1)
        guard a.z > 1e-9, b.z > 1e-9 else { return nil }
        let sign = spacing < 0 ? -1.0 : 1.0
        let x = (b.x / b.z - a.x / a.z) * sign
        let y = (b.y / b.z - a.y / a.z) * sign
        guard x.isFinite, y.isFinite, hypot(x, y) > 1e-8 else { return nil }
        return atan2(y, x) * 180 / .pi
    }

    func repeatGrip(from origin: CGPoint, direction: Double, spacing: Double) -> (handle: CGPoint, tip: CGPoint)? {
        guard abs(M.determinant) > 1e-12, direction.isFinite, fit.width >= 44, fit.height >= 44 else { return nil }
        let start = toLocal(origin), radians = direction * .pi / 180
        let sign = spacing < 0 ? -1.0 : 1.0
        let h = M * SIMD3(start.x + sign * cos(radians), start.y + sign * sin(radians), 1)
        guard h.z > 1e-9 else { return nil }
        let dx = CGFloat(h.x / h.z) + fit.minX - origin.x, dy = CGFloat(h.y / h.z) + fit.minY - origin.y
        let length = hypot(dx, dy)
        guard length.isFinite, length > 1e-8 else { return nil }
        // Keep a comfortable radius even when spacing or spread is zero.
        let bounds = fit.insetBy(dx: 22, dy: 22)
        let x = min(bounds.maxX, max(bounds.minX, origin.x + 64 * dx / length))
        let y = min(bounds.maxY, max(bounds.minY, origin.y + 64 * dy / length))
        let tip = CGPoint(x: origin.x + 64 * dx / length, y: origin.y + 64 * dy / length)
        return (CGPoint(x: x, y: y), tip)
    }

    /// The letter nearest to a screen point.
    func nearest(_ p: CGPoint) -> Glyph? {
        glyphs.min { a, b in hypot(a.center.x - p.x, a.center.y - p.y) < hypot(b.center.x - p.x, b.center.y - p.y) }
    }

    /// Caret index for a tap: before the nearest letter, or after it when the tap is on its right half.
    func caretIndex(_ p: CGPoint) -> Int {
        guard let g = nearest(p) else { return charCount }
        let mid = CGPoint(x: (g.left.0.x + g.right.0.x) / 2, y: (g.left.0.y + g.right.0.y) / 2)
        let dir = CGPoint(x: g.right.0.x - g.left.0.x, y: g.right.0.y - g.left.0.y)
        let after = (p.x - mid.x) * dir.x + (p.y - mid.y) * dir.y > 0
        return min(charCount, g.charIndex + (after ? 1 : 0))
    }

    func caretLine(_ i: Int) -> (CGPoint, CGPoint)? {
        if let g = glyphs.first(where: { $0.charIndex == i }) { return g.left }
        if let g = glyphs.last(where: { $0.charIndex < i }) { return g.right }
        return nil
    }

    func draw(_ ctx: GraphicsContext, selected: Set<UInt32>, caret: Range<Int>?) {
        for g in glyphs where selected.contains(g.id) {
            var p = Path(); p.addLines(g.quad); p.closeSubpath()
            ctx.fill(p, with: .color(Theme.accent.opacity(0.32)))
            ctx.stroke(p, with: .color(Theme.accentGlow), lineWidth: 1.5)
        }
        guard let caret else { return }
        if caret.isEmpty {
            if let l = caretLine(caret.lowerBound) {
                var p = Path(); p.move(to: l.0); p.addLine(to: l.1)
                ctx.stroke(p, with: .color(Theme.accentGlow), style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
            }
        } else {
            for g in glyphs where caret.contains(g.charIndex) {
                var p = Path(); p.addLines(g.quad); p.closeSubpath()
                ctx.fill(p, with: .color(Theme.accentGlow.opacity(0.28)))
            }
        }
    }
}

/// On-canvas letter editing while Text Studio is open: tap a letter to type there (real caret), drag across letters
/// to select them, drag selected letters to move them (writes their animator, keyframes when animated).
/// Pinch sizing is handled by the canvas pinch (TextStudioSession.pinch). Touches outside the letters fall through
/// to the canvas (moving the layer as usual).
struct TextCanvasOverlay: View {
    @ObservedObject var state: EditorState
    @ObservedObject private var session = TextStudioSession.shared
    let fit: CGRect
    @State private var mode: Mode?
    @GestureState private var draggingLetters = false

    enum Mode {
        case select(anchor: Int)
        case move(base: Vec2, startLocal: Vec2, ids: [UInt32], anchor: Bool)
    }

    var body: some View {
        let p = state.canvasProject
        let t = state.currentTime
        if let id = state.selectedLayerID,
           let layer = Renderer.resolveParenting(p, time: t).layers.first(where: { $0.id == id }), layer.isActive(at: t),
           layer.text?.counter == nil,
           let text = Renderer.renderTextData(layer, time: t) {
            let geo = TextCanvasGeometry(layer: layer, project: p, text: text, time: t, fit: fit)
            let selected = Set(session.selectedIDs)
            let caret = state.textTyping ? session.caret : nil
            ZStack {
                Canvas { ctx, _ in geo.draw(ctx, selected: selected, caret: caret) }
                    .allowsHitTesting(false)
                Color.clear
                    .contentShape(geo.hitShape)
                    .gesture(drag(geo, layerText: layer.text ?? text, time: t))
                    .simultaneousGesture(SpatialTapGesture().onEnded { v in tap(geo, at: v.location) })
                    .accessibilityLabel("Text Letters")
                if !state.textTyping, !state.isPlaying, !layer.isLocked, session.repeatDirectionLayer == id,
                   let train = text.letterRepeat, train.enabled {
                    RepeatDirectionHandle(state: state, geometry: geo, train: train, time: t)
                        .id(id)
                } else if !state.textTyping, !session.selectedIDs.isEmpty {
                    LetterRotationHandle(state: state, geometry: geo, ids: session.selectedIDs)
                }
            }
            .onAppear { session.follow(id) }
            .onChange(of: id) { _, newID in finishDrag(); session.follow(newID) }
            .onChange(of: draggingLetters) { _, active in if !active { finishDrag() } }
            .onDisappear { finishDrag() }
        }
    }

    private func tap(_ geo: TextCanvasGeometry, at point: CGPoint) {
        let i = geo.caretIndex(point)
        session.selectedIDs = []
        session.caret = i..<i
        if !state.textTyping { state.beginTyping() }
    }

    private func drag(_ geo: TextCanvasGeometry, layerText: TextData, time: Double) -> some Gesture {
        DragGesture(minimumDistance: 8)
            .updating($draggingLetters) { _, active, _ in active = true }
            .onChanged { v in
                if mode == nil {
                    guard let g = geo.nearest(v.startLocation) else { return }
                    if session.selectedIDs.contains(g.id) {
                        let ids = session.selectedIDs
                        let anchor = session.dragMovesAnchor
                        let base = anchor ? TextStudioLogic.selectionAnchor(layerText, ids: ids, at: time)
                                          : TextStudioLogic.selectionOffset(layerText, ids: ids, at: time)
                        mode = .move(base: base, startLocal: geo.toLocal(v.startLocation), ids: ids, anchor: anchor)
                        state.beginPanelGesture(anchor ? "Move Letter Anchor" : "Move Letters")
                    } else {
                        mode = .select(anchor: g.charIndex)
                    }
                }
                switch mode {
                case .select(let a)?:
                    guard let g = geo.nearest(v.location) else { return }
                    let lo = min(a, g.charIndex), hi = max(a, g.charIndex) + 1
                    let ids = Array(geo.ids[max(0, min(lo, geo.ids.count))..<max(0, min(hi, geo.ids.count))])
                    if ids != session.selectedIDs { session.selectedIDs = ids }
                    if state.textTyping { session.caret = lo..<hi }
                case .move(let base, let start, let ids, let anchor)?:
                    let d = geo.toLocal(v.location) - start
                    guard d.x.isFinite, d.y.isFinite else { return }
                    let value = base + d
                    let tt = state.currentTime
                    state.editTextContinuous { td in
                        if anchor { TextStudioLogic.setSelectionAnchor(&td, ids: ids, to: value, at: tt) }
                        else { TextStudioLogic.setSelectionOffset(&td, ids: ids, to: value, at: tt) }
                    }
                case nil:
                    break
                }
            }
            .onEnded { _ in finishDrag() }
    }

    private func finishDrag() {
        if case .move? = mode { state.endPanelGesture() }
        mode = nil
    }
}


/// Screen-sized grip over the actual targeted glyphs, independent of copy count.
private struct RepeatDirectionHandle: View {
    @ObservedObject var state: EditorState
    let geometry: TextCanvasGeometry
    let train: LetterRepeat
    let time: Double
    @State private var start: CGPoint?
    @GestureState private var dragging = false

    var body: some View {
        let targets = Set(train.targets)
        let centers = geometry.glyphs.filter { targets.isEmpty || targets.contains($0.id) }.map(\.center)
        let spacing = train.spacing.value(at: time)
        let direction = train.direction.value(at: time)
        if let x0 = centers.map(\.x).min(), let x1 = centers.map(\.x).max(),
           let y0 = centers.map(\.y).min(), let y1 = centers.map(\.y).max() {
            let center = CGPoint(x: (x0 + x1) / 2, y: (y0 + y1) / 2)
            if let grip = geometry.repeatGrip(from: center, direction: direction, spacing: spacing) {
                Path { path in path.move(to: center); path.addLine(to: grip.handle) }
                    .stroke(Theme.accentGlow, style: StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
                    .allowsHitTesting(false)
                Image(systemName: "arrow.right")
                    .font(.system(size: 16, weight: .bold)).foregroundStyle(Theme.accentGlow)
                    .rotationEffect(.radians(Double(atan2(grip.tip.y - center.y, grip.tip.x - center.x))))
                    .frame(width: 34, height: 34).background(Circle().fill(Theme.surface))
                    .overlay(Circle().stroke(Theme.accentGlow, lineWidth: 1.5))
                    .frame(width: 44, height: 44).contentShape(Circle()).position(grip.handle)
                    .gesture(DragGesture(minimumDistance: 2, coordinateSpace: .global)
                        .updating($dragging) { _, active, _ in active = true }
                        .onChanged { drag in
                            let initial = start ?? grip.tip
                            let tip = CGPoint(x: initial.x + drag.translation.width, y: initial.y + drag.translation.height)
                            guard let value = geometry.repeatAngle(from: center, to: tip, spacing: spacing) else { return }
                            if start == nil {
                                start = initial
                                state.beginPanelGesture("Aim Letter Repeat")
                            }
                            state.editTextContinuous { $0.letterRepeat?.direction.set(value, at: time) }
                        }
                        .onEnded { _ in finish() })
                    .onChange(of: dragging) { _, active in if !active { finish() } }
                    .onDisappear { finish() }
                    .accessibilityLabel("Letter repeat direction")
                    .accessibilityValue(String(format: "%.1f degrees", direction))
            }
        }
    }

    private func finish() {
        guard start != nil else { return }
        start = nil
        state.endPanelGesture()
    }
}

/// One direct rotation handle for the current letter selection. Uses existing stable-ID animator tracks.
private struct LetterRotationHandle: View {
    @ObservedObject var state: EditorState
    let geometry: TextCanvasGeometry
    let ids: [UInt32]
    @State private var pose: Pose?
    @GestureState private var dragging = false

    private struct Pose {
        let center: CGPoint
        let handle: CGPoint
        let base: Double
        var previous: Double
        var accumulated = 0.0
    }

    var body: some View {
        let points = geometry.glyphs.filter { ids.contains($0.id) }.flatMap(\.quad)
        if let minX = points.map(\.x).min(), let maxX = points.map(\.x).max(),
           let minY = points.map(\.y).min(), let maxY = points.map(\.y).max() {
            let center = CGPoint(x: (minX + maxX) / 2, y: (minY + maxY) / 2)
            let handle = CGPoint(x: min(max(geometry.fit.minX + 22, center.x), geometry.fit.maxX - 22),
                                 y: max(geometry.fit.minY + 22, minY - 30))
            Image(systemName: "arrow.clockwise")
                .font(.system(size: 17, weight: .semibold)).foregroundStyle(Theme.accentGlow)
                .frame(width: 44, height: 44).background(Circle().fill(Theme.surface))
                .contentShape(Circle()).position(handle)
                .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                    .updating($dragging) { _, active, _ in active = true }
                    .onChanged { value in
                        if pose == nil {
                            guard let text = state.selectedLayer?.text else { return }
                            pose = Pose(center: center, handle: handle,
                                        base: TextStudioLogic.selectionRotation(text, ids: ids, at: state.currentTime),
                                        previous: Double(atan2(handle.y - center.y, handle.x - center.x)))
                            state.beginPanelGesture("Rotate Letters")
                        }
                        guard var p = pose else { return }
                        let point = CGPoint(x: p.handle.x + value.translation.width, y: p.handle.y + value.translation.height)
                        guard hypot(point.x - p.center.x, point.y - p.center.y) > 4 else { return }
                        let angle = Double(atan2(point.y - p.center.y, point.x - p.center.x))
                        var delta = angle - p.previous
                        if delta > .pi { delta -= 2 * .pi }
                        if delta < -.pi { delta += 2 * .pi }
                        p.accumulated += Double(delta) * 180 / .pi
                        p.previous = angle
                        pose = p
                        let time = state.currentTime
                        state.editTextContinuous { TextStudioLogic.setSelectionRotation(&$0, ids: ids, to: p.base + p.accumulated, at: time) }
                    }
                    .onEnded { _ in finish() })
                .onChange(of: dragging) { _, active in if !active { finish() } }
                .onDisappear { finish() }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Rotate selected letters")
                .accessibilityValue(String(format: "%.1f degrees", state.selectedLayer?.text.map {
                    TextStudioLogic.selectionRotation($0, ids: ids, at: state.currentTime)
                } ?? 0))
                .accessibilityHint("Drag around the selection; edits its existing rotation animator")
        }
    }

    private func finish() {
        guard pose != nil else { return }
        pose = nil
        state.endPanelGesture()
    }
}
