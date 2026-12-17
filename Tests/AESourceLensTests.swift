import Metal
import XCTest
@testable import AWIeffect

final class AESourceLensTests: XCTestCase {
    private let match = "BCC Fast Lens Blur"

    func testYutaIrisKeysAndSparseDefaultsSurviveSave() throws {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "yuta_edit", withExtension: "aep"))
        let root = try RIFXParser.parse(Data(contentsOf: url))
        var report = ImportReport()
        var effects: [EffectInstance] = []
        func visit(_ chunk: RIFXChunk) {
            // The separate EfDf definition also contains a copy of the animation.
            if chunk.key == "tdgp", chunk.children("tdmn").contains(where: { $0.string == match }) {
                for prop in AEPImporter.walkGroup(chunk) where prop.matchName == match {
                    effects.append(AEPImporter.importEffect(prop, timebase: 30720, layerStart: 1,
                                                            layer: "Lens", report: &report))
                }
            }
            for child in chunk.children { visit(child) }
        }
        visit(root)
        XCTAssertEqual(effects.count, 29)
        let saved = try JSONDecoder().decode([EffectInstance].self, from: JSONEncoder().encode(effects))
        XCTAssertEqual(saved, effects)
        var animated = 0, shortPulls = 0
        for e in saved {
            XCTAssertEqual(e.typeID, "source.ae.v2.BCC Fast Lens Blur")
            XCTAssertEqual(e.imported?.support, .approximation)
            XCTAssertEqual(e.imported?.matchName, match)
            XCTAssertFalse(try XCTUnwrap(e.imported?.properties.first?.bytes).isEmpty)
            XCTAssertEqual(e.number("scaleX", 0), 100)
            XCTAssertEqual(e.number("scaleY", 0), 100)
            XCTAssertEqual(e.number("gamma", 0), 220)
            XCTAssertEqual(e.choice("shape"), 4)
            XCTAssertTrue(e.bool("alpha"))
            guard case .number(let iris)? = e.params["iris"] else { return XCTFail("Missing Iris Scale") }
            if iris.keyframes.isEmpty {
                XCTAssertEqual(iris.staticValue, 15)
                continue
            }
            animated += 1
            XCTAssertEqual(iris.keyframes.map(\.value), [0, 40, 0])
            let ticks = iris.keyframes.map { Int((($0.time - 1) * 30720).rounded()) }
            if ticks == [12288, 15360, 18432] { shortPulls += 1 }
            else { XCTAssertEqual(ticks, [85504, 86528, 89600]) }
        }
        XCTAssertEqual(animated, 28)
        XCTAssertEqual(shortPulls, 26)
    }

    func testApertureIsCenteredAndNormalizedAtEveryQualityAndShape() throws {
        var effect = ImportedEffectRenderers.sourceBCCFastLensBlur.makeInstance()
        effect.params["rotation"] = .number(Animated(27))
        effect.params["scaleY"] = .number(Animated(17))
        for shape in 0...14 {
            effect.params["shape"] = .choice(shape)
            for quality in 0...3 {
                effect.params["quality"] = .choice(quality)
                for radius in [0.2, 5.9999, 11.9999, 40, 1000] {
                    effect.params["iris"] = .number(Animated(radius))
                    let lens = try XCTUnwrap(AESourceLens(effect, time: 0, unit: 1))
                    XCTAssertEqual(lens.blades, shape == 0 ? 0 : shape + 2)
                    XCTAssertTrue((0...1).contains(lens.coarseMix))
                    for coarse in [false, true] {
                        let taps = lens.taps(coarse: coarse)
                        XCTAssertLessThanOrEqual(taps.count, 169)
                        var weight = 0.0, x = 0.0, y = 0.0
                        for tap in taps {
                            weight += Double(tap.z)
                            x += Double(tap.x * tap.z)
                            y += Double(tap.y * tap.z)
                        }
                        XCTAssertEqual(weight, 1, accuracy: 1e-5)
                        XCTAssertEqual(x, 0, accuracy: 1e-5)
                        XCTAssertEqual(y, 0, accuracy: 1e-5)
                    }
                }
            }
        }
    }

    func testIrisCoverageAndNeutralEndpointsOnMetal() throws {
        guard let gpu = Renderer.shared else { throw XCTSkip("Metal unavailable") }
        let def = try XCTUnwrap(ImportedEffectRenderers.afterEffects(match))
        let registered = try XCTUnwrap(EffectRegistry.definition(def.id))
        guard case .pixels(let apply) = registered.stage else { return XCTFail("Missing source lens renderer") }
        let side = 128, row = 128 * MemoryLayout<SIMD4<Float16>>.stride
        let region = MTLRegionMake2D(0, 0, side, side)
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: side, height: side, mipmapped: false)
        desc.storageMode = .shared
        desc.usage = [.shaderRead, .shaderWrite]
        let src = try XCTUnwrap(gpu.device.makeTexture(descriptor: desc))
        var plate = [SIMD4<Float16>](repeating: .zero, count: side * side)
        for y in 60..<68 {
            for x in 60..<68 { plate[y * side + x] = SIMD4(0.5, 0.25, 0, 0.5) }
        }
        plate.withUnsafeBytes { src.replace(region: region, mipmapLevel: 0, withBytes: $0.baseAddress!, bytesPerRow: row) }
        func render(_ e: EffectInstance, unit: Double = 1) throws -> [SIMD4<Float16>] {
            let cb = try XCTUnwrap(gpu.queue.makeCommandBuffer())
            let ctx = EffectContext(gpu: gpu.fx, cb: cb, input: src, effect: e, time: 0, unit: unit, pool: gpu.makePool())
            let result = apply(ctx)
            let buffer = try XCTUnwrap(gpu.device.makeBuffer(length: row * side, options: .storageModeShared))
            let encoder = try XCTUnwrap(cb.makeBlitCommandEncoder())
            encoder.copy(from: result, sourceSlice: 0, sourceLevel: 0, sourceOrigin: region.origin, sourceSize: region.size,
                         to: buffer, destinationOffset: 0, destinationBytesPerRow: row, destinationBytesPerImage: row * side)
            encoder.endEncoding()
            cb.commit()
            cb.waitUntilCompleted()
            XCTAssertEqual(cb.status, .completed, cb.error?.localizedDescription ?? "Lens blur")
            XCTAssertNil(gpu.fx.failure(for: cb))
            XCTAssertFalse(ctx.pool.allocationFailed)
            return Array(UnsafeBufferPointer(start: buffer.contents().assumingMemoryBound(to: SIMD4<Float16>.self),
                                             count: plate.count))
        }
        var effect = def.makeInstance()
        effect.params["iris"] = .number(Animated(0))
        XCTAssertTrue(try render(effect) == plate)
        effect.params["iris"] = .number(Animated(22))
        effect.params["original"] = .number(Animated(100))
        XCTAssertTrue(try render(effect) == plate)
        effect.params["original"] = .number(Animated(0))
        effect.params["scaleY"] = .number(Animated(30))
        let blurred = try render(effect)
        XCTAssertGreaterThan(blurred[64 * side + 79].w, blurred[79 * side + 64].w)
        XCTAssertEqual(blurred.reduce(0.0) { $0 + Double($1.w) }, 32, accuracy: 0.2)
        XCTAssertTrue(blurred.allSatisfy { p in
            p.w >= 0 && p.w <= 0.5 && abs(Float(p.x - p.w)) < 0.001 && abs(Float(p.y - p.w * 0.5)) < 0.001 && p.z == 0
        })
        effect.params["iris"] = .number(Animated(44))
        XCTAssertTrue(try render(effect, unit: 0.5) == blurred)
        effect.params["alpha"] = .toggle(false)
        XCTAssertTrue(try render(effect).map(\.w) == plate.map(\.w))
        effect.params["iris"] = .number(Animated(2))
        effect.params["alpha"] = .toggle(true)
        let small = try render(effect)
        XCTAssertGreaterThan(small[64 * side + 68].w, 0)
        XCTAssertEqual(small[64 * side + 79].w, 0)
    }
}
