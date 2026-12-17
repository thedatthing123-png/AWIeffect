import Metal
import UIKit
import XCTest
@testable import AWIeffect

final class TypeBenchTests: XCTestCase {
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

    private func apply(_ effect: EffectInstance, _ pixels: [Float16],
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
                                unit: unit, pool: r.makePool(),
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

    // A closed O, an open C and an unrelated vertical bar. Straight source
    // colors are deliberately non-white so alpha-only math cannot hide halos.
    private func letters(_ opacity: Float = 1) -> [Float16] {
        plate { x, y in
            let o = (10..<56).contains(x) && (12..<68).contains(y)
                && !((20..<46).contains(x) && (22..<58).contains(y))
            let c = (66..<106).contains(x) && (16..<64).contains(y)
                && !((76..<96).contains(x) && (26..<54).contains(y))
                && !(x >= 96 && (37..<43).contains(y))
            let bar = (112..<118).contains(x) && (15..<65).contains(y)
            return (o || c || bar) ? SIMD4<Float>(0.25, 0.5, 1, 1) * opacity : .zero
        }
    }

    func testDefinitionsKernelsAndMotionStudies() throws {
        let r = try renderer()
        let lib = try XCTUnwrap(r.device.makeDefaultLibrary())
        XCTAssertEqual(Set(EffectRegistry.typeBench.map(\.id)).count, 5)
        for key in EffectRegistry.typeBenchKernels {
            XCTAssertTrue(EffectGPU.kernels.contains(key), key)
            XCTAssertNotNil(lib.makeFunction(name: key), key)
        }
        for def in EffectRegistry.typeBench {
            XCTAssertEqual(EffectRegistry.definition(def.id)?.name, def.name)
            XCTAssertEqual(Set(def.params.map(\.id)).count, def.params.count)
            var example = try XCTUnwrap(EffectRegistry.typeBenchPreview(def.makeInstance()))
            XCTAssertNotNil(example.layers.first?.text)
            EffectThumbnails.animateReveal(&example, definition: def)
            let p = try JSONDecoder().decode(Project.self, from: JSONEncoder().encode(example))
            func frame(_ t: Double) throws -> [UInt8] {
                try XCTUnwrap(r.renderPixels(project: p, time: t, renderScale: 1.0 / 3,
                                             mediaURL: { URL(fileURLWithPath: $0) })).rgba
            }
            let peak = try frame(0.1 + 7.0 / 12)
            let start = try frame(0.1)
            XCTAssertTrue(peak != start, def.name)
            XCTAssertTrue(try frame(0.1 + 7.0 / 12) == peak, def.name)
            let still = try XCTUnwrap(r.renderImage(project: p, time: 0.4, maxDimension: 360,
                                                      mediaURL: { URL(fileURLWithPath: $0) }))
            XCTAssertNotNil(still.pngData(), def.name)
        }
    }

    func testZeroAmountAndEmptyLayersAreNeutral() throws {
        let clear = plate { _, _ in .zero }
        let image = letters(0.75)
        for def in EffectRegistry.typeBench {
            var effect = def.makeInstance()
            XCTAssertTrue(try apply(effect, clear) == clear, def.name)
            XCTAssertTrue(try apply(effect, image) != image, def.name)
            effect.params["amount"] = .number(Animated(0))
            XCTAssertTrue(try apply(effect, image) == image, def.name)
        }
    }

    func testEnvelopeRespectsLayerOriginAndChangesBothAxes() throws {
        var effect = EffectRegistry.typeEnvelope.makeInstance()
        effect.params["bow"] = .number(Animated(8))
        effect.params["cap"] = .number(Animated(0))
        let dot = SIMD4<Float>(0.5, 0.125, 0.25, 0.5)
        let source = plate { x, y in x == 51 && y == 39 ? dot : .zero }
        let origin = SIMD2<Double>(20, 8), size = SIMD2<Double>(63, 63)
        let horizontal = try apply(effect, source, origin: origin, size: size)
        check(read(horizontal, 51, 31), dot)
        check(read(horizontal, 51, 39), .zero)
        effect.params["axis"] = .choice(1)
        let vertical = try apply(effect, source, origin: origin, size: size)
        check(read(vertical, 43, 39), dot)
        let half = try apply(effect, source, unit: 0.5, origin: origin, size: size)
        check(read(half, 47, 39), dot)
        effect.params["bow"] = .number(Animated(0))
        XCTAssertTrue(try apply(effect, source) == source)
    }

    func testNibDirectionalWeightColorAndErosion() throws {
        var effect = EffectRegistry.broadNib.makeInstance()
        effect.params["weight"] = .number(Animated(3))
        effect.params["thickness"] = .number(Animated(0))
        effect.params["angle"] = .number(Animated(0))
        let source = letters(0.75)
        let horizontal = try apply(effect, source)
        check(read(horizontal, 7, 28), read(source, 10, 28))
        check(read(horizontal, 6, 28), .zero)
        check(read(horizontal, 24, 10), .zero)
        effect.params["angle"] = .number(Animated(90))
        let vertical = try apply(effect, source)
        check(read(vertical, 7, 28), .zero)
        check(read(vertical, 24, 10), read(source, 24, 12))
        effect.params["angle"] = .number(Animated(0))
        effect.params["weight"] = .number(Animated(-3))
        let eroded = try apply(effect, source)
        check(read(eroded, 12, 30), .zero)
        check(read(eroded, 14, 30), read(source, 14, 30))
        check(read(eroded, 17, 30), .zero)
        XCTAssertEqual(EffectRegistry.broadNib.margin(effect, 0), 0)
    }

    func testInlineFollowsInnerAndOuterEdgesAndRetainsAlpha() throws {
        var effect = EffectRegistry.inlineLettering.makeInstance()
        effect.params["inset"] = .number(Animated(2))
        effect.params["width"] = .number(Animated(2))
        let source = letters(0.75)
        let cut = try apply(effect, source)
        for x in [12, 13, 16, 17] { check(read(cut, x, 40), .zero) }
        for x in [10, 11, 14, 15, 18, 19] { check(read(cut, x, 40), read(source, x, 40)) }
        effect.params["mode"] = .choice(1)
        effect.params["ink"] = .color(Animated(RGBA(1, 0, 0)))
        let inlay = try apply(effect, source)
        check(read(inlay, 12, 40), SIMD4(0.75, 0, 0, 0.75))
        check(read(inlay, 11, 40), read(source, 11, 40))
        effect.params["mode"] = .choice(2)
        let lines = try apply(effect, source)
        check(read(lines, 12, 40), read(source, 12, 40))
        check(read(lines, 11, 40), .zero)
        check(read(lines, 30, 40), .zero)
    }

    func testRuleGapMovesOnlyTheSecondCut() throws {
        var effect = EffectRegistry.inlineLettering.makeInstance()
        for key in ["inset", "width", "second", "gap"] { effect.params[key] = .number(Animated(1)) }
        let source = letters()
        let close = try apply(effect, source)
        effect.params["gap"] = .number(Animated(2))
        let wide = try apply(effect, source)
        for result in [close, wide] {
            check(read(result, 11, 40), .zero)
            check(read(result, 12, 40), read(source, 12, 40))
        }
        check(read(close, 13, 40), .zero)
        check(read(close, 14, 40), read(source, 14, 40))
        check(read(wide, 13, 40), read(source, 13, 40))
        check(read(wide, 14, 40), .zero)
    }

    func testCountersDistinguishEnclosedOpenAndAntialiasedAreas() throws {
        let source = letters()
        var effect = EffectRegistry.counterFill.makeInstance()
        effect.params["ink"] = .color(Animated(RGBA(1, 0, 0, 0.5)))
        let filled = try apply(effect, source)
        check(read(filled, 30, 36), SIMD4(0.5, 0, 0, 0.5))
        check(read(filled, 83, 32), .zero)
        check(read(filled, 63, 32), .zero)
        check(read(filled, 10, 38), read(source, 10, 38))
        effect.params["mode"] = .choice(1)
        let isolated = try apply(effect, letters(0.75))
        check(read(isolated, 30, 36), SIMD4(0.5, 0, 0, 0.5))
        check(read(isolated, 19, 38), SIMD4(0.125, 0, 0, 0.125))
        check(read(isolated, 10, 38), .zero)
        check(read(isolated, 85, 33), .zero)
        effect.params["threshold"] = .number(Animated(80))
        let open = try apply(effect, letters(0.75))
        XCTAssertTrue(open.allSatisfy { $0 == 0 })
    }

    func testStencilCutsOnlySelectedCounterWalls() throws {
        let source = letters(0.75)
        var effect = EffectRegistry.stencilBridges.makeInstance()
        effect.params["width"] = .number(Animated(4))
        let both = try apply(effect, source)
        for x in [10, 15, 19, 46, 55] {
            for y in [38, 39, 40, 41] { check(read(both, x, y), .zero) }
            for y in [37, 42] { check(read(both, x, y), read(source, x, y)) }
        }
        for x in [68, 112, 115] { check(read(both, x, 40), read(source, x, 40)) }
        var highThreshold = effect
        highThreshold.params["threshold"] = .number(Animated(80))
        XCTAssertEqual(try apply(highThreshold, source), source)
        effect.params["side"] = .choice(1)
        let left = try apply(effect, source)
        check(read(left, 15, 40), .zero)
        check(read(left, 50, 40), read(source, 50, 40))
        effect.params["axis"] = .choice(1)
        effect.params["side"] = .choice(2)
        effect.params["position"] = .number(Animated(25))
        let bottom = try apply(effect, source)
        check(read(bottom, 32, 64), .zero)
        check(read(bottom, 32, 17), read(source, 32, 17))
        check(read(bottom, 30, 64), .zero)
        check(read(bottom, 29, 64), read(source, 29, 64))
    }
}
