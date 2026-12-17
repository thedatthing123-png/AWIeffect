import Metal
import UIKit
import XCTest
@testable import AWIeffect

final class PrintBenchTests: XCTestCase {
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

    private func process(_ definition: EffectDefinition, _ controls: [String: Double]) -> EffectInstance {
        var result = definition.makeInstance()
        for (name, value) in controls { result.params[name] = .number(Animated(value)) }
        return result
    }

    func testProcessProofReservesBlackBeforeLimitingProcessInksAndModelsDotGain() throws {
        let source = plate { x, _ in
            let level: Float = x % 2 == 0 ? 0 : 0.5
            return SIMD4(level, level, level, 1)
        }
        var fx = process(EffectRegistry.processProof, ["black": 0, "limit": 100, "gain": 0])
        let limited = try render(fx, source)
        XCTAssertEqual(Double(limited[0].x), 2.0 / 3, accuracy: 0.001)
        fx.params["output"] = .choice(5)
        XCTAssertEqual(Double(try render(fx, source)[0].x), 0.25, accuracy: 0.001)
        fx.params["black"] = .number(Animated(100))
        fx.params["output"] = .choice(0)
        XCTAssertTrue(try render(fx, source) == source)
        fx.params["gain"] = .number(Animated(20))
        let proof = try render(fx, source)
        XCTAssertEqual(Double(proof[1].x), 0.3, accuracy: 0.001)
        fx.params["output"] = .choice(4)
        XCTAssertEqual(try render(fx, source)[1].x, 0.5)
        fx.params["output"] = .choice(1)
        XCTAssertEqual(try render(fx, source)[1].x, 1)
    }

    func testTrapSpreadsOnlyMissingInkOnTheDarkerSide() throws {
        let source = plate { x, _ in
            x < 48 ? SIMD4(0.75, 0.12, 0.16, 1) : SIMD4(0.12, 0.84, 0.75, 1)
        }
        var fx = process(EffectRegistry.colorTrap, ["width": 3, "strength": 100])
        let out = try render(fx, source)
        let row = 31 * width
        XCTAssertEqual(out[row + 44], source[row + 44])
        for x in 45...47 {
            XCTAssertEqual(Double(out[row + x].x), 0.12, accuracy: 0.001)
            XCTAssertEqual(out[row + x].y, source[row + x].y)
            XCTAssertEqual(out[row + x].z, source[row + x].z)
        }
        XCTAssertEqual(out[row + 48], source[row + 48])
        fx.params["inspect"] = .toggle(true)
        let plateOnly = try render(fx, source)
        XCTAssertGreaterThan(plateOnly[row + 47].x, 0.6)
        XCTAssertEqual(plateOnly[row + 48].x, 0)
        fx.params["width"] = .number(Animated(0))
        XCTAssertTrue(try render(fx, source) == source)
    }

    func testUnderbaseChokesOnlyTheBackingAndPreservesFractionalCoverage() throws {
        let source = plate { x, _ in x >= 32 && x < 64 ? SIMD4(0.4, 0.25, 0.16, 0.5) : .zero }
        var fx = process(EffectRegistry.whiteUnderbase, ["strength": 100, "select": 0, "choke": 2])
        fx.params["white"] = .color(Animated(RGBA.white))
        fx.params["stock"] = .color(Animated(RGBA.black))
        let proof = try render(fx, source)
        let row = 30 * width
        XCTAssertEqual(proof[row + 33].w, 0.5)
        XCTAssertEqual(proof[row + 33].x, 0)
        XCTAssertEqual(proof[row + 34], source[row + 34])
        fx.params["output"] = .choice(1)
        let backing = try render(fx, source)
        XCTAssertEqual(backing[row + 33], .zero)
        XCTAssertEqual(backing[row + 34], SIMD4<Float16>(repeating: 0.5))
        XCTAssertEqual(backing[row + 61].w, 0.5)
        XCTAssertEqual(backing[row + 62].w, 0)
        fx.params["select"] = .number(Animated(100))
        let selective = try render(fx, source)
        XCTAssertEqual(Double(selective[row + 48].w), 0.4, accuracy: 0.001)
    }

    func testMedialStrokeHasOnePixelOfCoverageAtBothGridPhases() throws {
        var fx = process(EffectRegistry.inkCenterline, ["radius": 9, "weight": 1, "threshold": 50])
        fx.params["only"] = .toggle(true)
        for length in [7, 8] {
            let source = plate { x, _ in
                let value: Float = (44..<(44 + length)).contains(x) ? 0 : 1
                return SIMD4(value, value, value, 1)
            }
            let result = try render(fx, source)
            let row = 32 * width
            let coverage = result[row..<(row + width)].reduce(0.0) { $0 + Double($1.w) }
            XCTAssertEqual(coverage, 1, accuracy: 0.005)
            XCTAssertEqual(Double(result[row + 47].w), length == 7 ? 1 : 0.5, accuracy: 0.002)
            XCTAssertEqual(Double(result[row + 48].w), length == 7 ? 0 : 0.5, accuracy: 0.002)
            XCTAssertEqual(result[row + 44], .zero)
        }
    }

    func testReliefPlotMapsHalfBrightnessToHalfAPitchAndHonorsLayerOrigin() throws {
        let source = plate { _, _ in SIMD4(0.5, 0.5, 0.5, 1) }
        var fx = process(EffectRegistry.reliefPlot, ["pitch": 8, "lift": 0, "weight": 2, "axis": 0])
        fx.params["ink"] = .color(Animated(RGBA.white))
        fx.params["paper"] = .color(Animated(RGBA.black))
        let base = try render(fx, source)
        XCTAssertEqual(base[31 * width].x, 1)
        XCTAssertEqual(base[32 * width].x, 1)
        XCTAssertEqual(base[28 * width].x, 0)
        let padded = try render(fx, source, origin: SIMD2(0, 4), size: SIMD2(96, 48))
        XCTAssertEqual(padded[28 * width].x, 1)
        fx.params["lift"] = .number(Animated(1))
        let raised = try render(fx, source)
        XCTAssertEqual(raised[28 * width].x, 1)
        XCTAssertEqual(raised[32 * width].x, 0)
        fx.params["phase"] = .number(Animated(360))
        XCTAssertTrue(try render(fx, source) == raised)
    }

    func testFlowFollowsColorEdgesInsteadOfDraggingAcrossThem() throws {
        let source = plate { x, _ in x < 48 ? SIMD4(1, 0, 0, 1) : SIMD4(0, 0, 1, 1) }
        var fx = process(EffectRegistry.flowBrush, ["axis": 0, "follow": 0, "length": 8, "bias": 0])
        let straight = try render(fx, source)
        let edge = 32 * width + 47
        XCTAssertGreaterThan(straight[edge].z, 0.35)
        fx.params["follow"] = .number(Animated(100))
        let guided = try render(fx, source)
        XCTAssertLessThan(guided[edge].z, 0.02)
        XCTAssertGreaterThan(guided[edge].x, 0.98)
        XCTAssertEqual(guided[edge - 20], source[edge - 20])
        fx.params["length"] = .number(Animated(0))
        XCTAssertTrue(try render(fx, source) == source)
    }

    func testThreeSpotInksYieldEightOverprintsAndCorrectPlateMasks() throws {
        var fx = process(EffectRegistry.spotPalette, ["density": 100, "softness": 0])
        fx.params["paper"] = .color(Animated(RGBA.white))
        fx.params["first"] = .color(Animated(RGBA(0, 1, 1)))
        fx.params["second"] = .color(Animated(RGBA(1, 0, 1)))
        fx.params["third"] = .color(Animated(RGBA(1, 1, 0)))
        let source = plate { x, _ in
            SIMD4((x & 1) == 0 ? 0.5 : 0, (x & 2) == 0 ? 0.5 : 0, (x & 4) == 0 ? 0.5 : 0, 0.5)
        }
        XCTAssertTrue(try render(fx, source) == source)
        for plate in 1...3 {
            fx.params["output"] = .choice(plate)
            let result = try render(fx, source)
            for x in 0..<8 {
                let opaque = (x & (1 << (plate - 1))) != 0
                XCTAssertEqual(result[x].w, opaque ? 0.5 : 0)
                XCTAssertEqual(result[x][plate - 1], 0)
                if !opaque { XCTAssertEqual(result[x], .zero) }
            }
        }
    }

    func testMixBypassesAndRetracesEveryPrintProcessAfterSerialization() throws {
        let source = plate { x, y in
            let a: Float = [0, 0.25, 0.625, 1][(x / 12 + y / 12) % 4]
            let r: Float = (x / 7) % 2 == 0 ? 0.15 : 0.82
            let g: Float = (x / 7) % 2 == 0 ? 0.73 : 0.23
            return SIMD4(r, g, Float(y % 7) / 7, 1) * a
        }
        for kernel in EffectRegistry.printBenchKernels { XCTAssertTrue(EffectGPU.kernels.contains(kernel)) }
        for def in EffectRegistry.printBench {
            var fx = def.makeInstance()
            var amount = Animated(0.0)
            amount.keyframes = [Keyframe(time: 0, value: 0), Keyframe(time: 1, value: 100)]
            fx.params["mix"] = .number(amount)
            let saved = try JSONDecoder().decode(EffectInstance.self, from: JSONEncoder().encode(fx))
            XCTAssertTrue(try render(saved, source) == source, def.name)
            let mid = try render(saved, source, time: 0.5)
            let end = try render(saved, source, time: 1)
            XCTAssertTrue(mid != end && end != source, def.name)
            XCTAssertTrue(try render(saved, source, time: 0.5) == mid, def.name)
            XCTAssertTrue(source.indices.allSatisfy { i in
                end[i].w == source[i].w && (source[i].w > 0 || end[i] == .zero)
            }, def.name)
            for c in 0..<3 {
                XCTAssertTrue(source.indices.allSatisfy { i in
                    let expected = (Float(source[i][c]) + Float(end[i][c])) * 0.5
                    return end[i][c].isFinite && abs(Float(mid[i][c]) - expected) < 0.001
                }, def.name)
            }
        }
    }

    func testPrintStudiesAnimateOnTheProofWithoutAlteringTheArtwork() throws {
        for def in [EffectRegistry.colorTrap, EffectRegistry.whiteUnderbase, EffectRegistry.inkCenterline] {
            let original = def.makeInstance()
            var demo = try XCTUnwrap(EffectRegistry.printBenchPreview(original))
            let source = try XCTUnwrap(demo.precomps.first)
            XCTAssertFalse(source.layers.isEmpty)
            EffectThumbnails.animateReveal(&demo, definition: def)
            let animated = try XCTUnwrap(demo.layers.first?.effects.first)
            XCTAssertFalse(animated.keyframeTimes.isEmpty, def.name)
            XCTAssertTrue(original.keyframeTimes.isEmpty)
            XCTAssertTrue(demo.precomps[0].layers.allSatisfy { $0.effects.isEmpty })
        }
    }
}

enum PrintBenchFixtures {
    /// Alternating spot seams, thin gray rulings and uncovered substrate for
    /// the catalog-wide visible, disabled and parameter-sensitivity checks.
    static func artwork(_ id: String, _ effect: EffectInstance?) -> Project {
        var art = Project.new(name: "Plates", width: 160, height: 128, fps: 30, duration: 2,
                              background: RGBA(0, 0, 0, 0))
        func bar(_ x: Double, _ y: Double, _ w: Double, _ h: Double, _ color: RGBA) {
            var layer = art.makeLayer(name: "Ink", content: .solid, size: Vec2(w, h))
            layer.fill = Animated(color)
            layer.transform.position = Animated(Vec2(x, y))
            art.layers.insert(layer, at: 0)
        }
        if id == EffectRegistry.inkCenterline.id {
            bar(80, 64, 160, 128, .white)
            for row in 0..<7 {
                let v = 0.05 + 0.07 * Double(row)
                bar(80, 10 + Double(row * 18), 140, Double(2 + row * 2), RGBA(v, v, v))
            }
        } else if id == EffectRegistry.whiteUnderbase.id {
            for i in 0..<6 {
                bar(18 + Double(i * 25), 64, 18, 98, i.isMultiple(of: 2) ? RGBA(0.97, 0.7, 0.24) : RGBA(0.2, 0.25, 0.45))
            }
        } else {
            let colors = [RGBA(0.86, 0.18, 0.2), RGBA(0.08, 0.84, 0.65),
                          RGBA(0.65, 0.27, 0.28), RGBA(0.34, 0.58, 0.56)]
            for i in 0..<10 {
                bar(Double(8 + i * 16), 64, 16, 128, colors[i % 4])
            }
        }
        if let effect {
            var adjustment = art.makeLayer(name: "Proof", content: .adjustment, size: Vec2(160, 128))
            adjustment.effects = [effect]
            art.layers.insert(adjustment, at: 0)
        }
        var p = Project.new(name: "Press", width: 160, height: 128, fps: 30, duration: 2, background: RGBA(hex: 0x252039))
        p.precomps = [art]
        let sheet = p.makeLayer(name: "Sheet", content: .precomp(id: art.id), size: Vec2(160, 128))
        p.layers = [sheet]
        return p
    }
}
