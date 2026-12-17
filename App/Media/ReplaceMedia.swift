import Foundation
import AVFoundation

/// One use of a source, including a missing imported footage layer. Never
/// resolve by name or effect ID, even when a precomp uses the same file.
struct MediaReplacement: Equatable {
    let root: UUID
    let composition: UUID
    let layerID: UUID
    let source: LayerContent
    let footage: ImportedFootage?
    var audioOnly: Bool { if case .audio = source { return true }; return false }

    @MainActor init?(_ state: EditorState, layerID: UUID) {
        guard let layer = state.selectedLayer, layer.id == layerID,
              layer.supportsMediaReplacement, !layer.isLocked else { return nil }
        root = state.rootProject.id
        composition = state.project.id
        self.layerID = layerID
        source = layer.content
        footage = layer.importedFootage
    }

    func prepare(_ url: URL, store: ProjectStore) async throws -> RelinkCopy {
        if !audioOnly { return try await RelinkCopy.prepare(url, store: store, projectID: root) }
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let asset = AVURLAsset(url: url)
        let duration = try await asset.load(.duration).seconds
        let tracks = try await asset.loadTracks(withMediaType: .audio)
        guard duration.isFinite, duration > 0,
              !tracks.isEmpty else {
            throw CocoaError(.fileReadCorruptFile)
        }
        try Task.checkCancellation()
        let file = try store.importMedia(fileAt: url, ext: url.pathExtension, into: root)
        return RelinkCopy(content: .audio(fileName: file, duration: duration),
                          storedURL: store.mediaURL(file, projectID: root))
    }
}

extension Layer {
    var supportsMediaReplacement: Bool {
        !isGroup && (mediaFile != nil || importedFootage != nil)
    }
}

extension EditorState {
    /// Recheck after the asynchronous picker/copy. Keep the original layer
    /// rectangle, including animated size and scale, in composition space.
    func replaceMedia(_ target: MediaReplacement, with content: LayerContent) -> Bool {
        guard !liveGesture, !editGroupOpen, let i = selectedIndex,
              MediaReplacement(self, layerID: target.layerID) == target else { return false }
        switch content {
        case .audio: guard target.audioOnly else { return false }
        case .video, .image: guard !target.audioOnly else { return false }
        default: return false
        }
        mutate("Replace Media") { p in
            p.layers[i].content = content
            p.layers[i].importedFootage = nil
            if target.footage != nil { p.layers[i].fill = Animated(.white) }
            // These refer to pixels in the previous source. User masks,
            // source effect IDs, timing, animation and links remain intact.
            p.layers[i].drawingID = nil
            p.layers[i].cutout = nil
            p.layers[i].relight = nil
            p.preRenderProxy = nil
        }
        AudioPreview.shared.invalidate()
        return true
    }
}
