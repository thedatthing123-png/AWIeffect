import SwiftUI
import UniformTypeIdentifiers

/// Only appears in Scene Settings when the current workspace has placeholders.
/// The layer's own one-tap picker always replaces just that use.
struct MissingFootageList: View {
    @ObservedObject var state: EditorState
    @EnvironmentObject private var launcher: MediaLauncher
    @State private var batches: [FootageBatch] = []
    @State private var expanded = false

    var body: some View {
        VStack(spacing: 0) {
            if !batches.isEmpty {
                VStack(spacing: 0) {
                    Button { expanded.toggle() } label: {
                        HStack {
                            Label("Missing footage", systemImage: "film.stack")
                            Spacer()
                            Text("\(batches.count)").monospacedDigit().foregroundStyle(Theme.textDim)
                            Image(systemName: expanded ? "chevron.up" : "chevron.down")
                                .font(.caption).foregroundStyle(Theme.accentGlow)
                        }
                        .font(.subheadline.weight(.semibold)).frame(minHeight: 44).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("scene-missing-sources")
                    .accessibilityValue(expanded ? "Expanded" : "Collapsed")
                    if expanded {
                        Text(state.isInPrecomp
                             ? "Link matching uses in this timeline. Open Scene Settings at the project level to include other compositions."
                             : "Choose a file once for every unlocked use of that source, including nested compositions. To replace one clip, tap its layer.")
                            .font(.caption).foregroundStyle(Theme.textDim)
                            .frame(maxWidth: .infinity, alignment: .leading).padding(.bottom, 6)
                        ForEach(batches) { batch in
                            Divider().overlay(Theme.stroke)
                            Button { launcher.relinkFileTarget = batch } label: {
                                HStack(spacing: 8) {
                                    Image(systemName: batch.id.soundOnly ? "waveform" : "link")
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(batch.label).lineLimit(1).truncationMode(.middle).foregroundStyle(Theme.text)
                                        Text(sourceDetail(batch)).font(.caption2).foregroundStyle(Theme.textDim)
                                            .lineLimit(1).truncationMode(.middle)
                                    }
                                    Spacer(minLength: 6)
                                    Text(batch.targets.isEmpty ? "Locked" : "Link \(batch.targets.count)")
                                        .font(.caption.bold()).foregroundStyle(Theme.accentGlow)
                                }
                                .frame(minHeight: 48).contentShape(Rectangle())
                            }
                            .buttonStyle(.plain).disabled(batch.targets.isEmpty)
                            .accessibilityIdentifier("link-source-\(batch.targets.count)")
                        }
                    }
                }
                .font(.subheadline)
                .padding(.horizontal, 10).glass(radius: 10)
                .foregroundStyle(Theme.text).tint(Theme.accentGlow)
            }
        }
        .onChange(of: state.project.modifiedAt, initial: true) { _, _ in refresh() }
        .onChange(of: state.project.id) { _, _ in refresh() }
    }

    private func refresh() {
        batches = state.project.missingFootageBatches(includeLibrary: !state.isInPrecomp)
    }

    private func sourceDetail(_ batch: FootageBatch) -> String {
        let ref = batch.id.reference
        let file = URL(string: ref)?.lastPathComponent.removingPercentEncoding ?? ""
        let tag = UInt32(ref) != nil ? "Source \(ref)" : (file.isEmpty ? "Source file" : file)
        return batch.locked == 0 ? tag : "\(tag) · \(batch.locked) locked"
    }
}

struct FootageFilePicker: View {
    @ObservedObject var state: EditorState
    @ObservedObject var launcher: MediaLauncher
    @State private var showing = false
    @State private var pending: FootageBatch?
    @State private var copying = false
    @State private var job: Task<Void, Never>?

    var body: some View {
        ZStack {
            Color.clear.allowsHitTesting(false)
            if copying {
                Color.black.opacity(0.24).ignoresSafeArea().contentShape(Rectangle()).onTapGesture {}
                HStack(spacing: 12) {
                    ProgressView().tint(Theme.playhead)
                    Text("Linking footage").font(.subheadline.bold())
                    Button("Cancel") { job?.cancel() }.frame(minHeight: 44).foregroundStyle(Theme.accentGlow)
                }
                .padding(.horizontal, 14).glass(radius: 12).foregroundStyle(Theme.text)
            }
        }
        .allowsHitTesting(copying)
        .onChange(of: launcher.relinkFileTarget) { _, request in
            guard let request else { return }
            launcher.relinkFileTarget = nil
            guard !copying else { return }
            pending = request
            showing = true
        }
        .fileImporter(isPresented: $showing, allowedContentTypes: pending?.id.soundOnly == true ? [.audio, .movie] : [.image, .movie]) { result in
            defer { pending = nil }
            guard let batch = pending, case .success(let url) = result else { return }
            link(url, to: batch)
        }
        .onDisappear { job?.cancel() }
    }

    @MainActor private func link(_ url: URL, to batch: FootageBatch) {
        state.pause()
        let comp = state.project.id
        let root = state.rootProject.id
        let store = state.store
        copying = true
        job = Task { @MainActor in
            defer { copying = false; job = nil }
            do {
                let worker = Task.detached(priority: .userInitiated) {
                    if batch.id.soundOnly {
                        return try await RelinkCopy.prepareSound(url, store: store, projectID: root)
                    }
                    return try await RelinkCopy.prepare(url, store: store, projectID: root)
                }
                let copy = try await withTaskCancellationHandler(operation: { try await worker.value },
                                                                  onCancel: { worker.cancel() })
                var applied = false
                defer { if !applied { try? FileManager.default.removeItem(at: copy.storedURL) } }
                guard !Task.isCancelled, state.project.id == comp, state.rootProject.id == root else { return }
                var update = state.project
                let count = update.relink(batch, with: copy.content)
                guard count > 0, !state.liveGesture, !state.editGroupOpen else {
                    state.recoveryNotice = "The selection changed. Choose the missing footage again."
                    return
                }
                state.mutate(count == 1 ? "Relink Footage" : "Relink \(count) Clips") { $0 = update }
                applied = true
                AudioPreview.shared.invalidate()
            } catch {
                if !Task.isCancelled { state.recoveryNotice = "Couldn’t link this file. \(error.localizedDescription)" }
            }
        }
    }
}
