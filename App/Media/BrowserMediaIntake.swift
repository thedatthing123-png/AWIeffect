import AVFoundation
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// The browser owns its file until insertion returns. Never use a page's MIME
/// type, URL suffix or suggested filename to choose the project's decoder.
private enum BrowserMediaIntake {
    enum Failure: LocalizedError {
        case unsupported, changed, editing, invalidTime

        var errorDescription: String? {
            switch self {
            case .unsupported: return "Choose an image or a playable video file. A webpage or streaming playlist can’t be added as a layer."
            case .changed: return "The composition changed. Open the intended composition and try again."
            case .editing: return "Finish the current gesture, then add the file again."
            case .invalidTime: return "Pick a time on the timeline and try again."
            }
        }
    }

    static func fileExtension(_ file: URL) throws -> String {
        let metadata = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard metadata.isRegularFile == true, metadata.isSymbolicLink != true,
              let size = metadata.fileSize, size > 0 else { throw Failure.unsupported }
        let input = try FileHandle(forReadingFrom: file)
        defer { try? input.close() }
        let header = try input.read(upToCount: 16) ?? Data()
        let box = String(decoding: header.dropFirst(4).prefix(4), as: UTF8.self)
        let brand = String(decoding: header.dropFirst(8).prefix(4), as: UTF8.self)
        // HEIC and AVIF also use ftyp. Give the actual still-image decoder
        // first choice. RelinkCopy verifies a decoded thumbnail before saving.
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        if let source = CGImageSourceCreateWithURL(file as CFURL, options),
           let identifier = CGImageSourceGetType(source),
           let type = UTType(identifier as String), type.conforms(to: .image),
           let ext = type.preferredFilenameExtension, !ext.isEmpty,
           CGImageSourceGetCount(source) > 0 {
            return ext
        }
        guard header.count >= 12 else { throw Failure.unsupported }
        if box == "ftyp" {
            if brand == "qt  " { return "mov" }
            if brand.hasPrefix("3gp") { return "3gp" }
            if brand.hasPrefix("3g2") { return "3g2" }
            if brand == "M4V " { return "m4v" }
            return "mp4"
        }
        if ["wide", "moov", "mdat"].contains(box) { return "mov" }
        throw Failure.unsupported
    }

    static func prepare(_ file: URL, store: ProjectStore, root: UUID) async throws -> (RelinkCopy, Double?) {
        try Task.checkCancellation()
        guard file.isFileURL else { throw Failure.unsupported }
        let access = file.startAccessingSecurityScopedResource()
        defer { if access { file.stopAccessingSecurityScopedResource() } }
        let ext = try fileExtension(file)
        let fm = FileManager.default
        var alias: URL?
        defer { if let alias { try? fm.removeItem(at: alias) } }
        if file.pathExtension != ext {
            // AVFoundation needs a real movie suffix even for a .download
            // file. Preserve the WebKit-owned name and avoid a second copy.
            let named = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathExtension(ext)
            alias = named
            do { try fm.linkItem(at: file, to: named) }
            catch { try fm.copyItem(at: file, to: named) }
        }
        let result = try await RelinkCopy.prepare(alias ?? file, store: store, projectID: root)
        do {
            try Task.checkCancellation()
            var seconds: Double?
            if case .video = result.content {
                let asset = AVURLAsset(url: result.storedURL)
                let (duration, playable) = try await asset.load(.duration, .isPlayable)
                guard playable, duration.seconds.isFinite, duration.seconds > 0 else { throw Failure.unsupported }
                let probe = AVAssetImageGenerator(asset: asset)
                probe.maximumSize = CGSize(width: 64, height: 64)
                _ = try await probe.image(at: .zero)
                seconds = duration.seconds
            }
            try Task.checkCancellation()
            return (result, seconds)
        } catch {
            try? fm.removeItem(at: result.storedURL)
            throw error
        }
    }
}

@MainActor extension EditorState {
    /// Validate the actual bytes before creating a reusable overlay. The
    /// project's copy is independent, so removing a library item later is safe.
    static func savePinOverlay(file: URL, pin: String, library: URL = UserLibrary.folder) async throws -> UserLibrary.Item {
        let worker = Task.detached(priority: .userInitiated) { () throws -> UserLibrary.Item in
            try Task.checkCancellation()
            guard file.isFileURL else { throw BrowserMediaIntake.Failure.unsupported }
            let ext = try BrowserMediaIntake.fileExtension(file)
            let fm = FileManager.default
            let named = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathExtension(ext)
            do { try fm.linkItem(at: file, to: named) }
            catch { try fm.copyItem(at: file, to: named) }
            defer { try? fm.removeItem(at: named) }
            let video = UserLibrary.isVideo(named)
            if video {
                let asset = AVURLAsset(url: named)
                let (duration, playable) = try await asset.load(.duration, .isPlayable)
                guard playable, duration.seconds.isFinite, duration.seconds > 0 else { throw BrowserMediaIntake.Failure.unsupported }
                let probe = AVAssetImageGenerator(asset: asset)
                probe.maximumSize = CGSize(width: 64, height: 64)
                _ = try await probe.image(at: .zero)
            } else {
                let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 64]
                guard let source = CGImageSourceCreateWithURL(named as CFURL, nil),
                      CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) != nil else {
                    throw BrowserMediaIntake.Failure.unsupported
                }
            }
            let kind = video ? "video" : (ext == "gif" ? "GIF" : "image")
            try Task.checkCancellation()
            return try UserLibrary.save(file: named, name: "Pinterest \(kind) · \(pin)", to: nil, in: library)
        }
        return try await withTaskCancellationHandler(operation: { try await worker.value }, onCancel: { worker.cancel() })
    }

    /// Commit to the captured composition using its latest layers and undo
    /// stack. A download may finish after other edits or a playhead move.
    @discardableResult
    func insertBrowserMedia(file: URL, at time: Double, projectID: UUID, rootID: UUID, libraryTitle: String? = nil) async throws -> UUID {
        try Task.checkCancellation()
        guard project.id == projectID, rootProject.id == rootID else { throw BrowserMediaIntake.Failure.changed }
        guard time.isFinite else { throw BrowserMediaIntake.Failure.invalidTime }
        let store = self.store
        let worker = Task.detached(priority: .userInitiated) {
            try await BrowserMediaIntake.prepare(file, store: store, root: rootID)
        }
        let (copy, duration) = try await withTaskCancellationHandler(operation: { try await worker.value },
                                                                    onCancel: { worker.cancel() })
        var committed = false
        defer { if !committed { try? FileManager.default.removeItem(at: copy.storedURL) } }
        try Task.checkCancellation()
        guard project.id == projectID, rootProject.id == rootID else { throw BrowserMediaIntake.Failure.changed }
        guard !isLiveGesture, !editGroupOpen else { throw BrowserMediaIntake.Failure.editing }
        let base = file.deletingPathExtension().lastPathComponent.trimmingCharacters(in: .whitespacesAndNewlines)
        let pinName = copy.storedURL.pathExtension.lowercased() == "gif" ? "Pinterest GIF"
            : (duration == nil ? "Pinterest image" : "Pinterest video")
        let title = libraryTitle ?? (base.hasPrefix("awi-pin-") ? pinName : base)
        guard insertImportedMedia(copy.content, title: title.isEmpty ? "Browser" : title,
                                  duration: duration, startingAt: time),
              let layer = selectedLayer, layer.content == copy.content else {
            throw BrowserMediaIntake.Failure.unsupported
        }
        committed = true
        multiSelection = nil
        multiAnchor = nil
        if linkPicking { endLinkPick(parent: nil) }
        return layer.id
    }
}
