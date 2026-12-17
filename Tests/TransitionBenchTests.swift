import Metal
import UIKit
import XCTest
@testable import AWIeffect

final class TransitionBenchTests: XCTestCase {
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

    func testGenevaDriveHasStationaryEndsAndSymmetricTravel() {
        var previous = -1.0
        for i in 0...100 {
            let t = Double(i) / 100
            let x = EffectRegistry.benchGateTravel(t)
            XCTAssertTrue(x > previous)
            XCTAssertEqual(x + EffectRegistry.benchGateTravel(1 - t), 1, accuracy: 1e-12)
            previous = x
        }
        XCTAssertEqual(EffectRegistry.benchGateTravel(0), 0, accuracy: 1e-12)
        XCTAssertEqual(EffectRegistry.benchGateTravel(1), 1, accuracy: 1e-12)
        XCTAssertTrue(EffectRegistry.benchGateTravel(0.001) < 0.00001)
        XCTAssertTrue(EffectRegistry.benchGateTravel(0.501) > 0.502)
    }

    func testFilmGateHoldsThenAdvancesHalfAFrameAndBroadensExposure() throws {
        var fx = EffectRegistry.filmPulldown.makeInstance()
        let source = plate { _, y in SIMD4(Float(y) / 64, 0.25, 0, 1) }
        fx.params["progress"] = .number(Animated(5))
        XCTAssertTrue(try render(fx, source) == source)
        for key in ["shutter", "dwell", "weave", "rock"] { fx.params[key] = .number(Animated(0)) }
        fx.params["progress"] = .number(Animated(50))
        let sharp = try render(fx, source)
        XCTAssertEqual(sharp[12 * width + 48], .zero)
        XCTAssertEqual(sharp[48 * width + 48], source[16 * width + 48])
        fx.params["shutter"] = .number(Animated(30))
        let exposed = try render(fx, source)
        XCTAssertTrue((0..<height).filter {
            let a = exposed[$0 * width + 48].w
            return a > 0.01 && a < 0.99
        }.count > 10)
    }

    func testPlaneTiltReversesFocusOrderAndPupilSpreadsOnlySourceLight() throws {
        var fx = EffectRegistry.focusHandoff.makeInstance()
        for (key, value) in ["axis": 0.0, "breathing": 0, "radius": 0, "overlap": 50, "tilt": 100] {
            fx.params[key] = .number(Animated(value))
        }
        let solid = plate { _, _ in SIMD4(1, 0.5, 0, 1) }
        let forward = try render(fx, solid)
        XCTAssertTrue(forward[24].w < 0.2 && forward[71].w > 0.8)
        fx.params["tilt"] = .number(Animated(-100))
        let reverse = try render(fx, solid)
        XCTAssertEqual(forward[24].w, reverse[71].w)
        fx.params["tilt"] = .number(Animated(0))
        let spot = plate { x, y in x == 48 && y == 32 ? SIMD4(1, 0.5, 0, 1) : .zero }
        let crisp = try render(fx, spot)
        fx.params["radius"] = .number(Animated(14))
        let soft = try render(fx, spot)
        XCTAssertEqual(crisp[32 * width + 48].w, 0.5)
        XCTAssertTrue(soft[32 * width + 48].w < 0.05)
        XCTAssertTrue(soft[34 * width + 48].w > 0)
        XCTAssertTrue(soft.allSatisfy { $0.x == $0.w && $0.z == 0 })
    }

    func testDyeConcentrationsFollowOpticalDensityAtPartialCoverage() throws {
        var fx = EffectRegistry.dyeWashout.makeInstance()
        for (key, value) in ["cyan": 2.0, "magenta": 1, "yellow": 0.5, "base": 1, "hold": 0] {
            fx.params[key] = .number(Animated(value))
        }
        let result = try render(fx, plate { _, _ in SIMD4(0.125, 0.125, 0.125, 0.5) })
        XCTAssertEqual(result[0].w, 0.25)
        for (i, rate) in [2.0, 1, 0.5].enumerated() {
            let transmittance = pow(0.26 / 1.01, pow(0.5, rate)) * 1.01 - 0.01
            XCTAssertEqual(Double(result[0][i]) / 0.25, transmittance, accuracy: 0.002)
        }
        fx.params["hold"] = .number(Animated(100))
        let stock = plate { x, _ in x < 48 ? SIMD4(0, 0, 0, 1) : SIMD4(1, 1, 1, 1) }
        let retained = try render(fx, stock)
        XCTAssertTrue(retained[16].w > retained[80].w)
    }

    func testWakeIsSymmetricAroundFlowAndCarryCanLeaveThePrintStill() throws {
        var fx = EffectRegistry.vortexWake.makeInstance()
        fx.params["axis"] = .number(Animated(0))
        fx.params["carry"] = .number(Animated(0))
        let source = plate { x, y in SIMD4(Float(x) / 128, Float(y) / 64, 0, 1) }
        let still = try render(fx, source)
        for y in 0..<(height / 2) {
            for x in 0..<width {
                let i = y * width + x
                let alpha = Float(still[i].w)
                XCTAssertEqual(alpha, Float(still[(height - 1 - y) * width + x].w), accuracy: 0.002)
                XCTAssertEqual(Float(still[i].x), alpha * Float(source[i].x), accuracy: 0.001)
            }
        }
        fx.params["carry"] = .number(Animated(100))
        let moved = try render(fx, source)
        XCTAssertTrue(moved != still)
        fx.params["curl"] = .number(Animated(-2.8))
        let reversed = try render(fx, source)
        XCTAssertTrue(reversed != moved)
        XCTAssertTrue(still[32 * width + 48].w < 0.2 && reversed[32 * width + 48].w > 0.8)
    }

    func testCleanEndpointsReverseTimingPaddingAndStablePartialAlpha() throws {
        let source = plate { x, y in
            let alpha: Float = (x + y) % 8 < 5 ? 0.625 : 0
            return SIMD4(0.8 * alpha, 0.5 * alpha, 0.1 * alpha, alpha)
        }
        let clear = plate { _, _ in .zero }
        for def in EffectRegistry.transitionBench {
            var fx = def.makeInstance()
            let middle = try render(fx, source, time: 3)
            XCTAssertTrue(middle != source && middle != clear, def.name)
            XCTAssertTrue(try render(fx, source, time: -2) == middle, def.name)
            XCTAssertTrue(try render(fx, clear) == clear, def.name)
            let padded = try render(fx, source, origin: SIMD2(2.25, 3.75), size: SIMD2(90, 55), unit: 0.5)
            XCTAssertTrue(padded.allSatisfy { value in
                let a = Float(value.w)
                return a.isFinite && a >= 0 && a <= 0.626 && (0..<3).allSatisfy {
                    let channel = Float(value[$0])
                    return channel.isFinite && channel >= 0 && channel <= a + 0.001
                }
            }, def.name)
            fx.params["ease"] = .choice(1)
            let early = try render(fx, source)
            fx.params["direction"] = .choice(1)
            fx.params["ease"] = .choice(2)
            XCTAssertTrue(try render(fx, source) == early, def.name)
            for direction in [0, 1] {
                fx.params["direction"] = .choice(direction)
                fx.params["progress"] = .number(Animated(0))
                XCTAssertTrue(try render(fx, source) == (direction == 0 ? source : clear), def.name)
                fx.params["progress"] = .number(Animated(100))
                XCTAssertTrue(try render(fx, source) == (direction == 0 ? clear : source), def.name)
            }
        }
    }

    @MainActor
    func testNestedAdjustmentHandsOffToTheActualBackingAndMatchesStillExport() throws {
        let gpu = try renderer()
        let media: (String) -> URL = { URL(fileURLWithPath: $0) }
        var insert = Project.new(name: "Print", width: 192, height: 128, fps: 30, duration: 2,
                                 background: RGBA(0, 0, 0, 0))
        var card = insert.makeLayer(name: "Red", content: .solid, size: Vec2(192, 128))
        card.fill = Animated(RGBA(0.85, 0.15, 0.08))
        var text = insert.makeLayer(name: "Title", content: .text, size: Vec2(176, 76))
        text.text = TextData(string: "FLOW", fontSize: 46)
        text.text?.fill = Animated(.white)
        let adjust = insert.makeLayer(name: "Process", content: .adjustment, size: Vec2(212, 148))
        insert.layers = [adjust, text, card]
        var p = Project.new(name: "Handoff", width: 212, height: 148, fps: 30, duration: 2)
        p.precomps = [insert]
        let art = p.makeLayer(name: "Print plate", content: .precomp(id: insert.id), size: Vec2(192, 128))
        var backing = p.makeLayer(name: "Backing", content: .solid, size: Vec2(212, 148))
        backing.fill = Animated(RGBA(0.03, 0.12, 0.95))
        func frame(_ project: Project, _ time: Double) throws -> Data {
            let image = try XCTUnwrap(gpu.renderInspectorImage(project: project, time: time, renderScale: 1, mediaURL: media))
            return try XCTUnwrap(image.pngData())
        }
        p.layers = [backing]
        let blue = try frame(p, 1)
        p.layers = [art, backing]
        let printFrame = try frame(p, 0)
        for def in EffectRegistry.transitionBench {
            var fx = def.makeInstance()
            var track = Animated(0.0)
            track.keyframes = [Keyframe(time: 0, value: 0, interpolation: .linear),
                               Keyframe(time: 1, value: 100)]
            fx.params["progress"] = .number(track)
            p.precomps[0].layers[0].effects = [fx]
            let midpoint = try frame(p, 0.5)
            let saved = try JSONDecoder().decode(Project.self, from: JSONEncoder().encode(p))
            XCTAssertEqual(saved.precomps[0].layers[0].effects.first, fx)
            XCTAssertEqual(try frame(saved, 1), blue, def.name)
            XCTAssertEqual(try frame(saved, 0), printFrame, def.name)
            XCTAssertNotEqual(midpoint, blue, def.name)
            XCTAssertNotEqual(midpoint, printFrame, def.name)
            XCTAssertEqual(try frame(saved, 0.5), midpoint, def.name)
            let url = try Exporter.renderFrame(project: saved, time: 0.5, scale: 1, format: .png, mediaURL: media)
            defer { try? FileManager.default.removeItem(at: url) }
            XCTAssertEqual(try Data(contentsOf: url), midpoint, def.name)
        }
    }
}
