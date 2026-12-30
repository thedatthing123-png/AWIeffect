import SwiftUI

/// Context-sensitive bottom panel (changes with selection), like Alight Motion's tool area.
struct BottomPanel: View {
    @ObservedObject var state: EditorState
    @Binding var showPhotoPicker: Bool
    var startPen: (PenTarget, PenStyle) -> Void = { _, _ in }

    let inspectorHeight: CGFloat

    var body: some View {
        VStack(spacing: 0) {
            Divider().overlay(Theme.stroke)
            if state.panel != .none {
                panelContent
                    // Pinned to the leading edge: a slightly-too-wide row can never push the header's buttons off-screen.
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .id(state.panel)                       // swap panels instantly: no overlapping cross-fade
                    .transaction { $0.animation = nil }
                    .modifier(InspectorViewport(height: inspectorHeight))
                Divider().overlay(Theme.stroke)
            }
            NavStrip(state: state, showPhotoPicker: $showPhotoPicker, startPen: startPen)
        }
        .background(Theme.panel)
        .animation(.spring(response: 0.2, dampingFraction: 0.9), value: state.panel == .none)
    }

    @ViewBuilder private var panelContent: some View {
            Group {
                switch state.panel {
                case .add, .addShapes: AddPanel(state: state, startPen: startPen)
                case .transform: TransformPanel(state: state)
                case .motionPath: MotionPathPanel(state: state)
                case .fill: FillPanel(state: state)
                case .blending: BlendingPanel(state: state)
                case .shape: ShapePanel(state: state, startPen: startPen)
                case .layerMenu: LayerMenuPanel(state: state)
                case .effects: EffectsPanel(state: state)
                case .text: TextPanel(state: state, startPen: startPen)
                case .masks: MasksPanel(state: state, startPen: startPen)
                case .clip: ClipPanel(state: state)
                case .threeD: ThreeDPanel(state: state)
                case .model: ModelPanel(state: state)
                case .physics: PhysicsPanel(state: state)
                case .presets: PresetsPanel(state: state)
                case .overlays: OverlaysPanel(state: state)
                case .multi: MultiSelectPanel(state: state)
                case .beats: BeatsPanel(state: state)
                case .cutout:
                    VStack(spacing: 0) {
                        PanelHeader(state: state, title: "Remove Background (AI)", showKeyNav: false)
                        ScrollView { CutoutSection(state: state).padding(.horizontal, 12).padding(.bottom, 12) }.accessibilityIdentifier("remove-bg-scroll")
                    }
                case .style: StylePanel(state: state)
                case .motionBlur: MotionBlurPanel(state: state)
                case .scene: ScenePanel(state: state)
                case .time: TimePanel(state: state)
                case .scene3D: Scene3DPanel(state: state)
                case .puppet: PuppetPanel(state: state)
                case .ccStudio: CCStudioPanel(state: state)
                case .rig:
                    if state.usesArtworkRigStudio, let layer = state.selectedLayer {
                        ArtworkRigStudio(state: state, layer: layer).id(layer.id)
                    } else if state.usesLegacyRigStudio {
                        RigPanel(state: state)
                    } else {
                        VStack(spacing: 8) {
                            PanelHeader(state: state, title: "Rig Studio", showKeyNav: false)
                            Text("Select artwork to place bones and bind a mesh.")
                                .font(.subheadline).foregroundStyle(Theme.textDim)
                                .padding(.bottom, 12)
                        }
                    }
                case .boneWeight: BoneWeightPanel(state: state)
                case .relight:
                    if let layer = state.selectedLayer, layer.supportsRelight {
                        RelightStudio(state: state, layer: layer).id(layer.id)
                    }
                case .layerHome: LayerHomePanel(state: state)
                case .graph:
                    switch state.inspectorGraph {
                    case .lane(let target):
                        TimelineGraphPanel(state: state, target: target).id(target.id)
                    case .text(let id, let targets):
                        TextGraphPanel(state: state, animatorID: id, targets: targets).id(id)
                    case nil:
                        FlowGraphPanel(state: state)
                    }
                case .keyframeMover: KeyframeMoverPanel(state: state)
                case .none: EmptyView()
                }
            }
    }

}

/// Header row shared by panels: back + title + keyframe nav.
struct PanelHeader: View {
    @ObservedObject var state: EditorState
    let title: String
    var showKeyNav = true
    /// Effects panel: Copy All / Paste All instead of the keyframe arrows.
    var effectTools = false
    var onBack: (() -> Void)? = nil

    var body: some View {
        HStack(spacing: 4) {
            Button { if let onBack { onBack() } else { state.panel = .none } } label: {
                Image(systemName: "chevron.down").font(.system(size: 15, weight: .semibold)).frame(width: 44, height: 44).contentShape(Rectangle())
            }
            .accessibilityLabel("Panel Back")
            Text(title).font(.system(size: 14, weight: .semibold)).lineLimit(1).truncationMode(.middle)
            Spacer()
            if effectTools, state.selectedLayer != nil {
                Button { state.copyEffects() } label: { Label("Copy All", systemImage: "doc.on.doc").labelStyle(.iconOnly).frame(width: 32, height: 32) }
                    .disabled(state.selectedLayer?.effects.isEmpty ?? true)
                    .accessibilityLabel("Copy All Effects")
                Button { state.pasteEffects() } label: {
                    ZStack(alignment: .topTrailing) {
                        Image(systemName: "doc.on.clipboard").frame(width: 32, height: 32)
                        if !state.effectClipboard.isEmpty {
                            Text("\(state.effectClipboard.count)").font(.system(size: 9, weight: .bold)).foregroundStyle(.white)
                                .padding(3).background(Circle().fill(Theme.accent)).offset(x: 4, y: -2)
                        }
                    }
                }
                .disabled(state.effectClipboard.isEmpty)
                .accessibilityLabel("Paste Effects")
            } else if showKeyNav, state.selectedLayer != nil {
                Button { state.jumpKeyframe(forward: false) } label: { Image(systemName: "chevron.left.to.line").frame(width: 32, height: 32) }
                Button { state.jumpKeyframe(forward: true) } label: { Image(systemName: "chevron.right.to.line").frame(width: 32, height: 32) }
            }
            Button { state.select(nil) } label: { Image(systemName: "xmark").frame(width: 44, height: 44).contentShape(Rectangle()) }
                .accessibilityLabel("Deselect")
        }
        .font(.system(size: 13, weight: .semibold))
        .foregroundStyle(Theme.text)
        .padding(.horizontal, 8)
        .frame(height: 44)
        .background(Theme.surface)
    }
}

// MARK: - Add

struct AddPanel: View {
    @ObservedObject var state: EditorState
    @ObservedObject private var layerClipboard = LayerClipboard.shared
    var startPen: (PenTarget, PenStyle) -> Void = { _, _ in }
    @EnvironmentObject private var drawLauncher: DrawLauncher
    @EnvironmentObject private var mediaLauncher: MediaLauncher

    @State private var atPlayhead = false
    @State private var showingBuilder = false
    @State private var pinInsertion: PinInsertion?

    private var start: Double {
        atPlayhead ? state.project.insertionTime(state.currentTime) : 0
    }

    private var columns: [GridItem] {
        Array(repeating: GridItem(.flexible(minimum: 48), spacing: 5), count: 4)
    }

    var body: some View {
        VStack(spacing: 0) {
            PanelHeader(state: state, title: state.panel == .addShapes ? "Shapes" : "Add", showKeyNav: false)
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    if state.panel != .addShapes {
                        HStack(spacing: 6) {
                            Label(state.project.name, systemImage: "square.stack.3d.up")
                                .lineLimit(1).truncationMode(.middle)
                            Spacer(minLength: 0)
                            if layerClipboard.payload != nil {
                                Button { state.pasteLayer() } label: {
                                    Label(layerClipboard.busy ? "Pasting\u{2026}" : "Paste Layer", systemImage: "doc.on.clipboard")
                                        .frame(minHeight: 44)
                                }.disabled(layerClipboard.busy)
                            }
                        }.font(.caption.weight(.semibold)).foregroundStyle(Theme.textDim)
                        LazyVGrid(columns: columns, spacing: 4) {
                            ToolTile(icon: "photo.on.rectangle", title: "Media") {
                                state.pause()
                                mediaLauncher.mediaInsertion = (state.project.id, start)
                                mediaLauncher.pickVideo = true
                            }
                            .accessibilityIdentifier("add-panel-media")
                            ToolTile(icon: "music.note", title: "Audio") { mediaLauncher.pickAudio = true }
                            ToolTile(icon: "square.stack.3d.up", title: "Library") { state.panel = .overlays }
                            ToolTile(icon: "paintbrush.pointed.fill", title: "Draw Studio") { drawLauncher.open(nil) }
                        }
                        .padding(.vertical, 3)
                        .background(Theme.accent.opacity(0.13), in: RoundedRectangle(cornerRadius: 12))
                    }
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 4) {
                            orderLabel.fixedSize()
                            Spacer(minLength: 0)
                            startControls.fixedSize()
                        }
                        VStack(alignment: .leading, spacing: 0) {
                            orderLabel
                            startControls
                        }
                    }
                    .accessibilityElement(children: .contain)
                    .accessibilityLabel("Layer start")
                    layerGrid
                    if state.panel != .addShapes {
                        Button {
                            state.pause()
                            pinInsertion = PinInsertion(composition:state.project.id,project:state.rootProject.id,time:start)
                        } label: {
                            Label("Pinterest",systemImage:"pin.fill")
                                .font(.subheadline.weight(.medium)).frame(maxWidth:.infinity,minHeight:44)
                        }.buttonStyle(.bordered).accessibilityIdentifier("add-panel-pinterest")
                        Button { showingBuilder = true } label: {
                            Label("Build from recipe",systemImage:"curlybraces")
                                .font(.subheadline.weight(.medium)).frame(maxWidth:.infinity,minHeight:44)
                        }.buttonStyle(.bordered)
                    }
                }.padding(.horizontal, 12).padding(.bottom, 14)
            }
            .accessibilityIdentifier("add-panel-scroll")
        }
        .fullScreenCover(item:$pinInsertion) { target in PinBrowser(state:state,destination:target) }
        .awiSheet(isPresented: $showingBuilder) { SceneRecipeSheet(state: state).presentationDetents([.large]) }
    }

    private var orderLabel: some View {
        Label("Add on top", systemImage: "arrow.up.to.line")
            .font(.caption.weight(.semibold)).foregroundStyle(Theme.textDim)
    }

    private var startControls: some View {
        HStack(spacing: 4) {
            startButton(false, title: "Start", icon: "backward.end.fill")
            startButton(true, title: formatTimecode(state.project.insertionTime(state.currentTime), fps: state.project.fps),
                        icon: "clock")
        }
    }

    private func startButton(_ playhead: Bool, title: String, icon: String) -> some View {
        let selected = atPlayhead == playhead
        return Button { atPlayhead = playhead } label: {
            HStack(spacing: 5) {
                Image(systemName: icon)
                Text(title).monospacedDigit().lineLimit(1).minimumScaleFactor(0.85)
            }
            .font(.caption.weight(.semibold))
            .foregroundStyle(selected ? Theme.text : Theme.textDim)
            .padding(.horizontal, 9).frame(minHeight: 32)
            .background(selected ? Theme.accent.opacity(0.34) : Theme.raised, in: Capsule())
            .frame(minHeight: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(playhead ? "At playhead" : "Composition start")
        .accessibilityValue(playhead ? title : "")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var layerGrid: some View {
        VStack(spacing: 7) {
            LazyVGrid(columns: columns, spacing: 5) {
                if state.panel != .addShapes {
                    ToolTile(icon: "textformat", title: "Text") { state.addText(startingAt: start) }
                    ToolTile(icon: "slider.horizontal.below.rectangle", title: "Adjustment") { state.addAdjustmentLayer(startingAt: start) }
                    ToolTile(icon: "video", title: "Camera") { state.addCamera(startingAt: start) }
                    ToolTile(icon: "lightbulb.fill", title: "Light") { state.addLight(startingAt: start) }
                }
                ForEach(ShapeKind.allCases.filter { $0 != .path }) { k in
                    ToolTile(icon: k.symbol, title: k.title) { state.addShape(k, startingAt: start) }
                }
                if state.panel != .addShapes {
                    ToolTile(icon: "circle.dashed", title: "Null") { state.addNull(startingAt: start) }
                }
                ToolTile(icon: "rectangle.fill", title: "Solid") { state.addSolid(startingAt: start) }
                ToolTile(icon: "pencil.tip", title: "Vector Shape") { startPen(.newShape(startingAt: start), .points) }
                ToolTile(icon: "scribble", title: "Draw Path") { startPen(.newShape(startingAt: start), .freehand) }
            }
            .background(Theme.raised.opacity(0.48), in: RoundedRectangle(cornerRadius: 12))
            if state.panel != .addShapes {
                LazyVGrid(columns: columns, spacing: 5) {
                    ToolTile(icon: "video.badge.plus", title: "3D Camera") { state.addCamera(spatial: true, startingAt: start) }
                    ToolTile(icon: "cube.transparent", title: "3D Text") { state.addModelLayer(text: "AWI", fileURL: nil, startingAt: start) }
                    ToolTile(icon: "shippingbox", title: "3D Model") {
                        mediaLauncher.modelInsertion = (state.project.id, start)
                        mediaLauncher.pickModel = true
                    }
                    ToolTile(icon: "sparkles", title: "Particles") { state.addParticleLayer(startingAt: start) }
                }
                .background(Theme.raised.opacity(0.48), in: RoundedRectangle(cornerRadius: 12))
            }
        }
    }
}

// MARK: - Transform

/// Label + keyframe diamond + controls.
struct PropertyRow<Content: View>: View {
    @ObservedObject var state: EditorState
    let key: PropertyKey
    @ViewBuilder let content: () -> Content
    @State private var showExpression = false

    var body: some View {
        let hasExpr = state.expression(key) != nil
        HStack(spacing: 6) {
            KeyframeDiamond(filled: state.hasKeyframe(key), animated: state.isAnimated(key)) { state.toggleKeyframe(key) }
            Button { showExpression = true } label: {
                Text("={}").font(.system(size: 10, weight: .bold, design: .monospaced))
                    .foregroundStyle(hasExpr ? (state.expressionError(key) == nil ? Theme.ok : Theme.danger) : Theme.textDim)
                    .frame(width: 30, height: 30)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Expression")
            Text(key.title).font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.text)
                .frame(width: 76, alignment: .leading)
            content()
        }
        .padding(.vertical, 2)
        .awiSheet(isPresented: $showExpression) {
            ExpressionSheet(state: state, key: key).presentationDetents([.medium, .large])
        }
    }
}

struct SliderRow: View {
    @ObservedObject var state: EditorState
    let key: PropertyKey
    let value: Double
    let range: ClosedRange<Double>
    let unit: String
    let onChange: (Double) -> Void

    var body: some View {
        PropertyRow(state: state, key: key) {
            // One undo step per drag / typed value.
            ValueScrubber(value: value, range: range, unit: unit, onBegin: { state.beginEdit("Edit \(key.title)") },
                          onChange: onChange, onEnd: { state.endEdit() }, allowBeyond: true)
        }
    }
}

/// Tappable number that edits by horizontal drag (like AE scrubby values) or by typing.
struct NumberField: View {
    let value: Double
    let label: String
    var step: Double = 1
    var precision: Int = 1
    var controlHeight: CGFloat = 34
    var active: Bool? = nil
    var onActivate: (() -> Void)? = nil
    /// Called when a drag starts / ends (one undo step and live edits for the whole drag).
    var onDragBegin: (() -> Void)? = nil
    var onDragEnd: (() -> Void)? = nil
    var followsExternalEdits = false
    let onCommit: (Double) -> Void
    @State private var editing = false
    @FocusState private var numberFocused: Bool
    @State private var text = ""
    @State private var dragBase: Double?
    /// The dragged value, shown right away so the number always follows the finger.
    @State private var dragValue: Double?
    @GestureState private var touching = false

    var body: some View {
        HStack(spacing: 4) {
            Text(label).font(.system(size: 10, weight: .bold)).foregroundStyle(active == true ? Theme.accentGlow : Theme.textDim)
            if editing {
                TextField("", text: $text, onCommit: {
                    if let v = Double(text.replacingOccurrences(of: ",", with: ".")), v.isFinite { onCommit(v) }
                    editing = false
                })
                .keyboardType(.numbersAndPunctuation)
                .submitLabel(.done)
                .focused($numberFocused)
                .accessibilityIdentifier("number-input-\(label)")
                .task {
                    await Task.yield()
                    if !Task.isCancelled { numberFocused = true }
                }
                .font(.system(size: 13, weight: .semibold, design: .monospaced))
                .foregroundStyle(Theme.accentGlow)
            } else {
                Text(formattedValue)
                    .font(.system(size: 13, weight: .semibold, design: .monospaced))
                    .lineLimit(1).minimumScaleFactor(0.55)
                    .foregroundStyle(Theme.accentGlow)
                    .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                    .accessibilityIdentifier("number-\(label)")
                    .onTapGesture { text = formattedValue; editing = true }
                    .gesture(DragGesture(minimumDistance: 3)
                        .updating($touching) { _, s, _ in s = true }
                        .onChanged { g in
                            if dragBase == nil { onActivate?(); dragBase = value; onDragBegin?() }
                            let increment = max(abs(step), 1e-9)
                            // Half a step per point: steady and precise (no acceleration).
                            let raw = (dragBase ?? value) + Double(g.translation.width) * 0.5 * increment
                            let v = (raw / increment).rounded() * increment
                            dragValue = v
                            onCommit(v)
                        }
                        .onEnded { _ in finishDrag() })
                    .onChange(of: touching) { _, down in if !down { finishDrag() } }
            }
        }
        .padding(.horizontal, 8).frame(minWidth: 0).frame(height: controlHeight)
        .background(active == true ? Theme.accent.opacity(0.18) : Theme.stage.opacity(0.70), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(active == true ? Theme.accent : Theme.stroke).allowsHitTesting(false))
        .contentShape(Rectangle())
        .simultaneousGesture(TapGesture().onEnded { onActivate?() })
        .onChange(of: value) { _, _ in
            if followsExternalEdits && editing { text = formattedValue }
        }
        .onDisappear { finishDrag() }
    }
    private var formattedValue: String { String(format: "%.*f", max(0, min(6, precision)), dragValue ?? value) }

    private func finishDrag() {
        guard dragBase != nil else { return }
        dragBase = nil; dragValue = nil
        onDragEnd?()
    }
}

// MARK: - Fill

struct FillPanel: View {
    @ObservedObject var state: EditorState

    var body: some View {
        VStack(spacing: 0) {
            PanelHeader(state: state, title: "Color & Fill")
            if state.selectedLayer?.shapeContents != nil, let item = state.selectedShapeContent, let c = item.component {
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(item.name).foregroundStyle(Theme.textDim)
                        ShapeComponentControls(state: state, id: item.id, component: c, fillOnly: true)
                    }.padding(.horizontal, 12)
                }
            } else if let layer = state.selectedLayer {
                let t = state.currentTime
                let c = layer.text?.fill.value(at: t) ?? layer.fill.value(at: t)
                ScrollView {
                VStack(spacing: 8) {
                    PropertyRow(state: state, key: .fill) {
                        AWIColorWell("", selection: Binding(get: { Color(c) }, set: { col in
                            state.coalescedEdit("Edit Fill") { l in
                                if l.text != nil { l.text?.fill.set(col.rgba, at: t) } else { l.fill.set(col.rgba, at: t) }
                            }
                        }), supportsOpacity: true)
                        .labelsHidden()
                        Spacer()
                    }
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 10) {
                            ForEach(swatches, id: \.self) { hex in
                                Button {
                                        state.beginEdit("Edit Fill")
                                        state.mutateLayer { l in
                                            if l.text != nil { l.text?.fill.set(RGBA(hex: hex, alpha: c.a), at: t) } else { l.fill.set(RGBA(hex: hex, alpha: c.a), at: t) }
                                        }
                                        state.endEdit()
                                } label: {
                                    RoundedRectangle(cornerRadius: 8).fill(Color(hex: hex)).frame(width: 30, height: 30)
                                        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.white.opacity(0.25)))
                                        .frame(width: 44, height: 44)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel(String(format: "Fill #%06X", hex))
                            }
                        }
                        .padding(.horizontal, 4)
                    }
                    if case .image = layer.content {
                        Text("Image layers use their own colors; fill tints arrive with Color effects.")
                            .font(.caption).foregroundStyle(Theme.textDim)
                    }
                    FillGradientSection(state: state, layer: layer)
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 10)
                }
            }
        }
    }

    private let swatches: [UInt32] = [0xFFFFFF, 0x000000, 0x9B5CFF, 0xB98CFF, 0x5C8CFF, 0x3FD6C6, 0x5CD67A,
                                      0xFFC75C, 0xFF8A3D, 0xFF5C7A, 0xFF5CA8, 0x8A8A8A]
}

// MARK: - Blending

struct BlendingPanel: View {
    @ObservedObject var state: EditorState
    private enum Page: String, CaseIterable { case blend = "Blend Modes", mattes = "Clipping & Mattes" }
    @State private var page: Page = .blend

    var body: some View {
        VStack(spacing: 0) {
            PanelHeader(state: state, title: "Blending & Opacity")
            if let layer = state.selectedLayer {
                SliderRow(state: state, key: .opacity, value: layer.transform.opacity.value(at: state.currentTime),
                          range: 0...100, unit: "%") { value in
                    let time = state.currentTime
                    state.mutateLayer { $0.transform.opacity.set(value, at: time) }
                }
                .padding(.horizontal, 12)
                .disabled(layer.isLocked)
                TSSegmented(options: Page.allCases.map { ($0, $0.rawValue) }, selection: page) { page = $0 }
                    .padding(.horizontal, 12)
                ScrollView {
                    VStack(spacing: 10) {
                        if page == .blend { BlendModePicker(state: state, layer: layer) }
                        else {
                        Toggle(isOn: Binding(get: { layer.clipToBelow }, set: { v in
                            state.mutate("Clip to Layer Below") { p in if let i = state.selectedIndex { p.layers[i].clipToBelow = v } }
                        })) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Clip to Layer Below").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.text)
                                Text("Only shows on the layer under this one").font(.caption).foregroundStyle(Theme.textDim)
                            }
                        }
                        .tint(Theme.accent)
                        .disabled(layer.isLocked || (state.selectedIndex.map { $0 + 1 >= state.project.layers.count } ?? true))
                        VStack(alignment: .leading, spacing: 6) {
                            Text("TRACK MATTE (uses the layer above)").font(.system(size: 11, weight: .bold)).foregroundStyle(Theme.textDim)
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 6) {
                                    ForEach(TrackMatte.allCases) { m in
                                        Button {
                                            state.setTrackMatteAbove(m)
                                        } label: {
                                            Text(m.title).font(.system(size: 12, weight: .semibold))
                                                .padding(.horizontal, 10).padding(.vertical, 7)
                                                .background(Capsule().fill(layer.trackMatte == m ? Theme.accent : Theme.surface))
                                                .foregroundStyle(layer.trackMatte == m ? Color.white : Theme.text)
                                                .frame(minHeight: 44).contentShape(Rectangle())
                                        }
                                        .buttonStyle(.plain)
                                        .disabled(layer.isLocked || m != .none && state.selectedIndex == 0)
                                    }
                                }
                            }
                            if state.selectedIndex == 0 && layer.trackMatte == .none {
                                Text("Move a matte layer (text, shape, image…) above this one to use it as a track matte.")
                                    .font(.caption).foregroundStyle(Theme.textDim)
                            }
                            MatteFromLayerSection(state: state, layer: layer)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    .padding(.horizontal, 12).padding(.vertical, 6)
                }
                .id(page)
            }
        }
    }
}

// MARK: - Shape

struct ShapePanel: View {
    @ObservedObject var state: EditorState
    var startPen: (PenTarget, PenStyle) -> Void = { _, _ in }
    var body: some View {
        VStack(spacing: 0) {
            PanelHeader(state: state, title: "Edit Shape")
            ScrollView {
                ShapeContentsSection(state: state, startPen: startPen)
                    .padding(.horizontal, 12).padding(.bottom, 12)
            }.accessibilityIdentifier("shape-contents-scroll")
        }
    }
}

// MARK: - Layer menu

struct LayerMenuPanel: View {
    @ObservedObject var state: EditorState
    @EnvironmentObject private var mediaLauncher: MediaLauncher
    @State private var showRename = false
    @State private var renaming = ""
    @State private var showParent = false

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title.uppercased()).font(.caption2.bold()).tracking(0.8).foregroundStyle(Theme.textDim)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 144), spacing: 6)], spacing: 6, content: content)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            PanelHeader(state: state, title: "Layer", showKeyNav: false, onBack: { state.panel = .layerHome })
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    section("Layer") {
                        LayerActionButton(icon: "character.cursor.ibeam", title: "Rename") { renaming = state.selectedLayer?.name ?? ""; showRename = true }
                        LayerActionButton(icon: state.selectedLayer?.isLocked == true ? "lock.fill" : "lock.open", title: state.selectedLayer?.isLocked == true ? "Unlock" : "Lock",
                                 active: state.selectedLayer?.isLocked == true) {
                            state.mutate("Lock Layer") { p in if let i = state.selectedIndex { p.layers[i].isLocked.toggle() } }
                        }
                        LayerActionButton(icon: "s.circle", title: "Solo", active: state.selectedLayer?.isSolo == true) {
                            state.mutate("Solo Layer") { p in if let i = state.selectedIndex { p.layers[i].isSolo.toggle() } }
                        }
                        LayerActionButton(icon: "plus.square.on.square", title: "Duplicate") { state.duplicateSelected() }
                        LayerActionButton(icon: "link", title: state.selectedLayer?.parentID == nil ? "Parent" : "Parented", active: state.selectedLayer?.parentID != nil) { showParent = true }
                        if state.selectedLayer?.supportsMediaReplacement == true, state.selectedLayer?.isLocked == false {
                            LayerActionButton(icon: "arrow.triangle.2.circlepath", title: "Replace Media") { mediaLauncher.replaceTarget = state.selectedLayerID }
                        }
                        if case .video(_, _, _, true)? = state.selectedLayer?.content {
                            LayerActionButton(icon: "waveform.badge.plus", title: "Extract Audio") { state.extractAudioFromSelected() }
                        }
                    }
                    section("Organize") {
                        LayerActionButton(icon: "checklist", title: "Select Many") { if let id = state.selectedLayerID { state.beginMultiSelect(id) } }
                        if case .precomp = state.selectedLayer?.content {
                            LayerActionButton(icon: "arrow.down.right.and.arrow.up.left", title: "Open Pre-comp") { state.openPrecomp() }
                        } else {
                            if let layer = state.selectedLayer, layer.content != .camera && layer.content != .light {
                                if layer.isGroup {
                                    LayerActionButton(icon: "folder.badge.minus", title: "Ungroup") { state.ungroupSelected() }
                                } else {
                                    LayerActionButton(icon: "folder.badge.plus", title: "Group") { state.groupSelected() }
                                }
                            }
                            LayerActionButton(icon: "square.stack.3d.up", title: "Pre-compose") { state.precomposeSelected() }
                        }
                    }
                    section("Copy & paste") {
                        LayerActionButton(icon: "doc.on.doc", title: "Copy Keys") { state.copyKeyframes() }
                        LayerActionButton(icon: "sparkles.rectangle.stack", title: "Copy Effects") { state.copyEffects() }
                        if !state.effectClipboard.isEmpty {
                            LayerActionButton(icon: "sparkles", title: "Paste Effects (\(state.effectClipboard.count))") { state.pasteEffects() }
                        }
                        LayerActionButton(icon: "doc.on.clipboard", title: "Paste Keys") { state.pasteKeyframes() }
                    }
                    section("Timeline") {
                        LayerActionButton(icon: "arrow.up", title: "Move Up") { state.moveSelected(up: true) }
                        LayerActionButton(icon: "arrow.down", title: "Move Down") { state.moveSelected(up: false) }
                        LayerActionButton(icon: "scissors", title: "Split") { state.splitSelected() }
                        LayerActionButton(icon: "eye", title: "Hide/Show") { if let id = state.selectedLayerID { state.toggleVisibility(id) } }
                        LayerActionButton(icon: "paintpalette", title: "Tag Color") {
                            state.mutate("Tag Color") { p in
                                guard let i = state.selectedIndex else { return }
                                let all = LayerTag.allCases
                                let next = (all.firstIndex(of: p.layers[i].tag)! + 1) % all.count
                                p.layers[i].tag = all[next]
                            }
                        }
                        LayerActionButton(icon: "trash", title: "Delete", destructive: true) { state.deleteSelected() }
                    }
                }
                .padding(.horizontal, 12).padding(.top, 6).padding(.bottom, 12)
            }
            .id(state.selectedLayerID)
        }
        .awiSheet(isPresented: $showParent) { ParentPicker(state: state) }
        .alert("Rename Layer", isPresented: $showRename) {
            TextField("Name", text: $renaming)
            Button("Rename") {
                let n = renaming.trimmingCharacters(in: .whitespaces)
                if !n.isEmpty { state.mutate("Rename Layer") { p in if let i = state.selectedIndex { p.layers[i].name = n } } }
            }
            Button("Cancel", role: .cancel) {}
        }
    }
}

/// Keep a small inspector usable without recreating its content on a detent change.
struct InspectorViewport: ViewModifier {
    let height: CGFloat
    func body(content: Content) -> some View {
        ScrollView(.vertical, showsIndicators: height < 196) {
            content.frame(height: max(196, height), alignment: .top)
        }
        .scrollBounceBehavior(.basedOnSize, axes: .vertical)
        .frame(height: height, alignment: .top)
        .clipped()
        .contentShape(Rectangle())
    }
}
