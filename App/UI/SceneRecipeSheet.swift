import SwiftUI

struct SceneRecipeSheet: View {
    @ObservedObject var state: EditorState
    @Environment(\.dismiss) private var dismiss
    @State private var source = SceneRecipe.example
    @State private var selection: SceneRecipe.Draft?
    @State private var before: Project?
    @State private var note = ""
    @State private var preview: UIImage?
    @State private var previewTime = 0.0
    @State private var showingGuide = false
    @FocusState private var editing: Bool

    var body: some View {
        NavigationStack {
            VStack(spacing: 10) {
                if let preview {
                    Image(uiImage: preview).resizable().scaledToFit().frame(maxHeight: 180)
                    if let selection {
                        Slider(value: $previewTime, in: 0...max(0.001,selection.project.duration),
                               onEditingChanged: { moving in if !moving { render(selection.project) } })
                            .accessibilityLabel("Preview time")
                        Text(String(format: "%.3f s",previewTime)).font(.caption.monospacedDigit())
                    }
                }
                TextEditor(text:$source)
                    .font(.system(size: 13, design:.monospaced))
                    .autocorrectionDisabled().textInputAutocapitalization(.never)
                    .focused($editing)
                    .accessibilityLabel("Build recipe")
                    .onChange(of:source) { _,_ in selection = nil; before = nil; preview = nil; note = "" }
                if !note.isEmpty { Text(note).font(.caption).frame(maxWidth:.infinity,alignment:.leading) }
                HStack {
                    Button("Syntax") { showingGuide = true }
                    Spacer()
                    Button("Preview",action: inspect).buttonStyle(.bordered)
                    Button("Build",action: apply).buttonStyle(.borderedProminent).disabled(selection == nil)
                }
            }
            .padding()
            .navigationTitle("Build layers")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement:.cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement:.primaryAction) {
                    Menu {
                        ShareLink(item:source) { Label("Share recipe",systemImage:"square.and.arrow.up") }
                        Section("Replace recipe") {
                            Button("Title with fitted backing") { source = SceneRecipe.fitTitle }
                            Button("Animated paths") { source = SceneRecipe.example }
                        }
                    } label: { Label("Recipe options",systemImage:"ellipsis.circle") }
                }
            }
            .sheet(isPresented:$showingGuide) {
                NavigationStack {
                    ScrollView {
                        Text(SceneRecipe.schema).textSelection(.enabled).padding()
                        if let l = state.selectedLayer {
                            Text("Selected layer").font(.caption)
                            Text(l.id.uuidString).font(.caption.monospaced()).textSelection(.enabled)
                        }
                    }.navigationTitle("Recipe syntax")
                    .toolbar { Button("Done") { showingGuide = false } }
                }
            }
        }.onAppear { previewTime = state.currentTime }
    }
    private func render(_ p: Project) {
        let store = state.store, root = state.rootProject.id
        preview = Renderer.shared?.renderImage(project:p, time:min(previewTime,max(0,p.duration-p.frameDuration)),
                                               maxDimension:540, mediaURL:{ store.mediaURL($0, projectID:root) })
        if preview == nil { note = "Preview unavailable. No layers added."; selection = nil }
    }
    private func inspect() {
        editing = false
        do {
            guard let input = try JSONSerialization.jsonObject(with: Data(source.utf8)) as? SceneRecipe.Fields else {
                throw SceneRecipe.Failure("Expected a JSON object containing layers.")
            }
            let project = state.project
            let draft = try SceneRecipe.prepare(input,in:project)
            before = project
            selection = draft
            note = "\(draft.ids.count) new layers · One undo step"
            render(draft.project)
        } catch { note = error.localizedDescription; selection = nil; before = nil; preview = nil }
    }
    private func apply() {
        guard let draft = selection, let original = before else { return }
        do {
            try SceneRecipe.commit(draft,original:original,editor:state)
            dismiss()
        } catch { note = error.localizedDescription; selection = nil }
    }
}
