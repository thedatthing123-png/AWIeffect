import SwiftUI
import simd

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
                Button { showing = true } label: {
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
            ForEach(LandmarkMorph.definition.params.filter { $0.id == "from\(index)" || $0.id == "to\(index)" }) { parameter in
                ParamRow(state: state, effect: effect, def: parameter)
            }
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
    @State private var projection = matrix_identity_double3x3
    @State private var half = Vec2(1, 1)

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
                Text(target ? "Place the same feature on the destination. Select another number for the next pair." :
                        "Mark a feature here. Tap To, then mark where it lands.")
                    .font(.subheadline).foregroundStyle(Theme.textDim)
                MorphPairBar(count: LandmarkMorph.count(active), selected: $selected)
            }
        }
        .padding().preferredColorScheme(.dark)
        .onAppear { prepare() }
        .onDisappear { finish(); queue.invalidate() }
    }

    private func marker(_ e: EffectInstance, _ i: Int, _ scale: Double) -> some View {
        let uv = e.point((target ? "to" : "from") + String(i), state.currentTime)
        let q = projection * SIMD3((uv.x * 2 - 1) * half.x, (uv.y * 2 - 1) * half.y, 1)
        let x = q.x * scale / q.z, y = q.y * scale / q.z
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
        guard scale > 0 else { return }
        let q = projection.inverse * SIMD3(Double(point.x) / scale, Double(point.y) / scale, 1)
        let uv = Vec2(0.5 + q.x / q.z / (2 * half.x), 0.5 + q.y / q.z / (2 * half.y))
        guard uv.x.isFinite, uv.y.isFinite else { return }
        let safe = Vec2(min(2, max(-1, uv.x)), min(2, max(-1, uv.y)))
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
        let resolved = Renderer.resolveParenting(project, time: time)
        guard let l = resolved.layers.first(where: { $0.id == project.layers[index].id }) else { failed = true; return }
        if l.content == .adjustment {
            half = Vec2(Double(project.width) / 2, Double(project.height) / 2)
            projection.columns.2 = SIMD3(half.x, half.y, 1)
        } else {
            half = Renderer.layerHalfSize(l, time: time)
            projection = Renderer.placementMatrix(l, camera: Renderer.activeCamera(resolved, time: time), time: time, renderScale: 1)
        }
        let ref = project.layers[index].effects[j].text?["layer"]
        if let r = project.layers.firstIndex(where: { $0.id.uuidString == ref }) { project.layers[r].isVisible = false }
        project.layers[index].effects[j].isEnabled = true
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
