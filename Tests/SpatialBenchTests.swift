import Metal
import XCTest
@testable import AWIeffect

final class SpatialBenchTests: XCTestCase {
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
                       time: Double = 0, unit: Double = 1,
                       origin: SIMD2<Double>? = nil, size: SIMD2<Double>? = nil) throws -> [Float16] {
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
                                unit: unit, pool: r.makePool(), reference: try reference.map(texture),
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

    private func settings(_ def: EffectDefinition, _ values: [String: Double]) -> EffectInstance {
        var effect = def.makeInstance()
        for (key, value) in values { effect.params[key] = .number(Animated(value)) }
        return effect
    }

    func testHoldoutRespectsLayerOriginSlopesAndPartialOccluders() throws {
        let ink = SIMD4<Float>(0.5, 0.25, 0.125, 0.5)
        let source = plate { _, _ in ink }
        let mid = plate { _, _ in SIMD4(0.5, 0.5, 0.5, 1) }
        var effect = settings(EffectRegistry.depthHoldout, ["plane": 50, "slopeX": 100, "feather": 0])
        func draw() throws -> [Float16] {
            try apply(effect, source, plate: mid, origin: SIMD2(16, 8), size: SIMD2(80, 64))
        }
        // Layer center x=56, independent of the enclosing 128 px buffer.
        let across = try draw()
        check(read(across, 55, 40), .zero)
        check(read(across, 56, 40), ink)
        effect.params["slopeX"] = .number(Animated(0))
        effect.params["slopeY"] = .number(Animated(100))
        let down = try draw()
        check(read(down, 56, 39), .zero)
        check(read(down, 56, 40), ink)
        effect = settings(EffectRegistry.depthHoldout, ["plane": 50, "feather": 4])
        check(read(try draw(), 56, 40), ink * 0.5)
        let reference = plate { _, _ in SIMD4(repeating: 0.25) }
        check(read(try apply(effect, source, plate: reference), 50, 32), ink * 0.75)
        effect.params["invert"] = .toggle(true)
        check(read(try apply(effect, source, plate: reference), 50, 32), ink)
        effect.params["mode"] = .choice(1)
        check(read(try draw(), 50, 32), SIMD4(0.25, 0.25, 0.25, 0.5))
    }

    func testFocusRackRejectsForeignDepthBeforeFilteringColor() throws {
        let source = plate { x, _ in
            if x == 20 || x == 96 { return SIMD4(repeating: 1) }
            return x < 64 ? SIMD4(1, 0, 0, 1) : SIMD4(0, 1, 0, 1)
        }
        let ref = plate { x, _ in
            let z: Float = x < 64 ? 0.75 : 0.25
            return SIMD4(z, z, z, 1)
        }
        var effect = settings(EffectRegistry.depthDefocus, ["focus": 25, "band": 0, "radius": 16])
        let far = try apply(effect, source, plate: ref)
        check(read(far, 63, 40), SIMD4(1, 0, 0, 1))
        check(read(far, 64, 40), SIMD4(0, 1, 0, 1))
        check(read(far, 96, 40), SIMD4(repeating: 1))
        XCTAssertLessThan(read(far, 20, 40).z, 0.2)
        let small = try apply(effect, source, plate: ref, unit: 0.5)
        XCTAssertGreaterThan(read(small, 20, 40).z, read(far, 20, 40).z * 1.7)
        effect.params["tolerance"] = .number(Animated(100))
        let soft = try apply(effect, source, plate: ref)
        XCTAssertGreaterThan(read(soft, 63, 40).y, 0.25)
        effect.params["invert"] = .toggle(true)
        let near = try apply(effect, source, plate: ref)
        check(read(near, 20, 40), SIMD4(repeating: 1))
        XCTAssertLessThan(read(near, 96, 40).z, 0.2)
        effect.params["focus"] = .number(Animated(50))
        effect.params["band"] = .number(Animated(30))
        XCTAssertTrue(try apply(effect, source, plate: ref) == source)
    }

    func testParallaxChoosesFrontIntersectionAndPinsSelectedDepth() throws {
        let red = SIMD4<Float>(1, 0, 0, 1)
        let source = plate { x, y in
            if x == 36 && y == 40 { return red }
            if x == 60 && y == 40 { return SIMD4(0, 1, 0, 1) }
            return SIMD4(0, 0, 0, 1)
        }
        var effect = settings(EffectRegistry.reliefParallax, ["travel": 32, "pin": 50])
        let map = plate { x, _ in
            let depth: Float = (30...42).contains(x) ? 1 : 0.25
            return SIMD4(depth, depth, depth, 1)
        }
        // Near red moves +16, far green moves -8. Both reach x=52.
        check(read(try apply(effect, source, plate: map), 52, 40), red)
        let flat = plate { _, _ in SIMD4(0.75, 0.75, 0.75, 1) }
        check(read(try apply(effect, source, plate: flat), 44, 40), red)
        check(read(try apply(effect, source, plate: flat, unit: 0.5), 40, 40), red)
        effect.params["angle"] = .number(Animated(90))
        check(read(try apply(effect, source, plate: flat), 36, 48), red)
        effect.params["invert"] = .toggle(true)
        check(read(try apply(effect, source, plate: flat), 36, 32), red)
        effect.params["pin"] = .number(Animated(25))
        XCTAssertTrue(try apply(effect, source, plate: flat) == source)
    }

    func testNormalConeDecodesPremultipliedVectorsAndGreenConvention() throws {
        let ink = SIMD4<Float>(0.5, 0.25, 0.125, 0.5)
        let source = plate { _, _ in ink }
        let guide = plate { x, _ in
            switch x / 32 {
            case 0: return SIMD4(0.5, 1, 0.5, 1)
            case 1: return SIMD4(0.5, 0, 0.5, 1)
            case 2: return SIMD4(0.25, 0.25, 0.5, 0.5)
            default: return SIMD4(0.5, 0.5, 0.5, 1)
            }
        }
        var effect = settings(EffectRegistry.normalSelector, ["tilt": 90, "azimuth": 90, "cone": 20])
        let up = try apply(effect, source, plate: guide)
        check(read(up, 8, 32), ink)
        check(read(up, 40, 32), .zero)
        check(read(up, 72, 32), ink * 0.5)
        check(read(up, 104, 32), ink)
        effect.params["flipY"] = .toggle(true)
        let down = try apply(effect, source, plate: guide)
        check(read(down, 8, 32), .zero)
        check(read(down, 40, 32), ink)
        effect.params["tilt"] = .number(Animated(0))
        check(read(try apply(effect, source, plate: guide), 72, 32), ink)
        effect.params["mode"] = .choice(1)
        check(read(try apply(effect, source, plate: guide), 72, 32), ink * 0.5)
        effect.params["mode"] = .choice(2)
        check(read(try apply(effect, source, plate: guide), 8, 32), SIMD4(0, 0, 0, 0.5))
    }

    func testVelocityCentroidPhaseIsolationAndEightBitNeutral() throws {
        let point = plate { x, y in x == 50 && y == 40 ? SIMD4(repeating: 1) : SIMD4(0, 0, 0, 1) }
        var effect = settings(EffectRegistry.velocityBlur, ["speed": 32, "shutter": 180, "phase": 0])
        let still = plate { _, _ in SIMD4(128.0 / 255, 127.0 / 255, 0, 1) }
        XCTAssertTrue(try apply(effect, point, plate: still) == point)
        func centroid(vertical: Bool = false) throws -> Double {
            let ref = plate { _, _ in vertical ? SIMD4(0.5, 1, 0, 1) : SIMD4(1, 0.5, 0, 1) }
            let frame = try apply(effect, point, plate: ref)
            var mass = 0.0, moment = 0.0
            for k in 0..<(vertical ? height : width) {
                let value = Double(read(frame, vertical ? 50 : k, vertical ? k : 40).x)
                mass += value
                moment += value * Double(k)
            }
            XCTAssertEqual(mass, 1, accuracy: 0.003)
            return moment / max(1e-8, mass)
        }
        XCTAssertEqual(try centroid(), 50, accuracy: 0.01)
        effect.params["phase"] = .number(Animated(50))
        XCTAssertEqual(try centroid(), 58, accuracy: 0.01)
        XCTAssertEqual(try centroid(vertical: true), 48, accuracy: 0.01)
        effect.params["flipY"] = .toggle(true)
        XCTAssertEqual(try centroid(vertical: true), 32, accuracy: 0.01)
        let crossing = plate { x, _ in x < 64 ? SIMD4(1, 0, 0, 1) : SIMD4(0, 1, 0, 1) }
        let speeds = plate { x, _ in SIMD4(x < 64 ? 1 : 0.5, 0.5, 0, 1) }
        effect.params["phase"] = .number(Animated(0))
        effect.params["isolation"] = .number(Animated(0))
        let blurred = try apply(effect, crossing, plate: speeds)
        effect.params["isolation"] = .number(Animated(100))
        let guarded = try apply(effect, crossing, plate: speeds)
        XCTAssertGreaterThan(read(blurred, 63, 32).y - read(guarded, 63, 32).y, 0.3)
        check(read(guarded, 64, 32), SIMD4(0, 1, 0, 1))
    }

    func testGuideRequirementsMatteSafetyAndExactReverseSeekAfterRoundTrip() throws {
        XCTAssertTrue(EffectRegistry.spatialBenchReferenceIDs.isSubset(of: EffectRegistry.layerRefIDs))
        for name in EffectRegistry.spatialBenchKernels { XCTAssertTrue(EffectGPU.kernels.contains(name)) }
        let strand = plate { x, y in
            let a: Float = [0, 0.25, 0.625, 1][(x + y / 3) % 4]
            return SIMD4(a * Float(x % 11) / 10, a * Float(y % 7) / 6, 0, a)
        }
        let clear = plate { _, _ in .zero }
        for def in EffectRegistry.spatialBench {
            var effect = def.makeInstance()
            var amount = Animated(0.0)
            amount.keyframes = [Keyframe(time: 0, value: 0), Keyframe(time: 1, value: 100)]
            effect.params["amount"] = .number(amount)
            let saved = try JSONDecoder().decode(EffectInstance.self, from: JSONEncoder().encode(effect))
            let normal = def.id == EffectRegistry.normalSelector.id
            let ref = plate { _, _ in normal ? SIMD4(0, 0.5, 0.5, 1) : SIMD4(0.875, 0.875, 0.875, 1) }
            XCTAssertTrue(try apply(saved, strand, time: 1) == strand, def.name)
            XCTAssertTrue(try apply(saved, strand, plate: clear, time: 1) == strand, def.name)
            XCTAssertTrue(try apply(saved, clear, plate: ref, time: 1) == clear, def.name)
            XCTAssertTrue(try apply(saved, strand, plate: ref, time: 0) == strand, def.name)
            let middle = try apply(saved, strand, plate: ref, time: 0.5)
            let end = try apply(saved, strand, plate: ref, time: 1)
            XCTAssertTrue(middle != end && end != strand, def.name)
            XCTAssertTrue(try apply(saved, strand, plate: ref, time: 0.5) == middle, def.name)
            XCTAssertTrue(middle.indices.allSatisfy {
                abs(Float(middle[$0]) - (Float(end[$0]) + Float(strand[$0])) * 0.5) < 0.001
            }, def.name)
            if def.category != .keying {
                XCTAssertTrue(stride(from: 3, to: strand.count, by: 4).allSatisfy { end[$0] == strand[$0] })
            }
        }
    }

    func testLinkedPrecompGuidesWorkOnArtworkAndAdjustmentAndDetachCleanly() throws {
        let r = try renderer()
        func frame(_ p: Project) throws -> [UInt8] {
            try XCTUnwrap(r.renderInspectorPixels(project: p, time: 0.3, renderScale: 0.5,
                                                   mediaURL: { URL(fileURLWithPath: $0) })).rgba
        }
        for def in EffectRegistry.spatialBench {
            let original = def.makeInstance()
            let demo = try XCTUnwrap(EffectRegistry.spatialBenchPreview(original))
            XCTAssertNil(original.text?["layer"])
            XCTAssertFalse(try XCTUnwrap(demo.layers.last).isVisible)
            for adjustment in [false, true] {
                var p = demo
                if adjustment {
                    var layer = p.makeLayer(name: "Map", content: .adjustment, size: Vec2(360, 360))
                    layer.effects = p.layers[0].effects
                    p.layers[0].effects = []
                    p.layers.insert(layer, at: 0)
                }
                let linked = try frame(p)
                let guide = p.layers.removeLast()
                let missing = try frame(p)
                XCTAssertTrue(linked != missing, def.name)
                p.layers.append(guide)
                p.layers[0].effects[0].params["amount"] = .number(Animated(0))
                XCTAssertTrue(try frame(p) == missing, def.name)
            }
        }
    }
}
