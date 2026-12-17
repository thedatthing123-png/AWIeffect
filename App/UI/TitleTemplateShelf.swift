import SwiftUI

struct TitleTemplateShelf: View {
    @ObservedObject var state: EditorState
    @Environment(\.dismiss) private var dismiss
    @State private var items: [TitleTemplate] = []
    @State private var selected: UUID?
    @State private var fit = true
    @State private var loading = true
    @State private var busy = false
    @State private var draft = ""
    @State private var editing: TitleTemplate?
    @State private var naming = false
    @State private var deleting: TitleTemplate?
    @State private var message: String?
    private let store = TitleTemplateStore()
    private var choice: TitleTemplate? { items.first { $0.id == selected } }
    private var media: URL { state.store.mediaFolder(for: state.rootProject.id) }

    var body: some View {
        NavigationStack {
            GeometryReader { geo in
                let compact = geo.size.height < 480
                VStack(spacing: compact ? 6 : 12) {
                    if loading {
                        Spacer()
                        ProgressView("Opening templates")
                        Spacer()
                    } else if let layer = state.selectedLayer, layer.text != nil {
                        if let item = choice {
                            if compact {
                                HStack(spacing: 12) {
                                    stage(item, layer).frame(width: geo.size.width * 0.43)
                                    list
                                }
                            } else {
                                stage(item, layer).frame(height: min(252, geo.size.height * 0.34))
                                list
                            }
                            footer(item, layer)
                        } else {
                            Spacer()
                            Image(systemName: "rectangle.stack.badge.plus").font(.system(size: 36))
                                .foregroundStyle(Theme.accentGlow)
                            Text("Save this title’s look").font(.title3.bold())
                            Text("Reuse colors, 3D materials, animators and effects on another title. Its words, font and layout stay in place.")
                                .font(.subheadline).foregroundStyle(Theme.textDim)
                                .multilineTextAlignment(.center).frame(maxWidth: 320)
                            Button("Save as Template") { beginNaming(nil) }
                                .buttonStyle(.borderedProminent).tint(Theme.accent).controlSize(.large)
                            Spacer()
                        }
                    } else {
                        Text("Select a text layer to use templates.")
                    }
                }
                .padding(.horizontal, 14).padding(.vertical, compact ? 3 : 8)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .background(Theme.background.ignoresSafeArea())
            .navigationTitle("My Templates")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() }.disabled(busy) }
                ToolbarItem(placement: .primaryAction) {
                    Button { beginNaming(nil) } label: {
                        Label("Save Current Title", systemImage: "plus")
                    }.accessibilityLabel("Save Current Title").disabled(loading || busy || state.selectedLayer?.text == nil)
                }
            }
            .task {
                let library = store
                do {
                    items = try await Task.detached(priority: .userInitiated) { try library.load() }.value
                    selected = items.first?.id
                } catch { message = error.localizedDescription }
                loading = false
            }
            .alert(editing == nil ? "Save Current Title" : "Rename Template", isPresented: $naming) {
                TextField("Template name", text: $draft)
                Button("Cancel", role: .cancel) {}
                Button(editing == nil ? "Save" : "Rename", action: commitName)
            }
            .alert("Delete template?", isPresented: Binding(get: { deleting != nil }, set: {
                if !$0 { deleting = nil }
            }), presenting: deleting) { entry in
                Button("Cancel", role: .cancel) {}
                Button("Delete", role: .destructive) { remove(entry) }
            } message: { entry in
                Text("Delete “\(entry.name)” from your library? Titles already using it will stay unchanged.")
            }
            .alert("My Templates", isPresented: Binding(get: { message != nil }, set: {
                if !$0 { message = nil }
            })) { Button("OK") { message = nil } } message: { Text(message ?? "") }
        }
        .disabled(busy)
        .preferredColorScheme(.dark)
        .tint(Theme.accentGlow)
    }

    private func stage(_ item: TitleTemplate, _ layer: Layer) -> some View {
        TitleTemplateStage(template: item, layer: layer, fit: fit, markers: state.textPresetBeats,
                           assets: store.assets(item.id))
            .id(item.id.uuidString + (fit ? "-fit" : "-original"))
    }

    private var list: some View {
        ScrollView {
            LazyVStack(spacing: 6) {
                ForEach(items) { item in
                    let current = item.id == selected
                    HStack(spacing: 0) {
                        Button { selected = item.id } label: {
                            HStack(spacing: 11) {
                                Image(systemName: item.hasMotion ? "waveform.path" : "textformat")
                                    .foregroundStyle(current ? Theme.accentGlow : Theme.textDim)
                                    .frame(width: 34, height: 34)
                                    .background(Theme.stage.opacity(0.65), in: RoundedRectangle(cornerRadius: 9))
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(item.name).font(.subheadline.weight(.semibold)).lineLimit(1)
                                    Text("\(item.duration, specifier: "%.2f")s  ·  \(item.animatorCount) animators  ·  \(item.effectCount) FX")
                                        .font(.caption.monospacedDigit()).foregroundStyle(Theme.textDim)
                                }
                                Spacer(minLength: 2)
                                if current { Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.playhead) }
                            }.padding(.leading, 10).frame(minHeight: 57).contentShape(Rectangle())
                        }.buttonStyle(.plain).accessibilityAddTraits(current ? .isSelected : [])
                        Menu {
                            Button { beginNaming(item) } label: { Label("Rename", systemImage: "pencil") }
                            Button(role: .destructive) { deleting = item } label: { Label("Delete", systemImage: "trash") }
                        } label: { Image(systemName: "ellipsis").frame(width: 44, height: 48) }
                        .accessibilityLabel("Manage \(item.name)")
                    }
                    .background(current ? Theme.accent.opacity(0.23) : Theme.surface, in: RoundedRectangle(cornerRadius: 12))
                    .overlay(RoundedRectangle(cornerRadius: 12).stroke(current ? Theme.accentGlow.opacity(0.6) : Theme.stroke))
                }
            }.padding(1)
        }
    }

    private func footer(_ item: TitleTemplate, _ layer: Layer) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Button { fit.toggle() } label: {
                HStack(spacing: 9) {
                    Image(systemName: fit ? "checkmark.square.fill" : "square").font(.title3)
                    Text("Adapt to new duration").font(.subheadline.weight(.medium)).foregroundStyle(Theme.text)
                    Spacer()
                    Text("\(fit ? layer.outPoint - layer.inPoint : item.duration, specifier: "%.2f")s")
                        .font(.caption.monospacedDigit())
                }.frame(minHeight: 42).contentShape(Rectangle())
            }
            .accessibilityLabel("Adapt to new duration")
            .accessibilityValue(fit ? "On" : "Off")
            Text(item.needsLink ? "Layer links need a new source. Your words, font and layout stay." :
                 "Replaces styling, animators and effects. Keeps words, font and layout.")
                .font(.caption).foregroundStyle(Theme.textDim).fixedSize(horizontal: false, vertical: true)
            Button { apply(item) } label: {
                Text("Apply Template").font(.headline).frame(maxWidth: .infinity, minHeight: 46)
                    .foregroundStyle(.white)
                    .background(LinearGradient(colors: [Theme.accent, Color(hex: 0x554596)],
                                               startPoint: .topLeading, endPoint: .bottomTrailing),
                                in: RoundedRectangle(cornerRadius: 13))
            }.disabled(layer.isLocked).padding(.top, 3)
        }
    }

    private func beginNaming(_ item: TitleTemplate?) {
        editing = item
        draft = item?.name ?? ""
        naming = true
    }

    private func commitName() {
        let label = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !label.isEmpty else { message = "Enter a template name."; return }
        guard !items.contains(where: { $0.id != editing?.id && $0.name.localizedCaseInsensitiveCompare(label) == .orderedSame })
        else { message = "That name is taken. Choose another."; return }
        if let item = editing {
            do {
                try store.rename(item, to: label)
                items = items.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
                selected = item.id
            } catch { message = error.localizedDescription }
            return
        }
        guard let layer = state.selectedLayer, let item = TitleTemplate(name: label, layer: layer) else {
            message = "Choose a text layer with a positive duration."
            return
        }
        busy = true
        let library = store, source = media
        Task {
            defer { busy = false }
            do {
                try await Task.detached(priority: .userInitiated) { try library.save(item, media: source) }.value
                items.insert(item, at: 0)
                selected = item.id
            } catch { message = error.localizedDescription }
        }
    }

    private func remove(_ item: TitleTemplate) {
        do {
            try store.delete(item.id)
            items.removeAll { $0.id == item.id }
            if selected == item.id { selected = items.first?.id }
        } catch { message = error.localizedDescription }
    }

    private func apply(_ item: TitleTemplate) {
        guard let i = state.selectedIndex, !state.project.layers[i].isLocked,
              state.project.layers[i].text != nil else { return }
        let original = state.project.layers[i]
        let dest = media, library = store, adapt = fit
        busy = true
        Task {
            defer { busy = false }
            do {
                let mapping = try await Task.detached(priority: .userInitiated) {
                    try library.prepare(item, media: dest)
                }.value
                var applied = false
                defer {
                    if !applied {
                        for file in mapping.values { try? FileManager.default.removeItem(at: dest.appendingPathComponent(file)) }
                    }
                }
                guard state.selectedIndex == i, state.project.layers.indices.contains(i),
                      state.project.layers[i] == original, media == dest else {
                    message = "The selected layer changed. Choose it again."
                    return
                }
                var updated = original
                guard item.apply(to: &updated, fit: adapt, files: mapping) else {
                    message = "Check the clip duration and try again."
                    return
                }
                state.mutate("Apply Text Template") { $0.layers[i] = updated }
                applied = true
                dismiss()
            } catch { message = error.localizedDescription }
        }
    }
}
