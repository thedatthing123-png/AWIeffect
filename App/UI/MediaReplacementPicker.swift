import SwiftUI
import PhotosUI
import CoreTransferable
import UniformTypeIdentifiers

/// File transfer avoids holding a second full-size bitmap in the editor.
private struct ReplacementPhoto: Transferable {
    let url: URL
    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .image) { received in
            let url = FileManager.default.temporaryDirectory
                .appendingPathComponent(UUID().uuidString)
                .appendingPathExtension(received.file.pathExtension)
            try FileManager.default.copyItem(at: received.file, to: url)
            return ReplacementPhoto(url: url)
        }
    }
}

struct MediaReplacementPicker: View {
    @ObservedObject var state: EditorState
    @ObservedObject var launcher: MediaLauncher
    @State private var target: MediaReplacement?
    @State private var choose = false
    @State private var files = false
    @State private var photos = false
    @State private var item: PhotosPickerItem?
    @State private var job: Task<Void, Never>?

    var body: some View {
        ZStack {
            Color.clear.allowsHitTesting(false)
            if choose {
                Color.black.opacity(0.42).ignoresSafeArea().contentShape(Rectangle())
                    .onTapGesture { cancelChoice() }
                    .accessibilityHidden(true)
                sourceChoice
                    .accessibilityElement(children: .contain)
                    .accessibilityAddTraits(.isModal)
                    .accessibilityAction(.escape) { cancelChoice() }
            } else if job != nil {
                Color.black.opacity(0.24).contentShape(Rectangle()).onTapGesture {}
                HStack(spacing: 12) {
                    ProgressView().tint(Theme.playhead)
                    Text("Replacing media").font(.subheadline.bold())
                    Button("Cancel") { job?.cancel() }.frame(minHeight: 44).foregroundStyle(Theme.accentGlow)
                }
                .padding(.horizontal, 14).glass(radius: 12).foregroundStyle(Theme.text)
            }
        }
        .allowsHitTesting(choose || job != nil)
        .onChange(of: launcher.replaceTarget) { _, id in
            guard let id else { return }
            launcher.replaceTarget = nil
            guard job == nil, let request = MediaReplacement(state, layerID: id) else { return }
            state.pause()
            target = request
            if request.audioOnly { files = true } else { choose = true }
        }
        .photosPicker(isPresented: $photos, selection: $item, matching: .any(of: [.images, .videos]))
        .onChange(of: item) { _, selection in
            guard let selection else { return }
            item = nil
            replace(temporary: true) {
                if selection.supportedContentTypes.contains(where: { $0.conforms(to: .movie) }) {
                    if let movie = try await selection.loadTransferable(type: PickedMovie.self) { return movie.url }
                } else if let photo = try await selection.loadTransferable(type: ReplacementPhoto.self) {
                    return photo.url
                }
                throw CocoaError(.fileReadCorruptFile)
            }
        }
        .fileImporter(isPresented: $files, allowedContentTypes: target?.audioOnly == true ? [.audio, .movie] : [.image, .movie]) { result in
            if case .success(let url) = result { replace(temporary: false) { url } }
        }
        .onDisappear { job?.cancel() }
    }

    // Keep the chooser over the lower controls. The canvas stays visible
    // and no system action sheet has to dismiss before a picker can open.
    private var sourceChoice: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Replace Media").font(.headline)
                Spacer()
                Button("Cancel", action: cancelChoice)
                    .font(.subheadline.weight(.semibold)).foregroundStyle(Theme.accentGlow)
                    .frame(minWidth: 60, minHeight: 44)
                    .accessibilityIdentifier("replace-media-cancel")
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    Text("The new source fills this layer’s frame. Timing, masks and effects stay.")
                        .font(.subheadline).foregroundStyle(Theme.textDim).fixedSize(horizontal: false, vertical: true)
                    if let layer = state.selectedLayer, layer.cutout != nil || layer.drawingID != nil || layer.relight != nil {
                        Text("The old source’s cutout, drawing and relight maps will detach. You can undo this.")
                            .font(.footnote).foregroundStyle(Theme.keyframe).fixedSize(horizontal: false, vertical: true)
                    }
                    sourceButton("Photo Library", icon: "photo.on.rectangle.angled") {
                        choose = false
                        photos = true
                    }
                    sourceButton("Files", icon: "folder") {
                        choose = false
                        files = true
                    }
                }
                .padding(.vertical, 4)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .padding(.horizontal, 16).padding(.top, 6).padding(.bottom, 12)
        .frame(maxWidth: 430, maxHeight: 268)
        .background(Theme.panel, in: RoundedRectangle(cornerRadius: 19))
        .overlay(RoundedRectangle(cornerRadius: 19).strokeBorder(Theme.stroke))
        .foregroundStyle(Theme.text)
        .padding(12)
        .frame(maxHeight: .infinity, alignment: .bottom)
    }

    private func sourceButton(_ name: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: icon).foregroundStyle(Theme.accentGlow).frame(width: 24)
                Text(name).font(.subheadline.weight(.semibold))
                Spacer()
                Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(Theme.textDim)
            }
            .padding(.horizontal, 14).frame(minHeight: 48)
            .background(Theme.stage.opacity(0.55), in: RoundedRectangle(cornerRadius: 11))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(name)
    }

    private func cancelChoice() {
        choose = false
        target = nil
    }

    @MainActor private func replace(temporary: Bool, source: @escaping () async throws -> URL) {
        guard let target, job == nil else { return }
        let store = state.store
        job = Task { @MainActor in
            defer { job = nil; self.target = nil }
            do {
                let url = try await source()
                defer { if temporary { try? FileManager.default.removeItem(at: url) } }
                try Task.checkCancellation()
                let worker = Task.detached(priority: .userInitiated) {
                    try await target.prepare(url, store: store)
                }
                let copy = try await withTaskCancellationHandler(operation: { try await worker.value },
                                                                 onCancel: { worker.cancel() })
                guard !Task.isCancelled, state.replaceMedia(target, with: copy.content) else {
                    try? FileManager.default.removeItem(at: copy.storedURL)
                    if !Task.isCancelled { state.recoveryNotice = "The layer changed. Select it and choose Replace Media again." }
                    return
                }
            } catch {
                if !Task.isCancelled { state.recoveryNotice = "Couldn’t replace media. \(error.localizedDescription)" }
            }
        }
    }
}
