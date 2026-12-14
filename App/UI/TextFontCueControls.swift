import SwiftUI

struct TextFontCueControls: View {
    @ObservedObject var state: EditorState
    let cue: TextFontCue
    @State private var expanded = false
    @State private var target: SlotTarget?

    private struct SlotTarget: Identifiable {
        let layer: UUID
        let cue: UUID
        let id: Int
        let font: String
    }

    var body: some View {
        DisclosureGroup("Font Changes", isExpanded: $expanded) {
            let time = state.currentTime
            VStack(alignment: .leading, spacing: 5) {
                Text("Choose a font at this frame. Move its key on the timeline to change the timing.")
                    .font(.caption).foregroundStyle(Theme.textDim)
                let options = [(-1, "Layer Font")] + cue.fonts.enumerated().map { ($0.offset, FontLibrary.displayName($0.element)) }
                let visible = cue.font(at: time).flatMap { cue.fonts.firstIndex(of: $0) } ?? -1
                TSMenuRow(title: "Font at Playhead", options: options, selection: visible) { slot in
                    update("Font Change") { item in
                        var key = Keyframe(time: time, value: Double(slot), interpolation: .hold)
                        key.curve = nil
                        item.slot.insertKeyframe(key)
                    }
                }
                ForEach(cue.fonts.indices, id: \.self) { i in
                    Button {
                        if let layer = state.selectedLayerID {
                            target = SlotTarget(layer: layer, cue: cue.id, id: i, font: cue.fonts[i])
                        }
                    } label: {
                        Label(FontLibrary.displayName(cue.fonts[i]), systemImage: "textformat")
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    }.buttonStyle(.plain)
                }
                if cue.slot.hasKeyframe(at: time) {
                    Button("Delete Font Key", role: .destructive) {
                        update("Delete Font Key") { $0.slot.toggleKeyframe(at: time) }
                    }.frame(minHeight: 44)
                }
            }.padding(.vertical, 6)
        }
        .padding(.horizontal, 10)
        .frame(minHeight: 44)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 10))
        .sheet(item: $target) { item in
            FontPicker(current: item.font, sample: state.selectedLayer?.text?.string ?? "Text") { name in
                guard state.selectedLayerID == item.layer, cue.id == item.cue else { return }
                update("Edit Font Slot") { value in
                    if value.fonts.indices.contains(item.id) { value.fonts[item.id] = name }
                }
            }
        }
    }

    private func update(_ label: String, _ body: (inout TextFontCue) -> Void) {
        let id = cue.id
        state.editText(label) { text in
            guard let i = text.fontCues?.firstIndex(where: { $0.id == id }) else { return }
            body(&text.fontCues![i])
        }
    }
}
