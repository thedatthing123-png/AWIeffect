import AVFoundation
import XCTest
@testable import AWIeffect

@MainActor final class SoundCueTests: XCTestCase {
    private func wave(_ url: URL, frames: AVAudioFrameCount = 12_000) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames))
        buffer.frameLength = frames
        for channel in 0..<2 {
            for i in 0..<Int(frames) { buffer.floatChannelData![channel][i] = Float(i%100) / 1_000 }
        }
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        try file.write(from: buffer)
    }

    func testFolderImportPreservesNestedCueNamesAndSeparatesOverlays() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("Effects")
        let library = root.appendingPathComponent("Library")
        try wave(source.appendingPathComponent("Hits/Impact.wav"))
        try Data([1,2,3]).write(to: source.appendingPathComponent("title.png"))
        _ = try UserLibrary.createFolder("Overlays", parent: nil, in: library)
        XCTAssertEqual(UserLibrary.importSelection([source], to: nil, sounds: true, in: library), 0)
        let snapshot = try UserLibrary.snapshot(in: library)
        let sounds = snapshot.folders.filter { $0.sounds == true }
        XCTAssertEqual(sounds.count, 2)
        let hits = try XCTUnwrap(sounds.first { $0.name == "Hits" })
        XCTAssertEqual(hits.parent, sounds.first { $0.name == "Effects" }?.id)
        XCTAssertEqual(snapshot.items.count, 1)
        let item = try XCTUnwrap(snapshot.items.first)
        XCTAssertTrue(item.sound)
        XCTAssertEqual(item.name, "Impact")
        XCTAssertEqual(item.folder, hits.id)
        try UserLibrary.organize(item, name: "Heavy Hit", folder: nil, in: library)
        let renamed = try XCTUnwrap(UserLibrary.snapshot(in: library).items.first)
        XCTAssertEqual(renamed.name, "Heavy Hit")
        XCTAssertNil(renamed.folder)
        XCTAssertEqual(item.id, renamed.id)
    }

    func testMixAuditionUsesPlayheadWithoutEditingAndStopCancelsLoading() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ProjectStore(root: root)
        var p = Project.new(name: "Mix", width: 96, height: 96, fps: 30, duration: 2)
        let folder = store.mediaFolder(for: p.id)
        try wave(folder.appendingPathComponent("bed.wav"), frames: 96_000)
        let bed = p.makeLayer(name: "Bed", content: .audio(fileName: "bed.wav", duration: 2), size: Vec2(1,1))
        p.layers = [bed]
        let url = root.appendingPathComponent("cue.wav")
        try wave(url)
        let item = UserLibrary.Item(url: url, name: "Hit", folder: nil)
        let timeline = try SoundCue.mix(item, duration: 0.25, project: p, at: 1.5, folder: folder)
        let tracks = timeline.composition.tracks(withMediaType: .audio)
        XCTAssertEqual(tracks.count, 2)
        let starts = tracks.compactMap { $0.segments.first(where: { !$0.isEmpty })?.timeMapping.target.start.seconds }
        XCTAssertTrue(starts.contains { abs($0-1.5) < 0.0001 })
        XCTAssertEqual(p.layers, [bed])
        let state = EditorState(project: p, store: store)
        state.currentTime = 1.5
        let audition = SoundAudition()
        audition.toggle(item, state: state, inMix: true)
        XCTAssertEqual(audition.active, item.id)
        audition.stop()
        await Task.yield()
        XCTAssertNil(audition.active)
        XCTAssertNil(audition.error)
        XCTAssertFalse(audition.loading)
        XCTAssertFalse(state.canUndo)
        XCTAssertEqual(state.currentTime, 1.5)
        XCTAssertEqual(state.project.layers, [bed])
    }

    func testCuePlacementSurvivesLibraryRemovalAndReplacementPreservesTimingAndMix() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let p = Project.new(name: "Cue", width: 64, height: 64, fps: 30, duration: 2)
        let state = EditorState(project: p, store: ProjectStore(root: root))
        let first = UserLibrary.Item(url: root.appendingPathComponent("whoosh.wav"), name: "Whoosh", folder: nil)
        let next = UserLibrary.Item(url: root.appendingPathComponent("hit.wav"), name: "Hit", folder: nil)
        try wave(first.url)
        try wave(next.url, frames: 24_000)
        state.currentTime = 1.9
        try await state.placeSound(first)
        let layer = try XCTUnwrap(state.selectedLayer)
        let media = state.mediaURL(try XCTUnwrap(layer.mediaFile))
        XCTAssertEqual(layer.inPoint, 1.9, accuracy: 0.0001)
        XCTAssertEqual(layer.outPoint, 2.15, accuracy: 0.0001)
        XCTAssertEqual(layer.name, "Whoosh")
        try FileManager.default.removeItem(at: first.url)
        XCTAssertTrue(FileManager.default.fileExists(atPath: media.path))
        state.undo()
        XCTAssertTrue(state.project.layers.isEmpty)
        state.redo()
        state.select(layer.id)
        state.project.layers[0].volume = Animated(35.0)
        var fades = LayerAudioFX()
        fades.fadeIn = 0.03
        fades.fadeOut = 0.08
        state.project.layers[0].audioFX = fades
        let before = try XCTUnwrap(state.selectedLayer)
        let target = try XCTUnwrap(MediaReplacement(state, layerID: layer.id))
        try await state.placeSound(next, replacing: target)
        let replacement = try XCTUnwrap(state.selectedLayer)
        XCTAssertEqual(replacement.id, before.id)
        XCTAssertEqual(replacement.volume, before.volume)
        XCTAssertEqual(replacement.audioFX, before.audioFX)
        XCTAssertEqual(replacement.inPoint, before.inPoint)
        XCTAssertEqual(replacement.outPoint, before.outPoint)
        XCTAssertNotEqual(replacement.mediaFile, before.mediaFile)
        do {
            try await state.placeSound(next, replacing: target)
            XCTFail("A stale replacement changed the cue")
        } catch SoundCue.Failure.stale {}
        state.undo()
        XCTAssertEqual(state.selectedLayer, before)
        state.redo()
        XCTAssertEqual(state.selectedLayer, replacement)
    }
}
