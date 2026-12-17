import Metal
import XCTest
@testable import AWIeffect

final class GlassLabTests: XCTestCase {
    private typealias Pixel = SIMD4<Float16>
    private let width = 192, height = 128
    private let black = Pixel(0, 0, 0, 1)
    private let white = Pixel(repeating: 1)

    private func image(_ value: (Int, Int) -> Pixel) -> [Pixel] {
        (0..<(width * height)).map { value($0 % width, $0 / width) }
    }

    private func controls(_ definition: EffectDefinition, _ values: [String: Double]) -> EffectInstance {
        var result = definition.makeInstance()
        for (key, value) in values { result.params[key] = .number(Animated(value)) }
        return result
    }

    private func render(_ effect: EffectInstance, _ input: [Pixel], time: Double = 0, unit: Double = 1,
                        origin: SIMD2<Double>? = nil, size: SIMD2<Double>? = nil) throws -> [Pixel] {
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("Metal unavailable") }
        let renderer = try XCTUnwrap(Renderer.shared)
        let definition = try XCTUnwrap(EffectRegistry.definition(effect.typeID))
        guard case .pixels(let encode) = definition.stage else { throw RenderError.pipeline(definition.name) }
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: width,
                                                            height: height, mipmapped: false)
        desc.storageMode = .shared
        desc.usage = [.shaderRead, .shaderWrite]
        let source = try XCTUnwrap(renderer.device.makeTexture(descriptor: desc))
        let stride = MemoryLayout<Pixel>.stride
        input.withUnsafeBytes {
            source.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0,
                           withBytes: $0.baseAddress!, bytesPerRow: width * stride)
        }
        let cb = try XCTUnwrap(renderer.queue.makeCommandBuffer())
        let ctx = EffectContext(gpu: renderer.fx, cb: cb, input: source, effect: effect, time: time,
                                unit: unit, pool: renderer.makePool(), layerPixels: size, layerPixelOrigin: origin)
        let texture = encode(ctx)
        let count = input.count * stride
        let data = try XCTUnwrap(renderer.device.makeBuffer(length: count, options: .storageModeShared))
        let copy = try XCTUnwrap(cb.makeBlitCommandEncoder())
        copy.copy(from: texture, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
                  sourceSize: MTLSize(width: width, height: height, depth: 1), to: data, destinationOffset: 0,
                  destinationBytesPerRow: width * stride, destinationBytesPerImage: count)
        copy.endEncoding()
        cb.commit()
        cb.waitUntilCompleted()
        XCTAssertEqual(cb.status, .completed, cb.error?.localizedDescription ?? definition.name)
        XCTAssertNil(renderer.fx.failure(for: cb))
        XCTAssertFalse(ctx.pool.allocationFailed)
        return Array(UnsafeBufferPointer(start: data.contents().assumingMemoryBound(to: Pixel.self), count: input.count))
    }

    func testFissureRefractsBothFacesAndRevealsTheSameCurve() throws {
        let plate = image { x, y in Pixel(Float16(x) / 192, Float16(y) / 128, 0, 1) }
        var fx = controls(EffectRegistry.glassFissure, ["spread": 12, "slip": 0, "glint": 0,
                                                        "width": 18, "bend": 0, "progress": 50])
        fx.params["start"] = .point(Animated(Vec2(0.125, 0.5)))
        fx.params["end"] = .point(Animated(Vec2(0.875, 0.5)))
        func frame() throws -> [Pixel] {
            try render(fx, plate, origin: SIMD2(16, 16), size: SIMD2(160, 96))
        }
        let half = try frame()
        let above = 60 * width + 66, below = 67 * width + 66, ahead = 67 * width + 120
        XCTAssertLessThan(Float(half[above].y), Float(plate[above].y) - 0.05)
        XCTAssertGreaterThan(Float(half[below].y), Float(plate[below].y) + 0.05)
        XCTAssertEqual(half[ahead], plate[ahead])
        fx.params["progress"] = .number(Animated(100))
        let full = try frame()
        XCTAssertEqual(full[above], half[above])
        XCTAssertNotEqual(full[ahead], plate[ahead])
        XCTAssertEqual(full[20 * width + 66], plate[20 * width + 66])
        fx.params["end"] = fx.params["start"]
        XCTAssertTrue(try frame() == plate)
    }

    func testDoveRotationDoublesAroundFractionallyPaddedCenter() throws {
        let plate = image { x, y in (x == 104 && y == 50) || (x == 3 && y == 3) ? white : black }
        for (angle, x, y) in [(0, 104, 60), (45, 89, 65), (90, 84, 50), (180, 104, 60)] {
            let fx = controls(EffectRegistry.dovePrism, ["angle": Double(angle), "feather": 0])
            // The actual optical center is (94.5, 55.5), distinct from the texture center.
            let frame = try render(fx, plate, origin: SIMD2(0.5, 7.5), size: SIMD2(188, 96))
            XCTAssertGreaterThan(Float(frame[y * width + x].x), 0.99)
            XCTAssertEqual(frame[50 * width + 104], black)
            XCTAssertEqual(frame[3 * width + 3], white)
        }
    }

    func testCalciteConservesBeamPowerAndOpticalDelaySeparatesColors() throws {
        let plate = image { x, y in x == 60 && y == 64 ? white : black }
        var fx = controls(EffectRegistry.calciteDisplacer, ["distance": 16, "axis": 0, "analyzer": 30, "delay": 0])
        let split = try render(fx, plate)
        XCTAssertEqual(Float(split[64 * width + 60].x), 0.75, accuracy: 0.001)
        XCTAssertEqual(Float(split[64 * width + 76].x), 0.25, accuracy: 0.001)
        fx.params["axis"] = .number(Animated(90))
        let scaled = try render(fx, plate, unit: 0.5)
        XCTAssertEqual(Float(scaled[72 * width + 60].x), 0.25, accuracy: 0.001)
        fx.params["analyzer"] = .number(Animated(0))
        XCTAssertTrue(try render(fx, plate) == plate)
        fx.params["delay"] = .number(Animated(270))
        let colored = try render(fx, plate)
        let shifted = colored[80 * width + 60]
        XCTAssertGreaterThan(Float(shifted.y), Float(shifted.z) + 0.04)
        for c in 0..<3 {
            XCTAssertEqual(Float(shifted[c]) + Float(colored[64 * width + 60][c]), 1, accuracy: 0.001)
        }
    }

    func testAxiconRingsFollowScreenDistanceAndRejectDimEmitters() throws {
        let plate = image { x, y in abs(x - 96) <= 1 && abs(y - 64) <= 1 ? white : black }
        func radius(_ distance: Double) throws -> Double {
            let fx = controls(EffectRegistry.axiconHalo, ["distance": distance, "angle": 14, "width": 0, "threshold": 0])
            let out = try render(fx, plate)
            var sum = 0.0, weight = 0.0
            var quadrants = Array(repeating: 0.0, count: 4)
            for i in out.indices where plate[i] == black {
                let x = i % width - 96, y = i / width - 64
                let glow = Double(out[i].x)
                sum += hypot(Double(x), Double(y)) * glow
                weight += glow
                quadrants[(x < 0 ? 1 : 0) + (y < 0 ? 2 : 0)] += glow
            }
            XCTAssertTrue(quadrants.allSatisfy { $0 > 0.4 })
            return sum / max(weight, 1e-9)
        }
        let first = try radius(80)
        let angle = 14 * Double.pi / 180
        XCTAssertEqual(first, 80 * tan(asin(1.52 * sin(angle)) - angle), accuracy: 0.6)
        XCTAssertEqual(try radius(160), 2 * first, accuracy: 0.9)
        // Cross the full-size to reduced emitter-buffer boundary. A one-pixel
        // source must be thresholded before any subpixel averaging.
        let lamp = image { x, y in x == 94 && y == 65 ? white : black }
        func emitted(_ distance: Double) throws -> Double {
            let fx = controls(EffectRegistry.axiconHalo, ["distance": distance, "angle": 14, "threshold": 90,
                                                          "energy": 300, "width": 0])
            let frame = try render(fx, lamp)
            return frame.indices.reduce(0.0) { $0 + Double(frame[$1].x) - Double(lamp[$1].x) }
        }
        let near = try emitted(130)
        XCTAssertGreaterThan(near, 0.2)
        XCTAssertEqual(try emitted(140), near, accuracy: 0.04)
        let dim = image { _, _ in Pixel(0.2, 0.2, 0.2, 1) }
        XCTAssertTrue(try render(EffectRegistry.axiconHalo.makeInstance(), dim) == dim)
    }

    func testComaKeepsTheAxisSharpAndReversesTheTail() throws {
        let plate = image { x, y in (x == 96 || x == 152) && y == 64 ? white : black }
        func shift(_ amount: Double, _ aperture: Double) throws -> Double {
            var fx = controls(EffectRegistry.lensComa, ["amount": amount, "aperture": aperture])
            fx.params["center"] = .point(Animated(Vec2(96.5 / 192, 64.5 / 128)))
            let out = try render(fx, plate)
            XCTAssertEqual(out[64 * width + 96], white)
            var weight = 0.0, moment = 0.0
            for y in 44...84 {
                for x in 128...184 {
                    let value = Double(out[y * width + x].x)
                    weight += value
                    moment += value * Double(x - 152)
                }
            }
            XCTAssertGreaterThan(weight, 0.2)
            return moment / max(1e-9, weight)
        }
        let full = try shift(24, 100)
        XCTAssertGreaterThan(full, 2.5)
        XCTAssertLessThan(try shift(-24, 100), -2.5)
        XCTAssertLessThan(try shift(24, 50), 0.45 * full)
    }

    func testMatteIdentityAndSeekAfterRoundTrip() throws {
        let strands = image { x, y in
            let a: Float16 = [0, 0.125, 0.625, 1][(x + y / 2) % 4]
            return Pixel(a * Float16(x) / 192, a * Float16(y) / 128, a * 0.45, a)
        }
        let empty = image { _, _ in .zero }
        let textured = image { x, y in (x % 27 < 6 || y % 21 < 4) ? white : black }
        let cases: [(EffectDefinition, String, Double, Double)] = [
            (EffectRegistry.glassFissure, "progress", 0, 100),
            (EffectRegistry.dovePrism, "angle", 0, 43),
            (EffectRegistry.calciteDisplacer, "analyzer", 0, 90),
            (EffectRegistry.axiconHalo, "distance", 0, 100),
            (EffectRegistry.lensComa, "amount", -18, 18)
        ]
        XCTAssertEqual(Set(EffectRegistry.glassLab.map(\.id)), Set(cases.map { $0.0.id }))
        for (definition, key, first, last) in cases {
            var fx = definition.makeInstance()
            let output = try render(fx, strands)
            XCTAssertTrue(output.indices.allSatisfy { i in
                let c = output[i]
                return c.w == strands[i].w && c.x.isFinite && c.y.isFinite && c.z.isFinite &&
                    (c.w > 0 || c == .zero)
            }, definition.name)
            if definition.id != EffectRegistry.axiconHalo.id {
                // Only Axicon adds light. A transmission through an LDR plate
                // must never turn partial coverage into full-brightness RGB.
                XCTAssertTrue(output.allSatisfy {
                    min($0.x, $0.y, $0.z) >= 0 && max($0.x, $0.y, $0.z) <= $0.w + 0.001
                }, definition.name)
            }
            XCTAssertTrue(try render(fx, empty) == empty, definition.name)
            fx.params["mix"] = .number(Animated(0))
            XCTAssertTrue(try render(fx, strands) == strands, definition.name)
            fx = definition.makeInstance()
            var track = Animated(first)
            track.keyframes = [Keyframe(time: 0, value: first), Keyframe(time: 1, value: last)]
            fx.params[key] = .number(track)
            let reopened = try JSONDecoder().decode(EffectInstance.self, from: JSONEncoder().encode(fx))
            let a = try render(reopened, textured, time: 0)
            let b = try render(reopened, textured, time: 1)
            XCTAssertTrue(a != b, definition.name)
            XCTAssertTrue(try render(reopened, textured, time: 0) == a, definition.name)
            XCTAssertTrue(try render(reopened, textured, time: 0.35) == render(fx, textured, time: 0.35), definition.name)
        }
    }
}
