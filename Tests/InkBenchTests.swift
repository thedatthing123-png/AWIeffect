import Metal
import UIKit
import XCTest
@testable import AWIeffect

enum InkBenchFixtures {
    static func study(_ id: String, _ effect: EffectInstance?) -> Project? {
        guard let def = EffectRegistry.inkBench.first(where: { $0.id == id }),
              var p = EffectRegistry.inkBenchPreview(effect ?? def.makeInstance()) else { return nil }
        if effect == nil { p.layers[0].effects = [] }
        return p
    }
}

final class InkBenchTests: XCTestCase {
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

    private func check(_ value: SIMD4<Float>, _ expected: SIMD4<Float>,
                       file: StaticString = #filePath, line: UInt = #line) {
        for i in 0..<4 {
            XCTAssertEqual(value[i], expected[i], accuracy: 0.002, file: file, line: line)
        }
    }

    func testCalibrationRejectsCollinearDensitiesAndSeparatesBothPigments() throws {
        let paper = SIMD4<Float>(1, 1, 1, 1), ink = SIMD4<Float>(0.1, 0.1, 0.1, 1)
        let blue = SIMD4<Float>(0.4, 0.75, 0.96, 1)
        XCTAssertNil(EffectRegistry.inkBenchAxis(paper: paper, wanted: ink, other: paper))
        XCTAssertNil(EffectRegistry.inkBenchAxis(paper: paper, wanted: ink, other: SIMD4(0.2, 0.2, 0.2, 1)))
        for (wanted, other) in [(ink, blue), (blue, ink)] {
            let axis = try XCTUnwrap(EffectRegistry.inkBenchAxis(paper: paper, wanted: wanted, other: other))
            for (swatch, expected) in [(wanted, 1.0), (other, 0.0)] {
                var coefficient = 0.0
                for c in 0..<3 { coefficient -= log(Double(swatch[c])) * Double(axis[c]) }
                XCTAssertEqual(coefficient, expected, accuracy: 1e-5)
            }
        }
    }

    func testTwoPigmentOverlapsWithHalfCoverageAndInvalidCalibration() throws {
        let ink = SIMD4<Float>(0.1, 0.1, 0.1, 1), blue = SIMD4<Float>(0.4, 0.75, 0.96, 1)
        let src = plate { x, _ in
            if x < 32 { return ink * 0.5 }
            if x < 64 { return blue * 0.5 }
            if x < 96 { return ink * blue * 0.5 }
            return SIMD4<Float>(repeating: 0.5)
        }
        var e = EffectRegistry.inkSeparate.makeInstance()
        let main = try apply(e, src)
        check(read(main, 12, 20), ink * 0.5)
        check(read(main, 48, 20), .zero)
        check(read(main, 72, 20), ink * 0.5)
        check(read(main, 116, 20), .zero)
        e.params["plate"] = .choice(1)
        let draft = try apply(e, src)
        check(read(draft, 12, 20), .zero)
        check(read(draft, 72, 20), blue * 0.5)
        e.params["draft"] = .color(Animated(RGBA(0.5, 0.5, 0.5)))
        XCTAssertTrue(try apply(e, src) == src)
    }

    func testAdaptiveInkReadsTwoLocalPaperLevelsAndRetainsSolidBlack() throws {
        let src = plate { x, y in
            if y > 60 { return SIMD4(0, 0, 0, 0.5) }
            let value: Float = x < 64 ? (y == 24 ? 0.12 : 0.36) : (y == 24 ? 0.63 : 0.95)
            return SIMD4<Float>(value, value, value, 1) * 0.5
        }
        var e = EffectRegistry.inkAdaptive.makeInstance()
        e.params["radius"] = .number(Animated(4.0))
        let scan = try apply(e, src)
        for x in [16, 96] {
            check(read(scan, x, 24), SIMD4(0, 0, 0, 0.5))
            check(read(scan, x, 36), SIMD4(repeating: 0.5))
            check(read(scan, x, 76), SIMD4(0, 0, 0, 0.5))
        }
        e.params["output"] = .choice(1)
        let matte = try apply(e, src)
        check(read(matte, 16, 36), .zero)
        check(read(matte, 96, 24), SIMD4(0, 0, 0, 0.5))
    }

    func testScreenRemovalReconstructsTwoDimensionalDotCoverageAndProtectsType() throws {
        let src = plate { x, y in
            if x >= 90 { return SIMD4(0, 0, 0, 0.5) }
            let ink = x % 8 < 4 && y % 8 < 4
            return ink ? SIMD4(0, 0, 0, 0.5) : SIMD4(repeating: 0.5)
        }
        var e = EffectRegistry.inkDescreen.makeInstance()
        e.params["protect"] = .number(Animated(100.0))
        let filtered = try apply(e, src)
        for y in 24..<32 {
            for x in 24..<32 { check(read(filtered, x, y), SIMD4(0.375, 0.375, 0.375, 0.5)) }
        }
        for x in [0, 1, 32] {
            for y in [0, 1, 79] { check(read(filtered, x, y), SIMD4(0.375, 0.375, 0.375, 0.5)) }
        }
        check(read(filtered, 90, 30), read(src, 90, 30))
        let besideLetter = plate { x, y in
            let dot = x % 8 < 4 && y % 8 < 4
            let glyph = x >= 86
            return (glyph || dot) ? SIMD4(0, 0, 0, 1) : SIMD4(repeating: 1)
        }
        let edge = try apply(e, besideLetter)
        check(read(edge, 86, 30), read(besideLetter, 86, 30))
        let inverse = plate { x, y in
            let hole = x < 86 && x % 8 < 4 && y % 8 < 4
            return hole ? SIMD4(repeating: 1) : SIMD4(0, 0, 0, 1)
        }
        // A paper hole one period from a letter can still be recognized.
        let darkScreen = try apply(e, inverse)
        check(read(darkScreen, 81, 25), SIMD4(0.25, 0.25, 0.25, 1))
        e.params["protect"] = .number(Animated(0.0))
        XCTAssertGreaterThan(read(try apply(e, src), 90, 30).x, 0.05)
        XCTAssertTrue(try apply(e, src, unit: 0.125) == src)
    }

    func testScreenRemovalAdaptsTheSamplingGridAcrossDotSizes() throws {
        for period in [4, 6, 10, 12, 16] {
            var e = EffectRegistry.inkDescreen.makeInstance()
            e.params["period"] = .number(Animated(Double(period)))
            let dots = plate { x, y in
                let dot = x % period < period / 2 && y % period < period / 2
                return dot ? SIMD4(0, 0, 0, 1) : SIMD4(repeating: 1)
            }
            let filtered = try apply(e, dots)
            for y in 24..<(24 + period) {
                for x in 32..<(32 + period) {
                    check(read(filtered, x, y), SIMD4(0.75, 0.75, 0.75, 1))
                }
            }
        }
    }

    func testGapRepairRequiresAlignedSupportAndLeavesOpeningsAndPaperAlone() throws {
        let ink = SIMD4<Float>(0.05, 0.1, 0.15, 0.5), paper = SIMD4<Float>(repeating: 0.5)
        let src = plate { x, y in
            if y == 8 && !(50...52).contains(x) { return ink }
            if y == 20 && !(50...58).contains(x) { return ink }
            if y == 34 && (x == 48 || x == 52) { return ink }
            if (45...65).contains(y) && (x == 48 || x == 52) { return ink }
            if x == y && (60...78).contains(x) && !(67...68).contains(x) { return ink }
            return paper
        }
        var e = EffectRegistry.inkBridge.makeInstance()
        let repaired = try apply(e, src)
        for x in 50...52 { check(read(repaired, x, 8), ink) }
        check(read(repaired, 51, 9), paper)
        check(read(repaired, 54, 20), paper)
        check(read(repaired, 50, 34), paper)
        check(read(repaired, 50, 55), paper)
        check(read(repaired, 67, 67), ink)
        e.params["inspect"] = .toggle(true)
        let marked = try apply(e, src)
        check(read(marked, 51, 8), SIMD4(0.5, 0.135, 0.025, 0.5))
        check(read(marked, 49, 8), ink)
        e.params["gap"] = .number(Animated(2.0))
        check(read(try apply(e, src), 51, 8), paper)
    }

    func testMixAndAlphaAcrossRegistryAndEveryKernelIsAvailable() throws {
        let library = try XCTUnwrap(renderer().device.makeDefaultLibrary())
        XCTAssertEqual(Set(EffectRegistry.inkBenchKernels).count, 5)
        for name in EffectRegistry.inkBenchKernels {
            XCTAssertTrue(EffectGPU.kernels.contains(name), name)
            XCTAssertNotNil(library.makeFunction(name: name), name)
        }
        let source = plate { x, y in
            if x < 10 { return .zero }
            if y == 12 && !(50...52).contains(x) { return SIMD4(0, 0, 0, 0.5) }
            if y < 28 { return SIMD4(repeating: 0.5) }
            let value: Float = x % 8 < 4 && y % 8 < 4 ? 0.04 : 0.32
            return SIMD4(value, value, value, 0.5)
        }
        for def in EffectRegistry.inkBench {
            var e = def.makeInstance()
            var mix = Animated(0.0)
            mix.keyframes = [Keyframe(time: 0, value: 0, interpolation: .linear), Keyframe(time: 1, value: 100)]
            e.params["mix"] = .number(mix)
            let saved = try JSONDecoder().decode(EffectInstance.self, from: JSONEncoder().encode(e))
            XCTAssertTrue(try apply(saved, source, time: 0) == source, def.name)
            let full = try apply(saved, source, time: 1)
            let half = try apply(saved, source, time: 0.5)
            XCTAssertTrue(half != source && half != full, def.name)
            XCTAssertTrue(try apply(saved, source, time: 0.5) == half, def.name)
            check(read(full, 4, 12), .zero)
            XCTAssertTrue(half.indices.allSatisfy {
                abs(Float(half[$0]) - (Float(full[$0]) + Float(source[$0])) * 0.5) < 0.001
            }, def.name)
        }
    }

    func testEditableStudiesAnimateOnlyThePreviewAndSurviveReopen() throws {
        let r = try renderer()
        for def in EffectRegistry.inkBench {
            let e = def.makeInstance()
            var demo = try XCTUnwrap(EffectRegistry.inkBenchPreview(e))
            EffectThumbnails.animateReveal(&demo, definition: def)
            XCTAssertEqual(e.params["mix"]?.keyframeTimes, [])
            let reopened = try JSONDecoder().decode(Project.self, from: JSONEncoder().encode(demo))
            func pixels(_ project: Project, _ time: Double) throws -> [UInt8] {
                try XCTUnwrap(r.renderPixels(project: project, time: time, mediaURL: { URL(fileURLWithPath: $0) })).rgba
            }
            let before = try pixels(demo, 0.1)
            let after = try pixels(demo, 0.6)
            XCTAssertTrue(before != after, def.name)
            XCTAssertTrue(try pixels(reopened, 0.6) == after, def.name)
        }
    }
}
