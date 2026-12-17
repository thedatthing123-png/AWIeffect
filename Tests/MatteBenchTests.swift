import Metal
import UIKit
import XCTest
@testable import AWIeffect

final class MatteBenchTests: XCTestCase {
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
                       time: Double = 0, unit: Double = 1) throws -> [Float16] {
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
                                unit: unit, pool: r.makePool(), reference: try reference.map(texture))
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
        XCTAssertFalse(ctx.pool.allocationFailed)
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

    func testLinkedSoftCoverageHasThreeDistinctOverlapModels() throws {
        let a = plate { _, _ in SIMD4(0.75, 0, 0, 0.75) }
        let b = plate { _, _ in SIMD4(0, 0.5, 0, 0.5) }
        var fx = EffectRegistry.coverageBoolean.makeInstance()
        for (model, overlap) in [Float(0.375), 0.5, 0.25].enumerated() {
            fx.params["overlap"] = .choice(model)
            let left: Float = 0.75 - overlap, right: Float = 0.5 - overlap
            let expected: [SIMD4<Float>] = [SIMD4(left, 0, 0, left), SIMD4(overlap, 0, 0, overlap),
                SIMD4(0.75, right, 0, 0.75 + right), SIMD4(left, right, 0, left + right)]
            for (i, pixel) in expected.enumerated() {
                fx.params["operation"] = .choice(i)
                check(read(try apply(fx, a, plate: b), 11, 22), pixel)
            }
        }
    }

    func testTrimapRecoversUnknownColorAndRejectsAmbiguousSamples() throws {
        // Blue and red are both opaque. The unknown band contains a 25% red foreground.
        let base = plate { x, _ in
            if x < 60 { return SIMD4(0, 0, 1, 1) }
            return x < 68 ? SIMD4(0.25, 0, 0.75, 1) : SIMD4(1, 0, 0, 1)
        }
        let guide = plate { x, _ in
            let a: Float = x < 60 ? 0 : (x < 68 ? 0.5 : 1)
            return SIMD4(a, a, a, 1)
        }
        var fx = EffectRegistry.trimapResolve.makeInstance()
        fx.params["restore"] = .number(Animated(100))
        let cut = try apply(fx, base, plate: guide)
        check(read(cut, 40, 40), .zero)
        check(read(cut, 64, 40), SIMD4(0.25, 0, 0, 0.25))
        check(read(cut, 80, 40), SIMD4(1, 0, 0, 1))
        let flat = plate { _, _ in SIMD4(0.75, 0.25, 0.5, 1) }
        let unresolved = try apply(fx, flat, plate: guide)
        check(read(unresolved, 64, 40), SIMD4(0.375, 0.125, 0.25, 0.5))
        fx.params["mode"] = .choice(2)
        check(read(try apply(fx, flat, plate: guide), 64, 40), SIMD4(0, 0, 0, 1))
    }

    func testRecoverScreenAndAddOnColoredAndClippedBackings() throws {
        let guide = plate { _, _ in SIMD4(0.5, 0.25, 1, 1) }
        let screen = plate { _, _ in SIMD4(0.625, 0.625, 1, 1) }
        var fx = EffectRegistry.screenPeel.makeInstance()
        check(read(try apply(fx, screen, plate: guide), 0, 0), SIMD4(0.25, 0.5, 0, 0.5))
        check(read(try apply(fx, guide, plate: guide), 0, 0), .zero)
        fx.params["blend"] = .choice(1)
        check(read(try apply(fx, screen, plate: guide), 0, 0), SIMD4(0.125, 0.375, 0, 0.375))
    }

    func testCoreAndFringeReconstructPremultipliedSourceIncludingTranslucency() throws {
        let base = plate { x, _ in
            let a: Float = x < 30 ? 0 : (x < 60 ? 0.75 : 1)
            return SIMD4(0.5, 0.25, 1, 1) * a
        }
        var fx = EffectRegistry.coverageSplit.makeInstance()
        fx.params["solid"] = .number(Animated(50))
        let fringe = try apply(fx, base)
        fx.params["mode"] = .choice(1)
        let core = try apply(fx, base)
        XCTAssertEqual(read(core, 40, 40).w, 0.5, accuracy: 0.001)
        XCTAssertEqual(read(fringe, 40, 40).w, 0.5, accuracy: 0.001)
        XCTAssertEqual(read(core, 31, 40).w, 0)
        XCTAssertEqual(read(fringe, 72, 40).w, 0)
        // Raising the cutoff past the translucent band sends all of it to Fringe.
        fx.params["solid"] = .number(Animated(80))
        let hardCore = try apply(fx, base)
        check(read(hardCore, 40, 40), .zero)
        check(read(hardCore, 72, 40), read(base, 72, 40))
        fx.params["mode"] = .choice(0)
        let softFringe = try apply(fx, base)
        check(read(softFringe, 40, 40), read(base, 40, 40))
        for y in stride(from: 0, to: height, by: 5) {
            for x in 0..<width {
                let a = read(fringe, x, y), b = read(core, x, y)
                check(a + b * (1 - a.w), read(base, x, y))
            }
        }
    }

    func testRegistrationMovesOnlyAlphaAndSuppliesNewColorAtProxyScale() throws {
        let plate = plate { x, _ in
            if x < 40 || x >= 80 { return SIMD4<Float>.zero }
            return x < 60 ? SIMD4(1, 0, 0, 1) : SIMD4(0, 0, 1, 1)
        }
        var fx = EffectRegistry.alphaRegister.makeInstance()
        fx.params["x"] = .number(Animated(3))
        let shifted = try apply(fx, plate, unit: 0.5)
        check(read(shifted, 40, 40), .zero)
        check(read(shifted, 41, 40), SIMD4(0.5, 0, 0, 0.5))
        check(read(shifted, 60, 40), SIMD4(0, 0, 1, 1))
        check(read(shifted, 81, 40), SIMD4(0, 0, 0.5, 0.5))
        fx.params["filter"] = .choice(1)
        let cubic = try apply(fx, plate, unit: 0.5)
        check(read(cubic, 41, 40), SIMD4(0.5, 0, 0, 0.5))
    }

    func testDistanceTracksSubpixelCrossingsAndDoesNotSeedConstantFields() throws {
        let matte = plate { x, _ in
            let a: Float = x < 64 ? 0 : 1
            return SIMD4(repeating: a)
        }
        var fx = EffectRegistry.matteDistance.makeInstance()
        fx.params["range"] = .number(Animated(16))
        fx.params["threshold"] = .number(Animated(25))
        let field = try apply(fx, matte, unit: 0.5)
        for x in 0..<width {
            let expected = min(1, max(0, 0.5 + (Float(x) - 63.25) / 16))
            check(read(field, x, 40), SIMD4(expected, expected, expected, 1))
        }
        let opaque = plate { _, _ in SIMD4(0, 0, 0, 1) }
        check(read(try apply(fx, opaque), 0, 0), SIMD4(repeating: 1))
        let empty = plate { _, _ in .zero }
        check(read(try apply(fx, empty), 127, 79), SIMD4(0, 0, 0, 1))
        fx.params["mode"] = .choice(2)
        let outside = try apply(fx, matte)
        check(read(outside, 75, 40), SIMD4(0, 0, 0, 1))
        check(read(outside, 12, 40), SIMD4(repeating: 1))
        fx.params["range"] = .number(Animated(96))
        let capped = try apply(fx, matte, unit: 4)
        let d: Float = 63.25 / 192
        check(read(capped, 0, 79), SIMD4(d, d, d, 1))
    }

    func testKernelsMissingGuidesAndZeroAmount() throws {
        XCTAssertTrue(EffectRegistry.matteBenchReferenceIDs.isSubset(of: EffectRegistry.layerRefIDs))
        let library = try XCTUnwrap(renderer().device.makeDefaultLibrary())
        for kernel in EffectRegistry.matteBenchKernels + ["fxSpatialContourJump"] {
            XCTAssertTrue(EffectGPU.kernels.contains(kernel), kernel)
            XCTAssertNotNil(library.makeFunction(name: kernel), kernel)
        }
        let input = plate { x, _ in x > 64 ? SIMD4(0.25, 0.5, 0, 0.5) : .zero }
        for def in EffectRegistry.matteBench {
            XCTAssertEqual(Set(def.params.map(\.id)).count, def.params.count)
            var fx = def.makeInstance()
            if EffectRegistry.matteBenchReferenceIDs.contains(def.id) {
                XCTAssertTrue(try apply(fx, input) == input, def.name)
            }
            fx.params["amount"] = .number(Animated(0))
            XCTAssertTrue(try apply(fx, input, plate: input) == input, def.name)
        }
    }

    func testEditableStudiesSurviveSaveScaledRenderAndScrub() throws {
        let r = try renderer()
        for def in EffectRegistry.matteBench {
            let candidate = def.makeInstance()
            var scene = try XCTUnwrap(EffectRegistry.matteBenchPreview(candidate))
            XCTAssertNil(candidate.text?["layer"])
            if EffectRegistry.matteBenchReferenceIDs.contains(def.id) {
                let ref = try XCTUnwrap(scene.layers.first(where: { !$0.isVisible }))
                XCTAssertEqual(scene.layers[0].effects[0].text?["layer"], ref.id.uuidString)
            }
            var amount = Animated(0.0)
            amount.keyframes = [Keyframe(time: 0, value: 0), Keyframe(time: 1, value: 100)]
            scene.layers[0].effects[0].params["amount"] = .number(amount)
            let copy = try JSONDecoder().decode(Project.self, from: JSONEncoder().encode(scene))
            func pixels(_ time: Double) throws -> [UInt8] {
                let shot = try XCTUnwrap(r.renderPixels(project: copy, time: time, renderScale: 0.5,
                                                        mediaURL: { URL(fileURLWithPath: $0) }))
                return shot.rgba
            }
            let on = try pixels(1), off = try pixels(0)
            XCTAssertTrue(on != off, def.name)
            XCTAssertTrue(try pixels(1) == on, def.name)
        }
    }
}
