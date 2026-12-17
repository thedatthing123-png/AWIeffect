import SwiftUI

/// A local spring is independent of the rigid bodies selected for simulation.
enum PhysicsSpringTarget: Hashable {
    case bone(UUID)
    case pin(Int)
    case group(UUID)

    var studio: ToolPanel {
        if case .bone = self { return .rig }
        return .puppet
    }
}

extension EditorState {
    func transferPhysicsTarget(from old: ToolPanel, to new: ToolPanel) {
        guard old == .physics || new == .physics || physicsTarget != nil else { return }
        if new == .physics {
            switch old {
            case .rig: physicsTarget = artworkRigSelectedBone.map(PhysicsSpringTarget.bone)
            case .puppet:
                if case .group = physicsTarget { break }
                if let pin = selectedPuppetPin, let group = controllingGroup(of: pin), group.root == pin {
                    physicsTarget = .group(group.id)
                } else {
                    physicsTarget = selectedPuppetPin.map(PhysicsSpringTarget.pin)
                }
            default: physicsTarget = nil
            }
        } else if old != .physics || physicsTarget?.studio != new {
            physicsTarget = nil
        }
        if let target = physicsTarget, !springTargets.contains(where: { $0.0 == target }) {
            physicsTarget = nil
        }
    }

    var springTargets: [(PhysicsSpringTarget, String)] {
        var targets: [(PhysicsSpringTarget, String)] = []
        for bone in selectedLayer?.artworkRig?.bones ?? [] {
            targets.append((.bone(bone.id), "Bone · \(bone.name)"))
        }
        if let effect = puppetEffect {
            if puppetUsesLocalDeformation {
                for group in effect.puppetGroups ?? [] {
                    targets.append((.group(group.id), "Group · \(group.name)"))
                }
            }
            for pin in 0..<32 {
                guard effect.params["pinR\(pin)"] != nil else { break }
                if EffectRegistry.puppetKind(effect, pin, currentTime).moves {
                    targets.append((.pin(pin), "Pin \(pin + 1)"))
                }
            }
        }
        return targets
    }

    /// Match playback's precedence. An anchored root stays put. A follower
    /// uses its group offset instead of its own spring, even during bypass.
    func controllingGroup(of pin: Int) -> PuppetPinGroup? {
        guard puppetUsesLocalDeformation, let groups = puppetEffect?.puppetGroups else { return nil }
        return groups.first { $0.root == pin && $0.pins.contains(pin) }
            ?? groups.first { $0.motion != nil && $0.driver != pin && $0.pins.contains(pin) }
    }

    func editSpringBone(_ id: UUID, label: String, change: (inout ArtworkBone) -> Void) {
        guard let index = selectedIndex, !project.layers[index].isLocked,
              let slot = project.layers[index].artworkRig?.bones.firstIndex(where: { $0.id == id }) else { return }
        mutate(label) { project in
            guard var rig = project.layers[index].artworkRig else { return }
            change(&rig.bones[slot])
            project.layers[index].artworkRig = rig
        }
    }

    func bakeBoneSpring(_ id: UUID) {
        guard let layer = selectedLayer, !layer.isLocked, let rig = layer.artworkRig,
              let bone = rig.bones.first(where: { $0.id == id }), bone.follow != nil,
              let keys = FollowMotion.bake(bone.rotation ?? Animated(0), from: layer.inPoint, to: layer.outPoint,
                                           fps: project.fps, value: { rig.authoredRotation(bone, at: $0) }) else { return }
        editSpringBone(id, label: "Bake Bone Spring") { $0.rotation = keys; $0.follow = nil }
    }

    func bakePinSpring(_ pin: Int) {
        guard let layer = selectedLayer, !layer.isLocked, let effect = puppetEffect,
              puppetKind(pin).moves, controllingGroup(of: pin) == nil,
              case .point(let track)? = effect.params["pinD\(pin)"],
              EffectRegistry.puppetFollow(effect, pin, at: currentTime) != nil,
              let keys = FollowMotion.bake(track, from: layer.inPoint, to: layer.outPoint, fps: project.fps,
                                           value: { time in
                  EffectRegistry.puppetFollow(effect, pin, at: time)?.position(track, at: time) ?? track.value(at: time)
              }) else { return }
        setPuppetFollow(pin, settings: nil, baked: keys)
    }
}

/// Shared by Physics, Rig Studio and Puppet so the driver and bake target
/// cannot change when switching panels.
struct PhysicsSpringControls: View {
    @ObservedObject var state: EditorState
    let target: PhysicsSpringTarget

    var body: some View {
        if let layer = state.selectedLayer {
            VStack(alignment: .leading, spacing: 7) {
                if layer.isLocked {
                    Label("Unlock \(layer.name) to edit springs.", systemImage: "lock.fill")
                        .font(.caption).foregroundStyle(Theme.warning)
                }
                switch target {
                case .bone(let id):
                    if let rig = layer.artworkRig, let bone = rig.bones.first(where: { $0.id == id }) {
                        boneControls(bone, rig: rig, layer: layer)
                    }
                case .pin(let pin): pinControls(pin, layer: layer)
                case .group(let id):
                    if let group = state.puppetEffect?.puppetGroups?.first(where: { $0.id == id }) {
                        groupControls(group, layer: layer)
                    }
                }
            }
            .disabled(layer.isLocked)
            .foregroundStyle(Theme.text)
        }
    }

    private func withinLimit(_ layer: Layer) -> Bool {
        let frames = (layer.outPoint - layer.inPoint) * state.project.fps
        return frames > 0 && frames <= 3600
    }

    private func scope(_ text: String, layer: Layer) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(text).accessibilityIdentifier("physics-spring-scope")
            if let parent = state.project.layers.first(where: { $0.id == layer.parentID }) {
                Text("Layer parent \(parent.name) moves the whole layer. Its tracks stay unchanged.")
            }
            if !withinLimit(layer) {
                Text("Bake needs a positive layer duration of up to 3,600 frames.").foregroundStyle(Theme.warning)
            }
        }
        .font(.caption).foregroundStyle(Theme.textDim)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func boneControls(_ bone: ArtworkBone, rig: ArtworkRig, layer: Layer) -> some View {
        let driver = bone.followDriver ?? .combined
        let parent = rig.bones.first { $0.id == bone.parentID }
        let bake: (() -> Void)? = bone.follow != nil && withinLimit(layer) ? { state.bakeBoneSpring(bone.id) } : nil
        return VStack(alignment: .leading, spacing: 7) {
            TSSection(title: "\(layer.name)  ·  \(bone.name)")
            TSMenuRow(title: "Motion Driver", options: BoneFollowDriver.allCases.map { ($0, $0.rawValue) },
                      selection: driver) { value in
                state.editSpringBone(bone.id, label: "Set Bone Motion Driver") { $0.followDriver = value == .combined ? nil : value }
            }
            if driver == .parent && parent == nil {
                Text("This is a root bone. Choose Bone, bind a control or enable Continuous Sway.")
                    .font(.caption).foregroundStyle(Theme.warning)
            } else if driver == .controller && (rig.controller == nil || bone.controllerBinding == nil) {
                Text("Bind this bone in Rig Studio’s Controls tab to drive it from a control.")
                    .font(.caption).foregroundStyle(Theme.warning)
            }
            scope("\(bone.name) follows \(driverName(driver, bone: bone, rig: rig, parent: parent)). Bake writes only its local rotation keys.", layer: layer)
            FollowMotionControls(settings: bone.follow, unit: "°", update: { value in
                state.editSpringBone(bone.id, label: "Bone Spring Follow") { $0.follow = value }
            }, bake: bake, begin: { state.beginEdit("Bone Spring Follow") }, end: state.endEdit)
        }
    }

    private func driverName(_ driver: BoneFollowDriver, bone: ArtworkBone, rig: ArtworkRig, parent: ArtworkBone?) -> String {
        switch driver {
        case .own: return "its own rotation"
        case .combined: return parent.map { "its own rotation and \($0.name)" } ?? "its own rotation"
        case .parent: return parent.map { "the chain through \($0.name)" } ?? "no parent"
        case .controller: return rig.controller?.name ?? "no control"
        }
    }

    @ViewBuilder private func pinControls(_ pin: Int, layer: Layer) -> some View {
        if let group = state.controllingGroup(of: pin) {
            let role = group.root == pin ? "is anchored by" : "follows"
            scope("Pin \(pin + 1) \(role) \(group.name). Edit the group to change its motion.", layer: layer)
            if state.panel == .physics {
                TSButton(title: "Edit \(group.name)", icon: "waveform.path") { state.physicsTarget = .group(group.id) }
            }
        } else if let effect = state.puppetEffect, state.puppetKind(pin).moves,
                  case .point(let track)? = effect.params["pinD\(pin)"] {
            let settings = EffectRegistry.puppetFollow(effect, pin, at: state.currentTime)
            let animated = track.keyframes.count > 1 || settings?.hasSway == true
            let bake: (() -> Void)? = settings != nil && animated && withinLimit(layer) ? { state.bakePinSpring(pin) } : nil
            scope("\(layer.name) · Pin \(pin + 1) follows its own position keys. Bake writes only this pin’s position.", layer: layer)
            if settings != nil && !animated {
                Text("Key two positions in Pose or enable Continuous Sway to bake.")
                    .font(.caption).foregroundStyle(Theme.textDim)
            }
            FollowMotionControls(settings: settings, update: { state.setPuppetFollow(pin, settings: $0) },
                                 bake: bake, begin: { state.beginEdit("Puppet Spring Follow") }, end: state.endEdit)
        } else {
            Text("Select a movable pin to tune follow-through.").font(.caption).foregroundStyle(Theme.textDim)
        }
    }

    private func groupControls(_ group: PuppetPinGroup, layer: Layer) -> some View {
        let followers = group.pins.filter { $0 != group.root && $0 != group.driver && state.puppetKind($0).moves }
        let names = followers.map { String($0 + 1) }.joined(separator: ", ")
        let driver = group.driver.map { "Pin \($0 + 1)" } ?? "Sway and drift"
        let canBake = group.motion != nil && group.bypassed != true && withinLimit(layer) && !followers.isEmpty
        return VStack(alignment: .leading, spacing: 7) {
            scope(followers.isEmpty ? "Choose movable followers in Puppet’s Groups tab."
                  : "\(layer.name) · \(group.name) follows \(driver). Bake writes position keys on pins \(names) and clears their individual springs.", layer: layer)
            TSToggleRow(title: "Preview Group Motion", isOn: group.bypassed != true) { enabled in
                editGroup(group.id, "Preview Group Motion") { $0.bypassed = enabled ? nil : true }
            }
            FollowMotionControls(settings: group.motion, update: { value in
                editGroup(group.id, "Puppet Group Dynamics") { $0.motion = value }
            }, bake: canBake ? { state.bakePuppetGroup(group) } : nil,
               begin: { state.beginPanelGesture("Puppet Group Dynamics") }, end: state.endPanelGesture, groupForces: true)
            if group.motion?.hasSway == true {
                TSNumberRow(title: "Sway Phase", value: group.phase ?? 0, range: -180...180, step: 1, unit: "°",
                            onBegin: { state.beginPanelGesture("Group Sway Phase") },
                            onChange: { phase in editGroup(group.id, "Group Sway Phase") { $0.phase = phase } },
                            onEnd: state.endPanelGesture)
            }
        }
    }

    private func editGroup(_ id: UUID, _ label: String, _ change: (inout PuppetPinGroup) -> Void) {
        state.editPuppetGroups(label) { groups in
            guard let index = groups.firstIndex(where: { $0.id == id }) else { return }
            change(&groups[index])
        }
    }
}
