import Metal
import UIKit
import XCTest
@testable import AWIeffect

final class SpatialTransitionsTests: XCTestCase {
    private let width = 192
    private let height = 128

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

    func testContourFollowsRealHolesAndTheSpecifiedDistanceAtHalfTime() throws {
        let source = plate { x, y in
            let outside = !(32..<160).contains(x) || !(16..<112).contains(y)
            let hole = (80..<112).contains(x) && (48..<80).contains(y)
            return outside || hole ? .zero : SIMD4(0.5, 0.25, 0, 0.5)
        }
        var effect = EffectRegistry.contourRetreat.makeInstance()
        effect.params["detail"] = .toggle(false)
        for (key, value) in ["progress": 50.0, "reach": 4, "softness": 0, "bias": 0] {
            effect.params[key] = .number(Animated(value))
        }
        let result = try render(effect, source)
        for x in [32, 35, 76, 79, 80, 111, 112, 115, 156, 159] {
            XCTAssertLessThan(Float(result[64 * width + x].w), 0.01, "Unexpected coverage at \(x)")
        }
        for x in [36, 75, 116, 155] { XCTAssertEqual(result[64 * width + x].w, 0.5) }
        effect.params["reach"] = .number(Animated(8))
        XCTAssertTrue(try render(effect, source, unit: 0.5) == result)
        let split = plate { x, _ in x < 96 ? SIMD4(0.5, 0.5, 0.5, 0.5) : SIMD4(0.05, 0.05, 0.05, 0.5) }
        XCTAssertEqual(try render(effect, split)[64 * width + 95].w, 0.5)
        effect.params["detail"] = .toggle(true)
        XCTAssertEqual(try render(effect, split)[64 * width + 95].w, 0)
        effect.params["contrast"] = .number(Animated(98))
        XCTAssertEqual(try render(effect, split)[64 * width + 95].w, 0.5)
    }

    func testDistanceScratchIsBoundedAndSubcellContoursSurvive() throws {
        for side in [1, 1536, 1537, 3071, 4096, 8192] {
            let cell = EffectRegistry.spatialFieldStride(width: side, height: 128)
            XCTAssertLessThanOrEqual((side + cell - 1) / cell, 1536)
            XCTAssertEqual(cell, EffectRegistry.spatialFieldStride(width: 128, height: side))
        }
        let w = 3136
        var pixels = [SIMD4<Float16>](repeating: SIMD4(1, 0, 0, 1), count: w * height)
        for y in 0..<height { pixels[y * w + 1601] = .zero }
        var effect = EffectRegistry.contourRetreat.makeInstance()
        effect.params["bias"] = .number(Animated(0))
        effect.params["reach"] = .number(Animated(10))
        effect.params["progress"] = .number(Animated(50))
        let result = try render(effect, pixels)
        for x in [1600, 1601, 1602] { XCTAssertEqual(result[64 * w + x].w, 0) }
        for x in [1570, 1632] { XCTAssertEqual(result[64 * w + x].w, 1) }
    }

    func testMembraneNodesRotateAroundTheFractionalUnpaddedCenter() throws {
        let white = plate { _, _ in SIMD4(repeating: 1) }
        var effect = EffectRegistry.standingWaveRelease.makeInstance()
        for (key, value) in ["mode": 1.0, "spacing": 1, "balance": 0, "gather": 0, "progress": 50, "size": 100] {
            effect.params[key] = .number(Animated(value))
        }
        let origin = SIMD2(12.5, 8.5), size = SIMD2(144.0, 96.0)
        let pose = try render(effect, white, origin: origin, size: size)
        XCTAssertEqual(pose[56 * width + 84].w, 1)
        XCTAssertEqual(pose[56 * width + 108].w, 1)
        XCTAssertEqual(pose[80 * width + 84].w, 0)
        effect.params["angle"] = .number(Animated(90))
        let turn = try render(effect, white, origin: origin, size: size)
        XCTAssertEqual(turn[56 * width + 108].w, 0)
        XCTAssertEqual(turn[80 * width + 84].w, 1)
        let shifted = try render(effect, white, origin: origin + SIMD2(10, 5), size: size)
        for y in stride(from: 8, to: 105, by: 6) {
            for x in stride(from: 13, to: 150, by: 5) {
                XCTAssertEqual(turn[y * width + x], shifted[(y + 5) * width + x + 10])
            }
        }
    }

    func testMobiusPinsAndCrossRatioAndFilteredMinification() throws {
        let gradient = plate { x, y in SIMD4((Float(x) + 0.5) / 192, (Float(y) + 0.5) / 128, 0, 1) }
        var effect = EffectRegistry.mobiusFlow.makeInstance()
        effect.params["center"] = .point(Animated(Vec2(64.5 / 192, 64.5 / 128)))
        effect.params["repeller"] = .point(Animated(Vec2(128.5 / 192, 64.5 / 128)))
        effect.params["orbit"] = .number(Animated(0))
        effect.params["travel"] = .number(Animated(1))
        effect.params["filter"] = .choice(0)
        let frame = try render(effect, gradient)
        for x in [64, 128] { XCTAssertEqual(frame[64 * width + x], gradient[64 * width + x]) }
        XCTAssertEqual(frame[64 * width], .zero, "The inverse pole must not clamp to a border pixel")
        for x in [48, 80, 96, 116, 140] {
            let ratio = 2 * Double(x - 64) / Double(x - 128)
            let expectedX = (64.5 - 128.5 * ratio) / (1 - ratio)
            XCTAssertEqual(Double(frame[64 * width + x].x) * 192, expectedX, accuracy: 0.15)
        }
        let checker = plate { x, y in SIMD4((x + y).isMultiple(of: 2) ? 0 : 1, 0, 0, 1) }
        effect.params["travel"] = .number(Animated(2))
        let fast = try render(effect, checker)
        effect.params["filter"] = .choice(2)
        let fine = try render(effect, checker)
        XCTAssertEqual(Float(fast[64 * width + 64].x), 0, accuracy: 0.01)
        XCTAssertEqual(Float(fine[64 * width + 64].x), 0.5, accuracy: 0.09)
        effect.params["repeller"] = effect.params["center"]
        XCTAssertTrue(try render(effect, checker) == checker)
    }

    func testPremultipliedStrandsBlankInputsAndExactEndpoints() throws {
        let source = plate { x, y in
            let a: Float = (x + y / 4) % 20 < 14 ? 0.625 : 0
            return SIMD4(a, 0.25 * a, 0, a)
        }
        let empty = plate { _, _ in .zero }
        for definition in EffectRegistry.spatialTransitions {
            var effect = definition.makeInstance()
            XCTAssertTrue(try render(effect, empty) == empty)
            if definition.id == "awi.contourRetreat" { effect.params["reach"] = .number(Animated(3)) }
            let middle = try render(effect, source)
            XCTAssertTrue(middle != source && middle != empty, definition.name)
            XCTAssertTrue(middle.allSatisfy {
                $0.w.isFinite && $0.w >= 0 && $0.w <= 0.626 && $0.x == $0.w &&
                abs(Float($0.y) - Float($0.w) * 0.25) < 0.001 && $0.z == 0
            }, definition.name)
            if definition.category == .transition {
                effect.params["progress"] = .number(Animated(100))
                XCTAssertTrue(try render(effect, source) == empty)
                effect.params["progress"] = .number(Animated(0))
            } else {
                effect.params["travel"] = .number(Animated(0))
                effect.params["orbit"] = .number(Animated(360))
            }
            XCTAssertTrue(try render(effect, source) == source)
        }
    }

    @MainActor func testNestedArtSeeksReopensAndRevealsTheActualBackingPlate() throws {
        let gpu = try renderer()
        let media: (String) -> URL = { URL(fileURLWithPath: $0) }
        var insert = Project.new(name: "Insert", width: 192, height: 128, fps: 24, duration: 2, background: RGBA(0, 0, 0, 0))
        var card = insert.makeLayer(name: "Card", content: .shape(.rectangle), size: Vec2(148, 96))
        card.fill = Animated(RGBA(0.96, 0.48, 0.14))
        var disc = insert.makeLayer(name: "Cutout", content: .shape(.ellipse), size: Vec2(52, 52))
        disc.fill = Animated(RGBA(0.03, 0.05, 0.18))
        disc.transform.position = Animated(Vec2(62, 64))
        insert.layers = [disc, card]
        var project = Project.new(name: "Reveal", width: 212, height: 148, fps: 24, duration: 2)
        project.precomps = [insert]
        let art = project.makeLayer(name: "Art", content: .precomp(id: insert.id), size: Vec2(192, 128))
        var back = project.makeLayer(name: "Blue", content: .solid, size: Vec2(212, 148))
        back.fill = Animated(RGBA(0.05, 0.34, 0.87))
        func frame(_ p: Project, _ time: Double) throws -> Data {
            let image = try XCTUnwrap(gpu.renderInspectorImage(project: p, time: time, renderScale: 1, mediaURL: media))
            return try XCTUnwrap(image.pngData())
        }
        project.layers = [back]
        let backing = try frame(project, 1)
        project.layers = [art, back]
        let original = try frame(project, 0)
        for definition in EffectRegistry.spatialTransitions {
            let transition = definition.category == .transition
            var effect = definition.makeInstance()
            var track = Animated(0.0)
            track.keyframes = [Keyframe(time: 0, value: 0, interpolation: .linear),
                               Keyframe(time: 1, value: transition ? 100 : 1.4, interpolation: .linear)]
            effect.params[transition ? "progress" : "travel"] = .number(track)
            if !transition { effect.params["orbit"] = .number(Animated(0)) }
            project.layers[0].effects = [effect]
            let before = try frame(project, 0.5)
            let saved = try JSONDecoder().decode(Project.self, from: JSONEncoder().encode(project))
            XCTAssertEqual(saved.layers[0].effects.first, effect)
            let end = try frame(saved, 1)
            if transition { XCTAssertEqual(end, backing, definition.name) }
            XCTAssertEqual(try frame(saved, 0), original, definition.name)
            XCTAssertNotEqual(before, original, definition.name)
            XCTAssertNotEqual(before, end, definition.name)
            XCTAssertEqual(try frame(saved, 0.5), before, definition.name)
            let url = try Exporter.renderFrame(project: saved, time: 0.5, scale: 1, format: .png, mediaURL: media)
            defer { try? FileManager.default.removeItem(at: url) }
            XCTAssertEqual(try Data(contentsOf: url), before, definition.name)
        }
    }
}
