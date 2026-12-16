import SwiftUI

struct TextMotionShelf: View {
    @ObservedObject var state: EditorState
    let didApply: (UUID) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var motions: [TextMotionTemplate] = []
    @State private var name = ""
    @State private var fit = true
    @State private var wholeTitle = false
    @State private var message: String?
    @State private var loading = true
    private let library = TextMotionLibrary()

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack {
                        TextField("Motion name", text: $name)
                        Button("Save", action: save).buttonStyle(.borderless)
                            .disabled(loading || name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                } header: {
                    Text("Save this layer’s animators")
                } footer: {
                    Text("Reuse the motion and letter effects across projects. The new title keeps its wording and base style.")
                }
                .listRowBackground(Theme.surface)
                if loading {
                    ProgressView()
                } else if motions.isEmpty {
                    Text("Add an animator, then save it here to use it on another title.")
                        .foregroundStyle(Theme.textDim).font(.callout).listRowBackground(Theme.surface)
                } else {
                    Section {
                        Picker("Timing", selection: $fit) {
                            Text("Fit Layer").tag(true)
                            Text("Keep Timing").tag(false)
                        }.pickerStyle(.segmented)
                        if motions.contains(where: { $0.hasLetterTargets }) {
                            Toggle("Expand letter picks to full text", isOn: $wholeTitle)
                        }
                    } footer: {
                        Text(fit ? "Stretches the motion to the layer’s duration." :
                            "Keeps the original seconds from the layer start. Long animations can extend past the end.")
                    }
                    .listRowBackground(Theme.surface)
                    Section("Tap to apply") {
                        ForEach(motions) { motion in
                            Button { apply(motion) } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: "diamond.lefthalf.filled")
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(motion.name).font(.headline).foregroundStyle(Theme.text)
                                        Text("\(motion.animators.count) animator\(motion.animators.count == 1 ? "" : "s") · \(motion.duration, specifier: "%.2f") s")
                                            .font(.caption).foregroundStyle(Theme.textDim)
                                    }
                                    Spacer()
                                    Image(systemName: "plus.circle")
                                }
                                .contentShape(Rectangle())
                            }
                            .swipeActions(allowsFullSwipe: false) {
                                Button("Delete", role: .destructive) {
                                    do {
                                        try library.delete(motion)
                                        motions.removeAll { $0.id == motion.id }
                                    } catch { message = error.localizedDescription }
                                }
                            }
                        }
                    }.listRowBackground(Theme.surface)
                }
            }
            .scrollContentBackground(.hidden)
            .background(Theme.background)
            .navigationTitle("My Motion")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .task {
                let store = library
                do { motions = try await Task.detached(priority: .userInitiated) { try store.load() }.value }
                catch { message = error.localizedDescription }
                loading = false
            }
            .alert("My Motion", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
                Button("OK") { message = nil }
            } message: { Text(message ?? "") }
        }
        .tint(Theme.accentGlow)
        .preferredColorScheme(.dark)
        .presentationDetents([.medium, .large])
    }

    private func save() {
        guard let layer = state.selectedLayer, let motion = TextMotionTemplate(name: name, layer: layer) else {
            message = "Add an animator to the current text layer first."
            return
        }
        guard !motions.contains(where: { $0.name.localizedCaseInsensitiveCompare(motion.name) == .orderedSame }) else {
            message = "This name is already saved. Choose a different name."
            return
        }
        do {
            try library.save(motion)
            motions.insert(motion, at: 0)
            name = ""
        } catch { message = error.localizedDescription }
    }

    private func apply(_ motion: TextMotionTemplate) {
        guard let layer = state.selectedLayer, !layer.isLocked else {
            message = "Select an unlocked text layer first."
            return
        }
        var added: UUID?
        state.editText("Apply Text Motion") { title in
            added = motion.apply(to: &title, start: layer.inPoint, duration: layer.outPoint - layer.inPoint,
                                 fit: fit, wholeTitle: wholeTitle)
        }
        if let added {
            didApply(added)
            dismiss()
        } else { message = "Choose a text layer with a positive duration." }
    }
}
