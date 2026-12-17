import XCTest
@testable import AWIeffect

final class OverlayLibraryTests: XCTestCase {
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

    func testPackCreatesOriginalFoldersAndDoesNotInstallTwice() throws {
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
