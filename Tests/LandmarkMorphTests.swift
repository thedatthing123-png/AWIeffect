import AVFoundation
import Metal
import XCTest
@testable import AWIeffect

final class LandmarkMorphTests: XCTestCase {
    private func renderer() throws -> Renderer {
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("Metal unavailable") }
        return try XCTUnwrap(Renderer.shared)
    }

    func testProjectedObjectsUseTheWholeFrameAndArcUsesPixelDistances() throws {
        var p = Project.new(name: "Projected", width: 240, height: 400, fps: 30)
        var model = p.makeLayer(name: "Dial", content: .model, size: Vec2(64, 80))
        model.is3D = true
        model.model3D = Model3DOptions()
        var type = p.makeLayer(name: "Title", content: .text, size: Vec2(120, 50))
        type.text = TextData(string: "TURN")
        type.text?.text3D = Text3DOptions()
        let adjustment = p.makeLayer(name: "Join", content: .adjustment, size: Vec2(50, 50))
        p.layers = [model, type, adjustment]
        for i in p.layers.indices {
            p.layers[i].transform.position = Animated(Vec2(23, 160))
            p.layers[i].transform.rotation = Animated(34)
            p.layers[i].transform.scale = Animated(Vec2(-75, 180))
            let map = try XCTUnwrap(LandmarkProjection(project: p, layerID: p.layers[i].id, time: 0))
            let start = Vec2(0.25, 0.5), end = Vec2(0.75, 0.5)
            XCTAssertEqual(map.position(start), Vec2(60, 200))
            let uv = try XCTUnwrap(map.endpoint(at: Vec2(180, 200)))
            XCTAssertEqual(uv.x, end.x, accuracy: 1e-8)
            XCTAssertEqual(uv.y, end.y, accuracy: 1e-8)
            // A 120 px horizontal move with 50% arc bows 30 px vertically.
            let mid = try XCTUnwrap(map.trajectory(from: start, to: end, bend: 0.5, progress: 0.5))
            XCTAssertEqual(mid.x, 120, accuracy: 1e-8)
            XCTAssertEqual(mid.y, 230, accuracy: 1e-8)
        }
    }

    func testReflectedParentUsesLocalCoordinatesAndCollapsedLayerRejectsTouches() throws {
        var p = Project.new(name: "Framing", width: 192, height: 108, fps: 30)
        var parent = p.makeLayer(name: "Rig", content: .solid, size: Vec2(1, 1))
        parent.isNull = true
        parent.transform.position = Animated(Vec2(146, 72))
        parent.transform.scale = Animated(Vec2(-100, 100))
        var art = p.makeLayer(name: "Tile", content: .solid, size: Vec2(64, 32))
        art.parentID = parent.id
        art.transform.position = Animated(Vec2(28, 9))
        art.transform.scale = Animated(Vec2(50, 125))
        p.layers = [art, parent]
        let map = try XCTUnwrap(LandmarkProjection(project: p, layerID: art.id, time: 0))
        let screen = try XCTUnwrap(map.position(Vec2(0.75, 0.25)))
        XCTAssertEqual(screen.x, 110, accuracy: 1e-8)
        XCTAssertEqual(screen.y, 71, accuracy: 1e-8)
        let edited = try XCTUnwrap(map.endpoint(at: Vec2(110, 71)))
        XCTAssertEqual(edited.x, 0.75, accuracy: 1e-8)
        XCTAssertEqual(edited.y, 0.25, accuracy: 1e-8)
        p.layers[0].transform.scale = Animated(Vec2(0, 100))
        XCTAssertNil(LandmarkProjection(project: p, layerID: art.id, time: 0))
    }

    @MainActor
    func testAnchorEditsOnePointAtThePlayheadInOneUndoStep() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        var p = Project.new(name: "Anchored", width: 192, height: 108, fps: 30, duration: 2)
        var art = p.makeLayer(name: "Tile", content: .solid, size: Vec2(64, 32))
        var e = LandmarkMorph.definition.makeInstance()
        let a = Vec2(0.18, 0.6), b = Vec2(0.48, 0.7), c = Vec2(0.82, 0.2)
        e.params["from0"] = .point(Animated(b))
        e.params["to0"] = .point(EditScenarioFixtures.track(a, c, from: 0, to: 1))
        art.effects = [e]
        p.layers = [art]
        let editor = EditorState(project: p, store: ProjectStore(root: root))
        editor.select(art.id)
        editor.seek(0.5)
        editor.anchorLandmark(e.id, index: 0, usingTarget: false)
        let updated = try XCTUnwrap(editor.selectedLayer?.effects.first)
        XCTAssertEqual(updated.params["to0"]?.keyframeTimes, [0, 0.5, 1])
        XCTAssertEqual(updated.point("to0", 0), a)
        XCTAssertEqual(updated.point("to0", 0.5), b)
        XCTAssertEqual(updated.point("to0", 1), c)
        XCTAssertEqual(updated.params["from0"], e.params["from0"])
        XCTAssertEqual(updated.params["to1"], e.params["to1"])
        editor.anchorLandmark(e.id, index: 0, usingTarget: false)
        editor.undo()
        XCTAssertEqual(editor.selectedLayer?.effects.first, e)
        editor.redo()
        XCTAssertEqual(editor.selectedLayer?.effects.first, updated)
        editor.seek(1)
        editor.anchorLandmark(e.id, index: 0, usingTarget: true)
        XCTAssertEqual(editor.selectedLayer?.effects.first?.point("from0", 1), c)
    }

    func testRegionalTimingEndpointsAndMonotonicity() {
        for lead in stride(from: -100.0, through: 100.0, by: 10) {
            let times = (0...100).map { LandmarkMorph.localProgress(Double($0) / 100, lead: lead) }
            XCTAssertEqual(times.first, 0)
            XCTAssertEqual(times.last, 1)
            XCTAssertTrue(zip(times, times.dropFirst()).allSatisfy { $0 < $1 })
            XCTAssertEqual(times[50] + LandmarkMorph.localProgress(0.5, lead: -lead), 1, accuracy: 1e-10)
        }
    }

    func testIndependentLandmarkTimingIsLocalReversibleAndOptional() throws {
        let r = try renderer()
        var project = Project.new(name: "Regional blend", width: 160, height: 100, fps: 60, duration: 2, background: .black)
        var source = project.makeLayer(name: "Ink", content: .solid, size: Vec2(160, 100))
        source.fill = Animated(.black)
        var target = project.makeLayer(name: "Paper", content: .solid, size: Vec2(160, 100))
        target.fill = Animated(.white)
        target.isVisible = false
        var e = LandmarkMorph.definition.makeInstance()
        e.text = ["layer": target.id.uuidString]
        e.params["pairs"] = .choice(1)
        for i in 0...1 {
            let at = Vec2(i == 0 ? 0.25 : 0.75, 0.5)
            e.params["from\(i)"] = .point(Animated(at))
            e.params["to\(i)"] = .point(Animated(at))
            e.params["radius\(i)"] = .number(Animated(20))
        }
        func row(_ effect: EffectInstance) throws -> [Int] {
            source.effects = [effect]
            project.layers = [source, target]
            let roundTrip = try JSONDecoder().decode(Project.self, from: JSONEncoder().encode(project))
            let pixels = try XCTUnwrap(r.renderPixels(project: roundTrip, time: 0.5,
                                                      mediaURL: { URL(fileURLWithPath: $0) }))
            return (0..<160).map { Int(pixels.rgba[(50 * 160 + $0) * 4]) }
        }
        let base = try row(e)
        e.params["lead0"] = .number(Animated(80))
        e.params["lead1"] = .number(Animated(-80))
        let mixed = try row(e)
        XCTAssertGreaterThan(mixed[40], base[40] + 25)
        XCTAssertLessThan(mixed[120], base[120] - 25)
        XCTAssertEqual(mixed[80], base[80], accuracy: 1)
        e.params["radius0"] = .number(Animated(5))
        let narrow = try row(e)
        XCTAssertGreaterThan(mixed[50], narrow[50] + 15)
        e.params["progress"] = .number(Animated(100))
        XCTAssertGreaterThan(try row(e).min() ?? 0, 248)
        e.params["progress"] = .number(Animated(0))
        XCTAssertLessThan(try row(e).max() ?? 255, 7)
        e.params["progress"] = .number(Animated(50))
        XCTAssertEqual(try row(e), narrow)
        for i in 0...1 { e.params["lead\(i)"] = nil; e.params["radius\(i)"] = nil }
        XCTAssertEqual(try row(e), base)
    }

    func testExtendKeepsTransparentPaddingAndAFeatheredEdgeOnStationaryPairs() throws {
        let r = try renderer()
        let w = 128, h = 64
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: w, height: h,
                                                                  mipmapped: false)
        descriptor.storageMode = .shared
        descriptor.usage = [.shaderRead, .shaderWrite]
        let input = try XCTUnwrap(r.device.makeTexture(descriptor: descriptor))
        var pixels = [Float16](repeating: 0, count: w * h * 4)
        for y in 0..<h {
            for x in 0..<w {
                let inside = (24..<104).contains(x) && (12..<52).contains(y)
                let alpha: Float16 = inside ? 1 : (x == 23 && (12..<52).contains(y) ? 0.25 : 0)
                let i = (y * w + x) * 4
                pixels[i] = alpha
                pixels[i + 1] = alpha * 0.5
                pixels[i + 3] = alpha
            }
        }
        pixels.withUnsafeBytes {
            input.replace(region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0,
                          withBytes: $0.baseAddress!, bytesPerRow: w * 8)
        }
        guard case .pixels(let encode) = LandmarkMorph.definition.stage else {
            return XCTFail("Landmark Morph must be a pixel stage")
        }
        for progress in [0.01, 50, 99.99] {
            var e = LandmarkMorph.definition.makeInstance()
            e.params["extend"] = .choice(1)
            e.params["progress"] = .number(Animated(progress))
            let cb = try XCTUnwrap(r.queue.makeCommandBuffer())
            let ctx = EffectContext(gpu: r.fx, cb: cb, input: input, effect: e, time: 0, unit: 1,
                                    pool: r.makePool(), reference: input, layerPixels: SIMD2(80, 40),
                                    layerPixelOrigin: SIMD2(24, 12))
            let output = encode(ctx)
            let read = try XCTUnwrap(r.device.makeBuffer(length: pixels.count * 2, options: .storageModeShared))
            let blit = try XCTUnwrap(cb.makeBlitCommandEncoder())
            blit.copy(from: output, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
                      sourceSize: MTLSize(width: w, height: h, depth: 1), to: read, destinationOffset: 0,
                      destinationBytesPerRow: w * 8, destinationBytesPerImage: w * h * 8)
            blit.endEncoding()
            cb.commit()
            cb.waitUntilCompleted()
            XCTAssertEqual(cb.status, .completed, cb.error?.localizedDescription ?? "Morph failed")
            XCTAssertNil(r.fx.failure(for: cb))
            let out = UnsafeBufferPointer(start: read.contents().assumingMemoryBound(to: Float16.self), count: pixels.count)
            XCTAssertTrue(zip(out, pixels).allSatisfy { abs(Float($0.0) - Float($0.1)) < 0.001 },
                          "Extend changed stationary coverage at \(progress)%")
        }
    }

    // Decode the delivery movie independently of the editor. Compare RGB over
    // 4x4 neighborhoods to allow 4:2:0 chroma sampling at the thin drawn edges.
    private func checkMovie(_ url: URL, against frames: [[UInt8]]) async throws {
        let asset = AVURLAsset(url: url)
        let tracks = try await asset.loadTracks(withMediaType: .video)
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: try XCTUnwrap(tracks.first), outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
        ])
        guard reader.canAdd(output) else { throw CocoaError(.fileReadCorruptFile) }
        reader.add(output)
        guard reader.startReading() else { throw reader.error ?? CocoaError(.fileReadCorruptFile) }
        var index = 0
        while let sample = output.copyNextSampleBuffer() {
            let image = try XCTUnwrap(CMSampleBufferGetImageBuffer(sample))
            guard index < frames.count, CVPixelBufferGetWidth(image) == 192, CVPixelBufferGetHeight(image) == 108 else {
                return XCTFail("Unexpected morph frame size or count")
            }
            XCTAssertEqual(CMSampleBufferGetPresentationTimeStamp(sample).seconds, Double(index) / 24, accuracy: 0.002)
            CVPixelBufferLockBaseAddress(image, .readOnly)
            defer { CVPixelBufferUnlockBaseAddress(image, .readOnly) }
            let decoded = try XCTUnwrap(CVPixelBufferGetBaseAddress(image)).assumingMemoryBound(to: UInt8.self)
            let row = CVPixelBufferGetBytesPerRow(image)
            let expected = frames[index]
            var total = 0
            for y in stride(from: 0, to: 108, by: 4) {
                for x in stride(from: 0, to: 192, by: 4) {
                    for channel in 0..<3 {
                        var difference = 0
                        for dy in 0..<4 {
                            for dx in 0..<4 {
                                let pixel = (y + dy) * row + (x + dx) * 4
                                let original = ((y + dy) * 192 + x + dx) * 4
                                difference += Int(decoded[pixel + 2 - channel]) - Int(expected[original + channel])
                            }
                        }
                        total += abs(difference)
                    }
                }
            }
            let error = Double(total) / Double(192 * 108 * 3)
            XCTAssertLessThan(error, 10, "Mismatch at frame \(index), 8-bit mean RGB error \(error)")
            index += 1
        }
        XCTAssertEqual(reader.status, .completed)
        XCTAssertEqual(index, frames.count)
    }

    @MainActor
    func testMixedRateMovingLandmarksSurviveBackwardSeeksAndVideoExport() async throws {
        let r = try renderer()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer {
            VideoSources.shared.clear()
            try? FileManager.default.removeItem(at: folder)
        }
        let media: (String) -> URL = { folder.appendingPathComponent($0) }
        try EditScenarioFixtures.drawPilot(to: media("day.png"), orange: true)
        try EditScenarioFixtures.drawPilot(to: media("night.png"), orange: false)
        try await EditScenarioMedia.makeClips(in: folder)

        var p = Project.new(name: "Moving handoff", width: 192, height: 108, fps: 24, duration: 1)
        let a = p.makeLayer(name: "Warm", content: .video(fileName: "cel24.mp4", pixelWidth: 192, pixelHeight: 108,
                                                         hasAudio: false), size: Vec2(192, 108))
        var b = p.makeLayer(name: "Cool", content: .video(fileName: "cel30.mp4", pixelWidth: 192, pixelHeight: 108,
                                                         hasAudio: false), size: Vec2(192, 108))
        b.transform.scale = Animated(Vec2(-100, 100))
        b.isVisible = false
        var join = p.makeLayer(name: "Handoff", content: .adjustment, size: Vec2(192, 108))
        var effect = LandmarkMorph.definition.makeInstance()
        effect.text = ["layer": b.id.uuidString]
        effect.params["pairs"] = .choice(0)
        effect.params["progress"] = .number(EditScenarioFixtures.track(0.0, 100, from: 0, to: 0.5))
        effect.params["bend"] = .number(Animated(-22))
        effect.params["extend"] = .choice(1)
        // The generated cel travels 52 px/s horizontally and -5.5 px/s vertically.
        for (key, x, speed) in [("from0", 42.0, 52.0), ("to0", 150.0, -52.0)] {
            let start = Vec2(x / 192, 60.0 / 108)
            let end = Vec2((x + speed * 0.5) / 192, 57.25 / 108)
            effect.params[key] = .point(EditScenarioFixtures.track(start, end, from: 0, to: 0.5))
        }
        join.effects = [effect]
        p.layers = [join, a, b]
        let reopened = try JSONDecoder().decode(Project.self, from: JSONEncoder().encode(p))
        func preview(_ project: Project, _ index: Int) throws -> [UInt8] {
            try XCTUnwrap(r.renderInspectorPixels(project: project, time: Double(index) / 24, renderScale: 1,
                                                   mediaURL: media)).rgba
        }
        let frames = try (0...12).map { try preview(reopened, $0) }
        XCTAssertTrue(frames[0] != frames[6] && frames[6] != frames[12])
        for index in [6, 3, 11, 1, 0, 9, 6] {
            XCTAssertTrue(try preview(reopened, index) == frames[index], "Unstable seek at \(index)")
        }
        var reference = p
        reference.layers = [a]
        XCTAssertTrue(try preview(reference, 0) == frames[0])
        reference.layers = [b]
        reference.layers[0].isVisible = true
        XCTAssertTrue(try preview(reference, 12) == frames[12])
        let settings = ExportSettings(format: .mp4, start: 0, end: 13.0 / 24)
        let movie = try await Exporter().export(project: reopened, settings: settings, mediaURL: media) { _ in }
        defer { try? FileManager.default.removeItem(at: movie) }
        try await checkMovie(movie, against: frames)
        let review = URL(fileURLWithPath: "/tmp/awi-authoring/morph", isDirectory: true)
        try FileManager.default.createDirectory(at: review, withIntermediateDirectories: true)
        try Data(contentsOf: movie).write(to: review.appendingPathComponent("moving-landmarks.mp4"), options: .atomic)
    }
}
