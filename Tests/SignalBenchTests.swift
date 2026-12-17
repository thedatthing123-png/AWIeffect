import Metal
import UIKit
import XCTest
@testable import AWIeffect

final class SignalBenchTests: XCTestCase {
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

    private func signal(_ definition: EffectDefinition, _ controls: [String: Double]) -> EffectInstance {
        var result = definition.makeInstance()
        for (name, value) in controls { result.params[name] = .number(Animated(value)) }
        return result
    }

    private func y(_ p: SIMD4<Float16>) -> Double {
        0.2126 * Double(p.x) + 0.7152 * Double(p.y) + 0.0722 * Double(p.z)
    }

    func testFieldRepairDetectsOutliersAndDoesNotSoftenProgressiveRamps() throws {
        let combed = plate { _, row in
            let value: Float = row.isMultiple(of: 2) ? 0.55 : 0.25
            return SIMD4(value, value, value, 1)
        }
        var fx = EffectRegistry.fieldRepair.makeInstance()
        let clean = try render(fx, combed)
        XCTAssertTrue(clean.allSatisfy { $0 == combed[0] })
        fx.params["keep"] = .choice(1)
        XCTAssertTrue(try render(fx, combed).allSatisfy { $0 == combed[width] })
        fx.params["keep"] = .choice(0)
        let padded = try render(fx, combed, origin: SIMD2(0.25, 1), size: SIMD2(95, 62))
        XCTAssertEqual(padded[21 * width], combed[width])
        XCTAssertEqual(padded[22 * width], combed[width])
        fx.params["threshold"] = .number(Animated(40))
        XCTAssertTrue(try render(fx, combed) == combed)
        fx.params["threshold"] = .number(Animated(6))
        let ramp = plate { _, row in
            let value = Float(row) / 64
            return SIMD4(value, value, value, 1)
        }
        XCTAssertTrue(try render(fx, ramp) == ramp)
    }

    func testDiagonalFieldReconstructionSelectsTheActualLineDirection() throws {
        let source = plate { x, y in
            let v: Float = y.isMultiple(of: 2) && x >= 25 + y ? 1 : 0
            return SIMD4(v, v, v, 1)
        }
        var fx = EffectRegistry.fieldRepair.makeInstance()
        fx.params["method"] = .choice(1)
        let aligned = try render(fx, source)
        fx.params["follow"] = .toggle(false)
        let vertical = try render(fx, source)
        let edge = 21 * width + 46
        XCTAssertEqual(aligned[edge].x, 1)
        XCTAssertEqual(aligned[edge - 1].x, 0)
        XCTAssertEqual(vertical[edge].x, 0.5)
        XCTAssertEqual(aligned[20 * width + 45], source[20 * width + 45])
    }

    func testChromaSitingAveragesTheCorrectSitesWhileRetainingPerPixelLuma() throws {
        let input = plate { x, y in
            if !y.isMultiple(of: 2) { return SIMD4(0.45, 0.45, 0.55, 1) }
            return x.isMultiple(of: 2) ? SIMD4(0.6, 0.3, 0.4, 1) : SIMD4(0.2, 0.5, 0.3, 1)
        }
        var fx = signal(EffectRegistry.chromaSiting, ["pitch": 1, "shiftX": 0])
        fx.params["siting"] = .choice(0)
        fx.params["layout"] = .choice(1)
        fx.params["filter"] = .choice(1)
        let horizontal = try render(fx, input)
        let m = (y(input[0]) + y(input[1])) / 2
        XCTAssertEqual(Double(horizontal[0].x), 0.4 + y(input[0]) - m, accuracy: 0.001)
        XCTAssertEqual(Double(horizontal[1].z), 0.35 + y(input[1]) - m, accuracy: 0.001)
        XCTAssertEqual(horizontal[width], input[width])
        fx.params["layout"] = .choice(0)
        let both = try render(fx, input)
        XCTAssertNotEqual(both[width], horizontal[width])
        for i in 0..<(2 * width) { XCTAssertEqual(y(both[i]), y(input[i]), accuracy: 0.0006) }
        fx.params["siting"] = .choice(2)
        let cosited = try render(fx, input)
        XCTAssertNotEqual(cosited[0], both[0])
        fx.params["layout"] = .choice(2)
        fx.params["filter"] = .choice(0)
        let sharp = plate { x, _ in x < 48 ? SIMD4(0.32, 0.02, 0.05, 0.5) : .zero }
        XCTAssertTrue(try render(fx, sharp) == sharp)
    }

    func testTwoLevelHaarGateShrinksDetailsAndKeepsTheTileMean() throws {
        let source = plate { x, _ in
            let value: Float = [0.2, 0.4, 0.6, 0.8][x % 4]
            return SIMD4(value, value, value, 1)
        }
        var fx = signal(EffectRegistry.waveletGate, ["threshold": 20, "coarse": 100, "bias": 0, "pitch": 1])
        let shrink = try render(fx, source)
        for i in 0..<4 {
            XCTAssertEqual(Double(shrink[i].x), i < 2 ? 0.4 : 0.6, accuracy: 0.001)
        }
        XCTAssertEqual(shrink.prefix(4).reduce(0.0) { $0 + Double($1.x) }, 2, accuracy: 0.002)
        fx.params["coarse"] = .number(Animated(0))
        let fine = try render(fx, source)
        XCTAssertEqual(Double(fine[0].x), 0.3, accuracy: 0.001)
        XCTAssertEqual(Double(fine[2].x), 0.7, accuracy: 0.001)
        fx.params["bias"] = .number(Animated(-100))
        XCTAssertTrue(try render(fx, source) == source)
        fx.params["threshold"] = .number(Animated(0))
        XCTAssertTrue(try render(fx, source) == source)
    }

    func testCableImpulseReproducesSixSignedReturnsAndNoDCOffset() throws {
        let input = plate { x, _ in
            let value: Float = x == 20 ? 0.75 : 0.25
            return SIMD4(value, value, value, 1)
        }
        var fx = signal(EffectRegistry.cableReflection, ["delay": 4, "gain": 60, "return": 50, "wander": 0])
        let positive = try render(fx, input)
        let normalizer = 1.96875
        for i in 1...6 {
            let expected = 0.25 + 0.3 * pow(0.5, Double(i - 1)) / normalizer
            XCTAssertEqual(Double(positive[20 + i * 4].x), expected, accuracy: 0.001)
        }
        XCTAssertEqual(Double(positive[20].x), 0.45, accuracy: 0.001)
        XCTAssertEqual(positive[48], input[48])
        XCTAssertEqual(positive[17], input[17])
        fx.params["gain"] = .number(Animated(-60))
        let inverse = try render(fx, input)
        XCTAssertEqual(Double(inverse[24].x), 0.25 - 0.3 / normalizer, accuracy: 0.001)
        let scaled = try render(fx, input, unit: 0.5)
        XCTAssertEqual(scaled[22], inverse[24])
        fx.params["gain"] = .number(Animated(0))
        XCTAssertTrue(try render(fx, input) == input)
    }

    func testPulseExposureMatchesIndependentAreaIntegrationAndReversesReadout() throws {
        let source = plate { _, _ in SIMD4(0.25, 0.125, 0.0625, 0.5) }
        var fx = signal(EffectRegistry.scanExposure, ["cycles": 4, "duty": 46, "exposure": 0.32,
                                                       "depth": 60, "phase": -33, "speed": 0])
        let frame = try render(fx, source)
        var sum = 0.0
        for row in 0..<height {
            // Integrate independently over the sensor row and open shutter,
            // without using the shader's periodic antiderivatives.
            var on = 0
            for i in 0..<32 {
                let scan = 4 * (Double(row) + (Double(i) + 0.5) / 32) / 64
                for j in 0..<96 {
                    let phase = scan - 33.0 / 360 + 0.32 * ((Double(j) + 0.5) / 96 - 0.5)
                    if phase - floor(phase) < 0.46 { on += 1 }
                }
            }
            let expected = 0.25 * (1 + 0.6 * (Double(on) / (32 * 96) - 0.46))
            XCTAssertEqual(Double(frame[row * width].x), expected, accuracy: 0.001)
            sum += Double(frame[row * width].x)
        }
        XCTAssertEqual(sum / 64, 0.25, accuracy: 0.0002)
        fx.params["scan"] = .choice(1)
        let up = try render(fx, source)
        for r in 0..<height { XCTAssertEqual(frame[r * width], up[(height - 1 - r) * width]) }
        for exposure in [1.0, 2.0] {
            fx.params["exposure"] = .number(Animated(exposure))
            XCTAssertTrue(try render(fx, source) == source)
        }
    }

    func testIntegratedRateAndReverseSeekReconstructTheSamePhase() throws {
        let source = plate { x, _ in SIMD4(Float((x / 5) % 3) / 4, 0.24, 0.45, 1) }
        for def in [EffectRegistry.cableReflection, EffectRegistry.scanExposure] {
            var fx = def.makeInstance()
            var rate = Animated(0.0)
            rate.keyframes = [Keyframe(time: 0, value: 0), Keyframe(time: 1, value: 1)]
            fx.params["speed"] = .number(rate)
            let saved = try JSONDecoder().decode(EffectInstance.self, from: JSONEncoder().encode(fx))
            let frame = try render(saved, source, time: 0.5)
            XCTAssertTrue(try render(saved, source, time: 1.25) != frame, def.name)
            XCTAssertTrue(try render(saved, source, time: 0.5) == frame, def.name)
            // The integral from 0 to 0.5 is 1/8 of a cycle.
            fx.params["speed"] = .number(Animated(0))
            fx.params["phase"] = .number(Animated(45))
            XCTAssertTrue(try render(fx, source, time: 2.5) == frame, def.name)
            XCTAssertTrue(try render(fx, source, time: -1) == frame, def.name)
        }
    }

    func testCoverageBypassAndFiniteResultsForEverySignalTool() throws {
        let source = plate { x, y in
            let alpha: Float = [0, 0.25, 0.625, 1][(x / 5 + y / 3) % 4]
            let v: Float = y.isMultiple(of: 2) ? 0.75 : 0.16
            return SIMD4(v, Float((x + y) % 8) / 8, Float(x % 5) / 5, 1) * alpha
        }
        for name in EffectRegistry.signalBenchKernels { XCTAssertTrue(EffectGPU.kernels.contains(name)) }
        for def in EffectRegistry.signalBench {
            var fx = def.makeInstance()
            let result = try render(fx, source, time: 0.25, origin: SIMD2(2.25, 4.5), size: SIMD2(90, 55))
            XCTAssertTrue(result != source, def.name)
            XCTAssertTrue(result.indices.allSatisfy { i in
                let pixel = result[i], alpha = pixel.w
                return alpha == source[i].w && (alpha != 0 || pixel == .zero) &&
                    (0..<3).allSatisfy { pixel[$0].isFinite && pixel[$0] >= 0 && pixel[$0] <= alpha }
            }, def.name)
            fx.params["mix"] = .number(Animated(0))
            XCTAssertTrue(try render(fx, source, time: 0.25) == source, def.name)
        }
    }

    func testFieldPreviewProducesDamageBeforeTheRepairAndSweepsOnlyMix() throws {
        let def = EffectRegistry.fieldRepair
        let effect = def.makeInstance()
        var demo = try XCTUnwrap(EffectRegistry.signalBenchPreview(effect))
        XCTAssertEqual(demo.layers[1].effects.first?.typeID, EffectRegistry.interlace19.id)
        let damage = demo.layers[1].effects
        EffectThumbnails.animateReveal(&demo, definition: def)
        let repair = try XCTUnwrap(demo.layers.first?.effects.first)
        XCTAssertEqual(repair.number("mix", 0.1), 0, accuracy: 0.001)
        XCTAssertEqual(repair.number("mix", 0.1 + 7.0 / 12), 100, accuracy: 0.001)
        XCTAssertEqual(effect.number("mix", 0), 100)
        XCTAssertEqual(demo.layers[1].effects, damage)
    }
}

// A moving edge woven from two fields, with alternating weak and strong
// chroma differences. Flat test colors alone cannot exercise a line repair.
enum SignalBenchFixtures {
    static func videoChart(_ effect: EffectInstance?) -> Project {
        var p = Project.new(name: "Woven fields", width: 96, height: 64, fps: 30,
                            duration: 2, background: RGBA(0.07, 0.1, 0.18))
        if let effect {
            var adjustment = p.makeLayer(name: "Process", content: .adjustment, size: Vec2(96, 64))
            adjustment.effects = [effect]
            p.layers = [adjustment]
        }
        for row in 0..<64 {
            var stripe = p.makeLayer(name: "Scan", content: .solid, size: Vec2(62, 1))
            let even = row.isMultiple(of: 2)
            let v = Double((row / 3) % 5) * 0.065
            let shift = even ? 0.0 : 14.0
            stripe.transform.position = Animated(Vec2(35 + shift + Double(row % 11), Double(row) + 0.5))
            stripe.fill = Animated(even ? RGBA(0.67 + v, 0.38, 0.27) : RGBA(0.40 + v, 0.25, 0.48))
            p.layers.append(stripe)
        }
        return p
    }
}
