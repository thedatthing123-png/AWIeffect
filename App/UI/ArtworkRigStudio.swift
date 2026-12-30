import SwiftUI
import simd

struct ArtworkRigStudio: View {
    @ObservedObject var state: EditorState
    let layer: Layer
    private enum Mode: String, CaseIterable { case setup = "Setup", weights = "Weights", animate = "Animate", controls = "Controls", dynamics = "Dynamics" }
    @State private var mode: Mode = .setup
    @State private var brush: BoneWeightBrush = .paint
    @State private var weightRadius = 40.0
    @State private var bindRadius = 90.0
    @State private var local = true
    @State private var showMessage = false
    @State private var message = ""
    @State private var editingStart = false
    @State private var namingBone = false
    @State private var boneDraft = ""
    @State private var recordPad = false
    @State private var padTake: MotionPadTake?
    @State private var controllerTake: MotionPadTake?
    @State private var recordControl = false

    private var rig: ArtworkRig { layer.artworkRig ?? ArtworkRig() }
    private var start: Vec2? { state.artworkRigDraftStart }
    private var selectedID: UUID? { state.artworkRigSelectedBone }
    private var selected: ArtworkBone? { rig.bones.first { $0.id == selectedID } }

    var body: some View {
        VStack(spacing: 0) {
            PanelHeader(state: state, title: "Rig Studio", showKeyNav: false)
            ScrollView {
                VStack(alignment: .leading, spacing: 7) {
                    TSSegmented(options: Mode.allCases.map { ($0, $0.rawValue) }, selection: mode, label: "Rig Studio") { mode = $0 }
                    if !rig.bones.isEmpty {
                        HStack(spacing: 4) {
                            boneRail
                            if let bone = selected {
                                Button {
                                    boneDraft = bone.name
                                    namingBone = true
                                } label: {
                                    Image(systemName: "pencil").frame(width: 44, height: 44)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("Rename Bone")
                                .disabled(layer.isLocked)
                                .alert("Rename Bone", isPresented: $namingBone) {
                                    TextField("Bone name", text: $boneDraft)
                                    Button("Cancel", role: .cancel) {}
                                    Button("Rename") {
                                        let name = boneDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                                        guard !name.isEmpty, name != bone.name else { return }
                                        changeBone(bone.id, "Rename Bone") { $0.name = name }
                                    }
                                    .disabled(boneDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                                }
                            }
                        }
                    }
                    switch mode {
                    case .setup:
                        Text("Place a start and end on the artwork, then bind it to the bones.")
                            .font(.caption).foregroundStyle(Theme.textDim)
                        setupControls
                    case .weights: weightControls
                    case .dynamics: dynamicsControls
                    case .controls:
                        LiveReader(live: state.live) { live in
                            let liveRig = live?.layers.first(where: { $0.id == layer.id })?.artworkRig ?? rig
                            controllerControls(liveRig)
                        }
                    case .animate:
                        LiveReader(live: state.live) { live in
                            let poseRig = live?.layers.first(where: { $0.id == layer.id })?.artworkRig ?? rig
                            poseControls(poseRig)
                        }
                    }
                }.padding(.horizontal, 12).padding(.vertical, 6)
            }
        }
        .onAppear {
            state.rigCursor = .zero
            if case .bone(let id) = state.physicsTarget, let bone = rig.bones.first(where: { $0.id == id }) {
                select(bone, atStart: false)
                mode = .dynamics
            } else if let bone = rig.bones.first { select(bone, atStart: false) }
        }
        .onChange(of: brush) { _, value in state.artworkRigBrush = value }
        .onChange(of: weightRadius) { _, value in state.artworkRigBrushRadius = value }
        .onChange(of: mode) { _, value in
            state.artworkRigDraftStart = nil
            state.artworkRigWeightBone = value == .weights ? selectedID : nil
            state.artworkRigAnimating = value == .animate || value == .dynamics || value == .controls
            state.artworkRigSettingUp = value == .setup
        }
        .onDisappear {
            state.artworkRigWeightBone = nil
            state.artworkRigSelectedBone = nil
            state.artworkRigDraftStart = nil
            state.artworkRigAnimating = false
            state.artworkRigSettingUp = true
        }
        .alert("Rig Studio", isPresented: $showMessage) { Button("OK", role: .cancel) {} } message: { Text(message) }
    }

    @ViewBuilder private func controllerControls(_ rig: ArtworkRig) -> some View {
        if let controller = rig.controller {
            let time = state.currentTime
            let point = controller.position.value(at: time)
            HStack(spacing: 6) {
                TextField("Control Name", text: Binding(get: { controller.name }, set: { name in
                    update("Rename Rig Control") { $0.controller?.name = String(name.prefix(48)) }
                })).font(.subheadline.weight(.semibold)).padding(8)
                    .background(Theme.surface, in: RoundedRectangle(cornerRadius: 8))
                KeyframeDiamond(filled: controller.position.hasKeyframe(at: time), animated: controller.position.isAnimated) {
                    update("Key Rig Control") { $0.controller?.position.toggleKeyframe(at: time) }
                }.accessibilityLabel("Key Rig Control X/Y")
                Button("Center") { setControllerPoint(.zero) }.frame(minHeight: 44)
                controlGraphButton("Look Graph", channel: "xy", animated: controller.position.isAnimated)
            }
            HStack {
                NumberField(value: point.x, label: "X", step: 1) { setControllerPoint(Vec2($0, point.y)) }
                NumberField(value: point.y, label: "Y", step: 1) { setControllerPoint(Vec2(point.x, $0)) }
            }
            SwipePad(hint: recordControl ? "Record both axes from the playhead" : "Swipe to drive bound bones",
                     gain: 200, steady: true, minimumHeight: 66) { delta in
                let live = state.live.project ?? state.project
                let old = live.layers.first(where: { $0.id == layer.id })?.artworkRig?.controller?.position.value(at: time) ?? point
                let next = limitedControlPoint(old + Vec2(Double(delta.width), Double(delta.height)))
                controllerTake?.add(next)
                setControllerPoint(next)
            } begin: {
                if recordControl { controllerTake = MotionPadTake(track: controller.position, start: time) }
                state.beginPanelGesture(recordControl ? "Record Rig Control" : "Move Rig Control")
            } end: {
                if let take = controllerTake {
                    let keys = take.keys(through: layer.outPoint, fps: state.project.fps) ?? take.track
                    update("Record Rig Control") { $0.controller?.position = keys }
                }
                controllerTake = nil
                state.endPanelGesture()
            }
            Toggle("Record Control Motion", isOn: $recordControl).tint(Theme.accent)
            expressionControl(controller, at: time)
            if let bone = rig.bones.first(where: { $0.id == selectedID }) {
                TSSection(title: bone.name)
                TSToggleRow(title: "Bind Selected Bone", isOn: bone.controllerBinding != nil) { enabled in
                    changeBone(bone.id, "Bind Rig Control") { $0.controllerBinding = enabled ? ArtworkRigBinding(turnX: 25) : nil }
                }
                if let binding = bone.controllerBinding {
                    bindingRow("Turn at X", value: binding.turnX, unit: "°", range: -180...180, bone: bone.id, path: \.turnX)
                    bindingRow("Turn at Y", value: binding.turnY, unit: "°", range: -180...180, bone: bone.id, path: \.turnY)
                    bindingRow("Travel X", value: binding.moveX, unit: "px", range: -500...500, bone: bone.id, path: \.moveX)
                    bindingRow("Travel Y", value: binding.moveY, unit: "px", range: -500...500, bone: bone.id, path: \.moveY)
                    if controller.expression != nil { expressionBindings(binding, bone: bone.id) }
                    TSToggleRow(title: "Gentle Response at Center", isOn: binding.ease) { enabled in
                        changeBone(bone.id, "Rig Control Response") { $0.controllerBinding?.ease = enabled }
                    }
                }
            }
        } else {
            TSButton(title: "Add X/Y Control", icon: "dot.scope", filled: true) {
                update("Add Rig Control") { $0.controller = ArtworkRigController() }
            }.disabled(rig.bones.isEmpty || layer.isLocked)
            Text("Bind multiple bones to one pad and set how far each bone moves or turns.")
                .font(.caption).foregroundStyle(Theme.textDim)
        }
    }

    private func expressionControl(_ controller: ArtworkRigController, at time: Double) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if let track = controller.expression {
                TextField("Expression Name", text: Binding(get: { controller.expressionName ?? "Blink" }, set: { name in
                    update("Rename Rig Expression") { $0.controller?.expressionName = String(name.prefix(48)) }
                }))
                .font(.subheadline.weight(.semibold)).padding(8)
                .background(Theme.stage, in: RoundedRectangle(cornerRadius: 8))
                TSNumberRow(title: controller.expressionName ?? "Blink", value: track.value(at: time),
                            range: 0...100, step: 1, unit: "%",
                            key: (track.hasKeyframe(at: time), track.isAnimated, {
                                update("Key Rig Expression") { $0.controller?.expression?.toggleKeyframe(at: time) }
                            }), onBegin: { state.beginPanelGesture("Rig Expression") },
                            onChange: { value in
                                update("Rig Expression") { $0.controller?.expression?.set(value, at: time) }
                            }, onEnd: state.endPanelGesture)
                controlGraphButton("Expression Graph", channel: "expression", animated: track.isAnimated)
            } else {
                TSButton(title: "Add Expression Channel", icon: "eye") {
                    update("Add Rig Expression") { $0.controller?.expression = Animated(0) }
                }
            }
        }
        .padding(8).background(Theme.panel, in: RoundedRectangle(cornerRadius: 10))
    }

    private func controlGraphButton(_ title: String, channel: String, animated: Bool) -> some View {
        TSIconButton(icon: "point.topleft.down.curvedto.point.bottomright.up", label: title) {
            state.openInspectorGraph(.lane(GraphTarget(layerID: layer.id, laneID: "artworkRig.control.\(channel)")))
        }.disabled(!animated)
    }

    private func expressionBindings(_ binding: ArtworkRigBinding, bone: UUID) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            let channels: [(String, Double?, ClosedRange<Double>, WritableKeyPath<ArtworkRigBinding, Double?>)] = [
                ("Vertical Scale Δ", binding.expressionScaleY, -97...200, \.expressionScaleY),
                ("Vertical Travel", binding.expressionMoveY, -500...500, \.expressionMoveY)
            ]
            ForEach(channels.indices, id: \.self) { index in
                let (name, value, range, property) = channels[index]
                TSNumberRow(title: name, value: value ?? 0, range: range, step: 0.1, unit: index == 0 ? "%" : "px",
                            onBegin: { state.beginPanelGesture("Bind Rig Expression") },
                            onChange: { value in
                                changeBone(bone, "Bind Rig Expression") { $0.controllerBinding?[keyPath: property] = value }
                            }, onEnd: state.endPanelGesture)
            }
        }
    }

    private func bindingRow(_ title: String, value: Double, unit: String, range: ClosedRange<Double>,
                            bone: UUID, path: WritableKeyPath<ArtworkRigBinding, Double>) -> some View {
        TSNumberRow(title: title, value: value, range: range, step: 0.1, unit: unit,
                    onBegin: { state.beginEdit("Rig Control Binding") },
                    onChange: { value in changeBone(bone, "Rig Control Binding") { $0.controllerBinding?[keyPath: path] = value } },
                    onEnd: state.endEdit)
    }

    private func limitedControlPoint(_ point: Vec2) -> Vec2 {
        Vec2(min(100, max(-100, point.x)), min(100, max(-100, point.y)))
    }

    private func setControllerPoint(_ point: Vec2) {
        let time = state.currentTime
        update("Move Rig Control") { $0.controller?.position.set(limitedControlPoint(point), at: time) }
    }

    @ViewBuilder private var dynamicsControls: some View {
        if let bone = selected {
            PhysicsSpringControls(state: state, target: .bone(bone.id))
            if rig.bones.contains(where: { $0.parentID == bone.id }) {
                ArtworkChainControls(state: state, layer: layer, bone: bone)
                    .id(bone.id)
            }
        } else {
            Text("Select a bone to tune follow-through.").font(.caption).foregroundStyle(Theme.textDim)
        }
    }

    private var boneRail: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 6) {
                ForEach(rig.bones) { bone in
                    let active = bone.id == selectedID
                    let parent = rig.bones.first { $0.id == bone.parentID }?.name
                    Button { select(bone, atStart: false) } label: {
                        HStack(spacing: 5) {
                            Image(systemName: bone.parentID == nil ? "scope" : "link")
                                .foregroundStyle(active ? Theme.playhead : Theme.textDim)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(bone.name).font(.caption.weight(.semibold))
                                Text(parent ?? "Root").font(.caption2).foregroundStyle(Theme.textDim)
                            }
                        }
                        .foregroundStyle(Theme.text)
                        .padding(.horizontal, 9)
                        .frame(minHeight: 44)
                        .background(active ? Theme.raised : Theme.surface, in: RoundedRectangle(cornerRadius: 8))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(bone.name)
                    .accessibilityValue(parent ?? "Root")
                    .accessibilityAddTraits(active ? .isSelected : [])
                }
            }
        }
        .scrollIndicators(.hidden)
    }

    private var setupControls: some View {
        VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        NumberField(value: state.rigCursor.x, label: "X", step: 0.1) { setCursor(Vec2($0, state.rigCursor.y)) }
                        NumberField(value: state.rigCursor.y, label: "Y", step: 0.1) { setCursor(Vec2(state.rigCursor.x, $0)) }
                    }
                    SwipePad(hint: "Position crosshair on the artwork",
                             gain: max(1, layer.size.value(at: state.currentTime).x), steady: true) { delta in
                        setCursor(nudgedCursor(delta))
                    } begin: { if selectedID != nil { state.beginEdit("Place Bone Endpoint") } }
                      end: { state.endEdit() }
                    HStack {
                        Button(start == nil ? "Add Bone" : "Place Endpoint") { place() }
                            .frame(minHeight: 44)
                        if start != nil {
                            Button("Cancel") { state.artworkRigDraftStart = nil }.frame(minHeight: 44)
                        } else if let selected {
                            Button(editingStart ? "Edit End" : "Edit Start") {
                                select(selected, atStart: !editingStart)
                            }.frame(minHeight: 44)
                            Spacer()
                            Menu {
                                Button("Make Root") { changeParent(of: selected.id, to: nil) }
                                ForEach(rig.bones.filter { rig.canParent(selected.id, to: $0.id) }) { candidate in
                                    Button(candidate.name) { changeParent(of: selected.id, to: candidate.id) }
                                }
                            } label: { Label("Set Parent", systemImage: "link").frame(minHeight: 44) }
                        }
                    }
                    if let bone = selected, start == nil {
                        Menu {
                            ForEach(state.project.layers.filter { state.canAttachToArtworkRig($0, owner: layer.id) }) { item in
                                Button(item.name) { state.attachArtworkLayer(item.id, owner: layer.id, bone: bone.id) }
                            }
                        } label: {
                            Label("Attach Layer", systemImage: "link.badge.plus").frame(minHeight: 44)
                        }
                        ForEach(state.project.layers.filter { $0.parentID == layer.id && $0.artworkRigBoneID == bone.id }) { prop in
                            Menu {
                                Button("Release to Artwork") { state.switchArtworkAttachment(prop.id, owner: layer.id, to: nil) }
                                Section("Bind to Another Bone") {
                                    ForEach(rig.bones.filter { $0.id != bone.id }) { other in
                                        Button(other.name) { state.switchArtworkAttachment(prop.id, owner: layer.id, to: other.id) }
                                    }
                                }
                            } label: {
                                Label(prop.name, systemImage: "link").lineLimit(1).frame(minHeight: 44)
                            }
                            .disabled(prop.isLocked)
                        }
                    }
                    if !rig.bones.isEmpty {
                        TSButton(title: rig.mesh == nil ? "Bind Artwork" : "Rebind Artwork",
                                 icon: "point.3.connected.trianglepath.dotted") { bindArtwork() }
                    }
        }
    }

    private var weightControls: some View {
        VStack(alignment: .leading, spacing: 8) {
            let mesh = rig.mesh
            TSSegmented(options: [(true, "Local Bind"), (false, "Whole Layer")], selection: local, label: "Bind Coverage") { local = $0 }
            if local {
                ValueScrubber(value: bindRadius, range: 4...1200, step: 1, unit: " px",
                              onChange: { bindRadius = $0 })
                    .accessibilityLabel("Bind Radius")
            }
            TSButton(title: mesh == nil ? "Bind Artwork" : "Rebind Artwork", icon: "point.3.connected.trianglepath.dotted") {
                bindArtwork()
            }
            .disabled(rig.bones.isEmpty)
            if let mesh {
                ValueScrubber(value: (mesh.amount ?? 1) * 100, range: 0...100, step: 1, unit: "%",
                              onBegin: { state.beginEdit("Deformation") },
                              onChange: { v in update("Deformation") { $0.mesh?.amount = v / 100 } },
                              onEnd: { state.endEdit() })
                    .accessibilityLabel("Deformation Amount")
                if let id = selectedID, mesh.boneIDs.contains(id) {
                    TSSegmented(options: BoneWeightBrush.allCases.map { ($0, $0.rawValue) }, selection: brush, label: "Weight Brush") { brush = $0 }
                    ValueScrubber(value: weightRadius, range: 4...300, step: 1, unit: " px", onChange: { weightRadius = $0 })
                        .accessibilityLabel("Weight Brush Radius")
                    SwipePad(hint: "Move weight brush", gain: max(1, layer.size.value(at: state.currentTime).x), steady: true) {
                        state.rigCursor = nudgedCursor($0)
                    }
                    TSButton(title: "\(brush.rawValue) Weights Here", icon: "paintbrush.pointed") {
                        update("Brush Bone Weights") { rig in
                            guard let index = rig.mesh?.boneIDs.firstIndex(of: id) else { return }
                            _ = rig.mesh?.paint([BoneWeightDab(center: state.rigCursor, amount: 0.75)], selected: index,
                                                radius: weightRadius, mode: brush)
                        }
                    }
                    TSToggleRow(title: "Lock Bone Weights", isOn: mesh.lockedBoneIDs?.contains(id) ?? false) { locked in
                        update("Lock Bone Weights") { rig in
                            var ids = Set(rig.mesh?.lockedBoneIDs ?? [])
                            if locked { ids.insert(id) } else { ids.remove(id) }
                            rig.mesh?.lockedBoneIDs = ids.sorted { $0.uuidString < $1.uuidString }
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder private func poseControls(_ poseRig: ArtworkRig) -> some View {
        let time = state.currentTime
        if let bone = poseRig.bones.first(where: { $0.id == selectedID }) {
            let ik = poseRig.constraint(on: bone.id)
            posePad(bone.id, movesIK: ik != nil)
            if let ik {
                let target = ik.target.value(at: time)
                HStack {
                    NumberField(value: target.x, label: "IK X", step: 0.1) { state.moveArtworkIK(layer.id, bone: bone.id, x: $0, y: nil) }
                    NumberField(value: target.y, label: "IK Y", step: 0.1) { state.moveArtworkIK(layer.id, bone: bone.id, x: nil, y: $0) }
                    KeyframeDiamond(filled: ik.target.hasKeyframe(at: time), animated: ik.target.isAnimated) {
                        update("Key IK Target") { $0.editIK(on: bone.id) { $0.target.toggleKeyframe(at: time) } }
                    }
                    .accessibilityLabel("Key IK Target")
                }
            } else {
                Text("Bone Position").font(.caption.weight(.semibold)).foregroundStyle(Theme.textDim)
                posePosition(bone, at: time)
            }
            let angle = bone.rotation ?? Animated(0)
            TSNumberRow(title: "Rotation", value: angle.value(at: time), range: -360...360, step: 0.1, unit: "deg",
                        allowBeyond: true, key: (angle.hasKeyframe(at: time), angle.isAnimated, {
                changeBone(bone.id, "Key Bone Rotation") { item in
                    var track = item.rotation ?? Animated(0)
                    track.toggleKeyframe(at: time)
                    item.rotation = track
                }
            }), onBegin: { state.beginEdit("Rotate Bone") }, onChange: { value in
                changeBone(bone.id, "Rotate Bone") { item in
                    var track = item.rotation ?? Animated(0)
                    track.set(value, at: time)
                    item.rotation = track
                }
            }, onEnd: { state.endEdit() })
            if ik == nil {
                if bone.parentID != nil { addIKControl(bone, at: time) }
            } else {
                posePosition(bone, at: time)
            }
        }
        if let id = selectedID, let ik = poseRig.constraint(on: id) {
            TSNumberRow(title: "IK Mix", value: ik.mix.value(at: time), range: 0...100, step: 1, unit: "%",
                        key: (ik.mix.hasKeyframe(at: time), ik.mix.isAnimated, {
                update("Key IK Mix") { $0.editIK(on: id) { $0.mix.toggleKeyframe(at: time) } }
            }), onBegin: { state.beginEdit("IK Mix") },
               onChange: { v in update("IK Mix") { $0.editIK(on: id) { $0.mix.set(v, at: time) } } },
               onEnd: { state.endEdit() })
            TSNumberRow(title: "Stretch Limit", value: ik.stretchLimit * 100, range: 100...200, step: 1, unit: "%",
                        onBegin: { state.beginEdit("Stretch Limit") },
                        onChange: { v in update("Stretch Limit") { $0.editIK(on: id) { $0.stretchLimit = v / 100 } } },
                        onEnd: { state.endEdit() })
            TSToggleRow(title: "Flip Bend", isOn: ik.flipped) { value in
                update("Flip IK Bend") { $0.editIK(on: id) { $0.flipped = value } }
            }
            Button("Remove IK") { update("Remove IK") { $0.constraints?.removeAll { $0.tipBoneID == id } } }.frame(minHeight: 44)
        }
        if let bone = selected { poseKeys(for: bone) }
    }

    private func posePosition(_ bone: ArtworkBone, at time: Double) -> some View {
        let offset = bone.offset ?? Animated(Vec2.zero)
        let value = offset.value(at: time)
        return HStack {
            NumberField(value: value.x, label: "X", step: 0.1) { setOffset(bone.id, x: $0, y: nil) }
            NumberField(value: value.y, label: "Y", step: 0.1) { setOffset(bone.id, x: nil, y: $0) }
            KeyframeDiamond(filled: offset.hasKeyframe(at: time), animated: offset.isAnimated) {
                changeBone(bone.id, "Key Bone Position") { item in
                    var track = item.offset ?? Animated(Vec2.zero)
                    track.toggleKeyframe(at: time)
                    item.offset = track
                }
            }
            .accessibilityLabel("Key Bone Position")
        }
    }

    private func posePad(_ id: UUID, movesIK: Bool) -> some View {
        let title = movesIK ? "Move IK Target" : "Move Bone"
        return VStack(alignment: .leading, spacing: 4) {
        SwipePad(hint: recordPad ? "Swipe to record X/Y from the playhead" : (movesIK ? "Swipe to move the IK target" : "Swipe to move the selected bone"),
                        gain: max(1, layer.size.value(at: state.currentTime).x), steady: true, minimumHeight: 66) { delta in
            let time = state.currentTime
            guard let projection = state.displayPlacement(of: layer.id),
                  let current = (state.live.project ?? state.project).layers.first(where: { $0.id == layer.id })?.artworkRig,
                  let bone = current.bones.first(where: { $0.id == id }) else { return }
            if movesIK, let ik = current.constraint(on: id) {
                let point = ik.target.value(at: time)
                guard let next = nudged(point, by: delta, projection: projection, artworkProjection: projection) else { return }
                padTake?.add(next)
                state.moveArtworkIK(layer.id, bone: id, x: next.x, y: next.y)
            } else if !movesIK {
                let frames = current.pose(at: time)
                let parent = bone.parentID.flatMap { frames[$0]?.matrix } ?? matrix_identity_double3x3
                let origin = bone.start + (bone.offset?.value(at: time) ?? .zero)
                guard let next = nudged(origin, by: delta, projection: projection * parent, artworkProjection: projection) else { return }
                let offset = next - bone.start
                padTake?.add(offset)
                setOffset(id, x: offset.x, y: offset.y)
            }
        } begin: {
            if recordPad, let bone = rig.bones.first(where: { $0.id == id }) {
                let track = movesIK ? rig.constraint(on: id)?.target : (bone.offset ?? Animated(.zero))
                if let track { padTake = MotionPadTake(track: track, start: state.currentTime) }
            }
            state.beginPanelGesture(recordPad ? "Record Rig Motion" : title)
        } end: {
            if let take = padTake {
                let keys = take.keys(through: layer.outPoint, fps: state.project.fps) ?? take.track
                if movesIK {
                    update("Record IK Target") { $0.editIK(on: id) { $0.target = keys } }
                } else {
                    changeBone(id, "Record Bone Offset") { $0.offset = keys }
                }
            }
            padTake = nil
            state.endPanelGesture()
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityIdentifier(movesIK ? "artwork-rig-ik-pad" : "artwork-rig-bone-pad")
        Toggle("Record Pad Motion", isOn: $recordPad).tint(Theme.accent)
        }
        .disabled(layer.isLocked)
    }

    @ViewBuilder private func addIKControl(_ bone: ArtworkBone, at time: Double) -> some View {
        let roots = rig.validIKRoots(for: bone.id)
        if roots.count > 1 {
            Menu {
                ForEach(roots) { root in
                    Button("From " + root.name) { addIK(bone, root: root.id, at: time) }
                }
            } label: {
                Label("Add IK Target", systemImage: "scope").frame(minHeight: 44)
            }
        } else {
            TSButton(title: "Add IK Target", icon: "scope") { addIK(bone, root: roots.first?.id, at: time) }
        }
    }

    private func addIK(_ bone: ArtworkBone, root: UUID?, at time: Double) {
        var added = false
        update("Add IK Target") { added = $0.enableIK(on: bone.id, root: root, time: time) }
        if !added { report("Use a connected chain with endpoints touching and choose bones free of other IK targets.") }
    }

    @ViewBuilder private func poseKeys(for bone: ArtworkBone) -> some View {
        let ik = rig.constraint(on: bone.id)
        let tracks = [bone.rotation?.keyframeTimes, bone.offset?.keyframeTimes, ik?.target.keyframeTimes, ik?.mix.keyframeTimes]
        let keys = Set(tracks.compactMap { $0 }.flatMap { $0 }).sorted()
        if !keys.isEmpty {
            ScrollView(.horizontal) {
                HStack(spacing: 8) {
                    ForEach(keys, id: \.self) { time in
                        Button { state.seek(time) } label: {
                            Label(String(format: "%.2fs", time), systemImage: "diamond.fill")
                                .font(.caption.monospacedDigit()).frame(minHeight: 44)
                        }
                    }
                }
            }
            .accessibilityLabel("Bone Keyframes")
            let graphs = [("rotation", "Rotation"), ("position", "Position"), ("target", "IK Target"), ("mix", "IK Mix")]
            ScrollView(.horizontal) {
                HStack(spacing: 12) {
                    ForEach(Array(graphs.enumerated()), id: \.offset) { index, graph in
                        if tracks[index]?.isEmpty == false {
                            Button { state.openInspectorGraph(.lane(GraphTarget(layerID: layer.id, laneID: "artworkRig.\(bone.id).\(graph.0)"))) } label: {
                                Label(graph.1, systemImage: "chart.xyaxis.line").frame(minHeight: 44)
                            }
                        }
                    }
                }
            }
            .accessibilityLabel("Bone Graphs")
        }
    }

    private func report(_ text: String) { message = text; showMessage = true }

    private func bindArtwork() {
        state.bindArtworkRig(layer, radius: local ? bindRadius : nil)
    }

    private func setOffset(_ id: UUID, x: Double?, y: Double?) {
        let time = state.currentTime
        changeBone(id, "Move Bone") { bone in
            var track = bone.offset ?? Animated(Vec2.zero)
            let value = track.value(at: time)
            track.set(Vec2(x ?? value.x, y ?? value.y), at: time)
            bone.offset = track
        }
    }

    private func changeBone(_ id: UUID, _ label: String, _ change: (inout ArtworkBone) -> Void) {
        update(label) { rig in
            guard let index = rig.bones.firstIndex(where: { $0.id == id }) else { return }
            change(&rig.bones[index])
        }
    }

    private func select(_ bone: ArtworkBone, atStart: Bool) {
        state.artworkRigDraftStart = nil
        state.artworkRigSelectedBone = bone.id
        state.artworkRigWeightBone = mode == .weights ? bone.id : nil
        editingStart = atStart
        state.rigCursor = atStart ? bone.start : bone.end
    }

    private func setCursor(_ point: Vec2) {
        guard point.x.isFinite, point.y.isFinite else { return }
        if let selected, start == nil {
            let opposite = editingStart ? selected.end : selected.start
            guard hypot(point.x - opposite.x, point.y - opposite.y) >= 0.1 else { return }
            update("Place Bone Endpoint") { rig in
                guard let index = rig.bones.firstIndex(where: { $0.id == selected.id }) else { return }
                if editingStart { rig.bones[index].start = point }
                else { rig.bones[index].end = point }
            }
        }
        state.rigCursor = point
    }

    private func nudgedCursor(_ delta: CGSize) -> Vec2 {
        let cursor = state.rigCursor
        guard let projection = state.displayPlacement(of: layer.id) else { return cursor }
        return nudged(cursor, by: delta, projection: projection, artworkProjection: projection) ?? cursor
    }

    private func nudged(_ cursor: Vec2, by delta: CGSize, projection: simd_double3x3,
                        artworkProjection: simd_double3x3) -> Vec2? {
        let step = Vec2(Double(delta.width), Double(delta.height))
        guard step != .zero, abs(projection.determinant) > 1e-10, abs(artworkProjection.determinant) > 1e-10,
              let point = LayerPlacement.projected(cursor, by: projection),
              let artworkPoint = LayerPlacement.projected(point, by: artworkProjection.inverse),
              let sample = LayerPlacement.projected(artworkPoint + Vec2(1, 0), by: artworkProjection) else { return nil }
        let unit = hypot(sample.x - point.x, sample.y - point.y)
        return LayerPlacement.projected(point + step * unit, by: projection.inverse)
    }

    private func place() {
        guard let start else {
            guard rig.bones.count < 128 else { return }
            state.artworkRigDraftStart = state.rigCursor
            return
        }
        state.addArtworkBone(layer.id, from: start, to: state.rigCursor)
        editingStart = false
    }

    private func changeParent(of bone: UUID, to parent: UUID?) {
        update("Parent Artwork Bone") { $0.reparent(bone, to: parent, at: state.currentTime) }
    }

    private func update(_ title: String, _ change: (inout ArtworkRig) -> Void) {
        state.mutate(title) { project in
            guard let index = project.layers.firstIndex(where: { $0.id == layer.id }),
                  !project.layers[index].isLocked else { return }
            var rig = project.layers[index].artworkRig ?? ArtworkRig()
            change(&rig)
            project.layers[index].artworkRig = rig
        }
    }
}

struct ArtworkRigOverlay: View {
    @ObservedObject var state: EditorState
    let layer: Layer
    let fit: CGRect
    @GestureState private var draggingIK = false
    @State private var editingIK = false
    @GestureState private var painting = false
    @State private var lastDab: Vec2?
    @GestureState private var sketch: Vec2? = nil

    var body: some View {
        if let placement = state.displayPlacement(of: layer.id), fit.width > 0 {
            let scale = Double(fit.width) / Double(max(1, state.project.width))
            let rig = state.canvasProject.layers.first(where: { $0.id == layer.id })?.artworkRig
            let time = state.currentTime
            let animating = state.artworkRigAnimating
            let frames = animating ? rig?.pose(at: time) ?? [:] : [:]
            let ik = animating ? state.artworkRigSelectedBone.flatMap { rig?.constraint(on: $0) } : nil
            let weightBone = state.artworkRigWeightBone
            let cursor = state.rigCursor
            let draft = state.artworkRigDraftStart
            let selected = state.artworkRigSelectedBone
            let screen: (Vec2) -> CGPoint? = { value in
                LayerPlacement.projected(value, by: placement).map {
                    CGPoint(x: fit.minX + CGFloat($0.x * scale), y: fit.minY + CGFloat($0.y * scale))
                }
            }
            ZStack {
                Canvas { context, _ in
                    func line(_ a: CGPoint, _ b: CGPoint, color: Color) {
                        var path = Path()
                        path.move(to: a); path.addLine(to: b)
                        context.stroke(path, with: .color(.black), lineWidth: 5)
                        context.stroke(path, with: .color(color), lineWidth: 2)
                    }
                    for bone in rig?.bones ?? [] {
                        let pose = frames[bone.id] ?? .identity
                        guard let a = screen(pose.apply(bone.start)), let b = screen(pose.apply(bone.end)) else { continue }
                        line(a, b, color: bone.id == (weightBone ?? selected) ? Theme.warning : Theme.accentGlow)
                        for joint in [a, b] {
                            context.fill(Path(ellipseIn: CGRect(x: joint.x-4, y: joint.y-4, width: 8, height: 8)), with: .color(.white))
                        }
                    }
                    if !animating, let point = screen(cursor) {
                        if let initial = draft ?? sketch, let origin = screen(initial) { line(origin, point, color: Theme.warning) }
                        line(CGPoint(x: point.x-10, y: point.y), CGPoint(x: point.x+10, y: point.y), color: .white)
                        line(CGPoint(x: point.x, y: point.y-10), CGPoint(x: point.x, y: point.y+10), color: .white)
                    }
                }
                .allowsHitTesting(false)
                if let weightBone, rig?.mesh?.boneIDs.contains(weightBone) == true,
                   rig?.mesh?.lockedBoneIDs?.contains(weightBone) != true {
                    Rectangle().fill(.clear).contentShape(Rectangle())
                        .frame(width: fit.width, height: fit.height).position(x: fit.midX, y: fit.midY)
                        .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named("artwork-rig-canvas"))
                            .updating($painting) { _, active, _ in active = true }
                            .onChanged { move in
                                guard let value = local(move.location, placement: placement, scale: scale) else { return }
                                let radius = state.artworkRigBrushRadius
                                if let lastDab {
                                    let delta = value - lastDab
                                    guard hypot(delta.x, delta.y) >= max(1, radius * 0.15) else { return }
                                } else {
                                    state.beginPanelGesture("Brush Bone Weights")
                                }
                                state.paintArtworkWeights(layer.id, bone: weightBone, from: lastDab,
                                                          to: value, radius: radius, brush: state.artworkRigBrush)
                                lastDab = value
                                state.rigCursor = value
                            }
                            .onEnded { _ in finishWeightStroke() })
                        .accessibilityLabel("Paint Rig Weights")
                } else if state.artworkRigSettingUp, abs(placement.determinant) > 1e-10 {
                    Rectangle().fill(.clear).contentShape(Rectangle())
                        .frame(width: fit.width, height: fit.height).position(x: fit.midX, y: fit.midY)
                        .gesture(DragGesture(minimumDistance: 6, coordinateSpace: .named("artwork-rig-canvas"))
                            .updating($sketch) { move, value, _ in
                                value = local(move.startLocation, placement: placement, scale: scale)
                            }
                            .onChanged { move in
                                if let value = local(move.location, placement: placement, scale: scale) { state.rigCursor = value }
                            }
                            .onEnded { move in
                                guard let value = local(move.location, placement: placement, scale: scale),
                                      let origin = draft ?? local(move.startLocation, placement: placement, scale: scale) else { return }
                                state.addArtworkBone(layer.id, from: origin, to: value)
                            })
                        .simultaneousGesture(SpatialTapGesture(coordinateSpace: .named("artwork-rig-canvas")).onEnded { tap in
                            guard let value = local(tap.location, placement: placement, scale: scale) else { return }
                            state.rigCursor = value
                        })
                        .accessibilityLabel("Draw Artwork Bones")
                }
                if let ik, let point = screen(ik.target.value(at: time)) {
                    Image(systemName: "scope").font(.system(size: 24, weight: .semibold))
                        .foregroundStyle(Theme.warning).frame(width: 44, height: 44)
                        .background(.black.opacity(0.35), in: Circle()).contentShape(Rectangle())
                        .position(point)
                        .gesture(DragGesture(minimumDistance: 2, coordinateSpace: .named("artwork-rig-canvas"))
                            .updating($draggingIK) { _, active, _ in active = true }
                            .onChanged { move in
                                guard let value = local(move.location, placement: placement, scale: scale) else { return }
                                if !editingIK { state.beginPanelGesture("Move Artwork IK"); editingIK = true }
                                state.moveArtworkIK(layer.id, bone: ik.tipBoneID, x: value.x, y: value.y)
                            }
                            .onEnded { _ in finishIKDrag() })
                        .accessibilityLabel("Artwork IK Target")
                }
            }
            .coordinateSpace(name: "artwork-rig-canvas")
            .onChange(of: draggingIK) { _, active in if !active { finishIKDrag() } }
            .onChange(of: painting) { _, active in if !active { finishWeightStroke() } }
            .onDisappear { finishIKDrag(); finishWeightStroke() }
        }
    }

    private func local(_ point: CGPoint, placement: simd_double3x3, scale: Double) -> Vec2? {
        guard abs(placement.determinant) > 1e-10 else { return nil }
        return LayerPlacement.projected(Vec2(Double(point.x-fit.minX) / scale, Double(point.y-fit.minY) / scale), by: placement.inverse)
    }

    private func finishWeightStroke() {
        guard lastDab != nil else { return }
        lastDab = nil
        state.endPanelGesture()
    }

    private func finishIKDrag() {
        guard editingIK else { return }
        editingIK = false
        state.endPanelGesture()
    }
}
