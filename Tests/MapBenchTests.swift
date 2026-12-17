import Metal
import UIKit
import XCTest
@testable import AWIeffect

final class MapBenchTests: XCTestCase {
    private let width = 128, height = 80

    private func renderer() throws -> Renderer {
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("Metal unavailable") }
        return try XCTUnwrap(Renderer.shared)
    }

    private func plate(_ pixel: (Int, Int) -> SIMD4<Float>) -> [Float16] {
        var pixels = [Float16]()
        pixels.reserveCapacity(width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let v = pixel(x, y)
                for c in 0..<4 { pixels.append(Float16(v[c])) }
            }
        }
        return pixels
    }

    private func read(_ pixels: [Float16], _ x: Int, _ y: Int) -> SIMD4<Float> {
        let i = (y * width + x) * 4
        return SIMD4(Float(pixels[i]), Float(pixels[i + 1]), Float(pixels[i + 2]), Float(pixels[i + 3]))
    }

    private func apply(_ effect: EffectInstance, _ pixels: [Float16], plate reference: [Float16]? = nil,
                       time: Double = 0, unit: Double = 1, origin: SIMD2<Double>? = nil,
                       size: SIMD2<Double>? = nil) throws -> [Float16] {
        let r = try renderer()
        let definition = try XCTUnwrap(EffectRegistry.definition(effect.typeID))
        guard case .pixels(let run) = definition.stage else { throw RenderError.pipeline(effect.typeID) }
        func texture(_ values: [Float16]) throws -> MTLTexture {
            let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: width,
                                                                height: height, mipmapped: false)
            desc.storageMode = .shared
            desc.usage = [.shaderRead, .shaderWrite]
            let texture = try XCTUnwrap(r.device.makeTexture(descriptor: desc))
            values.withUnsafeBytes {
                texture.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0,
                                withBytes: $0.baseAddress!, bytesPerRow: width * 8)
            }
            return texture
        }
        let cb = try XCTUnwrap(r.queue.makeCommandBuffer())
        let ctx = EffectContext(gpu: r.fx, cb: cb, input: try texture(pixels), effect: effect, time: time,
                                unit: unit, pool: r.makePool(), reference: try reference.map(texture),
                                layerPixels: size, layerPixelOrigin: origin)
        let out = run(ctx)
        let bytes = try XCTUnwrap(r.device.makeBuffer(length: pixels.count * 2, options: .storageModeShared))
        let copy = try XCTUnwrap(cb.makeBlitCommandEncoder())
        copy.copy(from: out, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
                  sourceSize: MTLSize(width: width, height: height, depth: 1), to: bytes, destinationOffset: 0,
                  destinationBytesPerRow: width * 8, destinationBytesPerImage: width * height * 8)
        copy.endEncoding()
        cb.commit()
        cb.waitUntilCompleted()
        XCTAssertEqual(cb.status, .completed, cb.error?.localizedDescription ?? definition.name)
        XCTAssertNil(r.fx.failure(for: cb))
        let result = Array(UnsafeBufferPointer(start: bytes.contents().assumingMemoryBound(to: Float16.self),
                                               count: pixels.count))
        // These fixtures are all SDR. A straight RGB value written into a
        // partially covered texel creates a visible halo on recomposition.
        XCTAssertTrue(stride(from: 0, to: result.count, by: 4).allSatisfy { i in
            let alpha = Float(result[i + 3])
            return alpha.isFinite && alpha >= 0 && alpha <= 1 &&
                (0..<3).allSatisfy { Float(result[i + $0]) >= 0 && Float(result[i + $0]) <= alpha + 0.001 }
        }, definition.name)
        return result
    }

    private func check(_ actual: SIMD4<Float>, _ expected: SIMD4<Float>,
                       file: StaticString = #filePath, line: UInt = #line) {
        for c in 0..<4 {
            XCTAssertEqual(actual[c], expected[c], accuracy: 0.001, file: file, line: line)
        }
    }

    func testCatalogAndLinkedStudies() throws {
        XCTAssertEqual(EffectRegistry.mapBenchReferenceIDs.count, 4)
        XCTAssertTrue(EffectRegistry.mapBenchReferenceIDs.isSubset(of: EffectRegistry.layerRefIDs))
        let library = try XCTUnwrap(renderer().device.makeDefaultLibrary())
        for kernel in EffectRegistry.mapBenchKernels {
            XCTAssertTrue(EffectGPU.kernels.contains(kernel), kernel)
            XCTAssertNotNil(library.makeFunction(name: kernel), kernel)
        }
        for def in EffectRegistry.mapBench {
            XCTAssertEqual(EffectRegistry.definition(def.id)?.name, def.name)
            XCTAssertEqual(Set(def.params.map(\.id)).count, def.params.count)
            let input = def.makeInstance()
            let example = try XCTUnwrap(EffectRegistry.mapBenchPreview(input))
            let linked = try XCTUnwrap(example.layers.first?.effects.first?.text?["layer"])
            XCTAssertEqual(example.layers.last?.id.uuidString, linked)
            XCTAssertNil(input.text?["layer"])
        }
    }

    func testNeutralCasesAndAnimatedMix() throws {
        let image = plate { x, _ in SIMD4<Float>(Float(x) / 256, 0.25, 0.125, 0.5) }
        let guide = plate { x, _ in x < 64 ? SIMD4(0.125, 0.125, 0.125, 0.5) : SIMD4(0.5, 0.25, 0.5, 0.5) }
        let clear = plate { _, _ in .zero }
        for def in EffectRegistry.mapBench {
            var effect = def.makeInstance()
            var amount = Animated(0.0)
            amount.keyframes = [Keyframe(time: 0, value: 0, interpolation: .linear), Keyframe(time: 1, value: 100)]
            effect.params["amount"] = .number(amount)
            XCTAssertTrue(try apply(effect, image, time: 1) == image, def.name)
            XCTAssertTrue(try apply(effect, image, plate: guide) == image, def.name)
            XCTAssertTrue(try apply(effect, clear, plate: guide, time: 1) == clear, def.name)
            XCTAssertTrue(try apply(effect, image, plate: clear, time: 1) == image, def.name)
            let a = try apply(effect, image, plate: guide, time: 1)
            let halfway = try apply(effect, image, plate: guide, time: 0.5)
            XCTAssertTrue(a != image && halfway != a, def.name)
            XCTAssertTrue(image.indices.allSatisfy {
                abs(Float(halfway[$0]) - 0.5 * (Float(a[$0]) + Float(image[$0]))) < 0.001
            }, def.name)
        }
    }

    func testCoordinatesRespectEndpointsAndAsymmetricPadding() throws {
        var effect = EffectRegistry.coordinateRemap.makeInstance()
        let src = plate { x, y in SIMD4<Float>(Float(x) / 128, Float(y) / 128, 0, 1) }
        let corners = plate { x, _ in x < 64 ? SIMD4(0, 1, 0, 1) : SIMD4(1, 0, 0, 1) }
        let origin = SIMD2<Double>(9, 7), size = SIMD2<Double>(64, 32)
        let mapped = try apply(effect, src, plate: corners, origin: origin, size: size)
        check(read(mapped, 40, 22), read(src, 9, 7))
        check(read(mapped, 70, 22), read(src, 72, 38))
        effect.params["origin"] = .choice(1)
        effect.params["extent"] = .choice(1)
        let flipped = try apply(effect, src, plate: corners, origin: origin, size: size)
        check(read(flipped, 40, 22), read(src, 9, 38))
        check(read(flipped, 70, 22), read(src, 72, 7))
        effect.params["edge"] = .choice(1)
        let outside = plate { _, _ in SIMD4(1.5, 0, 0, 1) }
        let clipped = try apply(effect, src, plate: outside, origin: origin, size: size)
        check(read(clipped, 63, 12), .zero)
        effect.params["warp"] = .number(Animated(0))
        XCTAssertTrue(try apply(effect, src, plate: outside) == src)
    }

    func testCoordinateFilteringResolvesMinificationWithoutCrossingCuts() throws {
        var effect = EffectRegistry.coordinateRemap.makeInstance()
        let bars = plate { x, _ in SIMD4<Float>(Float(x % 2), x < 64 ? 0 : 1, 0, 1) }
        func map(_ f: (Int) -> Int) -> [Float16] {
            plate { x, _ in SIMD4<Float>((Float(f(x)) + 0.5) / 128, 0.5, 0, 1) }
        }
        XCTAssertTrue(try apply(effect, bars, plate: map { $0 }) == bars)
        let exchange = try apply(effect, bars, plate: map { ($0 + 64) % 128 })
        for x in [0, 62, 63, 64, 65, 127] {
            check(read(exchange, x, 8), read(bars, (x + 64) % 128, 8))
        }
        let reduced = map { ($0 * 2) % 128 }
        let adaptive = try apply(effect, bars, plate: reduced)
        effect.params["filter"] = .choice(0)
        let linear = try apply(effect, bars, plate: reduced)
        for x in [12, 22, 63, 84] {
            XCTAssertEqual(read(adaptive, x, 8).x, 0.5, accuracy: 0.002)
            XCTAssertEqual(read(linear, x, 8).x, 0, accuracy: 0.002)
        }
    }

    func testSpliceSeparatesStraightColorAndMatteData() throws {
        var effect = EffectRegistry.channelSplice.makeInstance()
        effect.params["red"] = .choice(2)
        effect.params["green"] = .choice(8)
        effect.params["blue"] = .choice(5)
        let source = plate { _, _ in SIMD4(0.5, 0.25, 0.125, 0.5) }
        let donor = plate { x, _ in x < 64 ? SIMD4(0, 0.125, 0, 0.25) : .zero }
        let weighted = try apply(effect, source, plate: donor)
        check(read(weighted, 21, 16), SIMD4(0.4375, 0.21875, 0.125, 0.5))
        check(read(weighted, 97, 16), read(source, 97, 16))
        effect.params["coverage"] = .choice(1)
        let raw = try apply(effect, source, plate: donor)
        check(read(raw, 21, 16), SIMD4(0.25, 0.125, 0.125, 0.5))
        check(read(raw, 97, 16), SIMD4(0, 0.125, 0, 0.5))
    }

    func testGraftIgnoresSilhouetteAndCanReplaceExistingDetail() throws {
        var effect = EffectRegistry.frequencyGraft.makeInstance()
        let source = plate { _, _ in SIMD4(0.25, 0.25, 0.25, 0.5) }
        let cutout = plate { x, _ in
            let alpha: Float = x < 32 ? 0 : x < 66 ? 0.5 : 1
            return SIMD4<Float>(1, 0.5, 0, 1) * alpha
        }
        let flat = try apply(effect, source, plate: cutout)
        for x in [30, 32, 33, 65, 66, 67, 127] { check(read(flat, x, 40), read(source, x, 40)) }
        let detail = plate { x, _ in SIMD4<Float>(0.5, x % 2 == 0 ? 0.375 : 0.625, 0.5, 1) }
        let raised = try apply(effect, source, plate: detail)
        let light = read(raised, 71, 20)
        XCTAssertGreaterThan(light.x, 0.29)
        XCTAssertEqual(light.x, light.y, accuracy: 0.001)
        XCTAssertEqual(light.w, 0.5)
        effect.params["band"] = .choice(1)
        effect.params["replace"] = .number(Animated(100))
        let selfTransfer = try apply(effect, detail, plate: detail)
        XCTAssertTrue(selfTransfer == detail)
        effect.params["gain"] = .number(Animated(0))
        let smooth = try apply(effect, detail, plate: cutout)
        XCTAssertEqual(read(smooth, 100, 40).y, 0.5, accuracy: 0.002)
        check(read(smooth, 7, 40), read(detail, 7, 40))
    }

    func testRangesIntersectSplitHandlesAndKeepHardEndpoints() throws {
        var effect = EffectRegistry.blendRanges.makeInstance()
        effect.params["source"] = .choice(1)
        effect.params["under"] = .choice(3)
        effect.params["sOut"] = .number(Animated(25))
        effect.params["sHigh"] = .number(Animated(75))
        effect.params["uLow"] = .number(Animated(75))
        effect.params["uIn"] = .number(Animated(25))
        let src = plate { _, _ in SIMD4(0.25, 0.5, 0.125, 0.5) }
        let guide = plate { x, _ in x < 64 ? SIMD4(0, 0, 0.5, 1) : SIMD4(0, 0, 0.25, 0.5) }
        let kept = try apply(effect, src, plate: guide)
        check(read(kept, 21, 8), read(src, 21, 8) * 0.25)
        check(read(kept, 80, 8), read(src, 80, 8) * 0.625)
        effect.params["mode"] = .choice(1)
        let held = try apply(effect, src, plate: guide)
        check(read(held, 21, 8), read(src, 21, 8) * 0.75)
        effect.params["mode"] = .choice(2)
        let inspect = try apply(effect, src, plate: guide)
        check(read(inspect, 21, 8), SIMD4(0.125, 0.125, 0.125, 0.5))
        for key in ["sOut", "sHigh", "uLow", "uIn"] { effect.params[key] = .number(Animated(50)) }
        let equal = try apply(effect, src, plate: guide)
        check(read(equal, 21, 8), SIMD4(0.5, 0.5, 0.5, 0.5))
    }

    func testNestedStudiesSurviveScaledPreviewAndStillRender() throws {
        let r = try renderer()
        let size = Vec2(360, 360)
        for def in EffectRegistry.mapBench {
            var p = try XCTUnwrap(EffectRegistry.mapBenchPreview(def.makeInstance()))
            // Keep the study's real nested art and guide structure, replacing
            // only the user-selectable photo with a known horizontal ramp.
            let index = def.id == EffectRegistry.blendRanges.id ? 1 : 0
            var plate = p.precomps[index]
            var l = plate.makeLayer(name: "Ramp", content: .solid, size: size)
            var ramp = EffectRegistry.gradientRamp.makeInstance()
            ramp.params["start"] = .point(Animated(Vec2(0, 0.5)))
            ramp.params["end"] = .point(Animated(Vec2(1, 0.5)))
            l.effects = [ramp]
            plate.layers = [l]
            p.precomps[index] = plate
            var off = p
            off.layers[0].effects.removeAll()
            let url: (String) -> URL = { URL(fileURLWithPath: $0) }
            let before = try XCTUnwrap(r.renderPixels(project: off, time: 0, renderScale: 1.0 / 3, mediaURL: url))
            let after = try XCTUnwrap(r.renderPixels(project: p, time: 0, renderScale: 1.0 / 3, mediaURL: url))
            XCTAssertTrue(before.rgba != after.rgba, def.name)
            let still = try XCTUnwrap(r.renderImage(project: p, time: 0, maxDimension: 360, mediaURL: url))
            XCTAssertEqual(still.cgImage?.width, 360)
            XCTAssertNotNil(still.pngData(), def.name)
        }
    }

    func testHiddenGuideOnLayerAndAdjustmentAfterSaveAndReverseScrub() throws {
        let r = try renderer()
        for def in EffectRegistry.mapBench {
            for adjustment in [false, true] {
                var p = Project.new(name: "Layers", width: width, height: height, fps: 30, duration: 2,
                                    background: RGBA(0, 0, 0, 0))
                let size = Vec2(Double(width), Double(height))
                var shot = p.makeLayer(name: "Shot", content: .solid, size: size)
                shot.effects = [EffectRegistry.gradientRamp.makeInstance()]
                var guide = p.makeLayer(name: "Guide", content: .solid, size: size)
                guide.isVisible = false
                var ramp = EffectRegistry.gradientRamp.makeInstance()
                ramp.params["start"] = .point(Animated(Vec2(0.49, 0.5)))
                ramp.params["end"] = .point(Animated(Vec2(0.51, 0.5)))
                guide.effects = [ramp]
                var e = def.makeInstance()
                e.text = ["layer": guide.id.uuidString]
                var amount = Animated(0.0)
                amount.keyframes = [Keyframe(time: 0, value: 0), Keyframe(time: 1, value: 100)]
                e.params["amount"] = .number(amount)
                if adjustment {
                    var carrier = p.makeLayer(name: "Adjustment", content: .adjustment, size: size)
                    carrier.effects = [e]
                    p.layers = [carrier, shot, guide]
                } else {
                    shot.effects.append(e)
                    p.layers = [shot, guide]
                }
                var saved = try JSONDecoder().decode(Project.self, from: JSONEncoder().encode(p))
                func frame(_ project: Project, _ t: Double) throws -> [UInt8] {
                    try XCTUnwrap(r.renderPixels(project: project, time: t, preserveAlpha: true,
                                                 mediaURL: { URL(fileURLWithPath: $0) })).rgba
                }
                let after = try frame(saved, 1)
                let before = try frame(saved, 0)
                XCTAssertTrue(after != before, def.name)
                XCTAssertTrue(try frame(saved, 1) == after, def.name)
                saved.layers.removeLast()
                XCTAssertTrue(try frame(saved, 1) == before, def.name)
            }
        }
    }
}
