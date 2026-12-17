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
            if job != nil {
                Color.black.opacity(0.24).contentShape(Rectangle()).onTapGesture {}
                HStack(spacing: 12) {
                    ProgressView().tint(Theme.playhead)
                    Text("Replacing media").font(.subheadline.bold())
                    Button("Cancel") { job?.cancel() }.frame(minHeight: 44).foregroundStyle(Theme.accentGlow)
                }
                .padding(.horizontal, 14).glass(radius: 12).foregroundStyle(Theme.text)
            }
        }
        .allowsHitTesting(job != nil)
        .onChange(of: launcher.replaceTarget) { _, id in
            guard let id else { return }
            launcher.replaceTarget = nil
            guard job == nil, let request = MediaReplacement(state, layerID: id) else { return }
            state.pause()
            target = request
            if request.audioOnly { files = true } else { choose = true }
        }
        .confirmationDialog("Replace Media", isPresented: $choose, titleVisibility: .visible) {
            Button("Photo Library") { photos = true }
            Button("Files") { files = true }
            Button("Cancel", role: .cancel) { target = nil }
        } message: {
            Text("Only this layer changes. The new source fills its frame. Timing, masks and effects stay. Source cutouts, drawings and relight maps detach.")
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
        .fileImporter(isPresented: $files, allowedContentTypes: target?.audioOnly == true ? [.audio] : [.image, .movie]) { result in
            if case .success(let url) = result { replace(temporary: false) { url } }
        }
        .onDisappear { job?.cancel() }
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
