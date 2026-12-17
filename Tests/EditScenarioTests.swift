import AVFoundation
import CoreImage
import UIKit
import XCTest
@testable import AWIeffect

/// Each case has an isolated library. Keep only the compact review artifacts
/// under the existing simulator upload root, even when the test is retried.
@MainActor
private final class ScenarioLibrary {
    let store: ProjectStore
    let output: URL
    let renderer: Renderer

    init(_ name: String) throws {
        guard let gpu = Renderer.shared else { throw XCTSkip("Metal unavailable") }
        renderer = gpu
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        store = ProjectStore(root: root)
        output = URL(fileURLWithPath: "/tmp/awi-authoring/edit-scenarios", isDirectory: true)
            .appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: store.root) }

    func folder(_ project: Project) throws -> URL {
        try store.save(project)
        return store.mediaFolder(for: project.id)
    }

    func artwork(_ project: Project) throws -> URL {
        let folder = try folder(project)
        try EditScenarioFixtures.drawPilot(to: folder.appendingPathComponent("day.png"), orange: true)
        try EditScenarioFixtures.drawPilot(to: folder.appendingPathComponent("night.png"), orange: false)
        return folder
    }

    func reopen(_ p: Project, _ name: String) throws -> Project {
        try store.save(p)
        let archive = try ProjectPackage.export(p, store: store)
        defer { try? FileManager.default.removeItem(at: archive.deletingLastPathComponent()) }
        let data = try Data(contentsOf: archive)
        try data.write(to: output.appendingPathComponent(name + ".awi"), options: .atomic)
        let restored = try ProjectPackage.importPackage(data, store: store)
        XCTAssertNotEqual(restored.id, p.id)
        let loaded = try store.load(restored.id)
        XCTAssertEqual(loaded.layers.map(\.id), p.layers.map(\.id))
        XCTAssertEqual(loaded.duration, p.duration, accuracy: 1e-8)
        XCTAssertEqual(loaded.fps, p.fps)
        return loaded
    }

    func pixels(_ p: Project, _ t: Double) throws -> Data {
        let base = store.mediaFolder(for: p.id)
        let scale = min(1, 480 / Double(max(p.width, p.height)))
        let result = try XCTUnwrap(renderer.renderInspectorPixels(project: p, time: t, renderScale: scale,
                                                                  mediaURL: { base.appendingPathComponent($0) }))
        return Data(result.rgba)
    }

    @discardableResult
    func still(_ p: Project, _ time: Double, _ name: String, _ format: FrameFormat = .png,
               crop: FrameCrop = .original, alignment: Double = 0.5) throws -> CGImage {
        let base = store.mediaFolder(for: p.id)
        let url = try Exporter.renderFrame(project: p, time: time, scale: 1, format: format, crop: crop,
                                           alignment: alignment, mediaURL: { base.appendingPathComponent($0) })
        defer { try? FileManager.default.removeItem(at: url) }
        let bytes = try Data(contentsOf: url)
        try bytes.write(to: output.appendingPathComponent(name + "." + url.pathExtension), options: .atomic)
        return try XCTUnwrap(UIImage(data: bytes)?.cgImage)
    }

    func movie(_ p: Project, _ start: Double, _ end: Double, _ name: String) async throws -> AVURLAsset {
        let base = store.mediaFolder(for: p.id)
        let settings = ExportSettings(format: .mp4, start: start, end: end)
        let url = try await Exporter().export(project: p, settings: settings, mediaURL: { base.appendingPathComponent($0) }) { _ in }
        defer { try? FileManager.default.removeItem(at: url) }
        let saved = output.appendingPathComponent(name + ".mp4")
        try Data(contentsOf: url).write(to: saved, options: .atomic)
        let asset = AVURLAsset(url: saved)
        let duration = try await asset.load(.duration)
        XCTAssertEqual(duration.seconds, end - start, accuracy: 1 / p.fps)
        let tracks = try await asset.loadTracks(withMediaType: .video)
        XCTAssertEqual(tracks.count, 1)
        return asset
    }
}

@MainActor
final class EditScenarioTests: XCTestCase {
    private typealias Fixtures = EditScenarioFixtures

    func testMontageSwapsLitCelAndRetimesTheLastTwoFrameAccent() throws {
        let lab = try ScenarioLibrary("montage")
        let original = Fixtures.montage()
        _ = try lab.artwork(original)
        var p = try lab.reopen(original, "crosswind")
        let close = try lab.pixels(p, 21.5)
        let shards = try lab.pixels(p, 3.25)
        XCTAssertTrue(shards != close)
        XCTAssertTrue(try lab.pixels(original, 21.5) == close)
        XCTAssertTrue(try lab.pixels(p, 0.5) != shards)
        try lab.still(p, 3.25, "fragments")
        let lead = try XCTUnwrap(p.layers.firstIndex { $0.name == "Lead" })
        let wing = try XCTUnwrap(p.layers.firstIndex { $0.name == "Wing" })
        let lighting = p.layers[wing].relight
        let slash = try XCTUnwrap(p.layers.lastIndex { $0.name == "Two-frame slash" })
        p.layers[lead].content = p.layers[wing].content
        p.layers[slash].shiftTiming(by: 0.5, duration: p.duration)
        p.markers = [3,7.5,13,19.5]
        let revised = try lab.reopen(p, "recut")
        XCTAssertEqual(revised.layers[wing].relight, lighting)
        XCTAssertNotEqual(revised.layers[lead].relight, lighting)
        XCTAssertTrue(try lab.pixels(revised, 21.5) != close)
        let marked = try lab.pixels(revised, 19.5)
        XCTAssertTrue(try lab.pixels(revised, 19.5 + 1 / revised.fps) == marked)
        XCTAssertTrue(try lab.pixels(revised, 19.5 + 2 / revised.fps) == lab.pixels(revised, 21.5))
        XCTAssertTrue(try lab.pixels(revised, 19.0) != marked)
        try lab.still(revised, 21.5, "closing-pose")
    }

    func testLogoCounterRevisionIsUndoableAndExportsAfterRetime() async throws {
        let lab = try ScenarioLibrary("logo")
        let opened = try lab.reopen(OrbitStudy.make(), "orbit")
        let state = EditorState(project: opened, store: lab.store)
        let mark = try XCTUnwrap(opened.layers.firstIndex { $0.name == "Aperture" })
        let ending = try XCTUnwrap(opened.layers.firstIndex { $0.name == "Word ending" })
        var contents = try XCTUnwrap(opened.layers[mark].shapeContents)
        var hole = try XCTUnwrap(contents.first?.component)
        let contour = try XCTUnwrap(hole.path.keyframes.last?.value)
        hole.path.keyframes[1].value = contour.reordered(start: 2, backwards: false)
        contents[0].component = hole
        let original = try lab.pixels(opened, 1)
        state.mutate("Recut counter and suffix") { p in
            p.layers[mark].shapeContents = contents
            p.layers[ending].text?.string = "PEN"
            p.layers[ending].shiftTiming(by: 0.25, duration: 3.25)
            p.layers[mark].outPoint = 3.25
        }
        XCTAssertTrue(try lab.pixels(state.project, 1) != original)
        state.undo()
        XCTAssertTrue(try lab.pixels(state.project, 1) == original)
        state.redo()
        let revised = try lab.reopen(state.project, "open")
        XCTAssertEqual(revised.duration, 3.25, accuracy: 0.001)
        XCTAssertTrue(try lab.pixels(revised, 3.2) == lab.pixels(revised, 2.4))
        let image = try lab.still(revised, 3.2, "new-counter", .pngAlpha)
        XCTAssertEqual(image.width, 960)
        _ = try await lab.movie(revised, 0.9, 1.4, "counter-motion")
    }

    func testProductHingeAndScreenReplacementPreserveRegistration() throws {
        let lab = try ScenarioLibrary("product")
        let product = Fixtures.product()
        let folder = try lab.folder(product)
        for (filename,color) in [("display.png",Fixtures.mint),("revision.png",Fixtures.brass)] {
            var ui = Project.new(name: "Screen", width: 196, height: 131, fps: 24, duration: 1, background: color)
            ui.layers = [Fixtures.title(ui, "02", at: 65, size: 74)]
            let url = try Exporter.renderFrame(project: ui, time: 0, scale: 1, format: .png,
                                               mediaURL: { folder.appendingPathComponent($0) })
            defer { try? FileManager.default.removeItem(at: url) }
            try FileManager.default.copyItem(at: url, to: folder.appendingPathComponent(filename))
        }
        var p = try lab.reopen(product, "fold")
        try lab.still(p, 1, "closed")
        try lab.still(p, 9, "open")
        let screen = try XCTUnwrap(p.layers.firstIndex { $0.name == "Screen" })
        let lid = try XCTUnwrap(p.layers.first { $0.name == "Hinged lid" })
        let dial = try XCTUnwrap(p.layers.firstIndex { $0.name == "Chrome dial" })
        let camera = try XCTUnwrap(p.layers.firstIndex { $0.content == .camera })
        let before = try lab.pixels(p, 9)
        for t in [1.0, 3, 5, 12] {
            XCTAssertEqual(lid.transform.rotationX.value(at: t),p.layers[screen].transform.rotationX.value(at: t))
            let cameraState = Renderer.activeCamera(p, time: t)
            let matrix = Renderer.placementMatrix(lid, camera: cameraState, time: t, renderScale: 1)
            let hinge = try XCTUnwrap(LayerPlacement.projected(Vec2(0,73), by: matrix))
            var flat = lid
            flat.transform.rotationX = Animated(0)
            let reference = Renderer.placementMatrix(flat, camera: cameraState, time: t, renderScale: 1)
            let pivot = try XCTUnwrap(LayerPlacement.projected(Vec2(0,73), by: reference))
            XCTAssertEqual(hinge.x, pivot.x, accuracy: 0.01)
            XCTAssertEqual(hinge.y, pivot.y, accuracy: 0.01)
        }
        p.layers[screen].content = .image(fileName: "revision.png", pixelWidth: 196, pixelHeight: 131)
        let replaced = try lab.pixels(p, 9)
        var sceneOnly = p
        sceneOnly.layers[dial].model3D?.mixModelKey = nil
        XCTAssertTrue(try lab.pixels(sceneOnly, 9) != replaced, "The model key must remain visible in a lit scene")
        XCTAssertTrue(replaced != before)
        p.layers[dial].model3D?.metalness = 0.07
        p.layers[dial].model3D?.roughness = 0.88
        // The material must change the actual dial, independent of the camera
        // and replacement. A clipped dial used to touch two edges at once.
        let matte = try lab.pixels(p, 9)
        XCTAssertEqual(matte.count, 480 * 320 * 4)
        guard matte.count == replaced.count, matte.count == 480 * 320 * 4 else { return XCTFail("Invalid frame") }
        var changed = 0, border = 0
        for y in 0..<320 {
            for x in 0..<480 {
                let i = (y * 480 + x) * 4
                let delta = (0..<3).map { abs(Int(matte[i + $0]) - Int(replaced[i + $0])) }.max() ?? 0
                if delta <= 3 { continue }
                if x < 134 && y > 160 { changed += 1 }
                if x < 3 || y >= 317 { border += 1 }
            }
        }
        XCTAssertGreaterThan(changed, 40)
        XCTAssertEqual(border, 0)
        p.layers[camera].transform.position = Fixtures.track(Vec2(257,160), Vec2(218,160), from: 0, to: 13)
        let updated = try lab.reopen(p, "fold-matte")
        XCTAssertEqual(updated.layers[dial].model3D?.roughness, 0.88)
        XCTAssertEqual(updated.layers[dial].model3D?.mixModelKey, true)
        XCTAssertEqual(updated.layers[camera].camera?.focusDistance.keyframeTimes, [1,5])
        XCTAssertEqual(updated.layers[screen].transform, product.layers[screen].transform)
        try lab.still(updated, 9, "new-screen")
    }

    func testInterfaceMovesTheExistingActionAndKeepsThePromptUnchanged() throws {
        let lab = try ScenarioLibrary("interface")
        let first = try lab.reopen(NightRailStudy.make(), "search")
        var revised = first
        let button = try XCTUnwrap(first.layers.firstIndex { $0.name == "Find train" })
        let cursor = try XCTUnwrap(first.layers.firstIndex { $0.name == "Pointer" })
        let prompt = try XCTUnwrap(first.layers.firstIndex { $0.name == "Destination" })
        let ticket = try XCTUnwrap(first.layers.firstIndex { $0.name == "Ticket" })
        let caret = try XCTUnwrap(first.layers.firstIndex { $0.name == "Caret" })
        for i in first.layers.indices where first.layers[i].inPoint >= 1.18 || i == button || i == cursor {
            revised.layers[i].shiftTiming(by: 0.4, duration: 2.9)
        }
        revised.layers[caret].outPoint += 0.4
        revised.layers[prompt].text?.string = "OSAKA"
        // The prompt is drawn on the ticket itself before it expands. Move
        // the expansion keys, keeping the collapsed backing visible from 0.
        revised.layers[ticket].size.shift(by: 0.4)
        revised.layers[ticket].transform.position.shift(by: 0.4)
        revised.layers[ticket].size.keyframes[1].value = Vec2(860,700)
        var glow = EffectRegistry.glow.makeInstance()
        glow.params["threshold"] = .number(Animated(5))
        glow.params["radius"] = .number(Animated(36))
        revised.layers[button].effects = [glow]
        revised.duration = 2.9
        for i in revised.layers.indices where revised.layers[i].outPoint == 2.5 { revised.layers[i].outPoint = 2.9 }
        let result = try lab.reopen(revised, "osaka")
        XCTAssertEqual(result.layers[prompt].text?.animators, first.layers[prompt].text?.animators)
        XCTAssertEqual(result.layers[button].transform.scale.value(at: 1.58).x, 83, accuracy: 0.01)
        XCTAssertEqual(result.layers[cursor].transform.scale, result.layers[button].transform.scale)
        let paper = result.layers[ticket]
        XCTAssertTrue(paper.isActive(at: 0))
        XCTAssertEqual(paper.size.value(at: 1.45), Vec2(896,200))
        XCTAssertEqual(paper.transform.position.value(at: 1.45), Vec2(540,505))
        XCTAssertTrue(paper.isActive(at: 1.65))
        XCTAssertGreaterThan(paper.size.value(at: 1.65).y, 200)
        XCTAssertEqual(paper.size.value(at: 2.8), Vec2(860,700))
        XCTAssertTrue(try lab.pixels(result, 1.45) != lab.pixels(first, 1.45))
        let final = try lab.pixels(result, 2.8)
        try lab.still(result, 1.58, "tap")
        var unlit = result
        unlit.layers[button].effects = []
        XCTAssertTrue(try lab.pixels(result, 1.58) != lab.pixels(unlit, 1.58))
        XCTAssertTrue(try lab.pixels(result, 2.8) == final)
        try lab.still(result, 2.8, "ticket")
    }

    func testCoverAccentRevisionSurvivesIndependentMotionReuse() throws {
        let lab = try ScenarioLibrary("graphics")
        let scene = NightRailStudy.make()
        let wide = try NightRailStudy.poster(scene, name: "Departure", width: 1280, height: 720)
        let square = try NightRailStudy.poster(scene, name: "Square", width: 720, height: 720)
        let vertical = try NightRailStudy.poster(scene, name: "Phone", width: 720, height: 1280)
        let independent = try lab.reopen(square, "square")
        var edit = try lab.reopen(wide, "wide")
        let title = try XCTUnwrap(edit.layers.firstIndex { $0.name == "NIGHT RAIL" })
        let sun = try XCTUnwrap(edit.layers.firstIndex { $0.name == "Sun" })
        edit.layers[title].text?.string = "DAY RAIL"
        edit.layers[title].text?.fill = Animated(Fixtures.mint)
        edit.layers[sun].fill = Animated(Fixtures.mint)
        let revised = try lab.reopen(edit, "wide-revision")
        let still = try lab.still(revised, 1.8, "thumbnail", .jpg, crop: .landscape, alignment: 0.75)
        XCTAssertEqual(still.width,1280)
        XCTAssertEqual(still.height,720)
        let cover = try lab.still(vertical, 1.8, "mobile", .png, crop: .vertical, alignment: 0.25)
        XCTAssertEqual(cover.width,720)
        XCTAssertEqual(cover.height,1280)
        let untouched = try lab.store.load(independent.id)
        XCTAssertEqual(untouched.layers[title].text?.string, "NIGHT RAIL")
        XCTAssertNotEqual(untouched.layers[sun].fill, revised.layers[sun].fill)
        var motion = scene
        let slot = try XCTUnwrap(motion.layers.firstIndex { $0.name == "NIGHT RAIL" })
        motion.layers[slot].text = revised.layers[title].text
        motion.layers[slot].transform.rotation = Fixtures.track(-9.0,0,from: 0,to: 0.5)
        let reused = try lab.reopen(motion, "title-reuse")
        XCTAssertTrue(try lab.pixels(reused, 0.25) != lab.pixels(scene, 0.25))
        var element = reused
        element.layers = [reused.layers[slot]]
        let alpha = try lab.still(element, 0.5, "element", .pngAlpha)
        XCTAssertNotEqual(alpha.alphaInfo, .none)
    }

    func testMusicEditMovesCutAndIntroWithoutMovingTheHitOffItsSound() async throws {
        let lab = try ScenarioLibrary("music")
        let source = Fixtures.music()
        let media = try lab.artwork(source)
        try Fixtures.score(to: media.appendingPathComponent("cues.wav"))
        try await EditScenarioMedia.makeClips(in: media)
        var edit = try lab.reopen(source, "switchback")
        let cut = try XCTUnwrap(edit.layers.firstIndex { $0.name == "Cut 2" })
        let shot = edit.layers[cut]
        XCTAssertEqual(shot.sourceTime(at: 5.2), shot.sourceTime(at: 5.0), accuracy: 0.001)
        // Trim the previous shot earlier. Only the earlier part of Cut 2 changes.
        edit.layers[cut - 1].outPoint -= 0.25
        edit.layers[cut].inPoint -= 0.25
        edit.duration += 0.5
        for i in edit.layers.indices { edit.layers[i].shiftTiming(by: 0.5, duration: 16.5) }
        edit.markers = edit.markers.map { $0 + 0.5 }
        var intro = Fixtures.title(edit, "SWITCHBACK", at: 54, size: 22)
        intro.outPoint = 0.5
        edit.layers.insert(intro, at: 0)
        let revised = try lab.reopen(edit, "intro-and-roll")
        let retimed = try XCTUnwrap(revised.layers.first { $0.id == shot.id })
        XCTAssertEqual(retimed.inPoint, 4.25, accuracy: 1e-5)
        XCTAssertEqual(retimed.transform.rotation.keyframeTimes, [5.55,5.75])
        XCTAssertTrue(revised.markers.contains(5.5))
        for t in [4.0,4.5,5,5.2,5.8] {
            XCTAssertEqual(shot.sourceTime(at: t), retimed.sourceTime(at: t + 0.5), accuracy: 1e-5)
        }
        let first = try await lab.movie(source, 4.75, 5.25, "original-hit")
        let second = try await lab.movie(revised, 5.25, 5.75, "revised-hit")
        for movie in [first,second] {
            let pulses = try await EditScenarioMedia.whiteFrames(movie)
            let onset = try await EditScenarioMedia.firstPulse(movie)
            XCTAssertEqual(pulses.count, 3)
            XCTAssertEqual(try XCTUnwrap(pulses.first), 0.25, accuracy: 0.002)
            XCTAssertEqual(onset, 0.25, accuracy: 1.0 / 60)
        }
    }

    func testLongEditRelinksInsideImportedCompsAndRetriesLateExport() async throws {
        let lab = try ScenarioLibrary("long-edit")
        let bundle = Bundle(for: Self.self)
        let aeFile = try XCTUnwrap(bundle.url(forResource: "2_gaussian_animated", withExtension: "aep"))
        let amFile = try XCTUnwrap(bundle.url(forResource: "am_shakes", withExtension: "xml"))
        var ae = try AEPImporter.load(url: aeFile).project
        let am = try AMImporter.load(data: Data(contentsOf: amFile), fallbackName: "Cuts").project
        // This AE fixture contains solid artwork. Add a distinct missing plate
        // to exercise nested relink without assuming an external source file.
        var plate = ae.makeLayer(name: "Missing insert", content: .solid, size: Vec2(280,336))
        plate.importedFootage = ImportedFootage(name: "insert.png", sourceReference: "insert", sourceDocument: ae.id)
        ae.layers.insert(plate, at: 0)
        let source = Fixtures.longEdit(aep: ae, xml: am)
        let base = try lab.artwork(source)
        try Fixtures.score(to: base.appendingPathComponent("cues.wav"))
        try EditScenarioMedia.restoreArtwork(in: base)
        let opened = try lab.reopen(source, "before-relink")
        let state = EditorState(project: opened, store: lab.store)
        let batches = opened.missingFootageBatches(includeLibrary: true)
        XCTAssertGreaterThanOrEqual(batches.count, 2)
        let total = batches.reduce(0) { $0 + $1.targets.count }
        var changed = 0
        state.mutate("Relink imported inserts") { p in
            for batch in batches {
                let day = batch.targets.contains { $0.comp == ae.id }
                changed += p.relink(batch, with: .image(fileName: day ? "day.png" : "night.png",
                                                       pixelWidth: 180, pixelHeight: 216))
            }
        }
        XCTAssertEqual(changed, total)
        XCTAssertTrue(state.project.missingFootageBatches(includeLibrary: true).isEmpty)
        state.undo()
        XCTAssertEqual(state.project.missingFootageBatches(includeLibrary: true).count, batches.count)
        state.redo()
        let revised = try lab.reopen(state.project, "signal-archive")
        XCTAssertEqual(revised.duration,180)
        XCTAssertEqual(revised.precomps.map(\.importedFormat), [.afterEffects, .alightMotion])
        XCTAssertEqual(revised.precomps[1].layers.map(\.sourceStart),am.layers.map(\.sourceStart))
        XCTAssertNotNil(revised.layers.first { $0.name == "Bound portrait" }?.artworkRig)
        for t in revised.markers.reversed() {
            state.seek(t)
            XCTAssertEqual(state.currentTime, t, accuracy: 0.001)
            XCTAssertTrue(try lab.pixels(revised, t) == lab.pixels(state.project, t), "Reopen changed frame at \(t)")
            try lab.still(revised, t, "mark-\(Int(t * 30))")
        }
        let partial = Exporter()
        let directory = lab.store.mediaFolder(for: revised.id)
        do {
            let url = try await partial.export(project: revised, settings: ExportSettings(format: .mp4, start: 178.75, end: 179.75),
                                               mediaURL: { directory.appendingPathComponent($0) }) { fraction in
                if fraction > 0.2 { partial.cancel() }
            }
            try? FileManager.default.removeItem(at: url)
            XCTFail("A canceled edit was published")
        } catch ExportError.cancelled {}
        let last = try await lab.movie(revised, 178.75, 179.75, "retry-tail")
        let onset = try await EditScenarioMedia.firstPulse(last)
        XCTAssertEqual(onset, 0.25, accuracy: 1.0 / 30)
    }
}
