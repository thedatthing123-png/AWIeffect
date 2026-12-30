import Foundation
import AVFoundation
import ImageIO
import UniformTypeIdentifiers

/// Preserve the original bytes, including the logical canvas and per-frame
/// delays. A file picker, pasteboard or Photos asset may supply a proxy suffix.
enum GIFMediaType {
    static func isGIF(_ source: CGImageSource) -> Bool {
        guard let type = CGImageSourceGetType(source) else { return false }
        return (type as String) == UTType.gif.identifier
    }

    static func looksLikeGIF(_ data: Data) -> Bool {
        data.starts(with: "GIF87a".utf8) || data.starts(with: "GIF89a".utf8)
    }

    static func dimensions(_ data: Data) -> (Int, Int)? {
        guard looksLikeGIF(data),
              let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache:false] as CFDictionary),
              isGIF(source), CGImageSourceGetCount(source) > 0,
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int,
              let h = props[kCGImagePropertyPixelHeight] as? Int, w > 0, h > 0,
              CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceThumbnailMaxPixelSize: 64
              ] as CFDictionary) != nil else { return nil }
        return (w, h)
    }

    static func originalExtension(_ file: URL, fallback: String) -> String {
        // Only ask ImageIO to identify a possible GIF, never load a full movie.
        guard let reader = try? FileHandle(forReadingFrom: file) else { return fallback }
        defer { try? reader.close() }
        guard let bytes = try? reader.read(upToCount: 6),
              looksLikeGIF(bytes) || fallback.lowercased() == "gif",
              let source = CGImageSourceCreateWithURL(file as CFURL, [kCGImageSourceShouldCache:false] as CFDictionary),
              let identifier = CGImageSourceGetType(source),
              let type = UTType(identifier as String), type.conforms(to: .image) else { return fallback }
        return type.preferredFilenameExtension ?? fallback
    }
}

/// The composition ID makes a target unambiguous even for copied layers.
struct FootageTarget: Hashable {
    var comp: UUID
    var layer: UUID
}

struct FootageBatch: Equatable, Identifiable {
    struct Source: Hashable {
        var document: UUID?
        var reference: String
        var soundOnly: Bool
        var legacyName: String?
        var unreferencedLayer: UUID?

        init(_ item: ImportedFootage, layer: UUID) {
            document = item.sourceDocument
            reference = item.sourceReference
            soundOnly = item.soundOnly == true
            // Older AEP imports have numeric IDs without a document namespace.
            if document == nil && UInt32(reference) != nil { legacyName = item.name }
            if reference.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { unreferencedLayer = layer }
        }
    }

    var id: Source
    var label: String
    var targets: Set<FootageTarget>
    var locked = 0

    init(_ item: ImportedFootage, in comp: UUID, layer: UUID) {
        id = Source(item, layer: layer)
        let file = URL(string: item.sourceReference)?.lastPathComponent.removingPercentEncoding ?? ""
        label = item.name.isEmpty ? (file.isEmpty ? "Missing footage" : file) : item.name
        targets = [FootageTarget(comp: comp, layer: layer)]
    }
}

extension Project {
    /// Importers store a flat precomp library. Stamp before copy/paste, not on reopen.
    mutating func identifyFootageSources() {
        let document = id
        func stamp(_ comp: inout Project) {
            for i in comp.layers.indices where comp.layers[i].importedFootage != nil {
                comp.layers[i].importedFootage?.sourceDocument = document
            }
        }
        stamp(&self)
        var library = precomps
        for i in library.indices { stamp(&library[i]) }
        precomps = library
    }

    func missingFootageBatches(includeLibrary: Bool) -> [FootageBatch] {
        var bySource: [FootageBatch.Source: Int] = [:]
        var batches: [FootageBatch] = []
        func index(_ comp: Project) {
            for layer in comp.layers {
                guard let missing = layer.importedFootage else { continue }
                let key = FootageBatch.Source(missing, layer: layer.id)
                let slot = bySource[key] ?? batches.count
                if slot == batches.count {
                    bySource[key] = slot
                    var item = FootageBatch(missing, in: comp.id, layer: layer.id)
                    item.targets = []
                    batches.append(item)
                }
                if layer.isLocked { batches[slot].locked += 1 }
                else { batches[slot].targets.insert(FootageTarget(comp: comp.id, layer: layer.id)) }
            }
        }
        index(self)
        if includeLibrary { for item in precomps { index(item) } }
        return batches
    }

    /// Use only the exact placeholders the editor reviewed. Recheck their
    /// identity and locks because an asynchronous copy may finish after undo.
    mutating func relink(_ batch: FootageBatch, with media: LayerContent) -> Int {
        switch media {
        case .audio: guard batch.id.soundOnly else { return 0 }
        case .video, .image: guard !batch.id.soundOnly else { return 0 }
        default: return 0
        }
        let ids = Set(batch.targets.map(\.comp))
        func replace(_ comp: inout Project) -> Int {
            var changed = 0
            for i in comp.layers.indices {
                let layer = comp.layers[i]
                guard !layer.isLocked, let placeholder = layer.importedFootage,
                      batch.targets.contains(FootageTarget(comp: comp.id, layer: layer.id)),
                      FootageBatch.Source(placeholder, layer: layer.id) == batch.id else { continue }
                comp.layers[i].content = media
                comp.layers[i].importedFootage = nil
                comp.layers[i].relight = nil
                comp.layers[i].fill = Animated(.white)
                changed += 1
            }
            if changed > 0 { comp.preRenderProxy = nil; comp.modifiedAt = Date() }
            return changed
        }
        var count = 0
        if ids.contains(id) { count = replace(&self) }
        if ids.count > 1 || !ids.contains(id) {
            var library = precomps
            for i in library.indices where ids.contains(library[i].id) { count += replace(&library[i]) }
            precomps = library
        }
        return count
    }
}

struct RelinkCopy {
    static func prepareSound(_ url: URL, store: ProjectStore, projectID: UUID) async throws -> Self {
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
        let file = try store.importMedia(fileAt: url, ext: url.pathExtension, into: projectID)
        return RelinkCopy(content: .audio(fileName: file, duration: duration),
                          storedURL: store.mediaURL(file, projectID: projectID))
    }

    let content: LayerContent
    let storedURL: URL

    /// Called on a worker. Image metadata and a small decoder probe avoid a
    /// full camera-roll bitmap and a second Data copy on the editor thread.
    static func prepare(_ url: URL, store: ProjectStore, projectID: UUID) async throws -> Self {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let ext = GIFMediaType.originalExtension(url, fallback: url.pathExtension)
        let size: (Int, Int)
        let audio: Bool?
        if UTType(filenameExtension: ext)?.conforms(to: .movie) == true {
            let asset = AVURLAsset(url: url)
            guard let video = try await asset.loadTracks(withMediaType: .video).first else {
                throw CocoaError(.fileReadCorruptFile)
            }
            let (dimensions, transform) = try await video.load(.naturalSize, .preferredTransform)
            let bounds = CGRect(origin: .zero, size: dimensions).applying(transform)
            guard bounds.width.isFinite, bounds.height.isFinite,
                  (1...65536).contains(bounds.width), (1...65536).contains(bounds.height) else {
                throw CocoaError(.fileReadCorruptFile)
            }
            size = (Int(bounds.width.rounded()), Int(bounds.height.rounded()))
            let sound = try await asset.loadTracks(withMediaType: .audio)
            audio = !sound.isEmpty
        } else {
            let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                           kCGImageSourceThumbnailMaxPixelSize: 64]
            guard let image = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let info = CGImageSourceCopyPropertiesAtIndex(image, 0, nil) as? [CFString: Any],
                  let width = info[kCGImagePropertyPixelWidth] as? Int,
                  let height = info[kCGImagePropertyPixelHeight] as? Int,
                  width > 0, height > 0,
                  CGImageSourceCreateThumbnailAtIndex(image, 0, options as CFDictionary) != nil else {
                throw CocoaError(.fileReadCorruptFile)
            }
            size = (width, height)
            audio = nil
        }
        try Task.checkCancellation()
        let file = try store.importMedia(fileAt: url, ext: ext.isEmpty ? "png" : ext, into: projectID)
        let content: LayerContent
        if let audio {
            content = .video(fileName: file, pixelWidth: size.0, pixelHeight: size.1, hasAudio: audio)
        } else {
            content = .image(fileName: file, pixelWidth: size.0, pixelHeight: size.1)
        }
        return Self(content: content, storedURL: store.mediaURL(file, projectID: projectID))
    }
}
