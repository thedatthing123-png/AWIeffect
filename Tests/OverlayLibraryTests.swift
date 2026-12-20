import XCTest
import AVFoundation
import ImageIO
@testable import AWIeffect

final class OverlayLibraryTests: XCTestCase {
    #if AWI_LIVE_OVERLAY && targetEnvironment(simulator)
    private func verifyLegacyClip(_ url: URL, in library: URL, originalBytes: Int) async throws {
        XCTAssertTrue(UserLibrary.needsOverlayConversion(url, in: library))
        let mp4 = library.appendingPathComponent(UUID().uuidString + ".mp4")
        defer { try? FileManager.default.removeItem(at: mp4) }
        let frames: Int, width: Int, sample: Int, x: Int, y: Int
        let period: Double
        // Frame counts and asymmetric bright regions measured on the source with
        // ffprobe + area averages. ASF advertises twice the true picture rate.
        switch originalBytes {
        case 1_614_506:  (frames, width, sample, x, y, period) = (150, 1280, 85, 2, 12, 1.0/30)
        case 17_786_287: (frames, width, sample, x, y, period) = (1551, 1280, 122, 8, 15, 1.0/25)
        case 118_203_160: (frames, width, sample, x, y, period) = (19, 1920, 18, 6, 15, 1.0/30)
        case 199_074_080: (frames, width, sample, x, y, period) = (32, 1920, 15, 1, 13, 1001.0/24000)
        default: throw UserLibrary.Failure.unexpectedPack
        }
        let poster = try XCTUnwrap(LegacyOverlay.poster(url))
        XCTAssertLessThanOrEqual(poster.width, 320)
        try await LegacyOverlay.convert(url, to: mp4)
        let asset = AVURLAsset(url: mp4)
        let tracks = try await asset.loadTracks(withMediaType: .video)
        let track = try XCTUnwrap(tracks.first)
        let duration = try await asset.load(.duration)
        XCTAssertEqual(duration.seconds, Double(frames) * period, accuracy: 0.002)
        let size = try await track.load(.naturalSize)
        XCTAssertEqual(size, CGSize(width: width, height: width * 9 / 16))
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
        ])
        guard reader.canAdd(output) else { throw UserLibrary.Failure.unreadableMedia }
        reader.add(output)
        XCTAssertTrue(reader.startReading())
        var n = 0
        while let frame = output.copyNextSampleBuffer() {
            XCTAssertEqual(CMSampleBufferGetPresentationTimeStamp(frame).seconds, Double(n) * period, accuracy: 0.002)
            if n == sample {
                let image = try XCTUnwrap(CMSampleBufferGetImageBuffer(frame))
                guard CVPixelBufferLockBaseAddress(image, .readOnly) == kCVReturnSuccess else {
                    throw UserLibrary.Failure.unreadableMedia
                }
                defer { CVPixelBufferUnlockBaseAddress(image, .readOnly) }
                let bytes = try XCTUnwrap(CVPixelBufferGetBaseAddress(image)).assumingMemoryBound(to: UInt8.self)
                let w = CVPixelBufferGetWidth(image), h = CVPixelBufferGetHeight(image)
                let stride = CVPixelBufferGetBytesPerRow(image)
                func level(_ row: Int) -> Double {
                    var total: Double = 0
                    var count = 0
                    for j in (row*h/16)..<((row+1)*h/16) {
                        for i in (x*w/16)..<((x+1)*w/16) {
                            let p = bytes.advanced(by: j*stride + i*4)
                            total += 0.0722*Double(p[0]) + 0.7152*Double(p[1]) + 0.2126*Double(p[2])
                            count += 1
                        }
                    }
                    return total / Double(count)
                }
                XCTAssertGreaterThan(level(y), level(15-y) + 20, "Vertical orientation of \(originalBytes)")
            }
            n += 1
        }
        XCTAssertEqual(reader.status, .completed)
        XCTAssertEqual(n, frames)
        print("OVERLAY_CONVERT bytes=\(originalBytes) frames=\(n) duration=\(duration.seconds)")
    }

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
        var converted = 0
        var unsupported: [String: Int] = [:]
        var extensions: [String: Int] = [:]
        for item in library.items {
            let ext = item.url.pathExtension.lowercased()
            extensions[ext, default: 0] += 1
            let size = try item.url.resourceValues(forKeys: [.fileSizeKey]).fileSize
            bytes += Int64(try XCTUnwrap(size))
            if ["avi", "wmv"].contains(ext) {
                try await verifyLegacyClip(item.url, in: root, originalBytes: try XCTUnwrap(size))
                converted += 1
            } else if UserLibrary.isVideo(item.url) {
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
        XCTAssertEqual(converted, 4)
        XCTAssertTrue(unsupported.isEmpty, "Unable to open overlays: \(unsupported)")
        try FileManager.default.removeItem(at: base)
        print("OVERLAY_REVIEW resumed=\(saved) installed=\(bytes) formats=\(extensions) unreadableTracksOrImages=\(unsupported)")
    }
    #endif

    func testDamagedLegacyFilesDoNotPublishAnEmptyVideoOrOverwriteMedia() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let pack = root.appendingPathComponent(".awi-molob-2434113483")
        try FileManager.default.createDirectory(at: pack, withIntermediateDirectories: true)
        let url = pack.appendingPathComponent(UUID().uuidString + ".avi")
        let output = root.appendingPathComponent("out.mp4")
        let sample = Data([1, 2, 3, 4])
        try sample.write(to: url)
        XCTAssertTrue(UserLibrary.needsOverlayConversion(url, in: root))
        XCTAssertFalse(UserLibrary.needsOverlayConversion(root.appendingPathComponent(url.lastPathComponent), in: root))
        XCTAssertFalse(UserLibrary.needsOverlayConversion(pack.appendingPathComponent("clip.wmv"), in: root))
        XCTAssertNil(LegacyOverlay.poster(url))
        do { try await LegacyOverlay.convert(url, to: output); XCTFail("Truncated AVI was accepted") } catch { }
        XCTAssertFalse(FileManager.default.fileExists(atPath: output.path))
        try sample.write(to: output)
        do { try await LegacyOverlay.convert(url, to: output); XCTFail("Existing media was replaced") } catch { }
        XCTAssertEqual(try Data(contentsOf: output), sample)
        XCTAssertEqual(try Data(contentsOf: url), sample)
    }

    func testSoundRangeAndRenameKeepStableLibraryItem() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let root = directory.appendingPathComponent("Library")
        let source = directory.appendingPathComponent("source.wav")
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 44_100))
        buffer.frameLength = buffer.frameCapacity
        let samples = try XCTUnwrap(buffer.floatChannelData?[0])
        for i in 0..<Int(buffer.frameLength) { samples[i] = sin(Float(i) * 0.1) * 0.25 }
        try AVAudioFile(forWriting: source, settings: format.settings).write(from: buffer)
        let folder = try UserLibrary.createFolder("Impacts", parent: nil, sounds: true, in: root)
        let saved = try await LibraryMediaTransfer.save(source, to: .sound, title: "Slice", folder: folder.id,
                                                         start: 0.25, end: 0.65, root: root)
        XCTAssertTrue(saved.sound)
        let duration = try await AVURLAsset(url: saved.url).load(.duration)
        XCTAssertEqual(duration.seconds, 0.4, accuracy: 0.05)
        try UserLibrary.organize(saved, name: saved.name, folder: nil, in: root)
        try UserLibrary.rename(saved, to: "Hit", in: root)
        let current = try XCTUnwrap(UserLibrary.snapshot(in: root).items.first)
        XCTAssertEqual(current.id, saved.id)
        XCTAssertEqual(current.name, "Hit")
        XCTAssertNil(current.folder, "Renaming with a stale item must preserve its current location")
    }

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
