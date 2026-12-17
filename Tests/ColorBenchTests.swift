import Metal
import XCTest
@testable import AWIeffect

final class ColorBenchTests: XCTestCase {
    private typealias Pixel = SIMD4<Float16>
    private let width = 192, height = 128

    private func image(_ value: (Int, Int) -> Pixel) -> [Pixel] {
        (0..<(width * height)).map { value($0 % width, $0 / width) }
    }

    private func controls(_ definition: EffectDefinition, _ values: [String: Double]) -> EffectInstance {
        var result = definition.makeInstance()
        for (key, value) in values { result.params[key] = .number(Animated(value)) }
        return result
    }

    private func render(_ effect: EffectInstance, _ input: [Pixel], time: Double = 0, unit: Double = 1) throws -> [Pixel] {
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("Metal unavailable") }
        let renderer = try XCTUnwrap(Renderer.shared)
        let definition = try XCTUnwrap(EffectRegistry.definition(effect.typeID))
        guard case .pixels(let encode) = definition.stage else { throw RenderError.pipeline(definition.name) }
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: width,
                                                            height: height, mipmapped: false)
        desc.storageMode = .shared
        desc.usage = [.shaderRead, .shaderWrite]
        let source = try XCTUnwrap(renderer.device.makeTexture(descriptor: desc))
        let stride = MemoryLayout<Pixel>.stride
        input.withUnsafeBytes {
            source.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0,
                           withBytes: $0.baseAddress!, bytesPerRow: width * stride)
        }
        let cb = try XCTUnwrap(renderer.queue.makeCommandBuffer())
        let ctx = EffectContext(gpu: renderer.fx, cb: cb, input: source, effect: effect, time: time,
                                unit: unit, pool: renderer.makePool())
        let texture = encode(ctx)
        let count = input.count * stride
        let data = try XCTUnwrap(renderer.device.makeBuffer(length: count, options: .storageModeShared))
        let copy = try XCTUnwrap(cb.makeBlitCommandEncoder())
        copy.copy(from: texture, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
                  sourceSize: MTLSize(width: width, height: height, depth: 1), to: data, destinationOffset: 0,
                  destinationBytesPerRow: width * stride, destinationBytesPerImage: count)
        copy.endEncoding()
        cb.commit()
        cb.waitUntilCompleted()
        XCTAssertEqual(cb.status, .completed, cb.error?.localizedDescription ?? definition.name)
        XCTAssertNil(renderer.fx.failure(for: cb))
        XCTAssertFalse(ctx.pool.allocationFailed)
        return Array(UnsafeBufferPointer(start: data.contents().assumingMemoryBound(to: Pixel.self), count: input.count))
    }

    private func linear(_ definition: EffectDefinition, _ values: [String: Double] = [:]) -> EffectInstance {
        var fx = controls(definition, values)
        fx.params["input"] = .choice(1)
        return fx
    }

    private func y(_ pixel: Pixel) -> Double {
        0.212639006 * Double(pixel.x) + 0.715168679 * Double(pixel.y) + 0.072192315 * Double(pixel.z)
    }

    func testPhotographicWhitePointPreservesHeadroomAndLinkedRatios() throws {
        let fx = linear(EffectRegistry.photographicTone, ["white": 3, "link": 100])
        let input = image { x, _ in
            switch x % 4 {
            case 0: return Pixel(3, 3, 3, 1)
            case 1: return Pixel(9, 9, 9, 1)
            case 2: return Pixel(2, 0.5, 0.125, 0.5)
            default: return Pixel(1, 1, 1, 1)
            }
        }
        let out = try render(fx, input)
        XCTAssertEqual(Double(out[0].x), 1, accuracy: 0.001)
        XCTAssertEqual(Double(out[1].x), 1.8, accuracy: 0.002)
        XCTAssertEqual(Double(out[2].x) / Double(out[2].y), 4, accuracy: 0.005)
        XCTAssertEqual(Double(out[2].y) / Double(out[2].z), 4, accuracy: 0.005)
        XCTAssertEqual(Double(out[3].x), 5.0 / 9, accuracy: 0.001)
        let encoded = try render(EffectRegistry.photographicTone.makeInstance(), input)
        let expected = 1.055 * pow(5.0 / 9, 1.0 / 2.4) - 0.055
        XCTAssertEqual(Double(encoded[3].x), expected, accuracy: 0.001)
        XCTAssertTrue(try render(linear(EffectRegistry.photographicTone, ["white": 1]), input) == input)
    }

    func testBradfordNeutralizesTheMeasuredSwatchWithoutChangingLuminance() throws {
        let source = image { _, _ in Pixel(0.94, 0.78, 0.60, 1) }
        var fx = EffectRegistry.bradfordBalance.makeInstance()
        let result = try render(fx, source)[0]
        XCTAssertEqual(Double(result.x), Double(result.y), accuracy: 0.002)
        XCTAssertEqual(Double(result.x), Double(result.z), accuracy: 0.002)
        func decode(_ value: Float16) -> Double { pow((Double(value) + 0.055) / 1.055, 2.4) }
        let original = 0.212639006 * decode(source[0].x) + 0.715168679 * decode(source[0].y)
                     + 0.072192315 * decode(source[0].z)
        XCTAssertEqual(decode(result.x), original, accuracy: 0.002)
        fx.params["source"] = .color(Animated(RGBA.black))
        XCTAssertTrue(try render(fx, source) == source)
        fx.params["source"] = fx.params["target"]
        XCTAssertTrue(try render(fx, source) == source)
    }

    func testOklabHarmoniesPreserveLightnessAndRepeatAtPaletteSpacing() throws {
        let source = image { x, _ in
            if x == 0 { return Pixel(1.75, 1.75, 1.75, 1) }
            return x % 2 == 0 ? Pixel(0.6, 0.2, 0.35, 1) : Pixel(1, 0, 0, 1)
        }
        func lightness(_ p: Pixel) -> Double {
            let x = Double(p.x), y = Double(p.y), z = Double(p.z)
            let l = cbrt(0.41222147 * x + 0.53633254 * y + 0.05144599 * z)
            let m = cbrt(0.21190350 * x + 0.68069955 * y + 0.10739696 * z)
            let s = cbrt(0.08830246 * x + 0.28171884 * y + 0.62997870 * z)
            return 0.21045426 * l + 0.79361779 * m - 0.00407205 * s
        }
        let out = try render(linear(EffectRegistry.hueHarmony, ["axis": 0, "chroma": 130]), source)
        let again = try render(linear(EffectRegistry.hueHarmony, ["axis": 120, "chroma": 130]), source)
        XCTAssertEqual(out[0], source[0])
        XCTAssertNotEqual(out[2], source[2])
        for index in [1, 2] {
            XCTAssertEqual(lightness(out[index]), lightness(source[index]), accuracy: 0.001)
            for c in 0..<3 {
                XCTAssertTrue((0...1).contains(Double(out[index][c])))
                XCTAssertEqual(Double(out[index][c]), Double(again[index][c]), accuracy: 0.002)
            }
        }
    }

    func testGamutShoulderRepairsSignedChannelsAndRespectsUncompressedRange() throws {
        let source = image { x, _ in
            if x % 3 == 0 { return Pixel(4, -0.125, 0.25, 1) }
            if x % 3 == 1 { return Pixel(0.5, 0.45, 0.4, 1) }
            return Pixel(4, 4, 4, 1)
        }
        let result = try render(linear(EffectRegistry.gamutShoulder), source)
        XCTAssertEqual(source[1], result[1])
        XCTAssertEqual(source[2], result[2])
        XCTAssertGreaterThan(result[0].x, 1)
        XCTAssertGreaterThan(result[0].y, 0)
        XCTAssertGreaterThan(result[0].z, result[0].y)
        XCTAssertEqual(y(result[0]), y(source[0]), accuracy: 0.001)
        XCTAssertLessThan(1 - Double(result[0].y) / Double(result[0].x), 0.98)
    }

    func testFilmBaseIsBlackAndKnownDensitiesRoundTrip() throws {
        var printFX = linear(EffectRegistry.negativePrint, ["density": 2, "fog": 0, "gamma": 1])
        printFX.params["base"] = .color(Animated(RGBA.white))
        let scan = image { _, _ in Pixel(1, 0.1, 0.01, 1) }
        let printPixel = try render(printFX, scan)[0]
        XCTAssertEqual(Double(printPixel.x), 0, accuracy: 0.001)
        XCTAssertEqual(Double(printPixel.y), 0.5, accuracy: 0.001)
        XCTAssertEqual(Double(printPixel.z), 1, accuracy: 0.001)
        let source = image { x, _ in
            let v = Float16(Double(x) / Double(width - 1))
            return Pixel(v, 1 - v, 0.3, 1)
        }
        let positive = EffectRegistry.negativePrint.makeInstance()
        var inverse = positive
        inverse.params["direction"] = .choice(1)
        let generated = try render(inverse, source)
        XCTAssertGreaterThan(generated[0].x, generated[0].z)
        let result = try render(positive, generated)
        for x in 0..<width {
            for c in 0..<3 {
                XCTAssertEqual(Double(source[x][c]), Double(result[x][c]), accuracy: 0.004)
            }
        }
    }

    func testZoneHalfWidthAndInspectionAreMeasuredInStops() throws {
        let levels: [Float16] = [0, 0.045, 0.09, 0.18, 0.36, 0.72, 4]
        let source = image { x, _ in
            let level = levels[x % levels.count]
            return Pixel(level, level, level, 1)
        }
        var fx = linear(EffectRegistry.exposureZone, ["width": 2])
        let grade = try render(fx, source)
        fx.params["mode"] = .choice(1)
        let mask = try render(fx, source)
        let expected = [0.0, 0, 0.5, 1, 0.5, 0, 0]
        for i in expected.indices {
            XCTAssertEqual(Double(mask[i].x), expected[i], accuracy: 0.002)
            XCTAssertEqual(Double(grade[i].x), Double(levels[i]) * exp2(expected[i]), accuracy: 0.002)
        }
    }

    func testChromaRepairKeepsFineLumaAndRejectsForeignEdges() throws {
        let fx = linear(EffectRegistry.chromaRepair, ["radius": 2, "tolerance": 5])
        let noise = image { x, y in
            (x + y) % 2 == 0 ? Pixel(0.75, 0.25, 0.25, 1) : Pixel(0.25, 0.3987, 0.25, 1)
        }
        let repaired = try render(fx, noise)
        let index = 24 * width + 20
        XCTAssertLessThan(abs(Double(repaired[index].x - repaired[index + 1].x)), 0.08)
        for i in index...(index + 1) {
            XCTAssertEqual(y(repaired[i]), y(noise[i]), accuracy: 0.0005)
        }
        let edge = image { x, _ in
            if x < 80 { return Pixel(0.15, 0.02, 0.02, 1) }
            if x < 120 { return Pixel(0.25, 0.5, 0.5, 0.5) }
            return .zero
        }
        let protected = try render(fx, edge)
        for x in [79, 80, 119, 120] { XCTAssertEqual(protected[24 * width + x], edge[24 * width + x]) }
        let loose = try render(linear(EffectRegistry.chromaRepair, ["radius": 2, "tolerance": 100]), edge)
        XCTAssertNotEqual(loose[24 * width + 79], protected[24 * width + 79])
        XCTAssertEqual(y(loose[24 * width + 79]), y(edge[24 * width + 79]), accuracy: 0.0005)
    }

    func testAmountRoundTripReverseSeekAndAlphaForEveryGrade() throws {
        let source = image { x, y in
            let alpha: Float16 = [0, 0.25, 0.625, 1][(x + y / 4) % 4]
            return Pixel(alpha * Float16(x % 7) / 6, alpha * Float16(y % 9) / 8, alpha * 0.5, alpha)
        }
        for name in EffectRegistry.colorBenchKernels { XCTAssertTrue(EffectGPU.kernels.contains(name)) }
        for def in EffectRegistry.colorBench {
            var fx = def.makeInstance()
            var amount = Animated(0.0)
            amount.keyframes = [Keyframe(time: 0, value: 0), Keyframe(time: 1, value: 100)]
            fx.params["amount"] = .number(amount)
            let saved = try JSONDecoder().decode(EffectInstance.self, from: JSONEncoder().encode(fx))
            XCTAssertTrue(try render(saved, source) == source, def.name)
            let mid = try render(saved, source, time: 0.5)
            let end = try render(saved, source, time: 1)
            XCTAssertTrue(mid != end && end != source, def.name)
            XCTAssertTrue(try render(saved, source, time: 0.5) == mid, def.name)
            XCTAssertTrue(end.indices.allSatisfy { end[$0].w == source[$0].w }, def.name)
            XCTAssertTrue(end.indices.allSatisfy { source[$0].w != 0 || end[$0] == .zero }, def.name)
            for c in 0..<3 {
                XCTAssertTrue(end.indices.allSatisfy { i in
                    let expected = (Float(end[i][c]) + Float(source[i][c])) / 2
                    return abs(Float(mid[i][c]) - expected) < 0.002
                }, def.name)
            }
        }
    }

    func testSpecialPreviewsKeepCandidateAndPlateSeparate() throws {
        for def in [EffectRegistry.negativePrint, EffectRegistry.chromaRepair] {
            let fx = def.makeInstance()
            let demo = try XCTUnwrap(EffectRegistry.colorBenchPreview(fx))
            XCTAssertEqual(demo.layers.first?.effects.first?.typeID, fx.typeID)
            let source = try XCTUnwrap(demo.layers.last?.effects.first)
            if def.id == EffectRegistry.negativePrint.id {
                XCTAssertEqual(source.choice("direction"), 1)
                XCTAssertEqual(fx.choice("direction"), 0)
            } else {
                XCTAssertEqual(source.typeID, EffectRegistry.grain.id)
                XCTAssertTrue(source.bool("color"))
            }
        }
    }
}

// Narrow color and luminance steps exercise the denoiser at the catalog's
// small qualification size. The same chart is used for the bypass reference.
enum ColorBenchFixtures {
    static func chromaChart(_ effect: EffectInstance?) -> Project {
        var project = Project.new(name: "Chroma edges", width: 128, height: 128, fps: 30,
                                  duration: 2, background: .black)
        let colors = [RGBA(0.78, 0.12, 0.20), RGBA(0.12, 0.46, 0.60),
                      RGBA(0.35, 0.12, 0.70), RGBA(0.92, 0.74, 0.10)]
        if let effect {
            var grade = project.makeLayer(name: "Repair", content: .adjustment, size: Vec2(128, 128))
            grade.effects = [effect]
            project.layers = [grade]
        }
        for i in 0..<32 {
            var stripe = project.makeLayer(name: "Patch", content: .solid, size: Vec2(4, 128))
            stripe.fill = Animated(colors[i % colors.count])
            stripe.transform.position = Animated(Vec2(Double(i * 4 + 2), 64))
            project.layers.append(stripe)
        }
        return project
    }
}
