import Metal
import UIKit
import XCTest
@testable import AWIeffect

final class SurfaceBenchTests: XCTestCase {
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

    private func graphic() -> [Float16] {
        plate { x, y in
            if x < 8 || y < 6 || x > 120 || y > 73 { return .zero }
            let a: Float = y < 25 ? 0.375 : 1
            let v: Float = x < 64 ? 0.25 : 0.875
            return SIMD4<Float>(v, v, v, 1) * a
        }
    }

    func testCatalogAndMotionStudiesAcrossScales() throws {
        let r = try renderer()
        let lib = try XCTUnwrap(r.device.makeDefaultLibrary())
        XCTAssertEqual(Set(EffectRegistry.surfaceBench.map(\.id)).count, 5)
        for kernel in EffectRegistry.surfaceBenchKernels {
            XCTAssertTrue(EffectGPU.kernels.contains(kernel), kernel)
            XCTAssertNotNil(lib.makeFunction(name: kernel), kernel)
        }
        for def in EffectRegistry.surfaceBench {
            XCTAssertEqual(EffectRegistry.definition(def.id)?.name, def.name)
            XCTAssertEqual(Set(def.params.map(\.id)).count, def.params.count)
            var p = try XCTUnwrap(EffectRegistry.surfaceBenchPreview(def.makeInstance()))
            if case .image = p.layers[0].content {
                // The owner's preview photograph can be uniform or unavailable.
                // Use a controlled tiled plate at the same size for the sweep.
                var art = Project.new(name: "Study", width: 720, height: 720, fps: 30, duration: 2)
                for i in 0..<6 {
                    var stripe = art.makeLayer(name: "Block", content: .solid, size: Vec2(120, 720))
                    stripe.transform.position = Animated(Vec2(60 + Double(i) * 120, 360))
                    stripe.fill = Animated(i % 2 == 0 ? RGBA(0.15, 0.23, 0.35) : RGBA(0.91, 0.82, 0.54))
                    art.layers.append(stripe)
                }
                p.precomps = [art]
                p.layers[0].content = .precomp(id: art.id)
            }
            EffectThumbnails.animateReveal(&p, definition: def)
            let saved = try JSONDecoder().decode(Project.self, from: JSONEncoder().encode(p))
            func frame(_ index: Int) throws -> [UInt8] {
                let time = 0.1 + Double(index) / 12
                return try XCTUnwrap(r.renderPixels(project: saved, time: time, renderScale: 1.0 / 3,
                                                     mediaURL: { URL(fileURLWithPath: $0) })).rgba
            }
            let peak = try frame(7), start = try frame(0)
            XCTAssertTrue(peak != start, def.name)
            XCTAssertTrue(try frame(3) != peak, def.name)
            XCTAssertTrue(try frame(7) == peak, def.name)
            let still = try XCTUnwrap(r.renderImage(project: saved, time: 0.4, maxDimension: 360,
                                                      mediaURL: { URL(fileURLWithPath: $0) }))
            XCTAssertNotNil(still.pngData(), def.name)
        }
    }

    func testPremultipliedCoverageAndMixAnimation() throws {
        let src = graphic()
        for def in EffectRegistry.surfaceBench {
            var e = def.makeInstance()
            var mix = Animated(0.0)
            mix.keyframes = [Keyframe(time: 0, value: 0, interpolation: .linear), Keyframe(time: 1, value: 100)]
            e.params["mix"] = .number(mix)
            XCTAssertTrue(try apply(e, src) == src, def.name)
            let full = try apply(e, src, time: 1)
            let half = try apply(e, src, time: 0.5)
            XCTAssertTrue(full != src, def.name)
            XCTAssertTrue(stride(from: 3, to: src.count, by: 4).allSatisfy { full[$0] == src[$0] }, def.name)
            XCTAssertTrue(src.indices.allSatisfy {
                abs(Float(half[$0]) - 0.5 * (Float(src[$0]) + Float(full[$0]))) < 0.001
            }, def.name)
        }
    }

    func testThreadPhaseSurvivesAsymmetricPaddingAndSubpixelLimit() throws {
        var e = EffectRegistry.jacquardWeave.makeInstance()
        e.params["pitch"] = .number(Animated(8))
        e.params["axis"] = .number(Animated(0))
        let src = plate { _, _ in SIMD4<Float>(0.5, 0.625, 0.75, 1) }
        let size = SIMD2<Double>(80, 48)
        let first = try apply(e, src, origin: SIMD2(9, 8), size: size)
        let padded = try apply(e, src, origin: SIMD2(26, 15), size: size)
        for y in [10, 21, 37, 52] {
            for x in [11, 22, 40, 61, 79] { check(read(first, x, y), read(padded, x + 17, y + 7)) }
        }
        e.params["draft"] = .choice(0)
        XCTAssertTrue(try apply(e, src, origin: SIMD2(9, 8), size: size) != first)
        e.params["pitch"] = .number(Animated(1))
        let fine = try apply(e, src)
        let center = read(fine, 64, 40)
        for x in 0..<width { check(read(fine, x, 37), center) }
    }

    func testGuillocheSpindleAndIntegerLobeSeam() throws {
        var e = EffectRegistry.guilloche.makeInstance()
        e.params["twist"] = .number(Animated(0))
        e.params["azimuth"] = .number(Animated(0))
        e.params["swing"] = .number(Animated(0))
        let src = plate { _, _ in SIMD4<Float>(0.25, 0.375, 0.5, 0.5) }
        let size = SIMD2<Double>(63, 63), offset = SIMD2<Double>(20, 8)
        let flat = try apply(e, src, origin: offset, size: size)
        check(read(flat, 51, 39), read(src, 51, 39))
        for dy in 1...8 { check(read(flat, 20, 39 - dy), read(flat, 20, 39 + dy)) }
        e.params["swing"] = .number(Animated(60))
        e.params["lobes"] = .number(Animated(8.1))
        let first = try apply(e, src, origin: offset, size: size)
        e.params["lobes"] = .number(Animated(8.45))
        XCTAssertTrue(try apply(e, src, origin: offset, size: size) == first)
        XCTAssertTrue(first != flat)
        e.params["cut"] = .number(Animated(0))
        XCTAssertTrue(try apply(e, src) == src)
    }

    func testWaxLinearLightScatterAndCoverageNormalization() throws {
        var e = EffectRegistry.waxDiffusion.makeInstance()
        e.params["warmth"] = .number(Animated(100))
        e.params["detail"] = .number(Animated(0))
        e.params["radius"] = .number(Animated(6))
        let edge = plate { x, _ in x < 64 ? SIMD4(0, 0, 0, 1) : SIMD4(1, 1, 1, 1) }
        let warm = try apply(e, edge)
        let spill = read(warm, 60, 40)
        XCTAssertGreaterThan(spill.x, spill.y + 0.08)
        XCTAssertGreaterThan(spill.y, spill.z + 0.05)
        e.params["warmth"] = .number(Animated(0))
        let neutral = try apply(e, edge)
        let a = read(neutral, 63, 40), b = read(neutral, 64, 40)
        XCTAssertEqual(a.x, a.z, accuracy: 0.001)
        XCTAssertGreaterThan(a.y + b.y, 1.2)
        let cutout = plate { x, _ in
            let alpha: Float = x < 32 ? 0 : x < 60 ? 0.5 : 1
            return SIMD4<Float>(0.25, 0.5, 0.75, 1) * alpha
        }
        let wax = try apply(e, cutout)
        for x in [31, 32, 33, 58, 59, 60, 61, 127] { check(read(wax, x, 32), read(cutout, x, 32)) }
        e.params["detail"] = .number(Animated(100))
        XCTAssertTrue(try apply(e, edge) == edge)
        for (w, h) in [(1920, 1080), (4095, 2161), (7680, 4320), (8192, 8192)] {
            let n = EffectRegistry.surfaceDiffusionStride(w, h)
            XCTAssertLessThanOrEqual(((w + n - 1) / n) * ((h + n - 1) / n), 2_250_000)
        }
    }

    func testRakeProjectsOccludersOnlyAwayFromTheLight() throws {
        var e = EffectRegistry.rakingShadows.makeInstance()
        e.params["angle"] = .number(Animated(0))
        e.params["relief"] = .number(Animated(12))
        e.params["elevation"] = .number(Animated(45))
        e.params["size"] = .number(Animated(1))
        e.params["density"] = .number(Animated(80))
        let src = graphic()
        let right = try apply(e, src)
        XCTAssertEqual(read(right, 60, 42).x, 0.05, accuracy: 0.001)
        check(read(right, 52, 42), read(src, 52, 42))
        check(read(right, 66, 42), read(src, 66, 42))
        e.params["angle"] = .number(Animated(180))
        let left = try apply(e, src)
        check(read(left, 60, 42), read(src, 60, 42))
        e.params["height"] = .choice(1)
        let dark = try apply(e, src)
        XCTAssertLessThan(read(dark, 66, 42).x, 0.3)
        e.params["relief"] = .number(Animated(0))
        XCTAssertTrue(try apply(e, src) == src)
    }

    func testPigmentGlazeFiniteWhiteLayerAndComposedThickness() throws {
        var e = EffectRegistry.pigmentGlaze.makeInstance()
        e.params["thickness"] = .number(Animated(100))
        e.params["dark"] = .color(Animated(RGBA.white))
        e.params["light"] = .color(Animated(RGBA.white))
        let black = plate { _, _ in SIMD4<Float>(0, 0, 0, 0.5) }
        let white = try apply(e, black)
        // A lossless scattering layer of unit thickness over black reflects
        // half of the incident light. Encode linear 0.5, then premultiply.
        XCTAssertEqual(read(white, 63, 40).x, 0.735357 * 0.5, accuracy: 0.001)
        let dye = RGBA(0.28, 0.52, 0.73)
        e.params["dark"] = .color(Animated(dye))
        e.params["light"] = .color(Animated(dye))
        let src = graphic()
        let first = try apply(e, src)
        let twice = try apply(e, first)
        e.params["thickness"] = .number(Animated(200))
        let thick = try apply(e, src)
        for x in [22, 82] {
            for y in [17, 49] { check(read(twice, x, y), read(thick, x, y)) }
        }
        XCTAssertEqual(EffectRegistry.surfacePigmentRatio(1), 0)
        XCTAssertGreaterThan(EffectRegistry.surfacePigmentRatio(0), 100)
        e.params["thickness"] = .number(Animated(0))
        XCTAssertTrue(try apply(e, src) == src)
    }
}
