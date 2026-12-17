import Metal
import UIKit
import XCTest
@testable import AWIeffect

final class SignalLabTests: XCTestCase {
    private let width = 96
    private let height = 64

    private func renderer() throws -> Renderer {
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("Metal unavailable") }
        return try XCTUnwrap(Renderer.shared)
    }

    private func plate(_ paint: (Int, Int) -> SIMD4<Float>) -> [SIMD4<Float16>] {
        var pixels = [SIMD4<Float16>]()
        for y in 0..<height {
            for x in 0..<width {
                let p = paint(x, y)
                pixels.append(SIMD4(Float16(p.x), Float16(p.y), Float16(p.z), Float16(p.w)))
            }
        }
        return pixels
    }

    private func render(_ effect: EffectInstance, _ pixels: [SIMD4<Float16>], time: Double = 0,
                        origin: SIMD2<Double>? = nil, size: SIMD2<Double>? = nil, unit: Double = 1) throws -> [SIMD4<Float16>] {
        let gpu = try renderer()
        let definition = try XCTUnwrap(EffectRegistry.definition(effect.typeID))
        guard case .pixels(let encode) = definition.stage else { throw RenderError.pipeline(definition.id) }
        let w = pixels.count / height
        let region = MTLRegionMake2D(0, 0, w, height)
        let row = w * MemoryLayout<SIMD4<Float16>>.stride
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: w, height: height, mipmapped: false)
        d.storageMode = .shared
        d.usage = [.shaderRead, .shaderWrite]
        let source = try XCTUnwrap(gpu.device.makeTexture(descriptor: d))
        pixels.withUnsafeBytes { source.replace(region: region, mipmapLevel: 0, withBytes: $0.baseAddress!, bytesPerRow: row) }
        let cb = try XCTUnwrap(gpu.queue.makeCommandBuffer())
        let ctx = EffectContext(gpu: gpu.fx, cb: cb, input: source, effect: effect, time: time,
                                unit: unit, pool: gpu.makePool(), layerPixels: size, layerPixelOrigin: origin)
        let result = encode(ctx)
        let bytes = try XCTUnwrap(gpu.device.makeBuffer(length: row * height, options: .storageModeShared))
        let copy = try XCTUnwrap(cb.makeBlitCommandEncoder())
        copy.copy(from: result, sourceSlice: 0, sourceLevel: 0, sourceOrigin: region.origin, sourceSize: region.size,
                  to: bytes, destinationOffset: 0, destinationBytesPerRow: row, destinationBytesPerImage: row * height)
        copy.endEncoding()
        cb.commit()
        cb.waitUntilCompleted()
        XCTAssertEqual(cb.status, .completed, cb.error?.localizedDescription ?? definition.name)
        XCTAssertNil(gpu.fx.failure(for: cb))
        XCTAssertFalse(ctx.pool.allocationFailed)
        return Array(UnsafeBufferPointer(start: bytes.contents().assumingMemoryBound(to: SIMD4<Float16>.self),
                                         count: pixels.count))
    }

    func testPredictorFollowsSlopeLosesResidualsAndResetsAtMatteGap() throws {
        let source = plate { x, _ in
            if x == 12 { return .zero }
            return x < 5 ? SIMD4(0, 0, 0, 1) : SIMD4(1, 1, 1, 1)
        }
        var fx = EffectRegistry.predictorDrift.makeInstance()
        fx.params["loss"] = .number(Animated(0))
        fx.params["slope"] = .number(Animated(12.5))
        fx.params["reset"] = .number(Animated(16))
        let ramp = try render(fx, source)
        XCTAssertEqual(ramp[5].x, 0.125)
        XCTAssertEqual(ramp[8].x, 0.5)
        XCTAssertEqual(ramp[11].x, 0.875)
        XCTAssertEqual(ramp[12], .zero)
        XCTAssertEqual(ramp[13].x, 1)
        fx.params["loss"] = .number(Animated(100))
        let frozen = try render(fx, source)
        XCTAssertEqual(frozen[11].x, 0)
        XCTAssertEqual(frozen[13].x, 1)
        // Unpadded x = 3. The first complete packet starts at texture x = 3,
        // and the preceding partial packet still owns all the margin pixels.
        let shifted = try render(fx, plate { x, _ in SIMD4(Float(x) / 128, 0, 0, 1) },
                                 origin: SIMD2(3, 0), size: SIMD2(90, 64))
        XCTAssertEqual(shifted[2].x, 0)
        XCTAssertEqual(shifted[3].x, 3.0 / 128)
        XCTAssertEqual(shifted[18].x, 3.0 / 128)
        XCTAssertEqual(shifted[19].x, 19.0 / 128)
        XCTAssertEqual(shifted.last?.x, 83.0 / 128)
    }

    func testSensorLatticeReconstructsARealRedSiteAndSwapsRedAndBlue() throws {
        var fx = EffectRegistry.bayerPhase.makeInstance()
        fx.params["pitch"] = .number(Animated(1))
        fx.params["chroma"] = .number(Animated(100))
        let point = plate { x, y in SIMD4(x == 32 && y == 20 ? 1 : 0, 0, 0, 1) }
        let image = try render(fx, point)
        XCTAssertEqual(image[20 * width + 32].x, 1)
        XCTAssertEqual(image[20 * width + 33].x, 0.5)
        XCTAssertEqual(image[21 * width + 33].x, 0.25)
        XCTAssertEqual(image[20 * width + 34].x, 0)
        fx.params["decoder"] = .choice(3)
        let swapped = try render(fx, plate { _, _ in SIMD4(0.375, 0.25, 0.125, 0.5) })
        XCTAssertTrue(swapped.allSatisfy { $0 == SIMD4(0.125, 0.25, 0.375, 0.5) })
        fx.params["pitch"] = .number(Animated(2))
        XCTAssertTrue(try render(fx, point, unit: 0.5) != image)
        fx.params["decoder"] = .choice(0)
        XCTAssertTrue(try render(fx, point, unit: 0.5) == image)
    }

    func testBitReversalIsBijectiveAndSkipsAnIncompleteTail() throws {
        let source = plate { x, y in SIMD4(Float(x) / 128, Float(y) / 64, 0, 1) }
        for direction in 0...1 {
            var fx = EffectRegistry.scanInterleave.makeInstance()
            fx.params["density"] = .number(Animated(100))
            fx.params["direction"] = .choice(direction)
            fx.params["height"] = .number(Animated(3))
            let reordered = try render(fx, source, time: 0.4)
            XCTAssertTrue(reordered != source)
            if direction == 0 {
                XCTAssertTrue(reordered.suffix(16 * width).elementsEqual(source.suffix(16 * width)))
                XCTAssertEqual(Set((0..<48).map { reordered[$0 * width].y }).count, 48)
            }
            fx.params["inverse"] = .toggle(true)
            XCTAssertTrue(try render(fx, reordered, time: 0.4) == source)
        }
    }

    func testBandStopFrequencyResponseAndGPURejection() throws {
        for period in [2.0, 3.5, 6, 10, 14] {
            for bandwidth in [0.15, 0.6, 1.2] {
                let weights = EffectRegistry.signalBandWeights(period: period, width: bandwidth)
                XCTAssertEqual(weights.count, 11)
                var response = 0.0
                for (i, w) in weights.enumerated() {
                    response += 2 * Double(w.x) * (cos(2 * .pi * Double(i + 1) / period) - 1)
                }
                XCTAssertEqual(response, 1, accuracy: 1e-6)
            }
        }
        let bars = plate { x, _ in
            let gray = Float(0.5 + 0.25 * cos(Double(x) * .pi / 3))
            return SIMD4(gray, gray, gray, 1)
        }
        var fx = EffectRegistry.bandStop.makeInstance()
        let filtered = try render(fx, bars)
        for x in 12..<(width - 12) { XCTAssertEqual(Float(filtered[x].x), 0.5, accuracy: 0.001) }
        fx.params["axis"] = .number(Animated(90))
        let vertical = try render(fx, bars)
        for x in 12..<(width - 12) {
            XCTAssertEqual(Float(vertical[x].x), Float(bars[x].x), accuracy: 0.001)
        }
        fx.params["axis"] = .number(Animated(0))
        fx.params["channel"] = .choice(2)
        XCTAssertTrue(try render(fx, bars) == bars)
    }

    func testBitplaneSlipReplacesOnlySelectedBitsOfOneChannel() throws {
        let source = plate { x, _ in
            let c = Float(x < 32 ? 0b1010_0101 : 0b0101_1010) / 255
            return SIMD4(c * 0.5, c * 0.5, 0.125, 0.5)
        }
        var fx = EffectRegistry.bitplaneSlip.makeInstance()
        fx.params["channel"] = .choice(2)
        fx.params["distance"] = .number(Animated(4))
        let result = try render(fx, source)
        XCTAssertEqual(result[33].x, source[33].x)
        XCTAssertEqual(result[33].z, source[33].z)
        XCTAssertEqual(result[33].w, 0.5)
        XCTAssertEqual(Int((Float(result[33].y) * 510).rounded()), 0b1001_1010)
        XCTAssertEqual(result[36], source[36])
        XCTAssertEqual(result[0], source[0])
        fx.params["distance"] = .number(Animated(0))
        XCTAssertTrue(try render(fx, source) == source)
    }

    func testAllDefaultsKeepMatteAndBypassAndClockedEffectsHoldAndSeek() throws {
        let input = plate { x, y in
            let alpha: Float = x < 3 || y % 19 == 0 ? 0 : (x % 5 == 0 ? 0.25 : 1)
            return SIMD4(Float((x + y) % 11) / 10, Float(y % 7) / 7, Float(x % 3) / 2, 1) * alpha
        }
        for def in EffectRegistry.signalLab {
            var fx = def.makeInstance()
            let frame = try render(fx, input, time: 0)
            XCTAssertTrue(frame != input, def.name)
            XCTAssertTrue(zip(frame, input).allSatisfy { result, source in
                result.w == source.w && result.x.isFinite && result.y.isFinite && result.z.isFinite
                && (source.w != 0 || result == .zero)
            }, def.name)
            if fx.params["speed"] != nil {
                XCTAssertTrue(try render(fx, input, time: 0.1) == frame, def.name)
                XCTAssertTrue(try render(fx, input, time: 1.4) != frame, def.name)
                XCTAssertTrue(try render(fx, input, time: 0) == frame, def.name)
                fx.params["speed"] = .number(Animated(0))
                XCTAssertTrue(try render(fx, input, time: 2.5) == frame, def.name)
            }
            fx.params["mix"] = .number(Animated(0))
            XCTAssertTrue(try render(fx, input) == input, def.name)
        }
    }

    @MainActor
    func testAnimatedNestedTitleReopensAndMatchesExportDuringReverseScrub() throws {
        let gpu = try renderer()
        let media: (String) -> URL = { URL(fileURLWithPath: $0) }
        var art = Project.new(name: "Type", width: 192, height: 128, fps: 30, duration: 2,
                              background: RGBA(0.05, 0.1, 0.2))
        var title = art.makeLayer(name: "Title", content: .text, size: Vec2(184, 84))
        title.text = TextData(string: "EDIT", fontSize: 56)
        title.text?.fill = Animated(.white)
        // Precomps omit the project background. Give the decoder a real
        // residual to predict across the edges of otherwise constant white ink.
        var paper = art.makeLayer(name: "Paper", content: .solid, size: Vec2(192, 128))
        paper.fill = Animated(RGBA(0.05, 0.1, 0.2))
        art.layers = [title, paper]
        for def in EffectRegistry.signalLab {
            var fx = def.makeInstance()
            var mix = Animated(0.0)
            mix.keyframes = [Keyframe(time: 0, value: 0), Keyframe(time: 1, value: 100)]
            fx.params["mix"] = .number(mix)
            if fx.params["density"] != nil { fx.params["density"] = .number(Animated(100)) }
            var project = Project.new(name: def.name, width: 192, height: 128, fps: 30, duration: 2)
            project.precomps = [art]
            var nested = project.makeLayer(name: "Card", content: .precomp(id: art.id), size: Vec2(192, 128))
            nested.effects = [fx]
            project.layers = [nested]
            let data = try JSONEncoder().encode(project)
            let restored = try JSONDecoder().decode(Project.self, from: data)
            XCTAssertEqual(restored.layers.first?.effects.first, fx)
            func frame(_ p: Project, _ t: Double) throws -> Data {
                let image = try XCTUnwrap(gpu.renderInspectorImage(project: p, time: t, renderScale: 1, mediaURL: media))
                return try XCTUnwrap(image.pngData())
            }
            let mid = try frame(project, 0.5)
            XCTAssertNotEqual(try frame(restored, 1), try frame(restored, 0), def.name)
            XCTAssertEqual(try frame(restored, 0.5), mid, def.name)
            let url = try Exporter.renderFrame(project: restored, time: 0.5, scale: 1, format: .png, mediaURL: media)
            defer { try? FileManager.default.removeItem(at: url) }
            XCTAssertEqual(try Data(contentsOf: url), mid, def.name)
        }
    }
}
