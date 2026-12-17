import Metal
import UIKit
import XCTest
@testable import AWIeffect

final class CutBenchTests: XCTestCase {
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

    private func cut(_ definition: EffectDefinition, _ controls: [String: Double]) -> EffectInstance {
        var result = definition.makeInstance()
        for (name, value) in controls { result.params[name] = .number(Animated(value)) }
        return result
    }

    func testTextureDissolveSeparatesResidualsFromFieldsAndCanInvertTiming() throws {
        let source = plate { x, _ in
            let v: Float = x < 48 ? 0.2 : 0.8
            return SIMD4(v, v, v, 1)
        }
        var fx = cut(EffectRegistry.textureDissolve, ["radius": 4, "split": 2, "sensitivity": 10])
        let late = try render(fx, source)
        let flat = 30 * width + 20, edge = 30 * width + 47
        XCTAssertEqual(Double(late[flat].w), 0.125, accuracy: 0.003)
        XCTAssertGreaterThan(late[edge].w, 0.65)
        XCTAssertEqual(Double(late[edge].x) / Double(late[edge].w), 0.2, accuracy: 0.002)
        fx.params["split"] = .number(Animated(-2))
        let early = try render(fx, source)
        XCTAssertGreaterThan(early[flat].w, early[edge].w)
        XCTAssertEqual(Double(early[edge].w + late[edge].w), 1, accuracy: 0.001)
        fx.params["split"] = .number(Animated(0))
        XCTAssertTrue(try render(fx, source).allSatisfy { $0.w == 0.5 })
        fx.params["split"] = .number(Animated(2))
        let text = plate { x, _ in x < 48 ? SIMD4(1, 1, 1, 1) : .zero }
        let outline = try render(fx, text)
        XCTAssertGreaterThan(outline[edge].w, outline[flat].w)
        XCTAssertEqual(outline[edge + 1], .zero)
    }

    func testPaletteOrderFollowsChromaAtEqualCoverageAndLeavesGrayIndependent() throws {
        let source = plate { x, _ in
            switch x % 4 {
            case 0: return SIMD4(1, 0, 0, 1)
            case 1: return SIMD4(0, 1, 1, 1)
            case 2: return SIMD4(0.4, 0.4, 0.4, 1)
            default: return SIMD4(0.25, 0, 0, 0.25)
            }
        }
        var fx = cut(EffectRegistry.paletteRelay, ["hue": 0, "neutral": 50, "stagger": 100])
        let out = try render(fx, source)
        XCTAssertEqual(Double(out[0].w), 1.0 / 32, accuracy: 0.001)
        XCTAssertEqual(Double(out[1].w), 31.0 / 32, accuracy: 0.001)
        XCTAssertEqual(Double(out[2].w), 0.5, accuracy: 0.001)
        XCTAssertEqual(Double(out[3].w), 1.0 / 128, accuracy: 0.001)
        fx.params["hue"] = .number(Animated(360))
        XCTAssertTrue(try render(fx, source) == out)
        fx.params["hue"] = .number(Animated(180))
        let reverse = try render(fx, source)
        XCTAssertEqual(reverse[0].w, out[1].w)
        XCTAssertEqual(reverse[1].w, out[0].w)
        XCTAssertEqual(reverse[2].w, out[2].w)
        fx.params["progress"] = .number(Animated(99.9))
        XCTAssertTrue(try render(fx, source).allSatisfy { $0.w < 0.006 })
    }

    func testNodalPanReprojectsAReferenceRayAndExposesAcrossTheCut() throws {
        let source = plate { x, y in SIMD4((Float(x) + 0.5) / 96, (Float(y) + 0.5) / 64, 0, 1) }
        var fx = cut(EffectRegistry.nodalPan, ["axis": 0, "fov": 90, "shutter": 0, "readout": 0])
        let sharp = try render(fx, source)
        let x = 23, y = 39, i = y * width + x
        let u = Double(x) + 0.5 - 48, v = Double(y) + 0.5 - 32
        // With a 90-degree lens and a half turn of the progress track,
        // f = 48 and sin(theta) = cos(theta) = sqrt(1/2).
        let sourceX = 48 + 48 * (u + 48) / (48 - u)
        let sourceY = 32 + 48 * sqrt(2.0) * v / (48 - u)
        XCTAssertEqual(Double(sharp[i].x), sourceX / 96, accuracy: 0.001)
        XCTAssertEqual(Double(sharp[i].y), sourceY / 64, accuracy: 0.001)
        XCTAssertEqual(sharp[32 * width + 49], .zero)
        XCTAssertEqual(sharp[32 * width + 46].w, 1)
        fx.params["shutter"] = .number(Animated(24))
        let exposed = try render(fx, source)
        XCTAssertGreaterThan(exposed[32 * width + 49].w, 0)
        XCTAssertLessThan(exposed[32 * width + 46].w, 1)
        fx.params["shutter"] = .number(Animated(0))
        fx.params["readout"] = .number(Animated(24))
        let rolling = try render(fx, source)
        XCTAssertGreaterThan(rolling[21 * width + 48].w, rolling[42 * width + 48].w)
    }

    func testRasterIntegratesAlternatingLinesInsteadOfSelectingTheLastRow() throws {
        let source = plate { _, y in y.isMultiple(of: 2) ? SIMD4(1, 0, 0, 1) : SIMD4(0, 0, 1, 1) }
        var fx = cut(EffectRegistry.rasterCollapse, ["handoff": 50, "width": 2, "gain": 0])
        let line = try render(fx, source)
        XCTAssertEqual(line.filter { $0.w > 0 }.count, 2 * width)
        for y in [31, 32] {
            let p = line[y * width + 34]
            XCTAssertEqual(Double(p.x), 0.5, accuracy: 0.002)
            XCTAssertEqual(Double(p.z), 0.5, accuracy: 0.002)
            XCTAssertEqual(p.y, 0)
            XCTAssertEqual(p.w, 1)
        }
        fx.params["center"] = .point(Animated(Vec2(0.5, 0.25)))
        let offset = try render(fx, source, origin: SIMD2(0, 8), size: SIMD2(96, 48))
        let sum = offset.reduce(0.0) { $0 + Double($1.w) }
        let moment = offset.indices.reduce(0.0) { $0 + Double(offset[$1].w) * (Double($1 / width) + 0.5) }
        // Anchor = 8 + 48/4 = 20. The texture center is 12 pixels below
        // that anchor, then the padded texture is scaled by 2/48.
        XCTAssertEqual(moment / sum, 20.5, accuracy: 0.05)
        fx.params["first"] = .choice(1)
        let vertical = try render(fx, source)
        XCTAssertEqual(vertical.filter { $0.w > 0.01 }.count, 2 * height)
        XCTAssertEqual(vertical[47].x, 1)
        XCTAssertEqual(vertical[width + 47].z, 1)
    }

    func testPrintFlashBorrowsExposureFromHighlightsWithoutPaintingTheMatte() throws {
        let source = plate { x, _ in
            if x < 16 { return .zero }
            if x < 60 { return SIMD4(0.05, 0.05, 0.05, 0.5) }
            return SIMD4(1, 1, 1, 1)
        }
        var fx = cut(EffectRegistry.printFlash, ["peak": 50, "diffusion": 5, "strength": 3])
        let flashed = try render(fx, source)
        let near = 32 * width + 59, far = 32 * width + 32
        XCTAssertEqual(flashed[near].w, flashed[far].w)
        XCTAssertGreaterThan(flashed[near].x, flashed[far].x + 0.08)
        XCTAssertEqual(flashed[32 * width + 15], .zero)
        fx.params["strength"] = .number(Animated(0))
        let unlit = try render(fx, source)
        XCTAssertEqual(unlit[near].w, flashed[near].w)
        XCTAssertEqual(Double(unlit[near].x) / Double(unlit[near].w), 0.1, accuracy: 0.001)
        XCTAssertLessThan(unlit[near].x, flashed[near].x)
    }

    func testBothEndpointsPremultiplicationAndReverseSeekAfterReopen() throws {
        let source = plate { x, y in
            let alpha: Float = [0, 0.25, 0.625][(x / 9 + y / 8) % 3]
            return SIMD4(0.7 * alpha, 0.26 * alpha, Float(x) / 96 * alpha, alpha)
        }
        let clear = plate { _, _ in .zero }
        for name in EffectRegistry.cutBenchKernels { XCTAssertTrue(EffectGPU.kernels.contains(name)) }
        for definition in EffectRegistry.cutBench {
            var track = Animated(0.0)
            track.keyframes = [Keyframe(time: 0, value: 0), Keyframe(time: 1, value: 100)]
            var fx = definition.makeInstance()
            fx.params["progress"] = .number(track)
            let saved = try JSONDecoder().decode(EffectInstance.self, from: JSONEncoder().encode(fx))
            XCTAssertTrue(try render(saved, source, time: 0) == source, definition.name)
            XCTAssertTrue(try render(saved, source, time: 1) == clear, definition.name)
            XCTAssertTrue(try render(saved, clear, time: 0.5) == clear, definition.name)
            let middle = try render(saved, source, time: 0.25)
            XCTAssertTrue(middle != source && middle != clear, definition.name)
            let later = try render(saved, source, time: 0.75)
            XCTAssertTrue(middle != later, definition.name)
            XCTAssertTrue(try render(saved, source, time: 0.25) == middle, definition.name)
            for image in [middle, later] {
                XCTAssertTrue(image.allSatisfy { pixel in
                    let alpha = Float(pixel.w)
                    return alpha.isFinite && alpha >= 0 && alpha < 0.627 && (0..<3).allSatisfy {
                        let v = Float(pixel[$0])
                        return v.isFinite && v >= 0 && v <= alpha + 0.001
                    }
                }, definition.name)
            }
            fx.params["direction"] = .choice(1)
            XCTAssertTrue(try render(fx, source, time: 0.75) == middle, definition.name)
            XCTAssertTrue(try render(fx, source, time: 0) == clear, definition.name)
            XCTAssertTrue(try render(fx, source, time: 1) == source, definition.name)
            fx.params["ease"] = .choice(2)
            XCTAssertTrue(try render(fx, source, time: 0.5) == render(saved, source, time: 0.125),
                          definition.name)
        }
    }

    func testReopenedTimelineRevealsTheRealIncomingShotAtTheCut() throws {
        let gpu = try renderer()
        var project = Project.new(name: "Cut study", width: 128, height: 96, fps: 30, duration: 2)
        var next = project.makeLayer(name: "Incoming", content: .solid, size: Vec2(128, 96))
        next.fill = Animated(RGBA(0.12, 0.3, 0.9))
        var first = project.makeLayer(name: "Outgoing", content: .solid, size: Vec2(128, 96))
        first.fill = Animated(RGBA(0.9, 0.25, 0.09))
        func frame(_ p: Project, _ time: Double) throws -> [UInt8] {
            try XCTUnwrap(gpu.renderPixels(project: p, time: time, mediaURL: { URL(fileURLWithPath: $0) })).rgba
        }
        project.layers = [next]
        let incoming = try frame(project, 1)
        project.layers = [first, next]
        let outgoing = try frame(project, 0)
        for definition in EffectRegistry.cutBench {
            var fx = definition.makeInstance()
            var progress = Animated(0.0)
            progress.keyframes = [Keyframe(time: 0, value: 0), Keyframe(time: 1, value: 100)]
            fx.params["progress"] = .number(progress)
            project.layers[0].effects = [fx]
            let saved = try JSONDecoder().decode(Project.self, from: JSONEncoder().encode(project))
            let mid = try frame(saved, 0.5)
            XCTAssertTrue(mid != incoming && mid != outgoing, definition.name)
            XCTAssertTrue(try frame(saved, 1) == incoming, definition.name)
            let start = try frame(saved, 0)
            XCTAssertEqual(start.count, outgoing.count)
            XCTAssertTrue(zip(start, outgoing).allSatisfy { abs(Int($0.0) - Int($0.1)) <= 1 }, definition.name)
            XCTAssertTrue(try frame(saved, 0.5) == mid, definition.name)
        }
    }

    func testBrowserAnimatesOnlyTheOutgoingShot() throws {
        for definition in EffectRegistry.cutBench {
            let candidate = definition.makeInstance()
            var project = try XCTUnwrap(EffectRegistry.cutBenchPreview(candidate))
            XCTAssertEqual(project.layers.count, 2)
            let incoming = project.layers[1].effects
            EffectThumbnails.animateReveal(&project, definition: definition)
            let outgoing = try XCTUnwrap(project.layers.first?.effects.first)
            XCTAssertEqual(outgoing.number("progress", 0.1), 0, accuracy: 0.001)
            XCTAssertEqual(outgoing.number("progress", 0.1 + 13.0 / 24), 50, accuracy: 0.001)
            XCTAssertEqual(outgoing.number("progress", 0.1 + 13.0 / 12), 100, accuracy: 0.001)
            XCTAssertEqual(candidate.number("progress", 0), 50)
            XCTAssertEqual(project.layers[1].effects, incoming)
        }
    }
}
