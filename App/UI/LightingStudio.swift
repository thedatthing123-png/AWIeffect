import SwiftUI

struct LightFalloffControl: View {
    let current: LightFalloff
    let set: (LightFalloff) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            TSSegmented(options: [(LightFalloff.linear, "Linear"), (.smooth, "Smooth"), (.inverseSquare, "Inverse ²")],
                        selection: current, label: "Falloff Profile", set: set)
            Text(current == .linear ? "Fades from the light to zero at the radius." :
                 current == .smooth ? "Full strength inside the radius, then fades over the distance below." :
                 "Full strength inside the radius. Twice that distance gives one quarter of the light.")
                .font(.caption).foregroundStyle(Theme.textDim).fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// The light inspector stays below the live composition and shares the normal timeline.
struct LightingStudio: View {
    @ObservedObject var state: EditorState
    let authoredLayer: Layer
    let liveLayer: Layer?
    private var layer: Layer { liveLayer ?? authoredLayer }
    private var light: LightOptions { layer.light ?? LightOptions() }

    private enum Tab: String, CaseIterable {
        case light = "Light", placement = "Placement", layers = "Layers"
    }

    @State private var tab: Tab = .light
    private var time: Double { state.currentTime }

    var body: some View {
        VStack(spacing: 4) {
            PanelHeader(state: state, title: "Lighting Studio", showKeyNav: false)
            TSSegmented(options: Tab.allCases.map { ($0, $0.rawValue) }, selection: tab,
                        label: "Lighting controls") { tab = $0 }
                .padding(.horizontal, 12)
            Text(lightTypeHint)
                .font(.caption)
                .foregroundStyle(Theme.textDim)
            .padding(.horizontal, 12)
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    switch tab {
                    case .light: lightControls
                    case .placement: placementControls
                    case .layers: layerControls
                    }
                }
                .padding(.horizontal, 12).padding(.vertical, 6)
                .foregroundStyle(Theme.text)
            }
            .id(tab)
            .defaultScrollAnchor(.top)
            .accessibilityIdentifier("lighting-studio-scroll")
        }
    }

    private var lightControls: some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker("Light Type", selection: Binding(get: { light.type }, set: { type in
                state.mutate("Light Type") { project in
                    guard let index = project.layers.firstIndex(where: { $0.id == layer.id }) else { return }
                    project.layers[index].light?.type = type
                }
            })) {
                ForEach(LightType.allCases) { type in
                    Text(type == .parallel ? "Sun" : type.title).tag(type)
                }
            }
            .pickerStyle(.segmented)

            HStack {
                AWIColorWell("Color", selection: Binding(get: { Color(light.color.value(at: time)) }, set: { color in
                    state.coalescedEdit("Light Color") { $0.light?.color.set(color.rgba, at: time) }
                }))
                Spacer()
                KeyframeDiamond(filled: light.color.keyframes.contains { abs($0.time - time) < 1e-4 },
                                animated: light.color.isAnimated) {
                    state.mutate("Keyframe Light Color") { project in
                        guard let index = project.layers.firstIndex(where: { $0.id == layer.id }) else { return }
                        project.layers[index].light?.color.toggleKeyframe(at: time)
                    }
                }
                .accessibilityLabel("Keyframe Light Color")
            }
            lightRow("Intensity", \.intensity, 0...400, "%")
            if light.type == .spot {
                lightRow("Cone Angle", \.coneAngle, 1...180, "°")
                lightRow("Edge Hardness", \.coneFeather, 0...100, "%")
            }
            if light.type == .spot || light.type == .point {
                let radius = light.falloffRadius.value(at: time)
                TSSegmented(options: [(false, "Unlimited"), (true, "Limited Radius")],
                            selection: radius > 0, label: "Light Reach") { limited in
                    guard limited != (radius > 0) else { return }
                    let initial = startingRadius
                    state.mutate(limited ? "Limit Light Reach" : "Unlimited Light Reach") { project in
                        guard let index = project.layers.firstIndex(where: { $0.id == layer.id && !$0.isLocked }) else { return }
                        project.layers[index].light?.falloffRadius.set(limited ? max(1, initial) : 0, at: time)
                    }
                }
                if radius > 0 {
                    let range = 1...max(6000, ceil(radius))
                    LightFalloffControl(current: light.falloffProfile ?? .linear) { profile in
                        state.editSpatialLight(layer.id, label: "Falloff Profile") { lightLayer, _ in
                            lightLayer.light?.falloffProfile = profile == .linear ? nil : profile
                        }
                    }
                    lightRow("Falloff Radius", \.falloffRadius, range, " px")
                    if light.falloffProfile == .smooth {
                        lightRow("Fade Distance", \.fadeDistance, 0...max(6000, ceil(light.fadeDistance.value(at: time))), " px")
                    }
                    HStack(alignment: .center, spacing: 8) {
                        Label(reachMessage(light.reachGuide(at: time)), systemImage: "scope")
                            .font(.caption).foregroundStyle(Theme.textDim)
                        Spacer(minLength: 0)
                        Button("Expand Reach") {
                            let newRadius = max(radius, startingRadius)
                            state.editSpatialLight(layer.id, label: "Expand Light Reach") {
                                $0.light?.falloffRadius.set(newRadius, at: $1)
                            }
                        }.font(.caption.weight(.semibold)).frame(minHeight: 44)
                    }
                    if !state.project.layers.contains(where: { $0.light?.type == .ambient && $0.isActive(at: time) }) {
                        TSButton(title: "Add Ambient Fill", icon: "circle.lefthalf.filled") {
                            state.addLight(.ambient, select: false, intensity: 22)
                        }
                    }
                }
            }
            if light.type != .ambient {
                Divider()
                Toggle("Cast Shadows", isOn: Binding(
                    get: { light.castsShadows },
                    set: { value in state.mutateLayer { $0.light?.castsShadows = value } }
                ))
                .tint(Theme.accent)
                if light.castsShadows {
                    shadowRow("Darkness", value: light.shadowDarkness, range: 0...100, unit: "%") {
                        $0.shadowDarkness = $1
                    }
                    shadowRow("Edge Blur", value: light.shadowBlur, range: 0...60, unit: " px") {
                        $0.shadowBlur = $1
                    }
                    let spread = light.shadowSpread ?? Animated(0.0)
                    numberRow("Distance Spread", spread.value(at: time), 0...100, "%",
                              identifier: "shadow-distance-spread", animated: spread.isAnimated,
                              keyed: spread.hasKeyframe(at: time), set: { value in
                        setShadowSpread { $0.set(value, at: time) }
                    }, toggle: {
                        setShadowSpread { $0.toggleKeyframe(at: time) }
                    })
                }
            }
        }
    }

    private var receiverDistances: [Double] {
        let snapshot = state.live.project ?? state.project
        let posed = snapshot.layers.contains(where: { $0.parentID != nil })
            ? Renderer.resolveParenting(snapshot, time: time) : snapshot
        let lightZ = (posed.layers.first(where: { $0.id == layer.id }) ?? layer).transform.positionZ.value(at: time)
        return posed.layers.compactMap { receiver in
            guard receiver.isActive(at: time), EditorState.isLightingArtwork(receiver), receiver.receivesSceneLight else { return nil }
            let z = receiver.is3D || receiver.activeRelight != nil ? receiver.transform.positionZ.value(at: time) : 0
            let distance = abs(z - lightZ)
            return distance.isFinite ? distance : nil
        }
    }

    private var startingRadius: Double {
        let diagonal = hypot(Double(state.project.width), Double(state.project.height))
        return max(1, ceil(hypot(diagonal, receiverDistances.max() ?? abs(layer.transform.positionZ.value(at: time))) * 1.5))
    }

    private func reachMessage(_ radius: Double) -> String {
        guard let distance = receiverDistances.min() else { return "No receiving layers at this frame" }
        if light.falloffProfile == .inverseSquare { return "The dashed ring marks the full-strength area" }
        if radius <= distance { return "Nearest layer anchor is \(Int(min(distance.rounded(.up), 99999))) px away in depth" }
        return "Dashed ring shows reach on the nearest layer’s depth plane"
    }

    private var lightTypeHint: String {
        switch light.type {
        case .ambient: "Fills the scene evenly."
        case .point: "Spreads in all directions."
        case .spot: "Lights an aimed cone."
        case .parallel: "Lights the scene from a single direction."
        }
    }

    private var placementControls: some View {
        VStack(alignment: .leading, spacing: 10) {
            if light.type == .point || light.type == .spot {
                positionRow("Position X", axis: \.x, limit: Double(state.project.width))
                positionRow("Position Y", axis: \.y, limit: Double(state.project.height))
                transformRow("Depth (Z)", \.positionZ, -6000...6000, " px")
            }
            if light.type == .spot || light.type == .parallel {
                if let aim = light.pointOfInterest {
                    Text("Animated target · Aim X and Y offset its direction")
                        .font(.caption).foregroundStyle(Theme.textDim)
                    targetRow("Target X", aim, axis: \.x)
                    targetRow("Target Y", aim, axis: \.y)
                    if let z = light.pointOfInterestZ {
                        numberRow("Target Z", z.value(at: time), -6000...6000, " px", allowBeyond: true,
                                  animated: z.isAnimated, keyed: z.hasKeyframe(at: time), set: { value in
                            state.mutateLayer { $0.light?.pointOfInterestZ?.set(value, at: time) }
                        }, toggle: {
                            state.mutateLayer { $0.light?.pointOfInterestZ?.toggleKeyframe(at: time) }
                        })
                    }
                }
                transformRow("Aim X", \.rotationX, -360...360, "°")
                transformRow("Aim Y", \.rotationY, -360...360, "°")
                if let angles = layer.transform.sourceOrientation {
                    SourceOrientationRows(state: state, angles: angles)
                }
                TSButton(title: "Aim at Layer", icon: "scope") { state.pickLightAim() }
            }
            if light.type == .ambient {
                Text("Ambient light fills the scene evenly. Set its color and intensity under Light.")
                    .font(.caption).foregroundStyle(Theme.textDim)
            }
        }
    }

    private func targetRow(_ title: String, _ aim: Animated<Vec2>, axis: WritableKeyPath<Vec2, Double>) -> some View {
        numberRow(title, aim.value(at: time)[keyPath: axis], -6000...6000, " px", allowBeyond: true,
                  animated: aim.isAnimated, keyed: aim.hasKeyframe(at: time), set: { value in
            state.mutateLayer { layer in
                guard var point = layer.light?.pointOfInterest?.value(at: time) else { return }
                point[keyPath: axis] = value
                layer.light?.pointOfInterest?.set(point, at: time)
            }
        }, toggle: {
            state.mutateLayer { $0.light?.pointOfInterest?.toggleKeyframe(at: time) }
        })
    }

    private var layerControls: some View {
        ForEach(state.project.layers.filter(EditorState.isLightingArtwork)) { artwork in
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(artwork.name).font(.subheadline.weight(.semibold)).lineLimit(1)
                    Spacer()
                    Text(artwork.activeRelight != nil ? "Relit Surface" : (artwork.is3D ? "Depth Layer" : "Flat Layer"))
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(Theme.textDim)
                }
                Toggle("Receive Light", isOn: artworkToggle(artwork, "Receive Light", get: { $0.receivesSceneLight }) {
                    $0.receivesSceneLight = $1
                })
                if artwork.is3D {
                    Toggle("Cast Shadow", isOn: artworkToggle(artwork, "Cast Shadow", get: { $0.castsShadows }) {
                        $0.castsShadows = $1
                    })
                }
                if artwork.receivesSceneLight && artwork.content != .model && artwork.text?.text3D == nil {
                    Toggle("Receive Shadows", isOn: artworkToggle(artwork, "Receive Shadows", get: { $0.acceptsShadows }) {
                        $0.acceptsShadows = $1
                    })
                }
            }
            .font(.subheadline)
            .tint(Theme.accent)
            .padding(12)
            .background(Theme.raised, in: RoundedRectangle(cornerRadius: 10))
            .disabled(artwork.isLocked)
        }
    }

    private func setShadowSpread(_ change: (inout Animated<Double>) -> Void) {
        state.mutateLayer { layer in
            var value = layer.light?.shadowSpread ?? Animated(0.0)
            change(&value)
            layer.light?.shadowSpread = value
        }
    }

    private func artworkToggle(_ layer: Layer, _ title: String, get: (Layer) -> Bool,
                               set: @escaping (inout Layer, Bool) -> Void) -> Binding<Bool> {
        let current = get(layer)
        let id = layer.id
        return Binding(get: { current }, set: { flag in
            state.mutate(title) { project in
                guard let index = project.layers.firstIndex(where: { $0.id == id }), !project.layers[index].isLocked else { return }
                set(&project.layers[index], flag)
            }
        })
    }

    private func positionRow(_ title: String, axis: WritableKeyPath<Vec2, Double>, limit: Double) -> some View {
        let anim = layer.transform.position
        return numberRow(title, anim.value(at: time)[keyPath: axis], -limit...(limit * 2), " px",
                         animated: anim.isAnimated, keyed: anim.keyframes.contains { abs($0.time - time) < 1e-4 },
                         set: { value in
            state.mutateLayer {
                var position = $0.transform.position.value(at: time)
                position[keyPath: axis] = value
                $0.transform.position.set(position, at: time)
            }
        }, toggle: { state.toggleKeyframe(.position) })
    }

    private func transformRow(_ title: String, _ key: WritableKeyPath<LayerTransform, Animated<Double>>,
                              _ range: ClosedRange<Double>, _ unit: String) -> some View {
        let anim = layer.transform[keyPath: key]
        let isDepth = key == \.positionZ
        return numberRow(title, anim.value(at: time), range, unit, precisionTravel: isDepth ? 240 : 90,
                         allowBeyond: isDepth, animated: anim.isAnimated,
                         keyed: anim.keyframes.contains { abs($0.time - time) < 1e-4 },
                         set: { value in state.mutateLayer { $0.transform[keyPath: key].set(value, at: time) } },
                         toggle: {
                             if isDepth { state.toggleKeyframe(.positionZ) }
                             else { state.mutateLayer { $0.transform[keyPath: key].toggleKeyframe(at: time) } }
                         })
    }

    private func lightRow(_ title: String, _ key: WritableKeyPath<LightOptions, Animated<Double>>,
                          _ range: ClosedRange<Double>, _ unit: String) -> some View {
        let anim = light[keyPath: key]
        return numberRow(title, anim.value(at: time), range, unit, animated: anim.isAnimated,
                         keyed: anim.keyframes.contains { abs($0.time - time) < 1e-4 },
                         set: { value in state.mutateLayer { $0.light?[keyPath: key].set(value, at: time) } },
                         toggle: { state.mutateLayer { $0.light?[keyPath: key].toggleKeyframe(at: time) } })
    }

    private func shadowRow(_ title: String, value: Double, range: ClosedRange<Double>, unit: String,
                           set: @escaping (inout LightOptions, Double) -> Void) -> some View {
        HStack {
            Text(title).font(.subheadline).frame(width: 100, alignment: .leading)
            ValueScrubber(value: value, range: range, step: 1, unit: unit,
                          onBegin: { state.beginEdit(title) }, onChange: { value in
                state.mutateLayer { layer in
                    guard var options = layer.light else { return }
                    set(&options, value)
                    layer.light = options
                }
            }, onEnd: { state.endEdit() })
        }
    }

    private func numberRow(_ title: String, _ value: Double, _ range: ClosedRange<Double>, _ unit: String,
                           precisionTravel: Double? = nil, allowBeyond: Bool = false,
                           identifier: String? = nil,
                           animated: Bool, keyed: Bool, set: @escaping (Double) -> Void,
                           toggle: @escaping () -> Void) -> some View {
        HStack(spacing: 8) {
            KeyframeDiamond(filled: keyed, animated: animated) {
                state.beginEdit("Keyframe \(title)")
                toggle()
                state.endEdit()
            }
            .accessibilityLabel("Keyframe \(title)")
            Text(title).font(.subheadline).frame(width: 104, alignment: .leading)
            ValueScrubber(value: value, range: range, step: precisionTravel == nil ? 1 : 0.1, unit: unit,
                          onBegin: { state.beginEdit(title) }, onChange: set, onEnd: { state.endEdit() },
                          allowBeyond: allowBeyond, precisionTravel: precisionTravel)
                .accessibilityIdentifier(identifier ?? title)
        }
    }
}
