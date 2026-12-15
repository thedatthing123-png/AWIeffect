import SwiftUI

struct KeyframeMoverPanel: View {
    @ObservedObject var state: EditorState
    @State private var selection: Set<UUID> = []
    @State private var message: String?

    var body: some View {
        let markers = state.selectedLayer?.keyframeMarkers ?? []
        VStack(spacing: 0) {
            header(markers.map(\.id))
            if let layer = state.selectedLayer, !markers.isEmpty {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(markers, id: \.id) { marker in
                            markerRow(id: marker.id, time: marker.time)
                        }
                    }
                    .padding(.horizontal, 12)
                }
                .accessibilityIdentifier("keyframe-mover-scroll")
                let times = markers.filter { selection.contains($0.id) }.map(\.time)
                actions(for: layer, times: times)
            } else {
                Text("This layer has no keyframes yet.")
                    .font(.subheadline).foregroundStyle(Theme.textDim)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .foregroundStyle(Theme.text)
        .onChange(of: state.selectedLayerID) { _, _ in
            selection = []
            message = nil
        }
    }

    private func header(_ ids: [UUID]) -> some View {
        HStack(spacing: 4) {
            Button { state.closeKeyframeMover() } label: {
                Image(systemName: "chevron.down").frame(width: 44, height: 44).contentShape(Rectangle())
            }
            .accessibilityLabel("Panel Back")
            Text("Move Keyframes").font(.system(size: 14, weight: .semibold)).lineLimit(1)
            Spacer(minLength: 4)
            Button(selection.isEmpty ? "Select All" : "Clear") {
                selection = selection.isEmpty ? Set(ids) : []
                message = nil
            }
            .font(.subheadline.weight(.medium))
            .frame(minWidth: 76, minHeight: 44)
            .disabled(ids.isEmpty)
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, 8)
        .background(Theme.surface)
    }

    private func markerRow(id: UUID, time: Double) -> some View {
        let selected = selection.contains(id)
        let title = String(format: "%.3f s", time)
        return HStack(spacing: 4) {
            Button {
                if selected { selection.remove(id) } else { selection.insert(id) }
                message = nil
            } label: {
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(selected ? Theme.playhead : Theme.textDim)
                    .frame(width: 44, height: 44).contentShape(Rectangle())
            }
            .accessibilityLabel("Select keyframe at \(title)")
            .accessibilityAddTraits(selected ? .isSelected : [])
            Button {
                state.pause()
                state.seek(time)
            } label: {
                Text(title).monospacedDigit()
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
            }
        }
        .buttonStyle(.plain)
        .overlay(alignment: .bottom) { Divider().overlay(Theme.stroke).allowsHitTesting(false) }
    }

    private func actions(for layer: Layer, times: [Double]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(message ?? "\(times.count) selected")
                .font(.caption).foregroundStyle(Theme.textDim)
                .accessibilityIdentifier("keyframe-mover-selection")
                .padding(.top, 6)
            HStack(spacing: 8) {
                Button("−1 frame") { move(layer, times: times, delta: -state.project.frameDuration) }
                    .frame(maxWidth: .infinity, minHeight: 44)
                Button("To Playhead") { move(layer, times: times, delta: state.currentTime - (times.min() ?? state.currentTime)) }
                    .frame(maxWidth: .infinity, minHeight: 44)
                Button("+1 frame") { move(layer, times: times, delta: state.project.frameDuration) }
                    .frame(maxWidth: .infinity, minHeight: 44)
            }
            .buttonStyle(.borderless)
            .disabled(times.isEmpty)
        }
        .padding(.horizontal, 12)
        .background(Theme.surface)
    }

    private func move(_ layer: Layer, times: [Double], delta: Double) {
        guard !times.isEmpty, abs(delta) > 1e-8 else { return }
        state.beginEdit("Move Keyframes")
        let result = state.moveKeyframeSelection(of: layer, times: times, by: delta)
        state.endEdit()
        message = result == nil ? "That destination is occupied." : nil
    }
}
