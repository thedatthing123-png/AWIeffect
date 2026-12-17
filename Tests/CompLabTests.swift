import Metal
import UIKit
import XCTest
@testable import AWIeffect

enum CompLabFixtures {
    /// A single flat star cannot cross both exposure thresholds.
    static func exposureRamp(_ effect: EffectInstance?) -> Project {
        var ramp = Project.new(name: "Steps", width: 160, height: 112, fps: 30, duration: 2,
                               background: .black)
        for x in 0..<16 {
            let level = Double(x) / 15
            var step = ramp.makeLayer(name: "Step \(x)", content: .solid, size: Vec2(10, 112))
            step.fill = Animated(RGBA(level, level, level))
            step.transform.position = Animated(Vec2(Double(x * 10 + 5), 56))
            ramp.layers.append(step)
        }
        var p = Project.new(name: "Ramp", width: 160, height: 112, fps: 30, duration: 2, background: .black)
        p.precomps = [ramp]
        var shot = p.makeLayer(name: "Exposure", content: .precomp(id: ramp.id), size: Vec2(160, 112))
        if let effect { shot.effects = [effect] }
        p.layers = [shot]
        return p
    }
}

final class CompLabTests: XCTestCase {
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

    func testDefinitionsAndReferenceRequirements() throws {
        XCTAssertEqual(Set(EffectRegistry.compLab.map(\.id)).count, 5)
        XCTAssertTrue(EffectRegistry.compLabReferenceIDs.isSubset(of: EffectRegistry.layerRefIDs))
        XCTAssertFalse(EffectRegistry.layerRefIDs.contains(EffectRegistry.zebraMonitor.id))
        for def in EffectRegistry.compLab {
            XCTAssertEqual(EffectRegistry.definition(def.id)?.name, def.name)
            XCTAssertEqual(Set(def.params.map(\.id)).count, def.params.count)
        }
        XCTAssertEqual(Set(EffectRegistry.compLabKernels).count, 6)
        let library = try XCTUnwrap(renderer().device.makeDefaultLibrary())
        for name in EffectRegistry.compLabKernels {
            XCTAssertTrue(EffectGPU.kernels.contains(name), name)
            XCTAssertNotNil(library.makeFunction(name: name), name)
        }
    }

    func testHiddenReferencesAlignOnLayersAndAdjustmentsAndCanBeRemoved() throws {
        let r = try renderer()
        for def in EffectRegistry.compLab where EffectRegistry.compLabReferenceIDs.contains(def.id) {
            let keepInside = def.id == EffectRegistry.idCoverage.id || def.id == EffectRegistry.guidedCoverage.id
            let useBackings = def.id == EffectRegistry.dualBacking.id
            for adjustment in [false, true] {
                var p = Project.new(name: "Alignment", width: 160, height: 112, fps: 30, duration: 2,
                                    background: RGBA(0, 0, 0, 0))
                let red = RGBA(1, 0, 0)
                var shot = p.makeLayer(name: "Shot", content: .solid, size: Vec2(100, 64))
                shot.transform.position = Animated(Vec2(66, 65))
                shot.fill = Animated(useBackings ? RGBA.black : red)
                var guide = p.makeLayer(name: "Guide", content: .solid, size: Vec2(40, 48))
                guide.transform.position = Animated(Vec2(42, 65))
                guide.fill = Animated(useBackings ? RGBA.white : red)
                guide.isVisible = false
                var e = def.makeInstance()
                e.text = ["layer": guide.id.uuidString]
                if adjustment {
                    var layer = p.makeLayer(name: "Effect", content: .adjustment, size: Vec2(160, 112))
                    layer.effects = [e]
                    p.layers = [layer, shot, guide]
                } else {
                    shot.effects = [e]
                    p.layers = [shot, guide]
                }
                func render(_ project: Project) throws -> [UInt8] {
                    try XCTUnwrap(r.renderPixels(project: project, time: 0.25, preserveAlpha: true,
                                                 mediaURL: { URL(fileURLWithPath: $0) })).rgba
                }
                let frame = try render(p)
                let inside = (65 * 160 + 42) * 4 + 3, outside = (65 * 160 + 92) * 4 + 3
                XCTAssertGreaterThan(frame[keepInside ? inside : outside], 250, def.name)
                XCTAssertLessThan(frame[keepInside ? outside : inside], 3, def.name)
                p.layers.removeLast()
                let unlinked = try render(p)
                p.layers[0].effects = []
                XCTAssertTrue(try render(p) == unlinked, def.name)
            }
        }
    }

    func testAmountAnimationRoundTripMissingReferencesAndEmptyPixels() throws {
        let source = plate { _, _ in SIMD4(0.5, 0.25, 0.125, 0.5) }
        let ref = plate { _, _ in SIMD4(0.25, 0.25, 0.25, 0.5) }
        let clear = plate { _, _ in .zero }
        for def in EffectRegistry.compLab {
            var e = def.makeInstance()
            var amount = Animated(0.0)
            amount.keyframes = [Keyframe(time: 0, value: 0, interpolation: .linear), Keyframe(time: 1, value: 100)]
            e.params["amount"] = .number(amount)
            let saved = try JSONDecoder().decode(EffectInstance.self, from: JSONEncoder().encode(e))
            if EffectRegistry.compLabReferenceIDs.contains(def.id) {
                XCTAssertTrue(try apply(saved, source, time: 1) == source, def.name)
            }
            XCTAssertTrue(try apply(saved, source, plate: ref, time: 0) == source, def.name)
            XCTAssertTrue(try apply(saved, clear, plate: ref, time: 1) == clear, def.name)
            let half = try apply(saved, source, plate: ref, time: 0.5)
            let full = try apply(saved, source, plate: ref, time: 1)
            XCTAssertTrue(half != source && half != full, def.name)
            XCTAssertTrue(half.indices.allSatisfy {
                abs(Float(half[$0]) - (Float(full[$0]) + Float(source[$0])) * 0.5) < 0.001
            }, def.name)
        }
    }

    func testDualBackingReconstructsThirdCompositeAndDiagnosesMismatch() throws {
        var e = EffectRegistry.dualBacking.makeInstance()
        let source = plate { x, _ in
            let alpha: Float = x == 16 ? 0.5 : 1
            return SIMD4<Float>(0.25, 0.125, 0.0625, 1) * alpha
        }
        let ref = plate { x, _ in
            if x == 64 { return .zero }
            if x > 96 { return SIMD4(0.875, 0.625, 0.5625, 1) }
            return SIMD4(0.75, 0.625, 0.5625, 1)
        }
        let keyed = try apply(e, source, plate: ref)
        let fg = read(keyed, 32, 24)
        check(fg, SIMD4(0.25, 0.125, 0.0625, 0.5))
        check(fg + SIMD4<Float>(0, 0.5, 1, 1) * (1 - fg.w), SIMD4(0.25, 0.375, 0.5625, 1))
        check(read(keyed, 16, 24), fg * 0.5)
        check(read(keyed, 64, 24), read(source, 64, 24))
        e.params["mode"] = .choice(2)
        let error = try apply(e, source, plate: ref)
        check(read(error, 32, 24), SIMD4(0, 0, 0, 1))
        XCTAssertGreaterThan(read(error, 100, 24).x, 0.3)
        e.params["backB"] = .color(Animated(RGBA.black))
        XCTAssertTrue(try apply(e, source, plate: ref) == source)
    }

    func testArbitraryFourColorIDMixtureRecoversCoverageAndComplement() throws {
        var e = EffectRegistry.idCoverage.makeInstance()
        e.params["target"] = .color(Animated(RGBA(0.75, 0.25, 0.125)))
        e.params["otherA"] = .color(Animated(RGBA(0.125, 0.75, 0.25)))
        e.params["otherB"] = .color(Animated(RGBA(0.25, 0.125, 0.875)))
        e.params["background"] = .color(Animated(RGBA(0.125, 0.25, 0.125)))
        let beauty = SIMD4<Float>(0.375, 0.25, 0.125, 0.5)
        let src = plate { _, _ in beauty }
        // 25% target, 25% A, 12.5% B, 37.5% background. Pass alpha is 50%.
        let ids = plate { _, _ in SIMD4(0.1484375, 0.1796875, 0.125, 0.5) }
        let keep = read(try apply(e, src, plate: ids), 32, 24)
        check(keep, beauty * 0.125)
        e.params["mode"] = .choice(1)
        check(read(try apply(e, src, plate: ids), 32, 24) + keep, beauty)
        e.params["mode"] = .choice(2)
        check(read(try apply(e, src, plate: ids), 32, 24), SIMD4(0.0625, 0.0625, 0.0625, 0.5))
        e.params["otherA"] = e.params["target"]
        XCTAssertTrue(try apply(e, src, plate: ids) == src)
    }

    func testGuidedMatteReducesJaggedEdgeErrorAndSupportsNegativeSlopes() throws {
        var e = EffectRegistry.guidedCoverage.makeInstance()
        let step = plate { x, _ in x >= 64 ? SIMD4(1, 1, 1, 1) : SIMD4(0, 0, 0, 1) }
        let jagged = plate { x, y in
            let edge = y.isMultiple(of: 2) ? 63 : 65
            return x >= edge ? SIMD4(1, 1, 1, 1) : .zero
        }
        let result = try apply(e, step, plate: jagged)
        var error: Float = 0
        for y in 4..<76 {
            for x in 59..<69 {
                let delta = read(result, x, y).w - (x >= 64 ? 1 : 0)
                error += delta * delta
                XCTAssertLessThan(abs(delta), 0.25)
            }
        }
        XCTAssertLessThan((error / 720).squareRoot(), 0.13)
        let reverse = plate { x, _ in x < 64 ? SIMD4(1, 1, 1, 1) : SIMD4(0, 0, 0, 1) }
        e.params["channel"] = .choice(1)
        let sharp = try apply(e, step, plate: reverse)
        XCTAssertGreaterThan(read(sharp, 63, 40).w, 0.99)
        XCTAssertLessThan(read(sharp, 64, 40).w, 0.01)
        e.params["regularization"] = .number(Animated(50.0))
        XCTAssertGreaterThan(read(try apply(e, step, plate: reverse), 64, 40).w, 0.2)
    }

    func testUnmergeOverInvertsPremultipliedOpacityAndProtectsOcclusion() throws {
        var e = EffectRegistry.undoOver.makeInstance()
        e.params["overlayOpacity"] = .number(Animated(50.0))
        let composite = plate { _, _ in SIMD4(0.3125, 0.09375, 0.40625, 0.625) }
        let overlay = plate { _, _ in SIMD4(0.25, 0, 0.25, 0.5) }
        check(read(try apply(e, composite, plate: overlay), 16, 16), SIMD4(0.25, 0.125, 0.375, 0.5))
        e.params["overlayOpacity"] = .number(Animated(100.0))
        let blocked = plate { x, _ in x < 64 ? SIMD4(1, 1, 1, 1) : SIMD4(0.96875, 0.96875, 0.96875, 0.96875) }
        let white = plate { _, _ in SIMD4(1, 1, 1, 1) }
        let clear = plate { _, _ in .zero }
        XCTAssertTrue(try apply(e, white, plate: blocked) == clear)
        e.params["mode"] = .choice(1)
        XCTAssertTrue(try apply(e, white, plate: blocked) == white)
        e.params["mode"] = .choice(0)
        e.params["minimum"] = .number(Animated(0.0))
        let unlocked = try apply(e, white, plate: blocked)
        check(read(unlocked, 4, 4), .zero)
        check(read(unlocked, 100, 4), SIMD4(1, 1, 1, 1))
    }

    func testZebrasSeparatePeakFromLumaAndPreserveOpacityAndMidtones() throws {
        var e = EffectRegistry.zebraMonitor.makeInstance()
        e.params["pitch"] = .number(Animated(8.0))
        let src = plate { x, _ in
            if x < 32 { return SIMD4(0.5, 0.5, 0.5, 0.5) }
            if x < 64 { return SIMD4(0, 0, 0, 0.5) }
            if x < 96 { return SIMD4(0.25, 0.25, 0.25, 0.5) }
            return SIMD4(0.5, 0.0625, 0.0625, 0.5)
        }
        let peak = try apply(e, src)
        let orange = SIMD4<Float>(0.5, 0.125, 0, 0.5)
        check(read(peak, 2, 2), orange)
        check(read(peak, 38, 2), SIMD4(0, 0.425, 0.5, 0.5))
        check(read(peak, 34, 2), read(src, 34, 2))
        check(read(peak, 68, 0), read(src, 68, 0))
        check(read(peak, 100, 0), orange)
        e.params["signal"] = .choice(1)
        check(read(try apply(e, src), 100, 0), read(src, 100, 0))
    }
}
