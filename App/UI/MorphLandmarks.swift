import SwiftUI
import simd

/// SceneKit has already projected models and modeled text when it runs
/// the morph. Ordinary layers still run in their local artwork rectangle.
struct LandmarkProjection {
    private let matrix: simd_double3x3
    private let half: Vec2

    init?(project: Project, layerID: UUID, time: Double) {
        let scoped = SmoothScene.applying(to: project, at: time)
        let scene = Renderer.resolveParenting(ExpressionResolver.resolve(scoped, time: time),
                                               time: time, meshSource: project)
        guard let layer = scene.layers.first(where: { $0.id == layerID }) else { return nil }
        let model = layer.content == .model && layer.is3D && layer.model3D != nil
        let modeledType = layer.content == .text && layer.text?.text3D != nil
        if layer.content == .adjustment || model || modeledType {
            let center = Vec2(Double(project.width) / 2, Double(project.height) / 2)
            half = center
            var m = matrix_identity_double3x3
            m.columns.2 = SIMD3(center.x, center.y, 1)
            matrix = m
        } else {
            half = Renderer.layerHalfSize(layer, time: time)
            matrix = Renderer.placementMatrix(layer, camera: Renderer.activeCamera(scene, time: time),
                                              time: time, renderScale: 1)
        }
        guard half.x > 0, half.y > 0, abs(matrix.determinant) > 1e-12 else { return nil }
    }

    func position(_ uv: Vec2) -> Vec2? {
        let q = matrix * SIMD3((uv.x * 2 - 1) * half.x, (uv.y * 2 - 1) * half.y, 1)
        guard q.z > 1e-9 else { return nil }
        let point = Vec2(q.x / q.z, q.y / q.z)
        return point.x.isFinite && point.y.isFinite ? point : nil
    }

    func endpoint(at point: Vec2) -> Vec2? {
        let q = matrix.inverse * SIMD3(point.x, point.y, 1)
        guard q.z > 1e-9 else { return nil }
        let uv = Vec2(0.5 + q.x / q.z / (2 * half.x), 0.5 + q.y / q.z / (2 * half.y))
        guard uv.x.isFinite, uv.y.isFinite else { return nil }
        return Vec2(min(2, max(-1, uv.x)), min(2, max(-1, uv.y)))
    }

    // The shader bends the trajectory in pixels before projection. Bending
    // normalized UVs instead would stretch the guide on portrait artwork.
    func trajectory(from a: Vec2, to b: Vec2, bend: Double, progress t: Double) -> Vec2? {
        let delta = b - a
        let turn = Vec2(-delta.y * half.y / half.x, delta.x * half.x / half.y)
        return position(a + delta * t + turn * (2 * bend * t * (1 - t)))
    }
}

extension EditorState {
    /// Match one side at the playhead, retaining all other authored point keys.
    func anchorLandmark(_ id: UUID, index: Int, usingTarget: Bool) {
        guard let e = selectedLayer?.effects.first(where: { $0.id == id && $0.typeID == LandmarkMorph.id }),
              (0..<LandmarkMorph.count(EffectStackR4.resolved(e, at: currentTime) ?? e)).contains(index) else { return }
        let uv = LandmarkMorph.endpoint(e, index: index, target: usingTarget, time: currentTime)
        guard uv != LandmarkMorph.endpoint(e, index: index, target: !usingTarget, time: currentTime) else { return }
        beginEdit("Anchor Landmark")
        defer { endEdit() }
        setEffectParam(id, (usingTarget ? "from" : "to") + String(index)) { value, time in
            guard case .point(var track) = value else { return }
            track.set(uv, at: time)
            value = .point(track)
        }
    }
}

/// Only the active landmark's coordinates occupy the inspector. The sheet renders
/// two endpoint stills once and moves handles locally while the user edits.
struct MorphLandmarks: View {
    @ObservedObject var state: EditorState
    let effect: EffectInstance
    @State private var selected = 0
    @State private var showing = false

    private var count: Int { LandmarkMorph.count(effect) }
    var body: some View {
        let available = state.selectedLayer.flatMap {
            LandmarkMorph.destination(effect, source: $0, project: state.project, time: state.currentTime)
        }
        VStack(alignment: .leading, spacing: 8) {
            if let target = available {
                Button {
                    if state.isPlaying { state.pause() }
                    showing = true
                } label: {
                    Label("Match Landmarks", systemImage: "point.topleft.down.to.point.bottomright.curvepath")
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(PrimaryButtonStyle())
                Text(target.isVisible ? "Hide the destination layer to keep it from showing twice. The morph can still read it." :
                        "Key Progress from 0 to 100. Use an adjustment layer for a full-frame morph.")
                    .font(.caption).foregroundStyle(Theme.textDim)
            } else {
                Text("Choose an overlapping picture, title, shape or group. A destination that links back to this layer cannot be used.")
                    .font(.caption).foregroundStyle(Theme.textDim)
            }
            MorphPairBar(count: count, selected: $selected)
            let index = min(count - 1, selected)
            let keys = ["from", "to", "lead", "radius"].map { $0 + String(index) }
            ForEach(LandmarkMorph.definition.params.filter { keys.contains($0.id) }) { parameter in
                ParamRow(state: state, effect: effect, def: parameter)
            }
            Text("Positive Lead moves this feature earlier. Negative moves it later. Radius controls the local blend. Zero uses Reach.")
                .font(.caption).foregroundStyle(Theme.textDim)
        }
        .onChange(of: count) { _, n in selected = min(selected, n - 1) }
        .sheet(isPresented: $showing) {
            MorphPairEditor(state: state, effectID: effect.id, selected: $selected)
        }
    }
}

private struct MorphPairBar: View {
    let count: Int
    @Binding var selected: Int
    var body: some View {
        HStack(spacing: 2) {
            ForEach(0..<count, id: \.self) { i in
                Button { selected = i } label: {
                    Text("\(i + 1)").font(.subheadline.bold())
                        .frame(maxWidth: .infinity, minHeight: 41)
                        .background(i == selected ? Theme.accent : Theme.surface, in: RoundedRectangle(cornerRadius: 9))
                }
                .buttonStyle(.plain).accessibilityLabel("Landmark \(i + 1)")
            }
        }
    }
}

private struct MorphPairEditor: View {
    @ObservedObject var state: EditorState
    let effectID: UUID
    @Binding var selected: Int
    @Environment(\.dismiss) private var dismiss
    @State private var target = false
    @State private var stills: [UIImage] = []
    @State private var failed = false
    @State private var editing = false
    @State private var queue = ScopeRenderQueueOf<[UIImage]>()
    @State private var projection: LandmarkProjection?
    @State private var guideVisible = true

    var body: some View {
        VStack(spacing: 14) {
            HStack {
                Text("Match Landmarks").font(.headline)
                Spacer()
                Button("Done") { dismiss() }.frame(minHeight: 44)
            }
            if let e = state.selectedLayer?.effects.first(where: { $0.id == effectID }) {
                let active = EffectStackR4.resolved(e, at: state.currentTime) ?? e
                Picker("Frame", selection: $target) {
                    Text("From").tag(false)
                    Text("To").tag(true)
                }.pickerStyle(.segmented)
                if stills.count == 2 {
                    GeometryReader { geo in
                        let w = CGFloat(max(1, state.project.width))
                        let h = CGFloat(max(1, state.project.height))
                        let scale = min(geo.size.width / w, geo.size.height / h)
                        let sz = CGSize(width: w * scale, height: h * scale)
                        ZStack(alignment: .topLeading) {
                            Image(uiImage: stills[target ? 1 : 0]).resizable()
                                .frame(width: sz.width, height: sz.height)
                            if guideVisible { guide(active, scale: Double(scale)) }
                            ForEach(0..<LandmarkMorph.count(active), id: \.self) { i in
                                marker(e, i, Double(scale))
                            }
                        }
                        .frame(width: sz.width, height: sz.height)
                        .clipped().contentShape(Rectangle())
                        .gesture(DragGesture(minimumDistance: 0)
                            .onChanged { setPoint($0.location, scale: Double(scale)) }
                            .onEnded { _ in finish() })
                        .position(x: geo.size.width / 2, y: geo.size.height / 2)
                    }
                } else if failed {
                    Text("Preview unavailable. You can still set each pair by percentage in Effects.")
                } else { ProgressView().frame(maxHeight: .infinity) }
                if stills.count == 2 {
                    anchorTools(active)
                }
                MorphPairBar(count: LandmarkMorph.count(active), selected: $selected)
            }
        }
        .padding().preferredColorScheme(.dark)
        .onAppear { prepare() }
        .onDisappear { finish(); queue.invalidate() }
    }

    private func anchorTools(_ e: EffectInstance) -> some View {
        let from = LandmarkMorph.endpoint(e, index: selected, target: false, time: state.currentTime)
        let to = LandmarkMorph.endpoint(e, index: selected, target: true, time: state.currentTime)
        return VStack(alignment: .leading, spacing: 2) {
            HStack {
                Button {
                    finish()
                    state.anchorLandmark(effectID, index: selected, usingTarget: target)
                } label: {
                    Label(from == to ? "Anchored" : "Anchor Here", systemImage: from == to ? "pin.fill" : "pin")
                        .frame(minHeight: 44)
                }
                .disabled(from == to)
                .accessibilityHint("Match the other endpoint at the playhead. Other keyframes stay unchanged.")
                Spacer()
                Toggle("Path", isOn: $guideVisible).fixedSize()
            }
            Text(target ? "Place the destination. Anchor Here copies this position to From." :
                    "Place the source, then tap To. Anchor Here holds both ends at this point.")
                .font(.caption).foregroundStyle(Theme.textDim)
        }
    }

    private func guide(_ e: EffectInstance, scale: Double) -> some View {
        let from = LandmarkMorph.endpoint(e, index: selected, target: false, time: state.currentTime)
        let to = LandmarkMorph.endpoint(e, index: selected, target: true, time: state.currentTime)
        let bend = min(1, max(-1, e.number("bend", state.currentTime) / 100))
        let path = Path { line in
            var drawing = false
            for step in 0...24 {
                guard let p = projection?.trajectory(from: from, to: to, bend: bend, progress: Double(step) / 24)
                else { drawing = false; continue }
                let point = CGPoint(x: p.x * scale, y: p.y * scale)
                if drawing { line.addLine(to: point) } else { line.move(to: point) }
                drawing = true
            }
        }
        return ZStack {
            path.stroke(.black.opacity(0.65), lineWidth: 3)
            path.stroke(Color.mint, style: StrokeStyle(lineWidth: 1.5, dash: [5, 3]))
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func marker(_ e: EffectInstance, _ i: Int, _ scale: Double) -> some View {
        let uv = LandmarkMorph.endpoint(e, index: i, target: target, time: state.currentTime)
        let position = projection?.position(uv)
        let x = (position?.x ?? -1000) * scale, y = (position?.y ?? -1000) * scale
        return ZStack {
            Circle().stroke(Color.black.opacity(0.7), lineWidth: 4)
            Circle().stroke(i == selected ? Color.mint : Color.white, lineWidth: 2)
            Text("\(i + 1)").font(.caption.bold()).padding(3)
                .background(.black.opacity(0.75), in: Circle()).offset(y: -22)
        }
        .frame(width: 22, height: 22)
        .position(x: x.isFinite ? x : -100, y: y.isFinite ? y : -100)
        .allowsHitTesting(false)
    }

    private func setPoint(_ point: CGPoint, scale: Double) {
        guard scale > 0, let safe = projection?.endpoint(at: Vec2(Double(point.x) / scale, Double(point.y) / scale))
        else { return }
        if !editing { state.beginEdit("Match Landmark"); editing = true }
        state.setEffectParam(effectID, (target ? "to" : "from") + String(selected)) { v, time in
            if case .point(var track) = v { track.set(safe, at: time); v = .point(track) }
        }
    }

    private func finish() {
        if editing { state.endEdit(); editing = false }
    }

    private func prepare() {
        guard let index = state.selectedIndex else { failed = true; return }
        var project = state.project
        let time = state.currentTime
        guard let j = project.layers[index].effects.firstIndex(where: { $0.id == effectID }) else { failed = true; return }
        projection = LandmarkProjection(project: project, layerID: project.layers[index].id, time: time)
        guard projection != nil else { failed = true; return }
        if let ref = project.layers[index].effects[j].text?["layer"].flatMap(UUID.init(uuidString:)),
           let r = project.layers.firstIndex(where: { $0.id == ref }) {
            project.layers[r].isVisible = false
        }
        project.layers[index].effects[j].isEnabled = true
        project.layers[index].effects[j].text?.removeValue(forKey: "soloMute")
        project.layers[index].effects[j].params.removeValue(forKey: EffectStackR4.mixKey)
        for k in project.layers[index].effects.indices where k > j {
            let id = project.layers[index].effects[k].typeID
            if EffectRegistry.definition(id)?.isTransformEffect != true { project.layers[index].effects[k].isEnabled = false }
        }
        let input = project, store = state.store
        let root = state.compStack.first?.project.id ?? project.id
        queue.submit(token: UUID().uuidString) {
            guard let renderer = Renderer.shared else { return [] }
            return [0.0, 100.0].compactMap { progress in
                var p = input
                p.layers[index].effects[j].params["progress"] = .number(Animated(progress))
                return renderer.renderInspectorImage(project: p, time: time, maxDimension: 760,
                    mediaURL: { store.mediaURL($0, projectID: root) })
            }
        } apply: { frames in stills = frames; failed = frames.count != 2 }
    }
}
