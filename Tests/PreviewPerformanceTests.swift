import Combine
import Metal
import QuartzCore
import UIKit
import XCTest
@testable import AWIeffect

/// Fixed-size simulator comparisons. Timings include command submission and
/// completion on the same host. They do not measure drawable presentation.
final class PreviewPerformanceTests: XCTestCase {
    private let width = 192
    private let height = 128
    private let frames = 3..<24

    private struct Samples {
        var ms: [Double] = []
        var scratch: [Int] = []

        mutating func add(_ elapsed: Double, _ bytes: Int) {
            ms.append(elapsed * 1000)
            scratch.append(bytes)
        }

        func report(_ name: String) {
            guard !ms.isEmpty else { return }
            let sorted = ms.sorted()
            let p50 = sorted[Int(ceil(0.50 * Double(ms.count))) - 1]
            let p95 = sorted[Int(ceil(0.95 * Double(ms.count))) - 1]
            print(String(format: "SKIP-INFO %@ n=%d p50=%.3fms p95=%.3fms peak-new=%d bytes",
                         name, ms.count, p50, p95, scratch.max() ?? 0))
        }
    }

    /// The live-compositor and disk-window probes share the same camera, focus
    /// pull, occluding surfaces, light and shutter times. No external media.
    private func shot() -> Project {
        var p = Project.new(name: "Camera sweep", width: width*2, height: height*2,
                            fps: 30, duration: 1, background: RGBA(0.04,0.05,0.09,0.6))
        var camera = p.makeLayer(name: "Truck", content: .camera, size: Vec2(1,1))
        camera.camera = CameraOptions(zoom: Animated(490), depthOfField: true,
                                      focusDistance: EditScenarioFixtures.track(360.0,570,from: 0,to: 0.8),
                                      aperture: Animated(7))
        camera.transform.positionZ = EditScenarioFixtures.track(-490.0,-430,from: 0,to: 0.8)
        camera.transform.position = EditScenarioFixtures.track(Vec2(116,128),Vec2(266,120),from: 0,to: 0.8)
        var lamp = p.makeLayer(name: "Light", content: .light, size: Vec2(1,1))
        lamp.transform.position = Animated(Vec2(89,48))
        lamp.transform.positionZ = Animated(-190)
        lamp.light = LightOptions(type: .point)
        lamp.light?.falloffRadius = Animated(800)
        lamp.light?.intensity = Animated(80)
        lamp.light?.castsShadows = true
        p.layers = [camera,lamp]
        for i in 0..<18 {
            let x = Double(38 + 63 * (i % 6))
            let y = Double(58 + 69 * (i / 6))
            let color = i.isMultiple(of: 2) ? RGBA(0.91,0.32,0.08,0.86) : RGBA(0.07,0.62,0.48,0.71)
            var tile = EditScenarioFixtures.card(p,"Tile \(i)",x,y,74,85,color,depth:Double((i % 5)*46 - 85))
            let shift = Double(i % 6) / 60
            tile.transform.rotationY = EditScenarioFixtures.track(-44.0,59,from: shift,to: 0.78 + shift)
            tile.castsShadows = i.isMultiple(of: 5)
            p.layers.append(tile)
        }
        return p
    }

    private func complete(_ buffer: MTLCommandBuffer, _ gpu: EffectGPU, _ pool: TexturePool) throws {
        buffer.commit()
        buffer.waitUntilCompleted()
        XCTAssertEqual(buffer.status, .completed, buffer.error?.localizedDescription ?? "GPU failed")
        XCTAssertFalse(pool.allocationFailed)
        XCTAssertNil(gpu.failure(for: buffer))
        guard buffer.status == .completed, !pool.allocationFailed, gpu.failure(for: buffer) == nil else {
            throw RenderError.texture
        }
    }

    private func blur(_ box: ReferenceFragmentDefinition, _ instance: EffectInstance, _ gpu: EffectGPU,
                      _ queue: MTLCommandQueue, input: MTLTexture, readback: MTLTexture, pool: TexturePool,
                      paired: Bool, time: Double, samples: inout Samples) throws {
        pool.recycle()
        let start = CACurrentMediaTime()
        let buffer = try XCTUnwrap(queue.makeCommandBuffer())
        let context = EffectContext(gpu: gpu, cb: buffer, input: input, effect: instance, time: time, unit: 1, pool: pool,
                                    layerPixels: SIMD2(Double(width), Double(height)))
        let output = gpu.referenceFragments.render(box, context, allowPairs: paired)
        XCTAssertFalse(output === input)
        let blit = try XCTUnwrap(buffer.makeBlitCommandEncoder())
        blit.copy(from: output, to: readback)
        blit.endEncoding()
        try complete(buffer, gpu, pool)
        samples.add(CACurrentMediaTime() - start, pool.allocatedThisFrame)
    }

    func testMovingCameraPairedAndDirectBoxUseIdenticalFrames() throws {
        guard let r = Renderer.shared else { throw XCTSkip("Metal unavailable") }
        let project = shot()
        let box = try XCTUnwrap(ReferenceFragmentCatalog.bySourceID["com.alightcreative.effects.boxblur2"])
        var effect = box.definition.makeInstance()
        effect.params["strength"] = .number(Animated(0.93))
        effect.params["iter"] = .number(Animated(2))
        // A separate pipeline cache proves that the optimized route actually
        // compiled on this workload, even if prior tests warmed Renderer.shared.
        let gpu = try EffectGPU(device: r.device, library: XCTUnwrap(r.device.makeDefaultLibrary()))
        let before = gpu.compiledCount
        let composition = r.makePool(spareLimit: 24 * 1024 * 1024)
        let directPool = r.makePool(spareLimit: 12 * 1024 * 1024)
        let pairPool = r.makePool(spareLimit: 12 * 1024 * 1024)
        let input = try XCTUnwrap(r.makeCompTexture(width: width, height: height))
        let direct = try XCTUnwrap(r.makeCompTexture(width: width, height: height, shared: true))
        let paired = try XCTUnwrap(r.makeCompTexture(width: width, height: height, shared: true))
        var a = [Float16](repeating: 0, count: width * height * 4)
        var b = a
        var previous = Data()
        var changed = 0
        var maxError: Float = 0
        var scene = Samples(), reference = Samples(), optimized = Samples()
        let deadline = CACurrentMediaTime() + 90
        for index in [frames.lowerBound - 1] + Array(frames) {
            guard CACurrentMediaTime() < deadline else { return XCTFail("Camera comparison exceeded 90 seconds") }
            try autoreleasepool {
                let time = Double(index) / project.fps
                composition.recycle()
                let start = CACurrentMediaTime()
                let buffer = try XCTUnwrap(r.queue.makeCommandBuffer())
                r.encode(project: project, time: time, renderScale: 0.5, into: input, commandBuffer: buffer,
                         pool: composition, mediaURL: { URL(fileURLWithPath: $0) }, previewSamples: 12)
                try complete(buffer, r.fx, composition)
                scene.add(CACurrentMediaTime() - start, composition.allocatedThisFrame)
                // Alternate order so neither path always inherits a cold queue.
                for usePairs in [index.isMultiple(of: 2), !index.isMultiple(of: 2)] {
                    if usePairs {
                        try blur(box,effect,gpu,r.queue,input: input,readback: paired,pool: pairPool,
                                 paired: true,time: time,samples: &optimized)
                    } else {
                        try blur(box,effect,gpu,r.queue,input: input,readback: direct,pool: directPool,
                                 paired: false,time: time,samples: &reference)
                    }
                }
                if index < frames.lowerBound {
                    XCTAssertEqual(gpu.compiledCount, before + 1, "Comparison missed fxAMBoxPairs")
                    scene = Samples(); reference = Samples(); optimized = Samples()
                    return
                }
                let region = MTLRegionMake2D(0,0,width,height)
                direct.getBytes(&a,bytesPerRow: width*8,from: region,mipmapLevel: 0)
                paired.getBytes(&b,bytesPerRow: width*8,from: region,mipmapLevel: 0)
                let bytes = a.withUnsafeBytes { Data($0) }
                if !previous.isEmpty && bytes != previous { changed += 1 }
                previous = bytes
                for i in a.indices {
                    let delta = abs(Float(a[i]) - Float(b[i]))
                    guard delta.isFinite else { return XCTFail("Nonfinite component at frame \(index)") }
                    maxError = max(maxError, delta)
                }
            }
        }
        XCTAssertEqual(changed, frames.count - 1, "Camera scene stalled or returned blank frames")
        XCTAssertLessThan(maxError, 1.0 / 255.0)
        XCTAssertLessThanOrEqual(composition.spareBytes, 24 * 1024 * 1024)
        XCTAssertLessThanOrEqual(pairPool.spareBytes, 12 * 1024 * 1024)
        XCTAssertLessThanOrEqual(directPool.spareBytes, 12 * 1024 * 1024)
        print("SKIP-INFO Camera 192x128 maximum paired/direct component difference \(maxError)")
        scene.report("Camera preview")
        reference.report("Direct blur and copy")
        optimized.report("Paired blur and copy")
        let directory = URL(fileURLWithPath: "/tmp/awi-authoring/performance", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let report: [String: Any] = [
            "gpu": r.device.name, "os": ProcessInfo.processInfo.operatingSystemVersionString,
            "simulator": ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"] ?? "unknown",
            "width": width, "height": height, "frameNumbers": Array(frames),
            "previewMs": scene.ms, "directMs": reference.ms, "pairedMs": optimized.ms,
            "previewNewScratchBytes": scene.scratch, "directNewScratchBytes": reference.scratch,
            "pairedNewScratchBytes": optimized.scratch, "maxComponentError": maxError
        ]
        try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted,.sortedKeys])
            .write(to: directory.appendingPathComponent("camera-blur.json"), options: .atomic)
    }

    @MainActor
    func testDisplayLinkLoopsAcrossDiskWindowThenRecoversAfterMemoryPressure() async throws {
        guard let r = Renderer.shared else { throw XCTSkip("Metal unavailable") }
        guard UIApplication.shared.applicationState == .active else { throw XCTSkip("Display link needs an active host") }
        let p = shot()
        let state = EditorState(project: p)
        state.renderPreviewEnabled = true
        state.seek(Double(frames.lowerBound) / p.fps)
        state.setPreviewBoundary(first: true)
        state.seek(Double(frames.upperBound - 1) / p.fps)
        state.setPreviewBoundary(first: false)
        XCTAssertEqual(state.previewFrames, frames)
        let key = RenderPreviewCache.Key(revision: 1, clearID: state.previewClearID, frames: frames,
                                         viewport: CGSize(width: width,height: height), pan: .zero, zoom: 1,
                                         scale: 0.5, width: width, height: height)
        let cache = RenderPreviewCache(key: key, renderer: r)
        defer { state.pause(); cache.stop() }
        var submissions: [Int] = []
        cache.changed = { [weak cache] in
            if let frame = cache?.partial.first { submissions.append(frame) }
        }
        state.play()
        let run = try XCTUnwrap(state.previewRun)
        let start = CACurrentMediaTime()
        cache.prepare(run, project: p, mediaURL: { URL(fileURLWithPath: $0) })
        while state.preparingPreview && CACurrentMediaTime() < start + 90 {
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        guard state.isPlaying else { return XCTFail(state.previewError ?? "Preview did not start in 90 seconds") }
        let cold = CACurrentMediaTime() - start
        XCTAssertEqual(submissions, Array(frames))
        XCTAssertEqual(cache.frames, IndexSet(frames))
        let looped = expectation(description: "Two work-area wraps")
        var last = -1, wraps = 0, misses = 0, skips = 0, updates = 0
        var lastTime = CACurrentMediaTime(), longest = 0.0
        let observation = state.clock.$time.sink { [frames] t in
            let index = Int((t * p.fps).rounded())
            XCTAssertTrue(frames.contains(index))
            let now = CACurrentMediaTime()
            longest = max(longest, now - lastTime)
            lastTime = now
            if cache.texture(at: index) == nil { misses += 1 }
            if last >= 0 {
                let distance = (index - last + frames.count) % frames.count
                skips += max(0, distance - 1)
                if index < last {
                    wraps += 1
                    if wraps == 2 { looped.fulfill() }
                }
            }
            updates += 1
            last = index
        }
        await fulfillment(of: [looped], timeout: 8)
        observation.cancel()
        state.pause()
        cache.stop()
        XCTAssertGreaterThan(updates, 2)
        XCTAssertLessThan(misses, updates)
        print("SKIP-INFO Preview transport cold \(cold)s \(updates) updates \(wraps) wraps \(skips) skipped indices \(misses) immediate cache misses longest clock gap \(longest)s")
        // Exercise exact reads independently of the host's display scheduling.
        // The 21-frame window is deliberately longer than the RAM limit of 12.
        let deadline = CACurrentMediaTime() + 12
        func read(_ frame: Int) async throws -> Data {
            var texture = cache.texture(at: frame)
            while texture == nil && CACurrentMediaTime() < deadline {
                try await Task.sleep(nanoseconds: 1_000_000)
                texture = cache.texture(at: frame)
            }
            let ready = try XCTUnwrap(texture)
            var bytes = Data(count: width * height * 8)
            bytes.withUnsafeMutableBytes { (raw: UnsafeMutableRawBufferPointer) in
                ready.getBytes(raw.baseAddress!, bytesPerRow: width*8,
                               from: MTLRegionMake2D(0,0,width,height), mipmapLevel: 0)
            }
            return bytes
        }
        var rows: [Int: Data] = [:]
        for i in frames { rows[i] = try await read(i) }
        XCTAssertEqual(Set(rows.values).count, frames.count)
        cache.memoryWarning()
        XCTAssertEqual(cache.frames, IndexSet(frames))
        for i in frames.reversed() {
            let reverse = try await read(i)
            XCTAssertTrue(reverse == rows[i], "Disk seek returned another camera pose at \(i)")
        }
        XCTAssertEqual(submissions, Array(frames), "Playback or seeking recomposited cached frames")
    }
}
