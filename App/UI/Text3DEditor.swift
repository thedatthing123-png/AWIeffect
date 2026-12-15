import SwiftUI

/// 3D tab: real extruded 3D text (Text3DOptions on the layer), plus the older flat-slab and solid-model options.
struct Text3DTab: View {
    @ObservedObject var state: EditorState
    @ObservedObject private var session = TextStudioSession.shared
    @State private var part: Part = .front
    @State private var pane: Pane = .shape

    private enum Pane: String, CaseIterable {
        case shape = "Shape", pose = "Pose", material = "Material", lighting = "Lighting"
    }

    enum Part: Hashable { case front, bevel, side }

    var body: some View {
        if let l = state.selectedLayer, l.text != nil {
            let ids = session.selectedIDs
            VStack(alignment: .leading, spacing: 8) {
                if let text = l.text, TextStudioLogic.range(text, ids: ids) != nil {
                    selectionPose(text, ids: ids)
                }
                TSToggleRow(title: "Real 3D text", detail: "Turn flat letters or extruded type in space. Animate depth and rotation per letter.",
                            isOn: l.text?.text3D != nil) { on in
                    state.beginEdit(on ? "Real 3D Text On" : "Real 3D Text Off")
                    state.mutateLayer { layer in
                        if on {
                            let existing = layer.text?.text3D
                            layer.text?.text3D = existing ?? Text3DOptions()
                            layer.is3D = true
                        } else {
                            layer.text?.text3D = nil
                            layer.text?.text3DGroup = nil
                            layer.text?.text3DPremadeBackups = nil
                        }
                    }
                    state.endEdit()
                }
                .accessibilityIdentifier("text-studio-enable-extrusion")
                if let o = l.text?.text3D {
                    TSSegmented(options: Pane.allCases.map { ($0, $0.rawValue) }, selection: pane, label: "3D Text") { pane = $0 }
                    switch pane {
                    case .shape: shapeControls(o)
                    case .pose: poseControls(l)
                    case .material: materialControls(o)
                    case .lighting: lightingControls(o)
                    }
                } else { legacy(l) }
            }
        }
    }

    private func selectionPose(_ text: TextData, ids: [UInt32]) -> some View {
        let index = TextStudioLogic.selectionAnimatorIndex(text, ids: ids)
        let properties = index.map { text.animators[$0].properties } ?? TextAnimatorProperties()
        return VStack(alignment: .leading, spacing: 6) {
            TSSection(title: "Selected Text · 3D Pose")
            selectionPoseRow("Tilt X", properties, \.rotationX, ids: ids, range: -360...360, unit: "°")
            selectionPoseRow("Turn Y", properties, \.rotationY, ids: ids, range: -360...360, unit: "°")
            selectionPoseRow("Depth Z", properties, \.positionZ, ids: ids, range: -6000...6000, unit: "px")
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(Theme.panel, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Theme.stroke))
    }

    private func selectionPoseRow(_ title: String, _ properties: TextAnimatorProperties,
                                  _ property: WritableKeyPath<TextAnimatorProperties, Animated<Double>?>,
                                  ids: [UInt32], range: ClosedRange<Double>, unit: String) -> some View {
        let time = state.currentTime
        let track = properties[keyPath: property] ?? Animated(0)
        let label = "Selected Text " + title
        func edit(_ text: inout TextData, _ change: (inout Animated<Double>) -> Void) {
            let index = TextStudioLogic.ensureSelectionAnimator(&text, ids: ids)
            var value = text.animators[index].properties[keyPath: property] ?? Animated(0)
            change(&value)
            text.animators[index].properties[keyPath: property] = value
        }
        return TSNumberRow(title: title, value: track.value(at: time), range: range, step: 0.1, unit: unit,
                           allowBeyond: true, key: (track.hasKeyframe(at: time), track.isAnimated, {
                               state.editText("Keyframe " + label) { text in
                                   edit(&text) { $0.toggleKeyframe(at: time) }
                               }
                           }), onBegin: { state.beginEdit(label) },
                           onChange: { number in
                               state.editTextContinuous { text in edit(&text) { $0.set(number, at: time) } }
                           }, onEnd: { state.endEdit() })
    }

    private func poseControls(_ layer: Layer) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            TSSection(title: "Orientation & Depth")
            poseRow("Tilt X", layer.transform, \.rotationX, -360...360, "deg")
            poseRow("Turn Y", layer.transform, \.rotationY, -360...360, "deg")
            poseRow("Depth Z", layer.transform, \.positionZ, -6000...6000, "px")
        }
    }

    private func poseRow(_ label: String, _ transform: LayerTransform, _ key: WritableKeyPath<LayerTransform, Animated<Double>>,
                         _ range: ClosedRange<Double>, _ unit: String) -> some View {
        let time = state.currentTime
        let track = transform[keyPath: key]
        return TSNumberRow(title: label, value: track.value(at: time), range: range, step: 0.1, unit: unit,
                           allowBeyond: true, key: (track.hasKeyframe(at: time), track.isAnimated, {
            if key == \.positionZ { state.toggleKeyframe(.positionZ) }
            else {
                state.beginEdit("Keyframe \(label)")
                state.mutateLayer { $0.transform[keyPath: key].toggleKeyframe(at: time) }
                state.endEdit()
            }
        }), onBegin: { state.beginEdit(label) },
            onChange: { value in state.mutateLayer { $0.transform[keyPath: key].set(value, at: time) } },
            onEnd: { state.endEdit() })
    }

    // MARK: Real 3D

    private func edit(_ label: String, _ change: (inout Text3DOptions) -> Void) {
        state.beginEdit(label)
        state.mutateLayer { l in if var o = l.text?.text3D { change(&o); l.text?.text3D = o } }
        state.endEdit()
    }

    private func live(_ change: (inout Text3DOptions) -> Void) {
        state.mutateLayer { l in if var o = l.text?.text3D { change(&o); l.text?.text3D = o } }
    }

    private typealias Writer = (inout Text3DOptions, (inout Animated<Double>) -> Void) -> Void

    private func number(_ title: String, _ a: Animated<Double>, _ range: ClosedRange<Double>, unit: String = "", beyond: Bool = false,
                        _ write: @escaping Writer) -> some View {
        let t = state.currentTime
        return TSNumberRow(title: title, value: a.value(at: t), range: range, unit: unit, allowBeyond: beyond,
                           key: (a.hasKeyframe(at: t), a.isAnimated, { edit("Keyframe \(title)") { o in write(&o) { $0.toggleKeyframe(at: t) } } }),
                           onBegin: { state.beginEdit(title) },
                           onChange: { v in live { o in write(&o) { $0.set(v, at: t) } } },
                           onEnd: { state.endEdit() })
    }

    @ViewBuilder private func shapeControls(_ o: Text3DOptions) -> some View {
        TSSegmented(options: [(true, "Flat letters"), (false, "Extruded")], selection: o.planar, label: "Geometry") { flat in
            edit("Letter Geometry") { $0.planar = flat }
            if flat { part = .front }
        }
        if o.planar {
            Text("Two-sided letters with no thickness. Use Pose to turn them or move them in depth. Extrusion keys stay saved.")
                .font(.caption).foregroundStyle(Theme.textDim)
        } else {
            number("Extrusion", o.extrusion, 0...400, unit: "px", beyond: true) { o, w in w(&o.extrusion) }
            number("Bevel Size", o.bevelSize, 0...40, unit: "px", beyond: true) { o, w in w(&o.bevelSize) }
            TSNumberRow(title: "Bevel Segments", value: Double(o.bevelSegments), range: 1...12, step: 1, key: nil,
                        onBegin: { state.beginEdit("Bevel Segments") },
                        onChange: { v in live { $0.bevelSegments = max(1, min(12, Int(v.rounded()))) } },
                        onEnd: { state.endEdit() })
            TSSegmented(options: [(Text3DBevelProfile.flat, "Flat"), (.round, "Round"), (.angle, "Angle")], selection: o.bevelProfile, label: "Bevel Profile") { p in
                edit("Bevel Profile") { $0.bevelProfile = p }
            }
        }
    }

    @ViewBuilder private func materialControls(_ o: Text3DOptions) -> some View {
        if o.planar {
            materialEditor(o.front)
                .onAppear { part = .front }
        } else {
            TSSegmented(options: [(Part.front, "Front"), (.bevel, "Bevel"), (.side, "Sides")], selection: part, label: "Material Part") { part = $0 }
            materialEditor(material(o, part))
            TSButton(title: "Use this material on all parts", icon: "square.stack.3d.up") {
                let m = material(o, part)
                edit("Same Material") { $0.front = m; $0.bevel = m; $0.side = m }
            }
            TSSection(title: "Full Text Looks")
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 3), spacing: 6) {
                ForEach(Array(Text3DMaterial.presets.enumerated()), id: \.offset) { _, p in
                    TSButton(title: p.name) { edit("3D Look \(p.name)") { $0.front = p.material; $0.bevel = p.material; $0.side = p.material } }
                }
            }
        }
    }

    @ViewBuilder private func lightingControls(_ o: Text3DOptions) -> some View {
        number("Reflections", o.environmentIntensity, 0...4) { o, w in w(&o.environmentIntensity) }
        number("Environment Turn", o.environmentRotation, -180...180, unit: "°", beyond: true) { o, w in w(&o.environmentRotation) }
    }

    private func material(_ o: Text3DOptions, _ p: Part) -> Text3DMaterial {
        switch p { case .front: return o.front; case .bevel: return o.bevel; case .side: return o.side }
    }

    private func withPart(_ o: inout Text3DOptions, _ change: (inout Text3DMaterial) -> Void) {
        switch part {
        case .front: change(&o.front)
        case .bevel: change(&o.bevel)
        case .side: change(&o.side)
        }
    }

    @ViewBuilder private func materialEditor(_ m: Text3DMaterial) -> some View {
        let t = state.currentTime
        let partName = part == .front ? "Front" : (part == .bevel ? "Bevel" : "Sides")
        TSMenuRow(title: "\(partName) Look", options: [("", "Custom")] + Text3DMaterial.presets.map { ($0.name, $0.name) },
                  selection: Text3DMaterial.presets.first { $0.material == m }?.name ?? "") { name in
            guard let p = Text3DMaterial.preset(named: name) else { return }
            edit("\(partName) Look") { o in withPart(&o) { $0 = p } }
        }
        TSColorRow(title: "Color", color: m.color.value(at: t),
                   key: (m.color.hasKeyframe(at: t), m.color.isAnimated, { edit("Keyframe Color") { o in withPart(&o) { $0.color.toggleKeyframe(at: t) } } })) { c in
            edit("\(partName) Color") { o in withPart(&o) { $0.color.set(c, at: t) } }
        }
        number("Metal", m.metalness, 0...1) { o, w in withPart(&o) { w(&$0.metalness) } }
        number("Roughness", m.roughness, 0...1) { o, w in withPart(&o) { w(&$0.roughness) } }
        number("Glow", m.emission, 0...4) { o, w in withPart(&o) { w(&$0.emission) } }
        number("Clear Coat", m.clearcoat, 0...1) { o, w in withPart(&o) { w(&$0.clearcoat) } }
        number("Opacity", m.opacity, 0...1) { o, w in withPart(&o) { w(&$0.opacity) } }
        number("Glass", m.transmission, 0...1) { o, w in withPart(&o) { w(&$0.transmission) } }
        TSToggleRow(title: "Toon (cel shading + outline)", isOn: m.toon) { b in edit("Toon") { o in withPart(&o) { $0.toon = b } } }
    }

    // MARK: Older 3D options (kept for existing projects)

    @ViewBuilder private func legacy(_ l: Layer) -> some View {
        let t = state.currentTime
        TSSection(title: "Flat 3D layer")
        TSToggleRow(title: "3D layer (turns in space, catches lights)", isOn: l.is3D) { on in
            state.beginEdit("3D Text"); state.mutateLayer { $0.is3D = on; if on && $0.extrude.value(at: t) < 1 { $0.extrude = Animated(24) } }; state.endEdit()
        }
        if l.is3D {
            TSNumberRow(title: "Slab Depth", value: l.extrude.value(at: t), range: 0...300, unit: "px", allowBeyond: true,
                        key: (l.extrude.hasKeyframe(at: t), l.extrude.isAnimated, { state.beginEdit("Keyframe Depth"); state.mutateLayer { $0.extrude.toggleKeyframe(at: t) }; state.endEdit() }),
                        onBegin: { state.beginEdit("Depth") }, onChange: { v in state.mutateLayer { $0.extrude.set(v, at: t) } }, onEnd: { state.endEdit() })
            TSButton(title: "Make Solid 3D Model (separate model layer)", icon: "cube.fill") { state.makeSelected3DObject() }
        }
    }
}
