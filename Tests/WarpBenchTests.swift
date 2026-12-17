import Metal
import UIKit
import XCTest
@testable import AWIeffect

final class WarpBenchTests: XCTestCase {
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

    private func apply(_ effect: EffectInstance, _ pixels: [Float16], time: Double = 0, unit: Double = 1, origin: SIMD2<Double>? = nil,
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

    // Both axes are encoded in multiples of 1/256, exactly representable
    // in a half texture. Bilinear interpolation recovers the source location.
    private func coordinates() -> [Float16] {
        plate { x, y in SIMD4((Float(x) + 0.5) / 128, (Float(y) + 0.5) / 128, 0.25, 1) }
    }

    private func single(_ definition: EffectDefinition, _ values: [String: Double] = [:]) -> EffectInstance {
        var fx = definition.makeInstance()
        fx.params["quality"] = .choice(0)
        for (key, value) in values { fx.params[key] = .number(Animated(value)) }
        return fx
    }

    private func coordinate(_ image: [Float16], _ x: Int, _ y: Int, _ u: Double, _ v: Double,
                            file: StaticString = #filePath, line: UInt = #line) {
        check(read(image, x, y), SIMD4(Float(u / 128), Float(v / 128), 0.25, 1), file: file, line: line)
    }

    func testLatticeUsesBernsteinWeightsOnAnUnpaddedRectangle() throws {
        var fx = single(EffectRegistry.quadraticLattice)
        for (key, point) in [("top", Vec2(0.5, 0)), ("bottom", Vec2(0.5, 1)), ("left", Vec2(0, 0.5)),
                             ("right", Vec2(1, 0.5)), ("center", Vec2(0.75, 0.25))] {
            fx.params[key] = .point(Animated(point))
        }
        let result = try apply(fx, coordinates(), origin: SIMD2(12.5, 7.5), size: SIMD2(100, 60))
        coordinate(result, 62, 37, 62.5 - 6.25, 37.5 + 3.75)
        coordinate(result, 12, 7, 12.5, 7.5)
    }

    func testElasticGrabMovesTheAnchorExactlyAndLeavesTheExteriorIntact() throws {
        var fx = single(EffectRegistry.compactGrab, ["radius": 20, "travel": 40, "angle": 0])
        fx.params["center"] = .point(Animated(Vec2(40.5 / 128, 34.5 / 80)))
        let input = coordinates()
        let full = try apply(fx, input)
        coordinate(full, 48, 34, 40.5, 34.5)
        let proxy = try apply(fx, input, unit: 0.5)
        coordinate(proxy, 44, 34, 40.5, 34.5)
        for x in [0, 19, 61, 98] { XCTAssertEqual(read(input, x, 34), read(full, x, 34)) }
        fx.params["travel"] = .number(Animated(-45))
        coordinate(try apply(fx, input), 31, 34, 40.5, 34.5)
    }

    func testDiscCutsTheCornersAndReverseUsesTheEllipticalGrid() throws {
        var fx = single(EffectRegistry.squareDisc)
        let circle = try apply(fx, coordinates())
        check(read(circle, 2, 40), .zero)
        check(read(circle, 32, 8), .zero)
        fx.params["direction"] = .choice(1)
        let back = try apply(fx, coordinates())
        let x = (96.5 - 64) / 64, y = (60.5 - 40) / 40
        let u = 64 + 40 * x * sqrt(1 - y * y / 2)
        let v = 40 + 40 * y * sqrt(1 - x * x / 2)
        coordinate(back, 96, 60, u, v)
        coordinate(try apply(fx, circle), 96, 60, 96.5, 60.5)
    }

    func testNineSliceProtectsCornerTexelsAndAccountsForGrowth() throws {
        var fx = single(EffectRegistry.nineSlice, ["width": 140])
        fx.params["quality"] = .choice(2)
        let size = SIMD2<Double>(80, 60), origin = SIMD2<Double>(24, 10)
        let margin = try XCTUnwrap(EffectRegistry.nineSlice.expandedMargin)
        XCTAssertEqual(margin(fx, 0, Vec2(80, 60)), 16, accuracy: 1e-6)
        let input = coordinates()
        let output = try apply(fx, input, origin: origin, size: size)
        coordinate(output, 11, 40, 27.5, 40.5)
        coordinate(output, 118, 40, 102.5, 40.5)
        check(read(output, 120, 40), .zero)
        let dots = plate { x, y in (x + y).isMultiple(of: 2) ? SIMD4<Float>(repeating: 1) : .zero }
        let sharp = try apply(fx, dots, origin: origin, size: size)
        for x in 9...21 { XCTAssertEqual(read(sharp, x, 15), read(dots, x + 16, 15)) }
    }

    func testLensDecenterMatchesTangentialEquationAndInvertsInteriorRays() throws {
        var fx = single(EffectRegistry.lensDecenter)
        let forward = try apply(fx, coordinates())
        let x = (104.5 - 64) / 128, y = (16.5 - 40) / 80
        let p1 = -0.025, p2 = 0.06
        let dx = 2 * p1 * x * y + p2 * (3 * x * x + y * y)
        let dy = 2 * p2 * x * y + p1 * (3 * y * y + x * x)
        coordinate(forward, 104, 16, 104.5 + dx * 128, 16.5 + dy * 80)
        fx.params["direction"] = .choice(1)
        let restored = try apply(fx, forward)
        for y in stride(from: 10, through: 70, by: 10) {
            for x in stride(from: 12, through: 114, by: 17) {
                coordinate(restored, x, y, Double(x) + 0.5, Double(y) + 0.5)
            }
        }
    }

    func testSpiralArcLengthAndAngularSpacingDifferOnTheSameWinding() throws {
        let angle = atan2(0.5, 19.5) * 180 / Double.pi
        var fx = single(EffectRegistry.spiralTypeset, ["turns": 1, "hole": 0, "band": 100, "rotation": angle - 180])
        let arc = try apply(fx, coordinates())
        let rise = 0.5 / (2 * Double.pi)
        func g(_ r: Double) -> Double { r * hypot(r, rise) + rise * rise * asinh(r / rise) }
        let u = 128 * (g(0.5) - g(0.25)) / (g(0.75) - g(0.25))
        let v = 80 * (0.5 - (hypot(19.5, 0.5) / 40 - 0.5) / 0.5)
        coordinate(arc, 83, 40, u, v)
        check(read(arc, 127, 0), .zero)
        fx.params["spacing"] = .choice(1)
        coordinate(try apply(fx, coordinates()), 83, 40, 64, v)
    }

    func testSineFlowUsesTheUpdatedAxisAndUnwindsInReverseOrder() throws {
        var fx = single(EffectRegistry.sineFlow, ["amplitude": 5, "period": 128, "passes": 2, "phase": 0])
        let flow = try apply(fx, coordinates())
        var x = 75.5 - 64, y = 48.5 - 40
        for _ in 0..<2 {
            x += 5 * sin(y * .pi / 64)
            y += 5 * sin(x * .pi / 64)
        }
        coordinate(flow, 75, 48, x + 64, y + 40)
        fx.params["reverse"] = .toggle(true)
        coordinate(try apply(fx, flow), 75, 48, 75.5, 48.5)
    }

    func testNeutralSettingsAreExactIncludingSoftAlphaAndKernelRegistry() throws {
        let input = plate { x, _ in SIMD4<Float>(0.8, 0.4, 0.2, 1) * (Float(x) / 128) }
        let library = try XCTUnwrap(renderer().device.makeDefaultLibrary())
        for name in EffectRegistry.warpBenchKernels {
            XCTAssertTrue(EffectGPU.kernels.contains(name), name)
            XCTAssertNotNil(library.makeFunction(name: name), name)
        }
        for def in EffectRegistry.warpBench {
            XCTAssertEqual(EffectRegistry.definition(def.id)?.name, def.name)
            XCTAssertEqual(Set(def.params.map(\.id)).count, def.params.count)
            XCTAssertTrue(try apply(single(def, ["mix": 0]), input) == input, def.name)
        }
        let neutral = [single(EffectRegistry.quadraticLattice, ["strength": 0]),
                       single(EffectRegistry.compactGrab, ["travel": 0]),
                       single(EffectRegistry.squareDisc, ["strength": 0]),
                       single(EffectRegistry.nineSlice, ["width": 100]),
                       single(EffectRegistry.lensDecenter, ["p1": 0, "p2": 0]),
                       single(EffectRegistry.sineFlow, ["amplitude": 0])]
        for instance in neutral { XCTAssertTrue(try apply(instance, input) == input, instance.typeID) }
    }

    func testEditablePostersAnimateAfterRoundTripAndReverseScrub() throws {
        let r = try renderer()
        for def in EffectRegistry.warpBench {
            var scene = try XCTUnwrap(EffectRegistry.warpBenchPreview(def.makeInstance()))
            XCTAssertFalse(scene.precomps.isEmpty)
            let key: String, low: Double, high: Double
            switch def.id {
            case EffectRegistry.quadraticLattice.id: (key, low, high) = ("strength", -90, 100)
            case EffectRegistry.compactGrab.id: (key, low, high) = ("travel", -40, 45)
            case EffectRegistry.squareDisc.id: (key, low, high) = ("strength", 0, 100)
            case EffectRegistry.nineSlice.id: (key, low, high) = ("width", 45, 100)
            case EffectRegistry.lensDecenter.id: (key, low, high) = ("p2", -0.08, 0.08)
            case EffectRegistry.spiralTypeset.id: (key, low, high) = ("rotation", -80, 60)
            default: (key, low, high) = ("phase", 0, 135)
            }
            var curve = Animated(low)
            curve.keyframes = [Keyframe(time: 0, value: low), Keyframe(time: 1, value: high)]
            scene.layers[0].effects[0].params[key] = .number(curve)
            let saved = try JSONDecoder().decode(Project.self, from: JSONEncoder().encode(scene))
            func pixels(_ time: Double) throws -> [UInt8] {
                let shot = try XCTUnwrap(r.renderPixels(project: saved, time: time, renderScale: 0.5,
                                                        mediaURL: { URL(fileURLWithPath: $0) }))
                return shot.rgba
            }
            let on = try pixels(1), off = try pixels(0), mid = try pixels(0.5)
            XCTAssertTrue(on != off && mid != on && mid != off, def.name)
            XCTAssertTrue(try pixels(1) == on, def.name)
        }
    }
}
