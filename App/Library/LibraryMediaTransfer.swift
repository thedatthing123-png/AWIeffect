import AVFoundation
import Foundation
import UniformTypeIdentifiers

/// Transfers source media without adding or altering a timeline layer.
enum LibraryMediaTransfer {
    enum Destination: String, Sendable {
        case overlay, sound
    }

    enum Failure: LocalizedError {
        case unsupported, invalidRange, incompatibleFolder, cannotExport
        var errorDescription: String? {
            switch self {
            case .unsupported: return "Use an image or video for an overlay, or audio or a video with sound for Sound Library."
            case .invalidRange: return "Start and end must be source times inside the media, with end after start."
            case .incompatibleFolder: return "Choose a folder in the destination library."
            case .cannotExport: return "The selected clip could not be exported for the library."
            }
        }
    }

    @discardableResult
    static func save(_ source: URL, to destination: Destination, title: String?,
                     folder: UUID?, start: Double?, end: Double?, root: URL = UserLibrary.folder) async throws -> UserLibrary.Item {
        let work = Task.detached(priority: .userInitiated) {
            try await transfer(source, to: destination, title: title, folder: folder, start: start, end: end, root: root)
        }
        return try await withTaskCancellationHandler(operation: { try await work.value }, onCancel: { work.cancel() })
    }

    private static func transfer(_ source: URL, to destination: Destination, title: String?,
                                 folder: UUID?, start: Double?, end: Double?, root: URL) async throws -> UserLibrary.Item {
        let access = source.startAccessingSecurityScopedResource()
        defer { if access { source.stopAccessingSecurityScopedResource() } }

        if let folder, try !UserLibrary.snapshot(in: root).folders.contains(where: {
            $0.id == folder && ($0.sounds == true) == (destination == .sound)
        }) { throw Failure.incompatibleFolder }

        let title = title ?? source.deletingPathExtension().lastPathComponent
        let type = UTType(filenameExtension: source.pathExtension)
        if type?.conforms(to: .image) == true {
            guard destination == .overlay else { throw Failure.unsupported }
            guard start == nil, end == nil else { throw Failure.invalidRange }
            try Task.checkCancellation()
            return try UserLibrary.save(file: source, name: title, to: folder, in: root)
        }
        let asset = AVURLAsset(url: source)
        let mediaType: AVMediaType = destination == .sound ? .audio : .video
        let tracks = try await asset.loadTracks(withMediaType: mediaType)
        guard !tracks.isEmpty else { throw Failure.unsupported }
        let isDirectMedia = destination == .sound ? UserLibrary.isSound(source) : UserLibrary.isVideo(source)
        if isDirectMedia, start == nil, end == nil {
            try Task.checkCancellation()
            return try UserLibrary.save(file: source, name: title, to: folder, in: root)
        }

        let duration = try await asset.load(.duration)
        let first = start ?? 0
        let last = end ?? duration.seconds
        guard duration.seconds.isFinite, first.isFinite, last.isFinite, first >= 0, last <= duration.seconds + 0.000001,
              last > first else { throw Failure.invalidRange }
        let lower = CMTime(seconds: first, preferredTimescale: 60_000)
        let upper = end == nil ? duration : min(duration, CMTime(seconds: last, preferredTimescale: 60_000))
        guard upper > lower else { throw Failure.invalidRange }

        let sound = destination == .sound
        let preset = sound ? AVAssetExportPresetAppleM4A : AVAssetExportPresetPassthrough
        guard let exporter = AVAssetExportSession(asset: asset, presetName: preset) else { throw Failure.cannotExport }
        let file = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString).appendingPathExtension(sound ? "m4a" : "mov")
        defer { try? FileManager.default.removeItem(at: file) }
        exporter.timeRange = CMTimeRange(start: lower, end: upper)
        try await exporter.export(to: file, as: sound ? .m4a : .mov)
        try Task.checkCancellation()
        return try UserLibrary.save(file: file, name: title, to: folder, in: root)
    }
}
