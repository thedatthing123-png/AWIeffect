import XCTest
import AVFoundation
import ImageIO
@testable import AWIeffect

final class OverlayLibraryTests: XCTestCase {
    #if AWI_LIVE_OVERLAY && targetEnvironment(simulator)
    // Explicit workflow opt-in. No footage is ever included in review artifacts.
    private func verifyDriveDelivery() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        let expected = OverlayPackCache.current
        let cache = OverlayPackCache(file: base.appendingPathComponent("pack.zip"),
                                     archiveBytes: expected.archiveBytes, installedBytes: expected.installedBytes)
        let url = try XCTUnwrap(OverlayPackCache.sourceURL)
        let root = base.appendingPathComponent("Library")
        try cache.prepareForInstall()
        let partial = Progress(totalUnitCount: cache.archiveBytes)
        let observer = partial.observe(\.completedUnitCount, options: [.new]) { progress, _ in
            if progress.completedUnitCount >= 4 * 1024 * 1024 && !progress.isCancelled { progress.cancel() }
        }
        do {
            try await cache.download(from: url, progress: partial)
            XCTFail("Expected an interrupted transfer")
        } catch {
            guard partial.isCancelled else { throw error }
        }
        observer.invalidate()
        let saved = cache.savedBytes
        XCTAssertGreaterThan(saved, 0)
        XCTAssertLessThan(saved, cache.archiveBytes)
        try cache.prepareForInstall()
        try await cache.download(from: url, progress: Progress(totalUnitCount: cache.archiveBytes))
        XCTAssertEqual(cache.savedBytes, cache.archiveBytes)
        try cache.checkCapacity(saved: cache.archiveBytes)
        try UserLibrary.installPack(from: cache.file, in: root, progress: Progress(totalUnitCount: 181))
        try cache.discard()
        let library = try UserLibrary.snapshot(in: root)
        let collection = try XCTUnwrap(library.installedPack)
        let folders = library.folders.filter { $0.parent == collection }
        XCTAssertEqual(folders.count, 4)
        XCTAssertEqual(library.items.count, 181)
        XCTAssertEqual(Set(library.items.compactMap(\.folder)), Set(folders.map(\.id)))
        var bytes: Int64 = 0
        var unsupported: [String: Int] = [:]
        var extensions: [String: Int] = [:]
        for item in library.items {
            let ext = item.url.pathExtension.lowercased()
            extensions[ext, default: 0] += 1
            let size = try item.url.resourceValues(forKeys: [.fileSizeKey]).fileSize
            bytes += Int64(try XCTUnwrap(size))
            if UserLibrary.isVideo(item.url) {
                let asset = AVURLAsset(url: item.url)
                if (try? await asset.loadTracks(withMediaType: .video).first) == nil {
                    unsupported[ext, default: 0] += 1
                }
            } else {
                let readable = autoreleasepool {
                    CGImageSourceCreateWithURL(item.url as CFURL, nil).map { CGImageSourceGetCount($0) > 0 } ?? false
                }
                if !readable { unsupported[ext, default: 0] += 1 }
            }
        }
        XCTAssertEqual(bytes, cache.installedBytes)
        try FileManager.default.removeItem(at: base)
        print("OVERLAY_REVIEW resumed=\(saved) installed=\(bytes) formats=\(extensions) unreadableTracksOrImages=\(unsupported)")
    }
    #endif

    func testLibrarySearchUsesNestedFoldersWordsAndFormatsWithoutCrossingShelves() throws {
        let pack = UserLibrary.Folder(name: "Pack")
        let fx = UserLibrary.Folder(name: "Éclairs", parent: pack.id)
        let loose = UserLibrary.Folder(name: "Elsewhere")
        func item(_ file: String, _ folder: UUID?) -> UserLibrary.Item {
            .init(url: URL(fileURLWithPath: "/tmp/" + file), name: "Soft pulse", folder: folder)
        }
        let library = UserLibrary.Snapshot(folders: [pack, fx, loose],
            items: [item("a.mp4", fx.id), item("b.mov", loose.id), item("d.mov", nil), item("c.wav", nil)])
        XCTAssertTrue(library.matches(" ", folder: pack.id, sounds: false).isEmpty)
        XCTAssertEqual(library.matches("Eclairs  pulse", folder: pack.id, sounds: false).map(\.id), ["a.mp4"])
        XCTAssertEqual(library.matches("soft", folder: pack.id, sounds: false).map(\.id), ["a.mp4"])
        XCTAssertEqual(library.matches("MOV", folder: nil, sounds: false).map(\.id), ["b.mov", "d.mov"])
        XCTAssertEqual(library.matches("soft", folder: nil, sounds: true).map(\.id), ["c.wav"])
    }

    func testLibraryKeepsLegacyMediaAndPersistsNamesAndMoves() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let legacy = root.appendingPathComponent("fire.png")
        try Data([1, 2, 3]).write(to: legacy)

        let folder = try UserLibrary.createFolder("Effects", parent: nil, in: root)
        let subfolder = try UserLibrary.createFolder("Fire", parent: folder.id, in: root)
        let item = try XCTUnwrap(UserLibrary.snapshot(in: root).items.first)
        XCTAssertEqual(item.name, "fire")
        try UserLibrary.organize(item, name: "Fire Overlay", folder: subfolder.id, in: root)
        try UserLibrary.renameFolder(subfolder.id, to: "Fire & Smoke", in: root)

        let saved = try UserLibrary.snapshot(in: root)
        XCTAssertEqual(saved.items.first?.url, legacy)
        XCTAssertEqual(saved.items.first?.name, "Fire Overlay")
        XCTAssertEqual(saved.items.first?.folder, subfolder.id)
        XCTAssertTrue(saved.folders.contains { $0.parent == folder.id && $0.name == "Fire & Smoke" })
        XCTAssertEqual(try Data(contentsOf: legacy), Data([1, 2, 3]))
    }

    func testPackCreatesOriginalFoldersAndDoesNotInstallTwice() async throws {
        #if AWI_LIVE_OVERLAY && targetEnvironment(simulator)
        executionTimeAllowance = 600
        try await verifyDriveDelivery()
        #endif
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: base) }
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        let root = base.appendingPathComponent("Library")
        let zip = base.appendingPathComponent("pack.zip")
        let userFolder = try UserLibrary.createFolder("Handmade", parent: nil, in: root)
        let indexURL = root.appendingPathComponent(".library.json")
        let earlierIndex = try Data(contentsOf: indexURL)
        let builder = try ZipArchive.Writer(url: zip)
        let counts = ["backgrounds": 50, "other overlays": 75, "particles": 29, "shockwaves": 27]
        for (group, count) in counts {
            for i in 0..<count {
                try builder.add("Molob 300k FREE overlay pack/\(group)/Overlay \(i).mp4", data: Data([1, 2, 3]))
            }
        }
        try builder.finish()
        try UserLibrary.installPack(from: zip, in: root, progress: Progress(totalUnitCount: 181))
        let snapshot = try UserLibrary.snapshot(in: root)
        let collection = try XCTUnwrap(snapshot.installedPack)
        XCTAssertEqual(snapshot.items.count, 181)
        XCTAssertEqual(snapshot.folders.filter { $0.parent == collection }.count, 4)
        for folder in snapshot.folders where folder.parent == collection {
            XCTAssertEqual(snapshot.items.filter { $0.folder == folder.id }.count, counts[folder.name])
        }
        // Simulate interruption after the atomic directory move, before
        // consolidating the new pack into the existing library index.
        try earlierIndex.write(to: indexURL, options: .atomic)
        let recovered = try UserLibrary.snapshot(in: root)
        XCTAssertEqual(recovered.installedPack, collection)
        XCTAssertEqual(recovered.folders, snapshot.folders)
        XCTAssertTrue(recovered.folders.contains(userFolder))
        XCTAssertEqual(Set(recovered.items.map(\.id)), Set(snapshot.items.map(\.id)))
        let first = try XCTUnwrap(recovered.items.first)
        XCTAssertEqual(try Data(contentsOf: first.url), Data([1, 2, 3]))
        try UserLibrary.organize(first, name: "Night Rain", folder: userFolder.id, in: root)
        let edited = try XCTUnwrap(UserLibrary.snapshot(in: root).items.first { $0.id == first.id })
        XCTAssertEqual(edited.folder, userFolder.id)
        XCTAssertEqual(edited.name, "Night Rain")
        XCTAssertThrowsError(try UserLibrary.installPack(from: zip, in: root, progress: Progress(totalUnitCount: 181)))
        XCTAssertEqual(try UserLibrary.snapshot(in: root).items.count, 181)
        try UserLibrary.remove(edited, in: root)
        XCTAssertEqual(try UserLibrary.snapshot(in: root).items.count, 180)
        XCTAssertFalse(FileManager.default.fileExists(atPath: first.url.path))
    }
}
