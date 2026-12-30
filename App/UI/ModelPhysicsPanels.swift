import SwiftUI
import UniformTypeIdentifiers

/// 3D model / 3D text controls.
struct ModelPanel: View {
    @ObservedObject var state: EditorState
    @State private var draft = ""

    var body: some View {
        VStack(spacing: 0) {
            PanelHeader(state: state, title: state.selectedLayer?.model3D.map { $0.fileName == nil && $0.shapePath == nil && $0.shapeContours == nil && $0.imageFile == nil ? "3D Text" : "3D Model" } ?? "3D Model")
            if let o = state.selectedLayer?.model3D {
                let t = state.currentTime
                ScrollView {
                    VStack(spacing: 8) {
                        if o.fileName == nil {
                            if o.source2D != nil, o.sourceSize != nil {
                                Button { state.restoreExtrudedSource() } label: {
                                    Label("Restore 2D Source", systemImage: "square.stack.3d.down.right")
                                }
                                .disabled(state.selectedLayer?.isLocked == true)
                                .accessibilityIdentifier("model-restore-2d")
                            }
                            if o.shapePath == nil && o.shapeContours == nil && o.imageFile == nil {
                                HStack {
                                    TextField("Edit 3D text", text: $draft, axis: .vertical)
                                        .lineLimit(1...6)
                                        .accessibilityLabel("Edit 3D Text").padding(8).glass(radius: 10).foregroundStyle(Theme.text)
                                        // Live: the 3D text updates as you type.
                                        .onChange(of: draft) { _, d in if d != state.selectedLayer?.model3D?.text { edit("3D Text") { $0.text = d } } }
                                }
                            }
                            slider("Extrude", o.extrusion, 1...400) { v in cont { $0.extrusion = v } }
                            slider("Bevel", o.chamfer, 0...60) { v in cont { $0.chamfer = v } }
                            AWIColorWell("Color", selection: Binding(get: { Color(o.color.value(at: t)) }, set: { c in
                                state.coalescedEdit("3D Color") { l in if l.model3D != nil { l.model3D!.color.set(c.rgba, at: t) } }
                            })).foregroundStyle(Theme.text)
                            slider("Metal", o.metalness, 0...1) { v in cont { $0.metalness = v } }
                            slider("Roughness", o.roughness, 0...1) { v in cont { $0.roughness = v } }
                        }
                        if o.fileName != nil {
                            Toggle("Play Model's Animation", isOn: Binding(get: { o.playAnimation != false }, set: { b in edit("Model Animation") { $0.playAnimation = b ? nil : false } }))
                                .tint(Theme.accent).foregroundStyle(Theme.text).font(.system(size: 13))
                            if o.playAnimation != false {
                                slider("Anim Speed", o.animationSpeed ?? 1, 0...4) { v in cont { $0.animationSpeed = abs(v - 1) < 0.001 ? nil : v } }
                                slider("Start At (s)", o.animationOffset ?? 0, 0...30) { v in cont { $0.animationOffset = v > 0.001 ? v : nil } }
                            }
                            Toggle("Replace Model's Materials", isOn: Binding(get: { o.overrideMaterial == true }, set: { b in edit("Material") { $0.overrideMaterial = b ? true : nil } }))
                                .tint(Theme.accent).foregroundStyle(Theme.text).font(.system(size: 13))
                            if o.overrideMaterial == true {
                                AWIColorWell("Color", selection: Binding(get: { Color(o.color.value(at: t)) }, set: { c in
                                    state.coalescedEdit("3D Color") { l in if l.model3D != nil { l.model3D!.color.set(c.rgba, at: t) } }
                                })).foregroundStyle(Theme.text)
                                slider("Metal", o.metalness, 0...1) { v in cont { $0.metalness = v } }
                                slider("Roughness", o.roughness, 0...1) { v in cont { $0.roughness = v } }
                            }
                        }
                        if o.fileName == nil || o.overrideMaterial == true {
                            slider("Glow", o.emission ?? 0, 0...1) { v in cont { $0.emission = v > 0.001 ? v : nil } }
                        }
                        animRow("Yaw", o.yaw.value(at: t), -360...360, set: { v in cont { $0.yaw.set(v, at: t) } }, key: { edit("Yaw Key") { $0.yaw.toggleKeyframe(at: t) } })
                        animRow("Pitch", o.pitch.value(at: t), -180...180, set: { v in cont { $0.pitch.set(v, at: t) } }, key: { edit("Pitch Key") { $0.pitch.toggleKeyframe(at: t) } })
                        animRow("Roll", o.roll.value(at: t), -180...180, set: { v in cont { $0.roll.set(v, at: t) } }, key: { edit("Roll Key") { $0.roll.toggleKeyframe(at: t) } })
                        slider("Auto Spin °/s", o.spin, -360...360) { v in cont { $0.spin = v } }
                        Toggle("Keep Model Light with Scene Lights", isOn: Binding(
                            get: { o.mixModelKey == true },
                            set: { enabled in edit("Mix Model Light") { $0.mixModelKey = enabled ? true : nil } }
                        ))
                        .font(.subheadline)
                        .accessibilityHint("Adds the local angle and intensity below to the light on just this object.")
                        animRow("Light Angle", o.lightAngle.value(at: t), -180...180, set: { v in cont { $0.lightAngle.set(v, at: t) } }, key: { edit("Light Key") { $0.lightAngle.toggleKeyframe(at: t) } })
                        animRow("Light", o.lightIntensity.value(at: t), 0...4000, set: { v in cont { $0.lightIntensity.set(v, at: t) } }, key: { edit("Light Key") { $0.lightIntensity.toggleKeyframe(at: t) } })
                    }
                    .padding(.horizontal, 12).padding(.bottom, 14)
                }
                .onAppear { draft = o.text }
                .onChange(of: state.selectedLayerID) { _, _ in draft = state.selectedLayer?.model3D?.text ?? "" }
            }
        }
    }

    private func edit(_ label: String, _ f: (inout Model3DOptions) -> Void) {
        state.beginEdit(label); state.mutateLayer { l in if l.model3D != nil { f(&l.model3D!) } }; state.endEdit()
    }
    private func cont(_ f: (inout Model3DOptions) -> Void) {
        state.beginEdit("Edit 3D"); state.mutateLayer { l in if l.model3D != nil { f(&l.model3D!) } }
    }
    private func slider(_ title: String, _ v: Double, _ r: ClosedRange<Double>, _ set: @escaping (Double) -> Void) -> some View {
        HStack {
            Text(title).font(.system(size: 12)).foregroundStyle(Theme.text).frame(width: 90, alignment: .leading)
            Slider(value: Binding(get: { min(max(v, r.lowerBound), r.upperBound) }, set: set), in: r) { e in if !e { state.endEdit() } }
            Text(String(format: "%.1f", v)).font(.system(size: 11, design: .monospaced)).foregroundStyle(Theme.accentGlow).frame(width: 44)
        }
    }
    private func animRow(_ title: String, _ v: Double, _ r: ClosedRange<Double>, set: @escaping (Double) -> Void, key: @escaping () -> Void) -> some View {
        HStack(spacing: 4) {
            Button(action: key) { Image(systemName: "diamond").foregroundStyle(Theme.keyframe).frame(width: 28, height: 28) }
            slider(title, v, r, set)
        }
    }
}

/// Physics Studio: pick what falls and what's solid, set up the world, throw, then bake to normal keyframes.
/// Separates deformation from rigid body setup and baking.
struct PhysicsPanel: View {
    @ObservedObject var state: EditorState
    private enum Page: String, CaseIterable {
        case bodies = "Bodies", forces = "Forces", soft = "Soft Body", springs = "Springs", bake = "Bake"
    }
    @State private var page = Page.bodies
    @State private var settings = PhysicsSettings()
    @State private var dynamic: Set<UUID> = []
    @State private var obstacles: Set<UUID> = []
    @State private var running: Task<Void, Never>?
    @State private var initialized = false

    private var selection: PhysicsSelection {
        PhysicsSelection(state.project, moving: dynamic, solid: obstacles)
    }

    private func report(_ choices: PhysicsSelection) -> some View {
        let layers = state.project.layers.filter { choices.moving.contains($0.id) }
        return VStack(alignment: .leading, spacing: 6) {
            Text("\(layers.count) moving  ·  \(choices.solid.count) solid")
                .font(.caption.monospacedDigit()).foregroundStyle(Theme.textDim)
            if layers.isEmpty {
                Text("Choose an unlocked layer in Bodies.").font(.caption).foregroundStyle(Theme.textDim)
            }
            ForEach(layers) { layer in
                HStack {
                    Image(systemName: layer.content.symbol).foregroundStyle(Theme.accentGlow)
                    Text(layer.name).font(.subheadline.weight(.semibold)).lineLimit(1)
                    Spacer(minLength: 0)
                    if let parent = state.project.layers.first(where: { $0.id == layer.parentID }) {
                        Label(parent.name, systemImage: "link").lineLimit(1).font(.caption).foregroundStyle(Theme.textDim)
                    }
                }
                if let id = layer.artworkRigBoneID,
                   let owner = state.project.layers.first(where: { $0.id == layer.parentID }),
                   let bone = owner.artworkRig?.bones.first(where: { $0.id == id }) {
                    Text("Attached to \(owner.name) · \(bone.name). Keys stay relative to the bone.")
                        .font(.caption).foregroundStyle(Theme.textDim)
                }
            }
            if layers.contains(where: { $0.transform.positionFollow != nil || $0.transform.autoOrient }) {
                Text("Position follow or auto-orient stays active over baked motion. Disable it in Motion Path for a direct simulation.")
                    .font(.caption).foregroundStyle(Theme.warning)
            }
        }
    }

    @ViewBuilder private var springs: some View {
        let targets = state.springTargets
        if let layer = state.selectedLayer, let first = targets.first {
            let target = targets.first(where: { $0.0 == state.physicsTarget })?.0 ?? first.0
            HStack(spacing: 8) {
                Menu {
                    ForEach(targets, id: \.0) { choice in
                        Button { state.physicsTarget = choice.0 } label: {
                            if choice.0 == target { Label(choice.1, systemImage: "checkmark") }
                            else { Text(choice.1) }
                        }
                    }
                } label: {
                    HStack {
                        Text(targets.first(where: { $0.0 == target })?.1 ?? layer.name)
                            .lineLimit(1).truncationMode(.middle)
                        Spacer(minLength: 2)
                        Image(systemName: "chevron.up.chevron.down")
                    }
                    .font(.subheadline.weight(.semibold)).padding(.horizontal, 10)
                    .frame(minHeight: 44).background(Theme.raised, in: RoundedRectangle(cornerRadius: 9))
                }
                .accessibilityLabel("Spring Target")
                .accessibilityValue(targets.first(where: { $0.0 == target })?.1 ?? "")
                Button(target.studio == .rig ? "Rig Studio" : "Puppet") {
                    state.physicsTarget = target
                    state.panel = target.studio
                }
                .font(.subheadline.bold()).frame(minHeight: 44).foregroundStyle(Theme.accentGlow)
                .accessibilityIdentifier("physics-open-studio")
            }
            .foregroundStyle(Theme.text)
            LiveReader(live: state.live) { _ in
                PhysicsSpringControls(state: state, target: target).id(target)
            }
        } else if let layer = state.selectedLayer {
            Text("Add a movable pin or artwork bone to \(layer.name) to edit its local motion here.")
                .font(.subheadline).foregroundStyle(Theme.textDim)
            if layer.content != .text {
                TSButton(title: "Open Puppet", icon: "hand.point.up.braille") { state.panel = .puppet }
            }
            if state.usesArtworkRigStudio {
                TSButton(title: "Open Rig Studio", icon: "figure.arms.open") { state.panel = .rig }
            }
        } else {
            Text("Select an artwork layer to edit its springs.").font(.caption).foregroundStyle(Theme.textDim)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            let choices = selection
            PanelHeader(state: state, title: "Physics Studio", showKeyNav: false)
            TSSegmented(options: Page.allCases.map { ($0, $0.rawValue) }, selection: page, label: "Physics Studio") { page = $0 }
                .disabled(running != nil)
                .padding(.horizontal, 12).padding(.bottom, 6)
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    switch page {
                    case .springs:
                        springs
                    case .soft:
                        SoftPhysicsSection(state: state)
                    case .bodies:
                    group("Bodies", "Tap to cycle Falls, Solid and Off. Rig colliders stay solid unless set to fall. Springs edits local pins and bones.") {
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 2), spacing: 6) {
                            ForEach(state.project.layers.filter(PhysicsSelection.supports)) { l in
                                let mode = choices.moving.contains(l.id) ? 1 : (choices.solid.contains(l.id) ? 2 : 0)
                                Button {
                                    dynamic.remove(l.id)
                                    obstacles.remove(l.id)
                                    if (mode == 0 || l.isCollider && mode == 2) && !l.isLocked {
                                        dynamic.insert(l.id)
                                    } else if mode != 2 {
                                        obstacles.insert(l.id)
                                    }
                                    UISelectionFeedbackGenerator().selectionChanged()
                                } label: {
                                    HStack(spacing: 6) {
                                        Image(systemName: mode == 1 ? "arrow.down.circle.fill" : (mode == 2 ? "square.fill" : "circle.dashed"))
                                        VStack(alignment: .leading, spacing: 1) {
                                            Text(l.name).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                                            Text(mode == 1 ? "Falls" : (mode == 2 ? "Solid" : "Off")).font(.system(size: 10)).foregroundStyle(Theme.textDim)
                                        }
                                        Spacer(minLength: 0)
                                        if l.isLocked { Image(systemName: "lock.fill").font(.caption) }
                                        if l.isCollider { Image(systemName: "shield.fill").font(.caption) }
                                    }
                                    .padding(8).frame(minHeight: 44).contentShape(Rectangle())
                                    .background(RoundedRectangle(cornerRadius: 10).fill(mode == 0 ? Theme.raised : (mode == 1 ? Theme.accent.opacity(0.4) : Theme.warning.opacity(0.35))))
                                    .foregroundStyle(Theme.text)
                                }
                                .buttonStyle(.plain)
                                .disabled(l.isLocked && l.isCollider)
                            }
                        }
                        slider("Bounciness", $settings.bounciness, 0...1)
                        slider("Friction", $settings.friction, 0...1)
                        slider("Air Drag", $settings.airDrag, 0...0.5)
                    }
                    case .forces:
                    report(choices)
                    group("World", nil) {
                        slider("Gravity", $settings.gravity, -3000...5000)
                        HStack(spacing: 6) {
                            toggleTile("Floor", "rectangle.bottomhalf.filled", $settings.floor)
                            toggleTile("Walls", "rectangle.split.3x1", $settings.walls)
                            toggleTile("Ceiling", "rectangle.tophalf.filled", $settings.ceiling)
                        }
                    }
                    group("Throw & Wind", nil) {
                        slider("Throw X", Binding(get: { settings.launch.x }, set: { settings.launch.x = $0 }), -3000...3000)
                        slider("Throw Y", Binding(get: { settings.launch.y }, set: { settings.launch.y = $0 }), -4000...2000)
                        slider("Spin °/s", $settings.spin, -1440...1440)
                        slider("Wind X", Binding(get: { settings.wind.x }, set: { settings.wind.x = $0 }), -3000...3000)
                        slider("Wind Y", Binding(get: { settings.wind.y }, set: { settings.wind.y = $0 }), -3000...3000)
                        Toggle("Keep current motion (keyframed speed carries on)", isOn: $settings.keepMotion)
                            .tint(Theme.accent).foregroundStyle(Theme.text).font(.system(size: 13))
                    }
                    case .bake:
                    group("Rigid Body Bake", "Replaces layer position and rotation keys from the playhead. Linked layers keep their parent. To bake pin or bone motion, use Bake to Keys in Springs.") {
                        report(choices)
                        slider("Duration s", $settings.duration, 0.5...10)
                        slider("Accuracy", Binding(get: { Double(settings.substeps) }, set: { settings.substeps = Int($0.rounded()) }), 1...32)
                        Button {
                            if let running {
                                running.cancel()
                            } else {
                                let jobSettings = settings
                                running = Task { @MainActor in
                                    await state.bakePhysicsInBackground(choices, settings: jobSettings)
                                    running = nil
                                }
                            }
                        } label: {
                            Label(running == nil ? "Simulate & Bake Keyframes" : "Cancel Simulation",
                                  systemImage: running == nil ? "play.circle.fill" : "stop.circle.fill")
                                .font(.system(size: 14, weight: .bold))
                                .frame(maxWidth: .infinity, minHeight: 44)
                                .background(RoundedRectangle(cornerRadius: 12).fill(choices.moving.isEmpty ? Theme.raised : Theme.accent))
                                .foregroundStyle(.white)
                        }
                        .buttonStyle(.plain)
                        .disabled(choices.moving.isEmpty && running == nil)
                    }
                    }
                }
                .padding(.horizontal, 12).padding(.bottom, 14)
            }
            .id(page)
            .accessibilityIdentifier("physics-studio-scroll")
        }
        .onAppear {
            guard !initialized else { return }
            initialized = true
            if state.physicsTarget != nil { page = .springs }
            if let layer = state.selectedLayer, PhysicsSelection.supports(layer), !layer.isLocked, !layer.isCollider {
                dynamic.insert(layer.id)
            }
        }
        .onChange(of: page) { _, value in
            if value == .springs, state.physicsTarget == nil { state.physicsTarget = state.springTargets.first?.0 }
        }
        .onDisappear { running?.cancel() }
    }

    private func group<C: View>(_ title: String, _ hint: String?, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            TSSection(title: title)
            if let hint { Text(hint).font(.caption).foregroundStyle(Theme.textDim) }
            content()
        }
    }

    private func toggleTile(_ title: String, _ icon: String, _ on: Binding<Bool>) -> some View {
        Button { on.wrappedValue.toggle() } label: {
            VStack(spacing: 3) {
                Image(systemName: icon).font(.system(size: 15, weight: .semibold))
                Text(title).font(.system(size: 11, weight: .semibold))
            }
            .frame(maxWidth: .infinity, minHeight: 48)
            .background(RoundedRectangle(cornerRadius: 10).fill(on.wrappedValue ? Theme.accent.opacity(0.35) : Theme.raised))
            .foregroundStyle(on.wrappedValue ? Theme.accentGlow : Theme.text)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
    }

    private func slider(_ title: String, _ v: Binding<Double>, _ r: ClosedRange<Double>) -> some View {
        HStack {
            Text(title).font(.system(size: 12)).foregroundStyle(Theme.text).frame(width: 86, alignment: .leading)
            ValueScrubber(value: v.wrappedValue, range: r, onChange: { v.wrappedValue = $0 })
                .disabled(running != nil)
        }
    }
}

extension UTType {
    static let usdzModel = UTType(filenameExtension: "usdz") ?? .data
    static let objModel = UTType(filenameExtension: "obj") ?? .data
}
