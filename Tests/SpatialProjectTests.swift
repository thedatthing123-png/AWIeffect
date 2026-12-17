import Metal
import UIKit
import XCTest
@testable import AWIeffect

/// A short title ident. The camera pans across linked glass-colored tiles
/// which fold through a separate type plane. No external assets are required.
@MainActor
final class SpatialProjectTests: XCTestCase {
    private typealias Art = EditScenarioFixtures

    private func ident() -> Project {
        var p = Project.new(name: "Tide", width: 240, height: 144, fps: 12, duration: 1, background: Art.ink)
        var camera = p.makeLayer(name: "Slide", content: .camera, size: Vec2(1, 1))
        camera.camera = CameraOptions(zoom: Animated(360), depthOfField: true,
                                      focusDistance: Animated(360), aperture: Animated(24))
        camera.transform.positionZ = Animated(-360)
        camera.transform.position = Art.track(Vec2(112, 72), Vec2(128, 72), from: 0, to: 1)
        var sun = p.makeLayer(name: "Softbox", content: .light, size: Vec2(1, 1))
        sun.light = LightOptions(type: .parallel, color: Animated(.white), intensity: Animated(90))
        var word = Art.title(p, "TIDE", at: 72, size: 48)
        word.is3D = true
        var tile = Art.card(p, "Tiles", 120, 72, 22, 24, Art.mint, depth: 0)
        tile.cornerRadius = Animated(4)
        var glow = EffectRegistry.glow.makeInstance()
        glow.params["threshold"] = .number(Animated(30))
        glow.params["radius"] = .number(Animated(5))
        var blur = EffectRegistry.gaussianBlur.makeInstance()
        blur.params["blurriness"] = .number(Animated(2))
        tile.effects = [glow, blur]
        var array = SpatialRepeater()
        array.columns = 5
        array.rows = 3
        array.pitchX = Animated(44)
        array.pitchY = Animated(40)
        array.depthStep = Animated(16)
        array.tiltY = Animated(57)
        array.pivotX = Animated(100)
        array.lift = Animated(-26)
        array.field = Art.track(-10.0, 110, from: 0, to: 1)
        array.variation = Animated(15)
        array.seed = 18
        tile.spatialRepeater = array
        p.layers = [camera, sun, word, tile]
        return p
    }

    private func data(_ texture: MTLTexture) -> Data {
        XCTAssertEqual(texture.pixelFormat, .rgba16Float)
        let stride = texture.width * 8
        var bytes = Data(count: stride * texture.height)
        bytes.withUnsafeMutableBytes { (raw: UnsafeMutableRawBufferPointer) in
            texture.getBytes(raw.baseAddress!, bytesPerRow: stride,
                             from: MTLRegionMake2D(0, 0, texture.width, texture.height), mipmapLevel: 0)
        }
        return bytes
    }

    /// Use a fresh pool for each direct reference frame. Zero spare allowance
    /// makes any failure to recycle between identical cards easy to observe.
    private func direct(_ p: Project, frame: Int, renderer: Renderer) throws -> (image: Data, allocated: Int) {
        let pool = renderer.makePool(spareLimit: 0)
        let target = try XCTUnwrap(renderer.makeCompTexture(width: p.width, height: p.height, shared: true))
        let cb = try XCTUnwrap(renderer.queue.makeCommandBuffer())
        renderer.encodePreview(project: p, time: Double(frame) / p.fps, renderScale: 1, into: target,
                               commandBuffer: cb, pool: pool, mediaURL: { URL(fileURLWithPath: $0) })
        cb.commit()
        cb.waitUntilCompleted()
        XCTAssertEqual(cb.status, .completed)
        XCTAssertFalse(pool.allocationFailed)
        XCTAssertNil(renderer.fx.failure(for: cb))
        let allocated = pool.allocatedThisFrame
        pool.recycle()
        XCTAssertEqual(pool.spareBytes, 0)
        return (data(target), allocated)
    }

    func testTitleWorkAreaEditsInvalidatePlaybackAndSurviveAWIAndPNG() async throws {
        guard let r = Renderer.shared else { throw XCTSkip("Metal unavailable") }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ProjectStore(root: root)
        let state = EditorState(project: ident(), store: store)
        state.renderPreviewEnabled = true
        state.seek(2 / state.project.fps)
        state.setPreviewBoundary(first: true)
        state.seek(7 / state.project.fps)
        state.setPreviewBoundary(first: false)
        let area = 2..<8
        XCTAssertEqual(state.previewFrames, area)
        let original = state.project
        let key = RenderPreviewCache.Key(revision: 1, clearID: state.previewClearID, frames: area,
                                         viewport: CGSize(width: 240, height: 144), pan: .zero, zoom: 1,
                                         scale: 1, width: original.width, height: original.height)
        let cache = RenderPreviewCache(key: key, renderer: r)
        defer { state.pause(); cache.discard() }
        state.play()
        let run = try XCTUnwrap(state.previewRun)
        let media: (String) -> URL = { root.appendingPathComponent($0) }
        cache.prepare(run, project: original, mediaURL: media)
        let deadline = CACurrentMediaTime() + 45
        while state.preparingPreview && CACurrentMediaTime() < deadline {
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        guard state.isPlaying else { return XCTFail(state.previewError ?? "Preview never reached playback") }
        XCTAssertEqual(cache.frames, IndexSet(area))
        let start = data(try XCTUnwrap(cache.texture(at: 2)))
        let stop = data(try XCTUnwrap(cache.texture(at: 7)))
        let middle = data(try XCTUnwrap(cache.texture(at: 6)))
        XCTAssertTrue(start != stop)
        XCTAssertTrue(try direct(original, frame: 6, renderer: r).image == middle)
        XCTAssertTrue(try direct(original, frame: 2, renderer: r).image == start)
        let id = try XCTUnwrap(original.layers.last?.id)
        state.editSpatialRepeater(id, "Reverse fold") {
            $0.pivotX = Animated(-100)
            $0.tiltY = Animated(-68)
            $0.lift = Animated(40)
        }
        XCTAssertTrue(run.cancelled)
        XCTAssertFalse(state.isPlaying)
        XCTAssertNil(state.previewRun)
        XCTAssertNotEqual(state.previewClearID, key.clearID)
        let refolded = try direct(state.project, frame: 6, renderer: r).image
        XCTAssertTrue(refolded != middle)
        state.undo()
        XCTAssertTrue(try direct(state.project, frame: 6, renderer: r).image == middle)
        state.redo()
        state.mutate("Revise title") { $0.layers[2].text?.string = "EBB" }
        state.saveNow()
        XCTAssertNil(state.saveError)
        let revised = try store.load(state.project.id)
        let expected = try direct(revised, frame: 6, renderer: r).image
        XCTAssertTrue(expected != refolded, "The text plane must remain visible between the copies")
        let package = try ProjectPackage.export(revised, store: store)
        defer { try? FileManager.default.removeItem(at: package.deletingLastPathComponent()) }
        let restored = try ProjectPackage.importPackage(Data(contentsOf: package), store: store)
        let opened = try store.load(restored.id)
        XCTAssertNotEqual(opened.id, revised.id)
        XCTAssertEqual(opened.layers.count, 4)
        XCTAssertEqual(opened.layers.last?.id, id)
        XCTAssertEqual(opened.layers.last?.spatialRepeater, revised.layers.last?.spatialRepeater)
        XCTAssertEqual(opened.layers.last?.effects, original.layers.last?.effects)
        XCTAssertEqual(opened.layers[2].text?.string, "EBB")
        XCTAssertTrue(try direct(opened, frame: 6, renderer: r).image == expected)
        let time = 6 / opened.fps
        let still = try Exporter.renderFrame(project: opened, time: time, scale: 1, format: .png, mediaURL: media)
        defer { try? FileManager.default.removeItem(at: still) }
        let inspector = try XCTUnwrap(r.renderInspectorImage(project: revised, time: time, renderScale: 1, mediaURL: media))
        XCTAssertEqual(try Data(contentsOf: still), try XCTUnwrap(inspector.pngData()))
    }

    func testLitDefocusedGridReusesEffectAndFocusScratchAcrossTwentyFiveCards() throws {
        guard let r = Renderer.shared else { throw XCTSkip("Metal unavailable") }
        var p = ident()
        // Isolate the array and hold depth, scale, blur radius and card
        // resolution constant so the only variable is the number of draws.
        p.layers.remove(at: 2)
        p.layers[0].camera?.focusDistance = Animated(270)
        var array = try XCTUnwrap(p.layers[2].spatialRepeater)
        array.pitchY = Animated(26)
        array.tiltY = Animated(0)
        array.depthStep = Animated(0)
        array.lift = Animated(0)
        array.variation = Animated(0)
        array.columns = 1
        array.rows = 1
        p.layers[2].spatialRepeater = array
        let one = try direct(p, frame: 6, renderer: r)
        array.columns = 5
        array.rows = 5
        p.layers[2].spatialRepeater = array
        let many = try direct(p, frame: 6, renderer: r)
        XCTAssertGreaterThan(one.allocated, 0)
        XCTAssertEqual(many.allocated, one.allocated)
        XCTAssertTrue(many.image != one.image)
        p.layers[0].camera?.depthOfField = false
        XCTAssertTrue(try direct(p, frame: 6, renderer: r).image != many.image)
        p.layers[0].camera?.depthOfField = true
        p.layers[2].effects = []
        XCTAssertTrue(try direct(p, frame: 6, renderer: r).image != many.image)
    }

    func testCameraCrossingAndEmptyInterleavedPlaneDoNotInflateTheSharedRender() throws {
        var p = ident()
        p.layers.remove(at: 2)
        var array = try XCTUnwrap(p.layers[2].spatialRepeater)
        array.columns = 3
        array.rows = 1
        array.tiltY = Animated(0)
        array.lift = Animated(0)
        array.variation = Animated(0)
        array.depthStep = Animated(400)
        p.layers[2].spatialRepeater = array
        // Camera at Z=-360, cards at -400, 0 and +400. Only the last two
        // can render. The nearest visible card requests one texel per pixel.
        let camera = Renderer.activeCamera(p, time: 0.5)
        let ids = SpatialDraw.sources(in: p.layers, time: 0.5)
        let slots = try XCTUnwrap(SpatialDraw.queue(p.layers, sources: ids, camera: camera, time: 0.5, renderScale: 1))
        let visible = slots.filter { $0.pose != nil && $0.depth > 0 }
        XCTAssertEqual(visible.count, 2)
        for slot in visible { XCTAssertEqual(slot.density, 1, accuracy: 1e-8) }

        guard let r = Renderer.shared else { throw XCTSkip("Metal unavailable") }
        array.depthStep = Animated(40)
        p.layers[2].spatialRepeater = array
        let baseline = try direct(p, frame: 6, renderer: r)
        // A title at the start of a fade has a depth slot but needs no
        // scratch. Its presence must not evict the array's light/blur buffers.
        var title = Art.title(p, "TIDE", at: 72, size: 48)
        title.is3D = true
        title.transform.positionZ = Animated(-20)
        title.transform.opacity = Animated(0)
        p.layers.insert(title, at: 2)
        let interleaved = try direct(p, frame: 6, renderer: r)
        XCTAssertTrue(baseline.image == interleaved.image)
        XCTAssertEqual(interleaved.allocated, baseline.allocated)
    }
}
