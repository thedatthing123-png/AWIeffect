import XCTest
import AVFoundation
import Metal
import UIKit
@testable import AWIeffect

final class RenderPreviewTests: XCTestCase {
    func testWorkAreaUsesInclusiveHandlesAndExclusiveLoopBoundary() {
        var area = PreviewWorkArea()
        XCTAssertEqual(area.frames(duration: 2.283, fps: 60), 0..<137)
        XCTAssertTrue(area.frames(duration: .infinity, fps: 30).isEmpty)
        area.setBoundary(first: true, frame: 40)
        area.setBoundary(first: false, frame: 42)
        let range = area.frames(duration: 2, fps: 60)
        XCTAssertEqual(range, 40..<43)
        XCTAssertEqual(RenderPreviewCache.window(from: 42, range: range, limit: 12), [42, 40, 41])
        XCTAssertEqual(RenderPreviewCache.window(from: 41, range: range, limit: 2), [41, 42])
        XCTAssertEqual(RenderPreviewCache.window(from: 43, range: range, limit: 4), [])
        XCTAssertEqual(area.frames(duration: 0.25, fps: 60), 14..<15)
        area.setBoundary(first: false, frame: 12)
        XCTAssertEqual(area.frames(duration: 1, fps: 60), 0..<13)
    }

    func testRecommendationRespectsRoundedViewportDiskAndHighestFittingQuality() {
        var estimate = PreviewCapacity(width: 2048, height: 2048, baseScale: 1)
        XCTAssertEqual(estimate.frameLimit(.full), 32)
        XCTAssertEqual(estimate.bestFit(frames: 32), .full)
        XCTAssertEqual(estimate.bestFit(frames: 33), .half)
        XCTAssertEqual(estimate.bestFit(frames: 129), .quarter)
        XCTAssertEqual(estimate.bestFit(frames: 513), .eighth)
        XCTAssertNil(estimate.bestFit(frames: 2049))
        estimate.budget = 32 * 1024 * 1024
        XCTAssertEqual(estimate.bestFit(frames: 20), .eighth)
        XCTAssertNil(estimate.bestFit(frames: 65))
    }

    func testLosslessRandomAccessCleanupAndMidRunLowSpace() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        var freeBytes = PreviewFrameFile.reserve + 96
        let file = PreviewFrameFile(range: 30..<33, stride: 32, directory: folder, available: { _ in freeBytes })
        try file.checkCapacity(remaining: 3)
        XCTAssertThrowsError(try file.load(30))
        let bytes = Data((0..<32).map { UInt8($0 * 7) })
        try file.store(bytes, frame: 30)
        try file.store(Data(repeating: 0xfe, count: 32), frame: 31)
        XCTAssertEqual(try file.load(31), Data(repeating: 0xfe, count: 32))
        XCTAssertEqual(try file.load(30), bytes)
        XCTAssertThrowsError(try file.load(32))
        XCTAssertThrowsError(try file.store(Data(), frame: 32))
        XCTAssertThrowsError(try file.store(bytes, frame: 29))
        freeBytes = PreviewFrameFile.reserve + 31
        XCTAssertThrowsError(try file.store(bytes, frame: 32))
        XCTAssertEqual(try file.load(30), bytes)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), [])
        let huge = PreviewFrameFile(range: 0..<101, stride: 16 * 1024 * 1024, available: { _ in .max })
        XCTAssertThrowsError(try huge.checkCapacity(remaining: 101))
    }

    @MainActor func testEditsSeekClearQualityAndSupersededCompletionsStopPreparation() throws {
        let editor = EditorState(project: Project.new(name: "Work area", width: 64, height: 64, fps: 24, duration: 3))
        let before = editor.project
        XCTAssertFalse(editor.renderPreviewEnabled)
        editor.renderPreviewEnabled = true
        editor.seek(1)
        editor.setPreviewBoundary(first: true)
        editor.seek(2)
        editor.setPreviewBoundary(first: false)
        XCTAssertEqual(editor.previewFrames, 24..<49)
        editor.play()
        let old = try XCTUnwrap(editor.previewRun)
        XCTAssertTrue(editor.preparingPreview)
        XCTAssertFalse(editor.isPlaying)
        editor.seek(0)
        XCTAssertTrue(old.cancelled)
        editor.play()
        old.ready()
        old.failed(.memory)
        XCTAssertTrue(editor.preparingPreview)
        XCTAssertNil(editor.previewError)
        let current = try XCTUnwrap(editor.previewRun)
        current.ready()
        XCTAssertTrue(editor.isPlaying)
        XCTAssertEqual(editor.currentTime, 1)
        editor.pause()
        editor.play()
        editor.previewQuality = .quarter
        XCTAssertNil(editor.previewRun)
        editor.play()
        editor.clearRenderPreview()
        XCTAssertNil(editor.previewRun)
        XCTAssertEqual(editor.project, before)
        editor.play()
        editor.project.background = .white
        XCTAssertNil(editor.previewRun)
        editor.play()
        editor.redrawToken += 1
        XCTAssertNil(editor.previewRun)
        editor.play()
        editor.renderPreviewEnabled = false
        XCTAssertNil(editor.previewRun)
        XCTAssertFalse(editor.isPlaying)
    }

    @MainActor func testAudioClockSeeksToWorkAreaAndRestartsAtSameBoundary() async throws {
        let folder = FileManager.default.temporaryDirectory
        let url = folder.appendingPathComponent(UUID().uuidString + ".wav")
        defer { try? FileManager.default.removeItem(at: url) }
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2))
        let samples = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 48000))
        samples.frameLength = 48000
        let channels = try XCTUnwrap(samples.floatChannelData)
        for channel in 0..<2 { channels[channel].update(repeating: 0, count: 48000) }
        do {
            let file = try AVAudioFile(forWriting: url, settings: format.settings)
            try file.write(from: samples)
        }
        var project = Project.new(name: "Audio", width: 64, height: 64, fps: 60, duration: 2)
        let sound = project.makeLayer(name: "Track", content: .audio(fileName: url.lastPathComponent, duration: 1),
                                      size: Vec2(1, 1))
        project.layers = [sound]
        let clock = RenderPreviewAudio()
        defer { clock.stop() }
        let first = expectation(description: "Audio positioned before playback")
        clock.prepare(project, area: 15..<90, media: folder, ready: { first.fulfill() },
                      failed: { XCTFail("Audio did not prepare"); first.fulfill() })
        await fulfillment(of: [first], timeout: 15)
        let start = try XCTUnwrap(clock.time())
        XCTAssertGreaterThanOrEqual(start, 0.25)
        XCTAssertLessThan(start, 1.5)
        let loop = expectation(description: "Restart positioned")
        clock.restart(ready: { loop.fulfill() }, failed: { XCTFail("Audio did not seek"); loop.fulfill() })
        XCTAssertEqual(try XCTUnwrap(clock.time()), 0.25, accuracy: 0.001)
        await fulfillment(of: [loop], timeout: 15)
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(clock.time()), 0.25)
        clock.stop()
        XCTAssertNil(try clock.time())
    }

    private func key(_ project: Project, range: Range<Int>) -> RenderPreviewCache.Key {
        let scale = min(1.0, 160.0 / Double(max(project.width, project.height)))
        return .init(revision: 1, clearID: 0, frames: range, viewport: CGSize(width: 160, height: 160),
                     pan: .zero, zoom: 1, scale: scale, width: max(1, Int((Double(project.width) * scale).rounded())),
                     height: max(1, Int((Double(project.height) * scale).rounded())))
    }

    @MainActor private func prepare(_ cache: RenderPreviewCache, _ project: Project) async {
        let run = RenderPreviewRun()
        let done = expectation(description: "Ready \(project.name)")
        run.ready = { done.fulfill() }
        run.failed = { reason in XCTFail(reason.message); done.fulfill() }
        cache.prepare(run, project: project, mediaURL: { URL(fileURLWithPath: $0) })
        await fulfillment(of: [done], timeout: 90)
    }

    private func bytes(_ texture: MTLTexture) -> Data {
        var data = Data(count: texture.width * texture.height * 8)
        data.withUnsafeMutableBytes { (raw: UnsafeMutableRawBufferPointer) in
            texture.getBytes(raw.baseAddress!, bytesPerRow: texture.width * 8,
                             from: MTLRegionMake2D(0, 0, texture.width, texture.height), mipmapLevel: 0)
        }
        return data
    }

    @MainActor func testStopAfterOneFrameResumeAndEvictWithoutRecompositing() async throws {
        guard let renderer = Renderer.shared else { throw XCTSkip("Metal unavailable") }
        var project = Project.new(name: "Travel", width: 128, height: 128, fps: 30, duration: 1)
        var layer = project.makeLayer(name: "Moving card", content: .solid, size: Vec2(24, 24))
        layer.fill = Animated(.white)
        layer.transform.position.insertKeyframe(Keyframe(time: 0, value: Vec2(20, 64), interpolation: .linear))
        layer.transform.position.insertKeyframe(Keyframe(time: 0.2, value: Vec2(100, 64), interpolation: .linear))
        project.layers = [layer]
        let cache = RenderPreviewCache(key: key(project, range: 2..<6), renderer: renderer)
        let paused = expectation(description: "First completed GPU frame written")
        let first = RenderPreviewRun()
        first.ready = { XCTFail("Stopped run started playback") }
        first.failed = { reason in XCTFail(reason.message); paused.fulfill() }
        var started = IndexSet()
        cache.changed = { [weak cache] in
            guard let cache else { return }
            XCTAssertTrue(cache.partial.intersection(cache.frames).isEmpty)
            if cache.frames.count == 1, !first.cancelled {
                cache.stop()
                paused.fulfill()
            }
            started.formUnion(cache.partial)
        }
        cache.prepare(first, project: project, mediaURL: { URL(fileURLWithPath: $0) })
        await fulfillment(of: [paused], timeout: 30)
        XCTAssertEqual(cache.frames, IndexSet(integer: 2))
        XCTAssertTrue(first.cancelled)
        XCTAssertEqual(started, IndexSet(integer: 2))
        started.removeAll()
        await prepare(cache, project)
        XCTAssertEqual(started, IndexSet(3..<6))
        XCTAssertEqual(cache.frames, IndexSet(2..<6))
        let a = bytes(try XCTUnwrap(cache.texture(at: 2)))
        let b = bytes(try XCTUnwrap(cache.texture(at: 5)))
        XCTAssertNotEqual(a, b)
        cache.stop()
        cache.memoryWarning()
        started.removeAll()
        await prepare(cache, project)
        XCTAssertTrue(started.isEmpty)
        XCTAssertEqual(bytes(try XCTUnwrap(cache.texture(at: 5))), b)
        XCTAssertEqual(bytes(try XCTUnwrap(cache.texture(at: 2))), a)
        cache.stop()
    }

    @MainActor func testDenseAWIAEPAndXMLUseSameColdAndWarmPath() async throws {
        guard let renderer = Renderer.shared else { throw XCTSkip("Metal unavailable") }
        var native = Project.new(name: "Dense", width: 320, height: 240, fps: 60, duration: 1)
        for i in 0..<24 {
            var layer = native.makeLayer(name: "Layer \(i)", content: .shape(.rectangle), size: Vec2(40, 40))
            layer.transform.position = Animated(Vec2(12 + Double(i * 12), 80))
            layer.effects = [EffectRegistry.gaussianBlur.makeInstance()]
            native.layers.append(layer)
        }
        let bundle = Bundle(for: Self.self)
        let aep = try XCTUnwrap(bundle.url(forResource: "yuta_edit", withExtension: "aep"))
        let xml = try XCTUnwrap(bundle.url(forResource: "am_effects", withExtension: "xml"))
        let ae = try AEPImporter.load(url: aep).project
        let am = try AMImporter.load(data: Data(contentsOf: xml), fallbackName: "Dense XML").project
        for (format, project) in [("AWI", native), ("AEP", ae), ("XML", am)] {
            let start = min(Int(project.fps), max(0, project.frameCount - 3))
            let range = start..<(start + 3)
            let cache = RenderPreviewCache(key: key(project, range: range), renderer: renderer)
            let cold = CFAbsoluteTimeGetCurrent()
            await prepare(cache, project)
            let coldTime = CFAbsoluteTimeGetCurrent() - cold
            XCTAssertEqual(cache.frames, IndexSet(range))
            let originals = try range.map { bytes(try XCTUnwrap(cache.texture(at: $0))) }
            cache.stop()
            cache.memoryWarning()
            cache.changed = { [weak cache] in XCTAssertTrue(cache?.partial.isEmpty == true) }
            let warm = CFAbsoluteTimeGetCurrent()
            await prepare(cache, project)
            let warmTime = CFAbsoluteTimeGetCurrent() - warm
            for frame in range.reversed() {
                let reloaded = bytes(try XCTUnwrap(cache.texture(at: frame)))
                XCTAssertTrue(reloaded == originals[frame - start], "\(format) seek to \(frame) changed pixels")
            }
            print("SKIP-INFO Render Preview \(format) 3 frames cold \(coldTime)s warm \(warmTime)s")
            cache.stop()
            let output = try Exporter.renderFrame(project: project, time: Double(start) / project.fps, scale: 1,
                                                  format: .png, mediaURL: { URL(fileURLWithPath: $0) })
            defer { try? FileManager.default.removeItem(at: output) }
            let full = try XCTUnwrap(UIImage(contentsOfFile: output.path)?.cgImage)
            XCTAssertEqual(full.width, project.width, format)
            XCTAssertEqual(full.height, project.height, format)
        }
    }
}
