import Metal
import UIKit
import XCTest
@testable import AWIeffect

final class LightBenchTests: XCTestCase {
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

    func testCatalogAndMotionStudies() throws {
        let r = try renderer()
        let lib = try XCTUnwrap(r.device.makeDefaultLibrary())
        XCTAssertEqual(Set(EffectRegistry.lightBench.map(\.id)).count, 6)
        XCTAssertTrue(EffectRegistry.lightBenchReferenceIDs.isSubset(of: EffectRegistry.layerRefIDs))
        for name in EffectRegistry.lightBenchKernels {
            XCTAssertTrue(EffectGPU.kernels.contains(name), name)
            XCTAssertNotNil(lib.makeFunction(name: name), name)
        }
        for def in EffectRegistry.lightBench {
            XCTAssertEqual(EffectRegistry.definition(def.id)?.name, def.name)
            XCTAssertEqual(Set(def.params.map(\.id)).count, def.params.count)
            var p = try XCTUnwrap(EffectRegistry.lightBenchPreview(def.makeInstance()))
            // Replace just the user-supplied preview photo with a fixed ramp.
            // Leave the actual exposure, emitter, matte and haze layers intact.
            for index in p.precomps.indices {
                var art = p.precomps[index]
                for i in art.layers.indices {
                    if case .image = art.layers[i].content {
                        art.layers[i].content = .solid
                        art.layers[i].effects.insert(EffectRegistry.gradientRamp.makeInstance(), at: 0)
                    }
                }
                p.precomps[index] = art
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

    func testMissingGuidesEmptyInputAndZeroMix() throws {
        let image = plate { x, _ in x < 64 ? SIMD4(0.125, 0.25, 0.375, 0.5) : SIMD4(0.75, 0.5, 0.25, 1) }
        let clear = plate { _, _ in .zero }
        let ref = plate { _, _ in SIMD4(1, 0.125, 0.125, 1) }
        for def in EffectRegistry.lightBench {
            var e = def.makeInstance()
            if EffectRegistry.lightBenchReferenceIDs.contains(def.id) {
                XCTAssertTrue(try apply(e, image) == image, def.name)
                XCTAssertTrue(try apply(e, image, plate: clear) == image, def.name)
            }
            XCTAssertTrue(try apply(e, clear, plate: ref) == clear, def.name)
            e.params["mix"] = .number(Animated(0))
            XCTAssertTrue(try apply(e, image, plate: ref) == image, def.name)
        }
    }

    func testShadowContactLeanAndIsolatedOutput() throws {
        var e = EffectRegistry.shadowPlane.makeInstance()
        for (key, value) in [("ground", 50.0), ("lean", 0), ("length", 100), ("softness", 0),
                             ("fade", 0), ("density", 100)] {
            e.params[key] = .number(Animated(value))
        }
        e.params["ink"] = .color(Animated(RGBA.black))
        let src = plate { x, y in
            (45..<65).contains(x) && (10..<40).contains(y) ? SIMD4(0.5, 0.25, 0.125, 1) : .zero
        }
        let straight = try apply(e, src)
        check(read(straight, 55, 24), read(src, 55, 24))
        check(read(straight, 55, 52), SIMD4(0, 0, 0, 1))
        check(read(straight, 55, 75), .zero)
        // Moving contact down ten pixels moves the reflected silhouette by
        // twenty. A source pixel at y=24 stays untouched in both versions.
        e.params["ground"] = .number(Animated(62.5))
        let lowered = try apply(e, src)
        check(read(lowered, 55, 24), read(src, 55, 24))
        check(read(lowered, 55, 52), .zero)
        check(read(lowered, 55, 75), SIMD4(0, 0, 0, 1))
        e.params["ground"] = .number(Animated(50))
        e.params["lean"] = .number(Animated(50))
        e.params["mode"] = .choice(1)
        let lean = try apply(e, src)
        check(read(lean, 55, 24), .zero)
        check(read(lean, 48, 44), SIMD4(0, 0, 0, 1))
        check(read(lean, 48, 60), .zero)
        check(read(lean, 70, 60), SIMD4(0, 0, 0, 1))
        e.params["softness"] = .number(Animated(16))
        e.params["lean"] = .number(Animated(0))
        let soft = try apply(e, src)
        XCTAssertGreaterThan(read(soft, 42, 60).w, 0.20)
        XCTAssertLessThan(read(soft, 42, 44).w, 0.01)
    }

    func testSurroundRejectsColorsBehindOpaqueArtwork() throws {
        let src = plate { x, _ in x >= 64 ? SIMD4(0.125, 0.125, 0.125, 1) : .zero }
        let ref = plate { x, _ in x < 64 ? SIMD4(1, 0, 0, 1) : SIMD4(0, 1, 0, 1) }
        var e = EffectRegistry.surroundSpill.makeInstance()
        e.params["width"] = .number(Animated(4))
        let wrapped = try apply(e, src, plate: ref)
        let edge = read(wrapped, 64, 40)
        XCTAssertGreaterThan(edge.x, 0.65)
        XCTAssertEqual(edge.y, 0.125, accuracy: 0.001)
        check(read(wrapped, 63, 40), .zero)
        check(read(wrapped, 90, 40), read(src, 90, 40))
        e.params["width"] = .number(Animated(0))
        XCTAssertTrue(try apply(e, src, plate: ref) == src)
    }

    func testFusionUsesSymmetricOddsAndPreservesIdenticalDetail() throws {
        let dark = plate { _, _ in SIMD4(0.25, 0.25, 0.25, 1) }
        let bright = plate { _, _ in SIMD4(0.75, 0.75, 0.75, 1) }
        var e = EffectRegistry.bracketFusion.makeInstance()
        e.params["radius"] = .number(Animated(3))
        let balanced = try apply(e, dark, plate: bright)
        check(read(balanced, 64, 40), SIMD4(0.5, 0.5, 0.5, 1))
        e.params["bias"] = .number(Animated(2))
        let biased = try apply(e, dark, plate: bright)
        check(read(biased, 64, 40), SIMD4(0.65, 0.65, 0.65, 1))
        let bars = plate { x, _ in x % 2 == 0 ? SIMD4(0.5, 0.25, 0.125, 0.5) : SIMD4(0.25, 0.75, 0.125, 1) }
        XCTAssertTrue(try apply(e, bars, plate: bars) == bars)
        e.params["mode"] = .choice(1)
        check(read(try apply(e, dark, plate: bright), 64, 40), SIMD4(0.8, 0.8, 0.8, 1))
    }

    func testLightContrastPivotAndEdgeNormalization() throws {
        let src = plate { x, _ in x < 30 ? .zero : SIMD4(0.125, 0.125, 0.125, 0.5) }
        var e = EffectRegistry.illuminationSplit.makeInstance()
        e.params["contrast"] = .number(Animated(100))
        XCTAssertTrue(try apply(e, src) == src)
        e.params["contrast"] = .number(Animated(0))
        e.params["pivot"] = .number(Animated(18))
        e.params["radius"] = .number(Animated(4))
        let flat = try apply(e, src)
        for x in [30, 32, 50, 90] {
            // 18% linear gray encoded to sRGB, with 50% coverage.
            XCTAssertEqual(read(flat, x, 40).x, 0.23068, accuracy: 0.001)
            XCTAssertEqual(read(flat, x, 40).w, 0.5)
        }
        check(read(flat, 25, 40), .zero)
    }

    func testDarkChannelRecoversKnownTransmissionAndRejectsMatteHoles() throws {
        var e = EffectRegistry.darkChannel.makeInstance()
        e.params["air"] = .color(Animated(RGBA.white))
        e.params["strength"] = .number(Animated(100))
        e.params["smooth"] = .number(Animated(0))
        let src = plate { x, _ in x < 32 ? .zero : SIMD4(0.25, 0.3125, 0.375, 0.5) }
        let restored = try apply(e, src)
        check(read(restored, 32, 40), SIMD4(0, 0.125, 0.25, 0.5))
        check(read(restored, 31, 40), .zero)
        e.params["mode"] = .choice(1)
        check(read(try apply(e, src), 34, 40), SIMD4(0.25, 0.25, 0.25, 0.5))
        e.params["floor"] = .number(Animated(75))
        check(read(try apply(e, src), 34, 40), SIMD4(0.375, 0.375, 0.375, 0.5))
    }

    func testPanelSeparatesColorsAndFallsOffWithDistance() throws {
        let src = plate { _, _ in SIMD4(0.125, 0.25, 0.375, 0.5) }
        let plateRGB = plate { x, _ in x < 64 ? SIMD4(1, 0, 0, 1) : SIMD4(0, 0, 1, 1) }
        var e = EffectRegistry.radiancePanel.makeInstance()
        e.params["power"] = .number(Animated(100))
        e.params["mode"] = .choice(1)
        let near = try apply(e, src, plate: plateRGB)
        let left = read(near, 22, 40), right = read(near, 105, 40)
        XCTAssertGreaterThan(left.x, left.z + 0.15)
        XCTAssertEqual(left.x, right.z, accuracy: 0.001)
        XCTAssertEqual(left.z, right.x, accuracy: 0.001)
        XCTAssertEqual(left.w, 0.5)
        e.params["distance"] = .number(Animated(100))
        let far = try apply(e, src, plate: plateRGB)
        XCTAssertGreaterThan(left.x, read(far, 22, 40).x + 0.1)
    }

    func testHiddenLightPlatesOnFootageAndAdjustment() throws {
        let r = try renderer()
        for def in EffectRegistry.lightBench where EffectRegistry.lightBenchReferenceIDs.contains(def.id) {
            for adjustment in [false, true] {
                var p = Project.new(name: "Plate", width: width, height: height, fps: 30, duration: 2,
                                    background: RGBA(0, 0, 0, 0))
                let size = Vec2(Double(width), Double(height))
                var shot = p.makeLayer(name: "Artwork", content: .solid, size: Vec2(70, 50))
                shot.fill = Animated(RGBA(0.2, 0.3, 0.45))
                var guide = p.makeLayer(name: "Guide", content: .solid, size: size)
                guide.isVisible = false
                guide.fill = Animated(RGBA(0.8, 0.45, 0.28))
                var e = def.makeInstance()
                e.text = ["layer": guide.id.uuidString]
                if adjustment {
                    var carrier = p.makeLayer(name: "Adjustment", content: .adjustment, size: size)
                    carrier.effects = [e]
                    p.layers = [carrier, shot, guide]
                } else {
                    shot.effects = [e]
                    p.layers = [shot, guide]
                }
                func frame(_ project: Project) throws -> [UInt8] {
                    try XCTUnwrap(r.renderPixels(project: project, time: 0.3, preserveAlpha: true,
                                                 mediaURL: { URL(fileURLWithPath: $0) })).rgba
                }
                let linked = try frame(p)
                p.layers.removeLast()
                let missing = try frame(p)
                XCTAssertTrue(linked != missing, def.name)
                p.layers[0].effects.removeAll()
                XCTAssertTrue(try frame(p) == missing, def.name)
            }
        }
    }
}
