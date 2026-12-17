import SwiftUI

extension EditorState {
    func addSpatialRepeater(to id: UUID) {
        guard let i = project.layers.firstIndex(where: { $0.id == id }),
              !project.layers[i].isLocked, project.layers[i].supportsSpatialRepeater,
              project.layers[i].spatialRepeater == nil else { return }
        let array = SpatialRepeater.fitted(to: project.layers[i], in: project, time: currentTime)
        mutate("Add Spatial Repeater") { p in
            p.layers[i].is3D = true
            p.layers[i].spatialRepeater = array
        }
    }

    func editSpatialRepeater(_ id: UUID, _ label: String, _ edit: (inout SpatialRepeater) -> Void) {
        guard let i = project.layers.firstIndex(where: { $0.id == id }), !project.layers[i].isLocked,
              project.layers[i].spatialRepeater != nil else { return }
        mutate(label) { p in
            guard var array = p.layers[i].spatialRepeater else { return }
            edit(&array)
            p.layers[i].spatialRepeater = array
        }
    }

    func removeSpatialRepeater(from id: UUID) {
        guard let i = project.layers.firstIndex(where: { $0.id == id }), !project.layers[i].isLocked,
              project.layers[i].spatialRepeater != nil else { return }
        mutate("Remove Spatial Repeater") { $0.layers[i].spatialRepeater = nil }
    }
}

/// Shared between the layer inspector and the selected row in 3D Scene.
struct SpatialRepeaterPanel: View {
    @ObservedObject var state: EditorState
    let layer: Layer
    @State private var expanded = false

    var body: some View {
        if layer.supportsSpatialRepeater || layer.spatialRepeater != nil {
            VStack(alignment: .leading, spacing: 8) {
                if let array = layer.spatialRepeater {
                    DisclosureGroup(isExpanded: $expanded) {
                        controls(array)
                    } label: {
                        Label("Spatial Repeater (\(array.count))", systemImage: "square.grid.3x3")
                            .font(.subheadline.weight(.semibold)).frame(minHeight: 44)
                    }
                    .accessibilityIdentifier("spatial-repeater-settings")
                } else {
                    Button {
                        state.addSpatialRepeater(to: layer.id)
                        expanded = true
                    } label: {
                        Label("Add Spatial Repeater", systemImage: "square.grid.3x3")
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier("add-spatial-repeater")
                }
            }
            .tint(Theme.accent)
            .foregroundStyle(Theme.text)
            .disabled(layer.isLocked)
        }
    }

    private func controls(_ array: SpatialRepeater) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle("Repeat Layer", isOn: setting(array, \.enabled, "Repeat Layer"))
            if array.enabled && !layer.is3D {
                note("Turn on 3D Layer to show the array.")
            } else if array.enabled && !layer.canRenderSpatialRepeater(at: layer.timeFX?.localTime(state.currentTime) ?? state.currentTime) {
                note("Array paused. Use a flat card without extrusion, rigging, relighting, track mattes, echoes or effects that read other layers. Precompose complex artwork first.")
            } else if array.enabled && layer.isActive(at: state.currentTime) &&
                        !SpatialDraw.sources(in: state.project.layers, time: state.currentTime).contains(layer.id) {
                note("Only the first four active arrays in this composition can repeat. Disable one or move this layer above it.")
            }
            Picker("Layout", selection: setting(array, \.layout, "Repeater Layout")) {
                Text("Grid").tag(SpatialRepeater.Layout.grid)
                Text("Path").tag(SpatialRepeater.Layout.path)
            }.pickerStyle(.segmented)
            Stepper(value: Binding(get: { array.across }, set: { value in
                state.editSpatialRepeater(layer.id, "Repeater Count") { $0.columns = value }
            }), in: 1...(array.layout == .grid ? 5 : SpatialRepeater.maximumInstances)) {
                Text(array.layout == .grid ? "Columns \(array.across)" : "Copies \(array.across)")
            }
            if array.layout == .grid {
                Stepper(value: Binding(get: { array.down }, set: { value in
                    state.editSpatialRepeater(layer.id, "Repeater Rows") { $0.rows = value }
                }), in: 1...5) { Text("Rows \(array.down)") }
            } else {
                Toggle("Follow Tangent", isOn: setting(array, \.alignToPath, "Follow Tangent"))
            }
            placement(array)
            wave(array)
            DisclosureGroup("Variation") {
                slider(array, "Size Jitter", \.variation, 0...90, "%")
                Stepper("Seed \(array.seed)", value: setting(array, \.seed, "Repeater Seed"), in: 0...999)
            }
            note("Each card shares this layer's image and effects. Motion blur is off for repeated cards. Keyframe Field Position to sweep the wave.")
            Button(role: .destructive) {
                state.removeSpatialRepeater(from: layer.id)
            } label: {
                Label("Remove Repeater", systemImage: "trash").frame(maxWidth: .infinity, minHeight: 44)
            }.buttonStyle(.bordered)
        }
        .font(.subheadline)
        .padding(.vertical, 6)
    }

    private func placement(_ array: SpatialRepeater) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            slider(array, "Card Size", \.scale, 1...500, "%")
            slider(array, "Step X", \.pitchX, -12000...12000, " px")
            if array.layout == .grid {
                slider(array, "Step Y", \.pitchY, -12000...12000, " px")
            } else {
                slider(array, "Path Bend", \.bend, -12000...12000, " px")
            }
            slider(array, "Step Z", \.depthStep, -12000...12000, " px")
        }
    }

    private func wave(_ array: SpatialRepeater) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Wave").font(.subheadline.bold())
            slider(array, "Field Position", \.field, -100...200, "%")
            slider(array, "Field Width", \.width, 1...200, "%")
            slider(array, "Depth Lift", \.lift, -12000...12000, " px")
            slider(array, "X Tilt", \.tiltX, -360...360, "\u{00B0}")
            slider(array, "Y Tilt", \.tiltY, -360...360, "\u{00B0}")
            DisclosureGroup("Hinge Pivot") {
                slider(array, "Pivot X", \.pivotX, -200...200, "%")
                slider(array, "Pivot Y", \.pivotY, -200...200, "%")
                note("Offsets start at the layer anchor. With a centered anchor, 100% places the hinge at the right or lower edge.")
            }
        }
    }

    private func setting<T>(_ array: SpatialRepeater, _ path: WritableKeyPath<SpatialRepeater, T>,
                            _ label: String) -> Binding<T> {
        Binding(get: { array[keyPath: path] }, set: { value in
            state.editSpatialRepeater(layer.id, label) { $0[keyPath: path] = value }
        })
    }

    private func slider(_ array: SpatialRepeater, _ label: String, _ path: WritableKeyPath<SpatialRepeater, Animated<Double>>,
                        _ range: ClosedRange<Double>, _ unit: String) -> some View {
        let time = state.currentTime
        let track = array[keyPath: path]
        return HStack(spacing: 4) {
            KeyframeDiamond(filled: track.hasKeyframe(at: time), animated: track.isAnimated) {
                state.editSpatialRepeater(layer.id, "Keyframe \(label)") { $0[keyPath: path].toggleKeyframe(at: time) }
            }
            .frame(width: 44, height: 44)
            .accessibilityLabel("Keyframe \(label)")
            Text(label).font(.caption).frame(width: 86, alignment: .leading)
            ValueScrubber(value: track.value(at: time), range: range, step: 0.1, unit: unit,
                          onBegin: { state.beginPanelGesture(label) },
                          onChange: { value in
                              state.editSpatialRepeater(layer.id, label) { $0[keyPath: path].set(value, at: time) }
                          },
                          onEnd: { state.endPanelGesture() },
                          precisionTravel: unit == " px" ? 360 : nil, controlHeight: 44)
                .accessibilityLabel(label)
        }
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.caption).foregroundStyle(Theme.textDim).fixedSize(horizontal: false, vertical: true)
    }
}
