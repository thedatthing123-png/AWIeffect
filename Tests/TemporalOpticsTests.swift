import Metal
import UIKit
import XCTest
@testable import AWIeffect

final class TemporalOpticsTests: XCTestCase {
    private let width = 192
    private let height = 128

    private func renderer() throws -> Renderer {
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("Metal unavailable") }
        return try XCTUnwrap(Renderer.shared)
    }

    private func plate(_ color: (Int, Int) -> SIMD4<Float>) -> [Float16] {
        var result = [Float16]()
        result.reserveCapacity(width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let c = color(x, y)
                for index in 0..<4 { result.append(Float16(c[index])) }
            }
        }
        return result
    }

    private func render(_ effect: EffectInstance, _ input: [Float16], time: Double = 0,
                        origin: SIMD2<Double>? = nil, size: SIMD2<Double>? = nil) throws -> [Float16] {
        let r = try renderer()
        let definition = try XCTUnwrap(EffectRegistry.definition(effect.typeID))
        guard case .pixels(let encode) = definition.stage else { throw RenderError.pipeline(definition.name) }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: width,
                                                                  height: height, mipmapped: false)
        descriptor.storageMode = .shared
        descriptor.usage = [.shaderRead, .shaderWrite]
        let texture = try XCTUnwrap(r.device.makeTexture(descriptor: descriptor))
        input.withUnsafeBytes {
            texture.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0,
                            withBytes: $0.baseAddress!, bytesPerRow: width * 8)
        }
        let cb = try XCTUnwrap(r.queue.makeCommandBuffer())
        let ctx = EffectContext(gpu: r.fx, cb: cb, input: texture, effect: effect, time: time,
                                unit: 1, pool: r.makePool(), layerPixels: size, layerPixelOrigin: origin)
        let output = encode(ctx)
        let bytes = try XCTUnwrap(r.device.makeBuffer(length: input.count * 2, options: .storageModeShared))
        let copy = try XCTUnwrap(cb.makeBlitCommandEncoder())
        copy.copy(from: output, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
                  sourceSize: MTLSize(width: width, height: height, depth: 1), to: bytes, destinationOffset: 0,
                  destinationBytesPerRow: width * 8, destinationBytesPerImage: width * height * 8)
        copy.endEncoding()
        cb.commit()
        cb.waitUntilCompleted()
        XCTAssertEqual(cb.status, .completed, cb.error?.localizedDescription ?? definition.name)
        XCTAssertNil(r.fx.failure(for: cb))
        XCTAssertFalse(ctx.pool.allocationFailed)
        return Array(UnsafeBufferPointer(start: bytes.contents().assumingMemoryBound(to: Float16.self), count: input.count))
    }

    func testGratingSplitsWhiteLightIntoOpposedSpectraWithRedFurthestFromSource() throws {
        let source = plate { x, y in
            let v: Float = (abs(x - 96) <= 1 && abs(y - 64) <= 1) ? 1 : 0
            return SIMD4(v, v, v, 1)
        }
        var fx = EffectRegistry.diffractionGrating.makeInstance()
        let split = try render(fx, source)
        func centroid(_ side: Int, _ channel: Int) -> Double {
            var mass = 0.0, sum = 0.0
            for distance in 8...48 {
                let value = Double(split[(64 * width + 96 + side * distance) * 4 + channel])
                mass += value
                sum += Double(distance) * value
            }
            XCTAssertGreaterThan(mass, 0.05)
            return sum / max(1e-9, mass)
        }
        for sign in [-1, 1] {
            XCTAssertGreaterThan(centroid(sign, 0), centroid(sign, 1) + 2)
            XCTAssertGreaterThan(centroid(sign, 1), centroid(sign, 2) + 2)
        }
        XCTAssertEqual(centroid(-1, 0), centroid(1, 0), accuracy: 0.02)
        fx.params["threshold"] = .number(Animated(100))
        XCTAssertTrue(try render(fx, source) == source)
        fx.params["threshold"] = .number(Animated(42))
        fx.params["axis"] = .number(Animated(90))
        let rotated = try render(fx, source)
        XCTAssertGreaterThan(Float(rotated[((64 + 25) * width + 96) * 4 + 1]), 0.01)
        XCTAssertEqual(rotated[(64 * width + 96 + 25) * 4 + 1], 0)
    }

    func testShutterReadsOppositeRowsAtDifferentPosesAndSeeksWithoutHistory() throws {
        let source = plate { x, _ in SIMD4(x == 96 ? 1 : 0, 0, 0, 1) }
        var fx = EffectRegistry.rollingShutter.makeInstance()
        for (key, value) in ["readout": 1.0, "roll": 0, "travel": 18, "exposure": 0, "speed": 0] {
            fx.params[key] = .number(Animated(value))
        }
        let still = try render(fx, source)
        XCTAssertGreaterThan(Float(still[(32 * width + 78) * 4]), 0.95)
        XCTAssertGreaterThan(Float(still[(96 * width + 114) * 4]), 0.95)
        XCTAssertTrue(try render(fx, source, time: 1.75) == still)
        fx.params["readout"] = .number(Animated(-1))
        XCTAssertGreaterThan(Float(try render(fx, source)[(32 * width + 114) * 4]), 0.95)
        fx.params["speed"] = .number(Animated(-1))
        let backward = try render(fx, source, time: 0.25)
        XCTAssertTrue(try render(fx, source, time: 0.5) != backward)
        XCTAssertTrue(try render(fx, source, time: 0.25) == backward)
        XCTAssertTrue(try render(fx, source, time: 1.25) == backward)
        fx.params["speed"] = .number(Animated(1))
        let forward = try render(fx, source, time: 0.75)
        for i in stride(from: 0, to: forward.count, by: 4) {
            if abs(Float(forward[i]) - Float(backward[i])) > 0.002 {
                return XCTFail("Reverse playback changed the shutter pose")
            }
        }
    }

    func testStressFollowsSubpixelArtworkCenterAndCrossedPolarizerExtinction() throws {
        let source = plate { _, _ in SIMD4(1, 1, 1, 1) }
        var fx = EffectRegistry.photoelasticStress.makeInstance()
        fx.params["axis"] = .number(Animated(0))
        fx.params["polarizer"] = .number(Animated(0))
        fx.params["mix"] = .number(Animated(100))
        let origin = SIMD2(1.5, 4.5), size = SIMD2(176.0, 112.0)
        let dark = try render(fx, source, origin: origin, size: size)
        let center = (60 * width + 89) * 4
        XCTAssertEqual(Float(dark[center]), 0.12, accuracy: 0.002)
        fx.params["polarizer"] = .number(Animated(45))
        let bright = try render(fx, source, origin: origin, size: size)
        let channels = (0..<3).map { Float(bright[center + $0]) }
        XCTAssertGreaterThan((channels.max() ?? 0) - (channels.min() ?? 0), 0.2)
        let translated = try render(fx, source, origin: origin + SIMD2(10, 2), size: size)
        for y in stride(from: 9, to: 110, by: 7) {
            for x in stride(from: 10, to: 170, by: 9) {
                let a = (y * width + x) * 4
                let b = ((y + 2) * width + x + 10) * 4
                XCTAssertEqual(bright[a], translated[b])
            }
        }
        fx.params["load"] = .number(Animated(0))
        XCTAssertTrue(try render(fx, source) == source)
    }

    func testBokehClipsTheRadialPupilOnlyAwayFromTheOpticalCenter() throws {
        let source = plate { x, y in
            let dx = min(abs(x - 96), abs(x - 160))
            let v: Float = dx * dx + (y - 64) * (y - 64) <= 4 ? 1 : 0
            return SIMD4(v, v, v, 1)
        }
        var fx = EffectRegistry.catEyeBokeh.makeInstance()
        fx.params["radius"] = .number(Animated(14))
        fx.params["clip"] = .number(Animated(90))
        fx.params["highlights"] = .number(Animated(0))
        func aspect(_ image: [Float16], _ center: Int) -> Double {
            var xx = 0.0, yy = 0.0
            for y in -20...20 {
                for x in -20...20 {
                    let weight = Double(image[((64 + y) * width + center + x) * 4])
                    xx += Double(x * x) * weight
                    yy += Double(y * y) * weight
                }
            }
            XCTAssertGreaterThan(xx, 0)
            return sqrt(yy / max(1e-9, xx))
        }
        let image = try render(fx, source)
        XCTAssertEqual(aspect(image, 96), 1, accuracy: 0.12)
        XCTAssertGreaterThan(aspect(image, 160), 1.7)
        fx.params["center"] = .point(Animated(Vec2(160.5 / 192, 64.5 / 128)))
        let moved = try render(fx, source)
        XCTAssertEqual(aspect(moved, 160), 1, accuracy: 0.12)
        XCTAssertGreaterThan(aspect(moved, 96), 1.7)
    }

    func testFractionalMatteThinStrandsBlankAndNeutralSettingsStayIntact() throws {
        let source = plate { x, y in
            let strand = (x + y / 3) % 9
            let alpha: Float = strand == 0 ? 0.125 : (strand == 1 ? 0.8 : 0)
            return SIMD4(Float(x) / 192 * alpha, Float(y) / 128 * alpha, alpha, alpha)
        }
        let empty = plate { _, _ in .zero }
        for def in EffectRegistry.temporalOptics {
            var fx = def.makeInstance()
            let output = try render(fx, source)
            XCTAssertTrue(output.allSatisfy { $0.isFinite }, def.name)
            XCTAssertTrue(stride(from: 3, to: output.count, by: 4).allSatisfy { index in
                guard output[index] == source[index] else { return false }
                return source[index] > 0 || output[(index - 3)...index].allSatisfy { $0 == 0 }
            }, def.name)
            XCTAssertTrue(try render(fx, empty) == empty, def.name)
            fx.params["mix"] = .number(Animated(0))
            XCTAssertTrue(try render(fx, source) == source, def.name)
        }
    }

    private func nightTitle(_ effect: EffectInstance) -> Project {
        var art = Project.new(name: "Station sign", width: 320, height: 180, fps: 30, duration: 2,
                              background: RGBA(0.018, 0.027, 0.085))
        var title = art.makeLayer(name: "Title", content: .text, size: Vec2(250, 64))
        title.text = TextData(string: "ORBIT", fontSize: 52)
        title.text?.fontName = "HelveticaNeue-Bold"
        title.text?.fill = Animated(.white)
        art.layers = [title]
        for index in 0..<16 {
            let size = Double((index % 4) * 2 + 4)
            var light = art.makeLayer(name: "Lamp \(index)", content: .shape(.ellipse), size: Vec2(size, size))
            light.transform.position = Animated(Vec2(18 + 40 * Double(index % 8), index < 8 ? 24 : 156))
            light.fill = Animated(index % 2 == 0 ? RGBA(1, 0.8, 0.4) : RGBA(0.4, 0.85, 1))
            art.layers.append(light)
        }
        var p = Project.new(name: "Night train", width: 352, height: 208, fps: 30, duration: 2)
        p.precomps = [art]
        var nested = p.makeLayer(name: art.name, content: .precomp(id: art.id), size: Vec2(320, 180))
        nested.transform.position = Animated(Vec2(168, 96))
        var lens = p.makeLayer(name: "Lens", content: .adjustment, size: Vec2(352, 208))
        lens.effects = [effect]
        p.layers = [lens, nested]
        return p
    }

    @MainActor
    func testKeyedAdjustmentOverNestedTitleReopensSeeksAndMatchesExportedStill() throws {
        let r = try renderer()
        let media: (String) -> URL = { URL(fileURLWithPath: $0) }
        let folder = URL(fileURLWithPath: "/tmp/awi-authoring/temporal-optics", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let cases: [(EffectDefinition, String, Double, Double)] = [
            (EffectRegistry.diffractionGrating, "axis", 0, 82),
            (EffectRegistry.rollingShutter, "readout", -1, 1.5),
            (EffectRegistry.photoelasticStress, "load", 12, 76),
            (EffectRegistry.catEyeBokeh, "radius", 2, 16)
        ]
        for (definition, parameter, start, end) in cases {
            var effect = definition.makeInstance()
            var curve = Animated(start)
            curve.keyframes = [Keyframe(time: 0, value: start), Keyframe(time: 1, value: end)]
            effect.params[parameter] = .number(curve)
            let project = nightTitle(effect)
            let data = try JSONEncoder().encode(project)
            let restored = try JSONDecoder().decode(Project.self, from: data)
            XCTAssertEqual(restored.layers.first?.effects.first, effect)
            func frame(_ project: Project, _ time: Double) throws -> Data {
                let image = try XCTUnwrap(r.renderInspectorImage(project: project, time: time,
                                                                 renderScale: 1, mediaURL: media))
                return try XCTUnwrap(image.pngData())
            }
            let original = try frame(project, 0.5)
            let first = try frame(restored, 0)
            let last = try frame(restored, 1)
            XCTAssertNotEqual(first, last, definition.name)
            XCTAssertEqual(try frame(restored, 0.5), original, definition.name)
            let url = try Exporter.renderFrame(project: restored, time: 0.5, scale: 1, format: .png, mediaURL: media)
            defer { try? FileManager.default.removeItem(at: url) }
            let exported = try Data(contentsOf: url)
            XCTAssertEqual(exported, original, definition.name)
            for (index, image) in [first, exported, last].enumerated() {
                try image.write(to: folder.appendingPathComponent("\(definition.id)-\(index).png"), options: .atomic)
            }
        }
    }
}
