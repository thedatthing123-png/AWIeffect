import Foundation
import Darwin
import UniformTypeIdentifiers
import ZIPFoundation

enum UserLibrary {
    struct Folder: Codable, Identifiable, Equatable, Sendable {
        var id = UUID()
        var name: String
        var parent: UUID? = nil
        /// Absent on original libraries and installed overlay packs.
        var sounds: Bool? = nil
    }

    struct Item: Identifiable, Sendable {
        let url: URL
        let name: String
        let folder: UUID?
        let sound: Bool
        var id: String { url.lastPathComponent }

        init(url: URL, name: String, folder: UUID?) {
            self.url = url
            self.name = name
            self.folder = folder
            self.sound = UserLibrary.isSound(url)
        }
    }

    struct Index: Codable, Sendable {
        struct Details: Codable, Sendable {
            var name: String
            var folder: UUID?
        }

        var folders: [Folder] = []
        var details: [String: Details] = [:]
        var installedPack: UUID?
    }

    struct Snapshot: Sendable {
        /// A folder normally lists only its own media. A search also reaches
        /// its descendants, so a pack and its subfolders can be searched together.
        func matches(_ query: String, folder: UUID?, sounds: Bool) -> [Item] {
            let tokens = query.split(whereSeparator: { $0.isWhitespace }).map(String.init)
            guard !tokens.isEmpty else {
                return items.filter { $0.sound == sounds && (folder == nil || $0.folder == folder) }
            }
            let byID = Dictionary(folders.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            var paths: [UUID: String] = [:]
            for group in folders where (group.sounds == true) == sounds {
                var visited = Set<UUID>()
                var names = [String]()
                var id: UUID? = group.id
                while let key = id, visited.insert(key).inserted, let current = byID[key] {
                    names.append(current.name)
                    if key == folder { break }
                    id = current.parent
                }
                if let folder, !visited.contains(folder) { continue }
                paths[group.id] = names.joined(separator: " ")
            }
            return items.filter { item in
                guard item.sound == sounds else { return false }
                let path = item.folder.flatMap { paths[$0] }
                if folder != nil && path == nil { return false }
                let fields = [item.name, path ?? "", item.url.pathExtension].joined(separator: " ")
                return tokens.allSatisfy { fields.localizedStandardContains($0) }
            }
        }

        var folders: [Folder] = []
        var items: [Item] = []
        var installedPack: UUID?
    }

    private static let lock = NSLock()
    private static let fm = FileManager.default
    static let videoExtensions: Set<String> = ["mov", "mp4", "m4v", "avi", "wmv"]
    private static let packCategories = ["backgrounds": 50, "other overlays": 75, "particles": 29, "shockwaves": 27]

    static var folder: URL {
        fm.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("MyLibrary", isDirectory: true)
    }

    static func needsOverlayConversion(_ url: URL, in root: URL = folder) -> Bool {
        guard ["avi", "wmv"].contains(url.pathExtension.lowercased()),
              UUID(uuidString: url.deletingPathExtension().lastPathComponent) != nil else { return false }
        return url.deletingLastPathComponent().standardizedFileURL.path ==
            packDirectory(in: root).standardizedFileURL.path
    }

    private static func packDirectory(in root: URL) -> URL {
        root.appendingPathComponent(".awi-molob-2434113483", isDirectory: true)
    }

    private static func readIndex(in root: URL) throws -> Index {
        let url = root.appendingPathComponent(".library.json")
        var index = fm.fileExists(atPath: url.path)
            ? try JSONDecoder().decode(Index.self, from: Data(contentsOf: url)) : Index()
        // Publishing the directory makes all 181 files and their names visible
        // together. If the process stopped then, merge its pack-only index.
        // Once the library index carries the pack ID, later user edits win.
        if index.installedPack == nil {
            let manifest = packDirectory(in: root).appendingPathComponent(".pack.json")
            if fm.fileExists(atPath: manifest.path) {
                let pack = try JSONDecoder().decode(Index.self, from: Data(contentsOf: manifest))
                guard let id = pack.installedPack, pack.folders.contains(where: { $0.id == id }) else {
                    throw Failure.unexpectedPack
                }
                index.folders.append(contentsOf: pack.folders)
                index.details.merge(pack.details) { existing, _ in existing }
                index.installedPack = id
            }
        }
        return index
    }

    private static func update(in root: URL, _ change: (inout Index) throws -> Void) throws {
        try lock.withLock {
            try fm.createDirectory(at: root, withIntermediateDirectories: true)
            var index = try readIndex(in: root)
            try change(&index)
            try JSONEncoder().encode(index).write(to: root.appendingPathComponent(".library.json"), options: .atomic)
        }
    }

    static func snapshot(in root: URL = folder) throws -> Snapshot {
        try lock.withLock {
            let index = try readIndex(in: root)
            guard fm.fileExists(atPath: root.path) else { return Snapshot() }
            // Older installs and all ordinary user imports live directly in root.
            var files = try fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isRegularFileKey], options: .skipsHiddenFiles)
            let pack = packDirectory(in: root)
            if index.installedPack != nil, fm.fileExists(atPath: pack.path) {
                files += try fm.contentsOfDirectory(at: pack, includingPropertiesForKeys: [.isRegularFileKey], options: .skipsHiddenFiles)
            }
            let items = files.filter { (supported($0) || isSound($0)) && (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true }.map { url in
                let details = index.details[url.lastPathComponent]
                return Item(url: url, name: details?.name ?? legacyName(url), folder: details?.folder)
            }
            return Snapshot(folders: index.folders, items: items.sorted {
                $0.name.localizedStandardCompare($1.name) == .orderedAscending
            }, installedPack: index.installedPack)
        }
    }

    private static func legacyName(_ url: URL) -> String {
        let base = url.deletingPathExtension().lastPathComponent
        let parts = base.split(separator: "-", maxSplits: 1)
        if parts.count == 2, parts[0].count == 13, UUID(uuidString: String(parts[1])) != nil {
            return (isSound(url) ? "Imported Sound " : isVideo(url) ? "Imported Clip " : "Imported Image ") + parts[1].prefix(4)
        }
        return base
    }

    static func isVideo(_ url: URL) -> Bool {
        videoExtensions.contains(url.pathExtension.lowercased())
    }

    static func isSound(_ url: URL) -> Bool {
        UTType(filenameExtension: url.pathExtension.lowercased())?.conforms(to: .audio) == true
    }

    private static func supported(_ url: URL) -> Bool {
        isVideo(url) || UTType(filenameExtension: url.pathExtension)?.conforms(to: .image) == true
    }

    static func createFolder(_ name: String, parent: UUID?, sounds: Bool = false, in root: URL = folder) throws -> Folder {
        let created = Folder(name: try cleanName(name), parent: parent, sounds: sounds ? true : nil)
        try update(in: root) { $0.folders.append(created) }
        return created
    }

    static func renameFolder(_ id: UUID, to name: String, in root: URL = folder) throws {
        let name = try cleanName(name)
        try update(in: root) { index in
            guard let i = index.folders.firstIndex(where: { $0.id == id }) else { return }
            index.folders[i].name = name
        }
    }

    static func organize(_ item: Item, name: String, folder target: UUID?, in root: URL = folder) throws {
        let name = try cleanName(name)
        try update(in: root) { $0.details[item.id] = .init(name: name, folder: target) }
    }

    static func rename(_ item: Item, to value: String, in root: URL = folder) throws {
        let name = try cleanName(value)
        try update(in: root) { index in
            guard fm.fileExists(atPath: item.url.path) else { throw Failure.missingItem }
            let folder = index.details[item.id] == nil ? item.folder : index.details[item.id]?.folder
            index.details[item.id] = .init(name: name, folder: folder)
        }
    }

    static func remove(_ item: Item, in root: URL = folder) throws {
        try fm.removeItem(at: item.url)
        try update(in: root) { $0.details.removeValue(forKey: item.id) }
    }

    private static func cleanName(_ value: String) throws -> String {
        let name = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw Failure.emptyName }
        return name
    }

    static func save(data: Data, ext: String, name: String, to target: UUID?, in root: URL = folder) throws {
        let suffix = GIFMediaType.looksLikeGIF(data) && GIFMediaType.dimensions(data) != nil ? "gif" : ext
        try store(ext: suffix, name: name, target: target, root: root) { try data.write(to: $0, options: .atomic) }
    }

    @discardableResult
    static func save(file: URL, name: String? = nil, to target: UUID?, in root: URL = folder) throws -> Item {
        let granted = file.startAccessingSecurityScopedResource()
        defer { if granted { file.stopAccessingSecurityScopedResource() } }
        let ext = GIFMediaType.originalExtension(file, fallback: file.pathExtension.isEmpty ? "mov" : file.pathExtension)
        return try store(ext: ext, name: name ?? file.deletingPathExtension().lastPathComponent, target: target, root: root) {
            try fm.copyItem(at: file, to: $0)
        }
    }

    /// Imports a Files selection under the current folder, retaining any selected directory structure.
    static func importSelection(_ urls: [URL], to target: UUID?, sounds: Bool = false, in root: URL = folder) -> Int {
        var failures = 0
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey]
        func copy(_ url: URL, to destination: UUID?) {
            do {
                let properties = try url.resourceValues(forKeys: keys)
                guard properties.isSymbolicLink != true else { return }
                if properties.isDirectory == true {
                    let children = try fm.contentsOfDirectory(at: url, includingPropertiesForKeys: Array(keys), options: .skipsHiddenFiles)
                    let group = try createFolder(url.lastPathComponent, parent: destination, sounds: sounds, in: root)
                    for child in children { copy(child, to: group.id) }
                } else if properties.isRegularFile == true, sounds ? isSound(url) : supported(url) {
                    try save(file: url, to: destination, in: root)
                }
            } catch {
                failures += 1
            }
        }
        for url in urls {
            let granted = url.startAccessingSecurityScopedResource()
            copy(url, to: target)
            if granted { url.stopAccessingSecurityScopedResource() }
        }
        return failures
    }

    @discardableResult
    private static func store(ext: String, name: String, target: UUID?, root: URL, write: (URL) throws -> Void) throws -> Item {
        let name = try cleanName(name)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        let id = UUID().uuidString + "." + ext
        let staged = root.appendingPathComponent("." + id)
        let visible = root.appendingPathComponent(id)
        defer { try? fm.removeItem(at: staged) }
        try write(staged)
        do {
            try update(in: root) { index in
                try fm.moveItem(at: staged, to: visible)
                index.details[id] = .init(name: name, folder: target)
            }
        } catch {
            try? fm.removeItem(at: visible)
            throw error
        }
        return Item(url: visible, name: name, folder: target)
    }

    static func installPack(from file: URL, in root: URL = folder, progress: Progress) throws {
        if progress.isCancelled { throw CancellationError() }
        // A stale UI or repeat install must not unpack another 2.83 GB. Check
        // again at publication in case another installer won the race.
        guard try lock.withLock({ try readIndex(in: root).installedPack == nil }) else {
            throw Failure.alreadyInstalled
        }
        let archive: Archive
        do { archive = try Archive(url: file, accessMode: .read) }
        catch { throw Failure.unexpectedPack }
        var counts: [String: Int] = [:]
        var files: [(Entry, String)] = []
        let supportedRoot = "Molob 300k FREE overlay pack"
        let limit = UInt64(OverlayPackCache.current.installedBytes)
        var total: UInt64 = 0
        for entry in archive {
            if progress.isCancelled { throw CancellationError() }
            if entry.type == .directory { continue }
            guard entry.type == .file, entry.uncompressedSize <= limit - total else { throw Failure.unexpectedPack }
            total += entry.uncompressedSize
            let parts = entry.path.split(separator: "/", omittingEmptySubsequences: false)
            guard parts.count == 3, parts[0] == supportedRoot,
                  packCategories[String(parts[1])] != nil,
                  !parts[2].isEmpty, !parts[2].contains("\\"), parts[2] != ".", parts[2] != "..",
                  supported(URL(fileURLWithPath: String(parts[2]))) else { throw Failure.unexpectedPack }
            let category = String(parts[1])
            counts[category, default: 0] += 1
            guard counts[category, default: 0] <= packCategories[category, default: 0] else { throw Failure.unexpectedPack }
            files.append((entry, category))
        }
        guard counts == packCategories else { throw Failure.unexpectedPack }

        let collection = Folder(name: "Molob 300k FREE Overlay Pack")
        let categories = packCategories.keys.sorted().map { Folder(name: $0, parent: collection.id) }
        let categoryIDs = Dictionary(uniqueKeysWithValues: categories.map { ($0.name, $0.id) })
        let cache = OverlayPackCache.current
        let staging = file == cache.file ? cache.staging :
            fm.temporaryDirectory.appendingPathComponent("awi-overlay-pack-" + collection.id.uuidString, isDirectory: true)
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: staging) }

        var details: [String: Index.Details] = [:]
        progress.totalUnitCount = Int64(files.count)
        for (entry, category) in files {
            if progress.isCancelled { throw CancellationError() }
            let original = URL(fileURLWithPath: entry.path)
            let id = UUID().uuidString + "." + original.pathExtension
            let output = staging.appendingPathComponent(id)
            guard fm.createFile(atPath: output.path, contents: nil) else { throw CocoaError(.fileWriteUnknown) }
            let writer = try FileHandle(forWritingTo: output)
            var remaining = entry.uncompressedSize
            do {
                let checksum = try archive.extract(entry, bufferSize: 256 * 1024) { data in
                    if progress.isCancelled { throw CancellationError() }
                    guard UInt64(data.count) <= remaining else { throw Failure.unexpectedPack }
                    try writer.write(contentsOf: data)
                    remaining -= UInt64(data.count)
                }
                try writer.close()
                guard remaining == 0, checksum == entry.checksum else { throw Failure.unexpectedPack }
            } catch {
                try? writer.close()
                if progress.isCancelled { throw CancellationError() }
                if error is Archive.ArchiveError { throw Failure.unexpectedPack }
                throw error
            }
            details[id] = .init(name: original.deletingPathExtension().lastPathComponent, folder: categoryIDs[category])
            progress.completedUnitCount += 1
        }
        let pack = Index(folders: [collection] + categories, details: details, installedPack: collection.id)
        try JSONEncoder().encode(pack).write(to: staging.appendingPathComponent(".pack.json"), options: .atomic)
        try lock.withLock {
            try fm.createDirectory(at: root, withIntermediateDirectories: true)
            guard try readIndex(in: root).installedPack == nil else { throw Failure.alreadyInstalled }
            let destination = packDirectory(in: root)
            guard !fm.fileExists(atPath: destination.path) else { throw Failure.unexpectedPack }
            if progress.isCancelled { throw CancellationError() }
            // Both locations are in the application container. A failed rename
            // must never fall back to copying gigabytes across volumes.
            guard Darwin.rename(staging.path, destination.path) == 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            // The pack is now committed. Failure to consolidate (e.g. low
            // storage) is recoverable on every read until the next edit.
            if let index = try? readIndex(in: root) {
                try? JSONEncoder().encode(index).write(to: root.appendingPathComponent(".library.json"), options: .atomic)
            }
        }
    }

    enum Failure: LocalizedError {
        case emptyName, unexpectedPack, alreadyInstalled, unreadableMedia, missingItem
        var errorDescription: String? {
            switch self {
            case .emptyName: return "Enter a name."
            case .missingItem: return "That library file is no longer available."
            case .unexpectedPack: return "The download doesn't match the Molob overlay pack."
            case .alreadyInstalled: return "This overlay pack is already in My Library."
            case .unreadableMedia: return "This file can't play on iPhone. Convert it to MP4 and import the copy."
            }
        }
    }
}
