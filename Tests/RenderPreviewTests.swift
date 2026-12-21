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
        XCTAssertNil(PreviewCapacity(width: 0, height: 64, baseScale: 1).bestFit(frames: 1))
        XCTAssertNil(PreviewCapacity(width: 64, height: 64, baseScale: .infinity).bestFit(frames: 1))
        XCTAssertNil(PreviewCapacity(width: Int.max / 4, height: 7, baseScale: 1).bestFit(frames: 1))
    }

    func testLosslessRandomAccessCleanupAndMidRunLowSpace() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        var freeBytes = PreviewFrameFile.reserve + 96
        let file = PreviewFrameFile(range: 30..<33, stride: 32, directory: folder, available: { _ in freeBytes })
        func store(_ bytes: Data, frame: Int) throws {
            guard bytes.count == file.stride else { throw RenderPreviewFailure.render }
            try file.storeRows(frame: frame, bytesPerRow: 1, cancelled: { false }) { rows, pointer in
                bytes.copyBytes(to: pointer.assumingMemoryBound(to: UInt8.self), from: rows)
            }
        }
        func load(_ frame: Int) throws -> Data {
            var result = Data()
            try file.loadRows(frame: frame, bytesPerRow: 1, cancelled: { false }) { rows, pointer in
                result.append(pointer.assumingMemoryBound(to: UInt8.self), count: rows.count)
            }
            return result
        }
        try file.checkCapacity(remaining: 3)
        XCTAssertThrowsError(try load(30))
        let bytes = Data((0..<32).map { UInt8($0 * 7) })
        try store(bytes, frame: 30)
        try store(Data(repeating: 0xfe, count: 32), frame: 31)
        XCTAssertEqual(try load(31), Data(repeating: 0xfe, count: 32))
        XCTAssertEqual(try load(30), bytes)
        XCTAssertThrowsError(try load(32))
        XCTAssertThrowsError(try store(Data(), frame: 32))
        XCTAssertThrowsError(try store(bytes, frame: 29))
        freeBytes = PreviewFrameFile.reserve + 31
        XCTAssertThrowsError(try store(bytes, frame: 32))
        XCTAssertEqual(try load(30), bytes)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), [])
        let huge = PreviewFrameFile(range: 0..<101, stride: 16 * 1024 * 1024, available: { _ in .max })
        XCTAssertThrowsError(try huge.checkCapacity(remaining: 101))
    }

    func testBoundedRowTransfersCancelAndResumeWithoutChangingHalfFloatBytes() throws {
        // Neither the row length nor the frame length divides a 1 MiB transfer.
        let rowBytes = 513 * 8, height = 641
        let file = PreviewFrameFile(range: 10..<12, stride: rowBytes * height, available: { _ in .max })
        var writes = 0
        func store(_ frame: Int, cancellingAfter limit: Int, tint: Int = 0) throws {
            writes = 0
            try file.storeRows(frame: frame, bytesPerRow: rowBytes, cancelled: { writes >= limit }) { rows, pointer in
                XCTAssertLessThanOrEqual(rows.count * rowBytes, PreviewFrameFile.transferLimit)
                for row in rows {
                    let start = pointer.advanced(by: (row - rows.lowerBound) * rowBytes)
                    start.initializeMemory(as: UInt8.self, repeating: UInt8(truncatingIfNeeded: row + frame + tint), count: rowBytes)
                }
                writes += 1
            }
        }
        try store(10, cancellingAfter: .max)
        XCTAssertGreaterThan(writes, 1)
        XCTAssertThrowsError(try store(11, cancellingAfter: 1)) { XCTAssertTrue($0 is CancellationError) }
        XCTAssertEqual(writes, 1)
        var partialBytes = 0
        XCTAssertThrowsError(try file.loadRows(frame: 11, bytesPerRow: rowBytes, cancelled: { false }) { rows, _ in
            partialBytes += rows.count * rowBytes
        })
        XCTAssertEqual(partialBytes, 0, "A cancelled append must release its incomplete tail")
        try store(11, cancellingAfter: .max)
        // Cancel after one full chunk of different pixels made it to disk.
        // Both the old frame and its neighbor must remain bit-identical.
        XCTAssertThrowsError(try store(10, cancellingAfter: 2, tint: 87)) { XCTAssertTrue($0 is CancellationError) }
        XCTAssertEqual(writes, 2)
        var reads = 0
        XCTAssertThrowsError(try file.loadRows(frame: 11, bytesPerRow: rowBytes, cancelled: { reads > 0 }) {
            _, _ in reads += 1
        }) { XCTAssertTrue($0 is CancellationError) }
        XCTAssertEqual(reads, 1)
        for frame in [11, 10] {
            var next = 0
            try file.loadRows(frame: frame, bytesPerRow: rowBytes, cancelled: { false }) { rows, pointer in
                XCTAssertEqual(rows.lowerBound, next)
                XCTAssertLessThanOrEqual(rows.count * rowBytes, PreviewFrameFile.transferLimit)
                for row in rows {
                    let start = pointer.advanced(by: (row - rows.lowerBound) * rowBytes)
                    let expected = UInt8(truncatingIfNeeded: row + frame)
                    let buffer = UnsafeRawBufferPointer(start: start, count: rowBytes)
                    if !buffer.allSatisfy({ $0 == expected }) { XCTFail("Changed bytes at row \(row)") }
                }
                next = rows.upperBound
            }
            XCTAssertEqual(next, height)
        }
        XCTAssertThrowsError(try file.loadRows(frame: 10, bytesPerRow: 0, cancelled: { false }) { _, _ in })
        XCTAssertThrowsError(try file.storeRows(frame: 10, bytesPerRow: rowBytes + 1, cancelled: { false }) { _, _ in })
    }

    func testResumeReclaimsUnpublishedSlotsAndNeverReadsSparseHoles() throws {
        var free = PreviewFrameFile.reserve + 96
        let file = PreviewFrameFile(range: 10..<13, stride: 32, available: { _ in free })
        func store(_ frame: Int, _ color: UInt8, stopWhileFilling: Bool = false) throws {
            var stop = false
            try file.storeRows(frame: frame, bytesPerRow: 8, cancelled: { stop }) { rows, pointer in
                pointer.initializeMemory(as: UInt8.self, repeating: color, count: rows.count * 8)
                stop = stopWhileFilling
            }
        }
        func color(_ frame: Int) throws -> UInt8 {
            var result: UInt8 = 0
            try file.loadRows(frame: frame, bytesPerRow: 8, cancelled: { false }) { rows, pointer in
                result = pointer.load(as: UInt8.self)
                XCTAssertTrue(UnsafeRawBufferPointer(start: pointer, count: rows.count * 8).allSatisfy { $0 == result })
            }
            return result
        }
        try store(12, 42)
        XCTAssertThrowsError(try color(10), "Unwritten earlier frames must not look like black pixels")
        XCTAssertThrowsError(try store(10, 7, stopWhileFilling: true)) { XCTAssertTrue($0 is CancellationError) }
        XCTAssertThrowsError(try color(10))
        // Stop won the race with the main-thread acknowledgement for frame 10.
        try store(10, 11)
        free = PreviewFrameFile.reserve + 32
        try file.resume(keeping: IndexSet(integer: 12))
        XCTAssertEqual(try file.capacityBudget(), 96)
        XCTAssertThrowsError(try color(10))
        try store(10, 88)
        free -= 1
        XCTAssertThrowsError(try store(11, 34))
        XCTAssertEqual(try file.capacityBudget(), 95)
        free += 1
        try store(11, 34)
        // A read repair at the disk reserve reuses the invalidated slot.
        free = PreviewFrameFile.reserve
        try file.resume(keeping: IndexSet([10, 12]))
        try store(11, 67)
        XCTAssertEqual(try [10, 11, 12].map { try color($0) }, [88, 67, 42])
        XCTAssertEqual(try file.capacityBudget(), 96)
    }

    @MainActor func testEditsSeekClearQualityAndSupersededCompletionsStopPreparation() throws {
        let editor = EditorState(project: Project.new(name: "Work area", width: 64, height: 64, fps: 24, duration: 3))
        let before = editor.project
        XCTAssertFalse(editor.renderPreviewEnabled)
        // This test drives the cache completion itself. Full uses an async movie exporter.
        editor.previewQuality = .half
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

    @MainActor func testMoviePreviewSeeksAndIgnoresCancelledRequests() throws {
        let editor = EditorState(project: Project.new(name: "Movie", width: 64, height: 64, fps: 24, duration: 3))
        editor.renderPreviewEnabled = true
        XCTAssertTrue(editor.usesMoviePreview)
        editor.seek(1)
        editor.setPreviewBoundary(first: true)
        editor.seek(0)
        editor.play()
        let old = try XCTUnwrap(editor.previewRun)
        XCTAssertEqual(old.startFrame, 24)
        editor.seek(1.5)
        XCTAssertTrue(old.cancelled)
        editor.play()
        let new = try XCTUnwrap(editor.previewRun)
        XCTAssertEqual(new.startFrame, 36)
        old.failed(.memory)
        XCTAssertTrue(editor.previewRun === new)
        XCTAssertNil(editor.previewError)
        editor.clearRenderPreview()
        XCTAssertTrue(new.cancelled)
        XCTAssertNil(editor.previewRun)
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
        project.layers = []
        var silentReady = false
        clock.prepare(project, area: 0..<60, media: folder, ready: { silentReady = true },
                      failed: { XCTFail("Silent replacement should not create a player") })
        XCTAssertTrue(silentReady)
        XCTAssertNil(try clock.time(), "A replacement with no audio must use the display clock")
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

    @MainActor func testMidPreparationCapacityFailureUpdatesBudgetAndOnlyRendersMissingFrameOnRetry() async throws {
        guard let renderer = Renderer.shared else { throw XCTSkip("Metal unavailable") }
        let project = Project.new(name: "Low storage", width: 64, height: 64, fps: 30, duration: 1)
        let stride = 64 * 64 * 8
        var free = PreviewFrameFile.reserve + 2 * stride
        let cache = RenderPreviewCache(key: key(project, range: 0..<2), renderer: renderer, available: { _ in free })
        var budgets: [Int] = []
        cache.budgetChanged = { budgets.append($0) }
        let failed = expectation(description: "Space consumed by another process")
        let run = RenderPreviewRun()
        run.failed = { reason in XCTAssertEqual(reason, .capacity); failed.fulfill() }
        run.ready = { XCTFail("A failed frame must never start playback"); failed.fulfill() }
        cache.changed = { [weak cache] in
            if cache?.frames.count == 1 { free = PreviewFrameFile.reserve + stride - 1 }
        }
        cache.prepare(run, project: project, mediaURL: { URL(fileURLWithPath: $0) })
        await fulfillment(of: [failed], timeout: 20)
        XCTAssertEqual(budgets, [2 * stride, 2 * stride - 1])
        XCTAssertEqual(cache.frames, IndexSet(integer: 0))
        XCTAssertTrue(cache.partial.isEmpty)
        var restarted = IndexSet()
        cache.changed = { [weak cache] in if let cache { restarted.formUnion(cache.partial) } }
        free = PreviewFrameFile.reserve + stride
        await prepare(cache, project)
        XCTAssertEqual(budgets.last, 2 * stride)
        XCTAssertEqual(restarted, IndexSet(integer: 1))
        XCTAssertEqual(cache.frames, IndexSet(0..<2))
        // Explicit teardown is a pause, not invalidation of live playback.
        // Discarding a live run reports a viewport failure after ready.
        cache.stop()
        cache.discard()
    }

    @MainActor func testDiscardingActivePlaybackReportsViewportAfterReadyOnce() async throws {
        guard let renderer = Renderer.shared else { throw XCTSkip("Metal unavailable") }
        let p = Project.new(name: "Active discard", width: 64, height: 64, fps: 24, duration: 1)
        let cache = RenderPreviewCache(key: key(p, range: 0..<2), renderer: renderer)
        let run = RenderPreviewRun()
        let ready = expectation(description: "Ready to play")
        let failed = expectation(description: "Playback invalidated")
        run.ready = { ready.fulfill() }
        run.failed = { reason in XCTAssertEqual(reason, .viewport); failed.fulfill() }
        cache.prepare(run, project: p, mediaURL: { URL(fileURLWithPath: $0) })
        await fulfillment(of: [ready], timeout: 30)
        cache.discard()
        cache.discard()
        await fulfillment(of: [failed], timeout: 5)
        XCTAssertTrue(run.cancelled)
        XCTAssertTrue(cache.frames.isEmpty)
        XCTAssertTrue(cache.residentFrames.isEmpty)
    }

    @MainActor func testPausedSeeksKeepOnlyLatestTextureAndInvalidationCancelsQueuedReads() async throws {
        guard let renderer = Renderer.shared else { throw XCTSkip("Metal unavailable") }
        var p = Project.new(name: "Seek", width: 128, height: 80, fps: 24, duration: 1)
        var card = p.makeLayer(name: "Moving", content: .solid, size: Vec2(12, 24))
        card.fill = Animated(.white)
        card.transform.position.keyframes = [
            Keyframe(time: 0, value: Vec2(8, 40), interpolation: .linear),
            Keyframe(time: 0.5, value: Vec2(120, 40))
        ]
        p.layers = [card]
        let cache = RenderPreviewCache(key: key(p, range: 0..<10), renderer: renderer)
        await prepare(cache, p)
        XCTAssertEqual(cache.residentFrames, IndexSet(0..<10))
        let expected = bytes(try XCTUnwrap(cache.texture(at: 7)))
        cache.stop()
        XCTAssertEqual(cache.residentFrames, IndexSet(integer: 7))
        cache.memoryWarning()
        XCTAssertTrue(cache.residentFrames.isEmpty)
        let drawn = expectation(description: "Only the last scrub requests display")
        drawn.assertForOverFulfill = true
        cache.redraw = { drawn.fulfill() }
        // No main-queue completion can publish midway through this gesture.
        for frame in [9, 0, 4, 8, 2, 6, 7] { XCTAssertNil(cache.texture(at: frame)) }
        await fulfillment(of: [drawn], timeout: 5)
        XCTAssertEqual(cache.residentFrames, IndexSet(integer: 7))
        XCTAssertEqual(bytes(try XCTUnwrap(cache.texture(at: 7))), expected)
        cache.redraw = { XCTFail("Invalidated seek redrew the old project") }
        XCTAssertNil(cache.texture(at: 4))
        var lastPublished = cache.frames
        cache.changed = { [weak cache] in if let cache { lastPublished = cache.frames } }
        cache.discard()
        XCTAssertTrue(lastPublished.isEmpty, "A discard must notify the monitor after evicting its frames")
        let drained = expectation(description: "Cache I/O and prior UI completions drained")
        PreviewFrameFile.io.async { DispatchQueue.main.async { drained.fulfill() } }
        await fulfillment(of: [drained], timeout: 5)
        XCTAssertTrue(cache.frames.isEmpty)
        XCTAssertTrue(cache.residentFrames.isEmpty)
        XCTAssertNil(cache.texture(at: 4))
    }

    @MainActor func testPlayingSeekPreemptsUnrelatedPrefetchAndWarmsAcrossLoop() async throws {
        guard let renderer = Renderer.shared else { throw XCTSkip("Metal unavailable") }
        let p = Project.new(name: "Loop", width: 96, height: 64, fps: 30, duration: 1)
        let cache = RenderPreviewCache(key: key(p, range: 2..<28), renderer: renderer)
        defer { cache.stop() }
        await prepare(cache, p)
        XCTAssertEqual(cache.residentFrames, IndexSet(2..<14))
        let sought = expectation(description: "Display requested playhead")
        cache.redraw = {
            XCTAssertTrue(cache.residentFrames.contains(27))
            sought.fulfill()
        }
        XCTAssertNotNil(cache.texture(at: 3)) // starts prefetching frame 14
        XCTAssertEqual(cache.pendingReadIndex, 14)
        XCTAssertNil(cache.texture(at: 16))
        XCTAssertEqual(cache.pendingReadIndex, 16)
        XCTAssertNil(cache.texture(at: 27))
        XCTAssertEqual(cache.pendingReadIndex, 27)
        await fulfillment(of: [sought], timeout: 10)
        XCTAssertNotNil(cache.texture(at: 27))
        XCTAssertEqual(RenderPreviewCache.window(from: 27, range: 2..<28, limit: 3), [27, 2, 3])
        XCTAssertFalse(cache.residentFrames.contains(16))
        XCTAssertLessThanOrEqual(cache.residentFrames.count, 12)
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
