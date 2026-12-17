import SwiftUI

/// Fill style: Solid (the layer's own fill) or a Linear / Radial gradient (a Gradient Fill effect at the top of the
/// stack, every value keyframable). Switching back to Solid turns the gradient off (Undo restores it).
struct FillGradientSection: View {
    @ObservedObject var state: EditorState
    let layer: Layer

    private var gradient: EffectInstance? { layer.effects.first { $0.typeID == EffectRegistry.gradientR4.id } }
    private var style: Int { guard let g = gradient, g.isEnabled else { return 0 }; return 1 + g.choice("type") }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            TSSegmented(options: [(0, "Solid"), (1, "Linear"), (2, "Radial")], selection: style) { pick($0) }
            if style > 0, let g = gradient {
                ForEach(EffectRegistry.gradientR4.params.filter { $0.id != "type" }) { pd in ParamRow(state: state, effect: g, def: pd) }
                Text("Blend Normal = gradient fill; other blends = gradient overlay.").font(.caption).foregroundStyle(Theme.textDim)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func pick(_ v: Int) {
        guard let i = state.selectedIndex else { return }
        let t = state.currentTime
        state.mutate(v == 0 ? "Solid Fill" : "Gradient Fill") { p in
            let id = EffectRegistry.gradientR4.id
            if let j = p.layers[i].effects.firstIndex(where: { $0.typeID == id }) {
                p.layers[i].effects[j].isEnabled = v != 0
                if v != 0 { p.layers[i].effects[j].params["type"] = .choice(v - 1) }
            } else if v != 0 {
                var e = EffectRegistry.gradientR4.makeInstance()
                e.params["type"] = .choice(v - 1)
                // Starts from the layer's own color so the switch doesn't jump.
                e.params["color1"] = .color(Animated(p.layers[i].fill.value(at: t)))
                p.layers[i].effects.insert(e, at: 0)
            }
        }
    }
}

/// Preview a small set of modes against the live composition using its real compositor.
struct BlendModePicker: View {
    @ObservedObject var state: EditorState
    let layer: Layer
    @State private var family: String?

    private var stackMask: some View {
        Picker(selection: Binding(get: { layer.maskBelow }, set: { value in
            state.mutate("Mask Layers Below") { project in
                guard let index = project.layers.firstIndex(where: { $0.id == layer.id }) else { return }
                project.layers[index].maskBelow = value
            }
        })) {
            ForEach(TrackMatte.allCases) { mode in Text(mode.title).tag(mode) }
        } label: { Text("Mask Layers Below") }
        .pickerStyle(.menu)
        .disabled(layer.isLocked)
    }
    @State private var previews: [BlendMode: CGImage] = [:]
    @State private var previewToken: String?
    @State private var queue = ScopeRenderQueueOf<[BlendMode: CGImage]>()

    var body: some View {
        let group = family ?? (layer.blendMode == .normal ? "Common" : layer.blendMode.group)
        let modes: [BlendMode] = group == "Common" ? [.normal, .multiply, .screen, .overlay, .softLight, .add]
            : [.normal] + BlendMode.allCases.filter { $0 != .normal && $0.group == group }
        let time = state.project.snapToFrame(state.currentTime)
        let token = "\(state.project.id)|\(layer.id)|\(state.geometryRevision)|\(time)|\(group)|\(state.isPlaying)"
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Label(layer.blendMode.title, systemImage: "circle.lefthalf.filled").font(.subheadline.weight(.semibold))
                Spacer()
                Menu {
                    ForEach(["Common"] + BlendMode.groups.filter { $0 != "Normal" }, id: \.self) { title in Button(title) { family = title } }
                } label: {
                    Label(group, systemImage: "chevron.up.chevron.down")
                        .font(.caption.weight(.semibold)).frame(minHeight: 44)
                }
                .accessibilityLabel("Blend family: \(group)")
            }
            if !layer.isNull && layer.content != .adjustment && layer.content != .camera && layer.content != .light && !layer.isAudioOnly {
                HStack {
                    Label("Mask Layers Below", systemImage: "square.stack.3d.up")
                        .font(.caption.weight(.semibold))
                    Spacer()
                    stackMask
                }
                if layer.maskBelow != .none {
                    Text("The mask cuts every layer below it in this composition. Choose a blend mode to draw this layer instead.")
                        .font(.caption).foregroundStyle(Theme.textDim)
                }
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 8) {
                ForEach(modes) { mode in tile(mode, preview: previewToken == token ? previews[mode] : nil) }
            }
        }
        .task(id: token) {
            queue.invalidate()
            guard !state.isPlaying else { return }
            do { try await Task.sleep(for: .milliseconds(150)) } catch { return }
            let project = state.project
            guard let index = project.layers.firstIndex(where: { $0.id == layer.id }) else { return }
            let store = state.store
            let root = state.compStack.first?.project.id ?? project.id
            let renderQueue = queue
            queue.submit(token: token) { [weak renderQueue] in
                guard let renderer = Renderer.shared else { return [:] }
                var images: [BlendMode: CGImage] = [:]
                var preview = project
                for mode in modes {
                    guard renderQueue?.latestToken == token else { return nil }
                    preview.layers[index].maskBelow = .none
                    preview.layers[index].blendMode = mode
                    images[mode] = renderer.renderInspectorImage(project: preview, time: time, maxDimension: 160,
                                                        mediaURL: { store.mediaURL($0, projectID: root) })?.cgImage
                }
                return images
            } apply: { images in
                previews = images
                previewToken = token
            }
        }
        .onChange(of: layer.id) { _, _ in family = nil }
        .onDisappear { queue.invalidate() }
    }

    private func tile(_ mode: BlendMode, preview: CGImage?) -> some View {
        Button {
            let id = layer.id
            guard !layer.isLocked, mode != layer.blendMode || layer.maskBelow != .none else { return }
            if family == nil { family = layer.blendMode == .normal ? "Common" : layer.blendMode.group }
            state.mutate("Blend Mode") { project in
                if let index = project.layers.firstIndex(where: { $0.id == id }) {
                    project.layers[index].maskBelow = .none
                    project.layers[index].blendMode = mode
                }
            }
        } label: {
            VStack(spacing: 4) {
                ZStack {
                    Theme.stage
                    if let preview { Image(decorative: preview, scale: 1).resizable().scaledToFit() }
                    else { Image(systemName: "circle.lefthalf.filled").foregroundStyle(Theme.textDim) }
                }
                .frame(height: 54).clipped()
                Text(mode.title).font(.caption.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.75)
                    .padding(.horizontal, 3).frame(height: 27)
            }
            .frame(maxWidth: .infinity)
            .background(Theme.surface)
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8)
                .strokeBorder(layer.maskBelow == .none && layer.blendMode == mode ? Theme.playhead : Theme.stroke).allowsHitTesting(false))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(mode.title)
        .accessibilityValue(preview == nil ? "Preview pending" : "Preview ready")
        .accessibilityAddTraits(layer.maskBelow == .none && layer.blendMode == mode ? .isSelected : [])
        .disabled(layer.isLocked)
    }
}

/// Track matte from any layer (not just the one above): pick it by tapping it on the canvas.
struct MatteFromLayerSection: View {
    @ObservedObject var state: EditorState
    let layer: Layer
    @State private var pendingMode: TrackMatte = .alpha

    var body: some View {
        let current = state.matteSource(layer)
        let mode = current?.1 ?? pendingMode
        VStack(alignment: .leading, spacing: 6) {
            Text("MATTE FROM ANY LAYER").font(.system(size: 11, weight: .bold)).foregroundStyle(Theme.textDim).padding(.top, 6)
            if let cur = current {
                let id = cur.0, m = cur.1
                let name = state.project.layers.first { $0.id == id }?.name ?? "Missing layer"
                HStack(spacing: 8) {
                    Text("\(name) · \(m.title)").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.text).lineLimit(2)
                    Spacer()
                    Button(role: .destructive) { state.setMatteSource(nil, mode: .none) } label: {
                        Label("Remove", systemImage: "minus.circle").font(.system(size: 12, weight: .semibold)).padding(.horizontal, 10).frame(minHeight: 44)
                    }
                    .buttonStyle(.plain).foregroundStyle(Theme.danger)
                }
            }
            HStack(spacing: 8) {
                Menu {
                    ForEach(TrackMatte.allCases.filter { $0 != .none }) { choice in
                        Button {
                            pendingMode = choice
                            if let source = current?.0 { state.setMatteSource(source, mode: choice) }
                        } label: {
                            if choice == mode { Label(choice.title, systemImage: "checkmark") }
                            else { Text(choice.title) }
                        }
                    }
                } label: {
                    HStack { Text(mode.title).lineLimit(1); Image(systemName: "chevron.up.chevron.down").font(.system(size: 10)) }
                        .font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.accentGlow)
                        .frame(maxWidth: .infinity, minHeight: 44).background(RoundedRectangle(cornerRadius: 10).fill(Theme.surface))
                }
                Button {
                    state.beginLayerPick(returnTo: .blending, prompt: "Tap a matte layer") { [weak state] source in
                        if let source { state?.setMatteSource(source, mode: mode) }
                    }
                } label: {
                    Label(current == nil ? "Pick on Canvas" : "Change Source", systemImage: "hand.tap").font(.system(size: 13, weight: .semibold))
                        .frame(maxWidth: .infinity, minHeight: 44).background(RoundedRectangle(cornerRadius: 10).fill(Theme.accent.opacity(0.35)))
                        .foregroundStyle(Theme.accentGlow)
                }
                .buttonStyle(.plain)
            }
            Text("Uses that layer's alpha or brightness wherever it is in the stack. The matte layer still draws on its own.").font(.caption).foregroundStyle(Theme.textDim)
        }
        .disabled(layer.isLocked)
    }
}
