import SwiftUI

struct LetterOutlineControl: View {
    @ObservedObject var state: EditorState
    let restore: Bool
    @State private var confirm = false
    @State private var problem: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Button {
                if restore { confirm = true }
                else {
                    do { try state.createLetterOutlines() }
                    catch { problem = error.localizedDescription }
                }
            } label: {
                HStack(spacing: 9) {
                    Image(systemName: restore ? "textformat" : "point.topleft.down.to.point.bottomright.curvepath")
                        .foregroundStyle(Theme.accentGlow)
                    Text(restore ? "Restore Editable Text" : "Create Letter Outlines")
                        .font(.subheadline.weight(.semibold))
                    Spacer()
                    Image(systemName: "arrow.right").font(.caption)
                }
                .foregroundStyle(Theme.text)
                .padding(.horizontal, 12)
                .frame(minHeight: 44)
                .background(Theme.surface, in: RoundedRectangle(cornerRadius: 10))
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier(restore ? "shape-restore-text" : "text-create-outlines")
            .disabled(state.selectedLayer?.isLocked != false || state.textTyping)
            .confirmationDialog("Replace these paths with the saved title?", isPresented: $confirm, titleVisibility: .visible) {
                Button("Restore Editable Text", role: .destructive) { state.restoreOutlineText() }
            } message: {
                Text("This removes your path edits. Duplicate the layer first to keep both versions.")
            }
            .alert("Couldn’t create outlines", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) {
                Button("OK") { problem = nil }
            } message: { Text(problem ?? "") }
            Text(restore
                 ? "Contours of one letter share the first contour’s paint. Restore the title to edit its wording and animation."
                 : "Capture visible letters at this frame as editable paths. The original type, animation and styling stay saved. Paths start with a solid fill.")
                .font(.caption).foregroundStyle(Theme.textDim).fixedSize(horizontal: false, vertical: true)
        }
    }
}
