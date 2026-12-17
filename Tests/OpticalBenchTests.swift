import Metal
import XCTest
@testable import AWIeffect

final class OpticalBenchTests: XCTestCase {
    private typealias Pixel = SIMD4<Float16>
    private let width = 192, height = 128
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

    private func ramp() -> [Pixel] {
        image { x, y in
            let u = Float16((Double(x) + 0.5) / Double(width))
            let v = Float16((Double(y) + 0.5) / Double(height))
            return Pixel(u, v, 0.25, 1)
        }
    }

    func testPaniniInvertsTheHalfAngleAndPreservesVerticalLines() throws {
        let source = ramp()
        var fx = controls(EffectRegistry.paniniProjection, ["fov": 90, "compression": 100, "straighten": 0])
        func draw() throws -> [Pixel] {
            try render(fx, source, origin: SIMD2(0.5, 7.5), size: SIMD2(188, 96))
        }
        let frame = try draw()
        let index = 79 * width + 141
        // Halfway from the center to the right edge. At d=1 the Panini
        // horizontal coordinate is 2*tan(longitude/2).
        let fit = 2 / (1 + sqrt(2.0))
        let angle = 2 * atan(fit / 4)
        let u = tan(angle)
        let gain = 2 / (1 + hypot(1, u))
        XCTAssertEqual(Double(frame[index].x), (94.5 + 94 * u) / 192, accuracy: 0.001)
        XCTAssertEqual(Double(frame[index].y), (55.5 + 24 * fit / gain) / 128, accuracy: 0.001)
        XCTAssertEqual(frame[index].x, frame[29 * width + 141].x)
        XCTAssertEqual(frame[55 * width + 94], source[55 * width + 94])
        XCTAssertEqual(frame[0], source[0])
        fx.params["straighten"] = .number(Animated(100))
        let straight = try draw()
        XCTAssertEqual(straight[index].y, straight[79 * width + 94].y)
        fx.params["compression"] = .number(Animated(0))
        XCTAssertTrue(try draw() == source)
    }

    func testStereoUnpacksEachLayoutWithoutSamplingAcrossTheSeam() throws {
        let left = Pixel(1, 0.125, 0.5, 1), right = Pixel(0.25, 0.625, 0.875, 1)
        for layout in [0, 1] {
            // Put a white stripe at the center of an odd-sized pair.
            let packed = image { x, y in
                let offset = layout == 0 ? x - 95 : y - 63
                return offset == 0 ? white : (offset < 0 ? left : right)
            }
            var fx = controls(EffectRegistry.stereoAnaglyph, ["convergence": 0, "balance": 0])
            fx.params["layout"] = .choice(layout)
            func draw() throws -> [Pixel] {
                try render(fx, packed, origin: .zero, size: SIMD2(191, 127))
            }
            let decoded = try draw()
            for (x, y) in [(0, 0), (190, 126), (96, 64)] {
                XCTAssertEqual(decoded[y * width + x], Pixel(1, 0.625, 0.875, 1))
            }
            fx.params["swap"] = .toggle(true)
            let swapped = try draw()
            XCTAssertEqual(swapped[64 * width + 96], Pixel(0.25, 0.125, 0.5, 1))
            fx.params["swap"] = .toggle(false)
            fx.params["balance"] = .number(Animated(100))
            XCTAssertEqual(Double(try draw()[64 * width + 96].x), 0.2375, accuracy: 0.001)
        }
        let original = EffectRegistry.stereoAnaglyph.makeInstance()
        let preview = try XCTUnwrap(EffectRegistry.opticalBenchPreview(original))
        XCTAssertEqual(preview.layers.count, 3)
        XCTAssertEqual(preview.layers.first?.effects.first, original)
        XCTAssertEqual(preview.layers[1].transform.position.staticValue, Vec2(90, 180))
        XCTAssertEqual(preview.layers[2].transform.position.staticValue, Vec2(270, 180))
        XCTAssertNil(EffectRegistry.opticalBenchPreview(EffectRegistry.paniniProjection.makeInstance()))
    }

    func testStereoAlignmentUsesOutputPixelsAtReducedDensity() throws {
        let source = image { x, y in
            Pixel(Float16((Double(x % 96) + 0.5) / 96), Float16((Double(y) + 0.5) / 128), 0, 1)
        }
        let fx = controls(EffectRegistry.stereoAnaglyph, ["convergence": 32, "vertical": 16, "balance": 0])
        let pixel = try render(fx, source, unit: 0.5)[64 * width + 96]
        XCTAssertEqual(Double(pixel.x), (96.5 - 8) / 192, accuracy: 0.001)
        XCTAssertEqual(Double(pixel.y), (64.5 + 4) / 128, accuracy: 0.001)
    }

    func testAstigmatismExchangesOrthogonalLineFociWithoutMovingTheCenter() throws {
        let plate = image { x, y in Pixel(x == 170 ? 1 : 0, y == 55 ? 1 : 0, 0, 1) }
        func cross(_ focus: Double) throws -> Pixel {
            let fx = controls(EffectRegistry.fieldAstigmatism, ["radius": 10, "focus": focus])
            let frame = try render(fx, plate, origin: SIMD2(0.5, 7.5), size: SIMD2(188, 96))
            XCTAssertEqual(frame[55 * width + 94], plate[55 * width + 94])
            return frame[55 * width + 170]
        }
        let a = try cross(-100), b = try cross(100), middle = try cross(0)
        XCTAssertLessThan(Float(a.x), 0.35)
        XCTAssertGreaterThan(Float(a.y), 0.995)
        XCTAssertGreaterThan(Float(b.x), 0.995)
        XCTAssertLessThan(Float(b.y), 0.35)
        XCTAssertEqual(Float(middle.x), Float(middle.y), accuracy: 0.002)
        XCTAssertLessThan(Float(middle.x), 0.7)
    }

    func testFocusBreathingTracksThinLensMagnificationAndCompensation() throws {
        let source = ramp()
        var fx = controls(EffectRegistry.focusBreathing, ["lens": 100, "stop": 22, "subject": 1, "focus": 0.5])
        func draw(_ pixels: [Pixel]) throws -> [Pixel] {
            try render(fx, pixels, origin: SIMD2(0.5, 7.5), size: SIMD2(188, 96))
        }
        let frame = try draw(source)
        // v(500 mm) / v(1000 mm) = 1.125. A 45 px offset reads from 40 px.
        let index = 55 * width + 139
        XCTAssertEqual(Double(frame[index].x), (94.5 + 40) / 192, accuracy: 0.002)
        fx.params["compensate"] = .number(Animated(100))
        let fixed = try draw(source)
        XCTAssertEqual(Double(fixed[index].x), Double(source[index].x), accuracy: 0.002)
        let lines = image { x, _ in x % 8 < 4 ? white : Pixel(0, 0, 0, 1) }
        let stopped = try draw(lines)
        fx.params["stop"] = .number(Animated(1.2))
        let open = try draw(lines)
        let peak = 60 * width + 97
        XCTAssertGreaterThan(Float(stopped[peak].x) - Float(open[peak].x), 0.2)
        fx.params["focus"] = .number(Animated(1))
        XCTAssertTrue(try draw(lines) == lines)
    }

    func testOpticalBenchPreservesMatteAndReplaysKeysAfterReopening() throws {
        let strands = image { x, y in
            let a: Float16 = [0, 0.125, 0.625, 1][(x + y / 2) % 4]
            return Pixel(a * Float16(x) / 192, a * Float16(y) / 128, a * 0.45, a)
        }
        let empty = image { _, _ in .zero }
        let checker = image { x, y in (x % 31 < 6 || y % 23 < 4) ? white : Pixel(0, 0, 0, 1) }
        let cases: [(EffectDefinition, String, Double, Double)] = [
            (EffectRegistry.paniniProjection, "compression", 0, 150),
            (EffectRegistry.stereoAnaglyph, "convergence", -14, 14),
            (EffectRegistry.fieldAstigmatism, "focus", -100, 100),
            (EffectRegistry.focusBreathing, "focus", 0.32, 1.6)
        ]
        XCTAssertEqual(Set(EffectRegistry.opticalBench.map(\.id)), Set(cases.map { $0.0.id }))
        for kernel in EffectRegistry.opticalBenchKernels { XCTAssertTrue(EffectGPU.kernels.contains(kernel)) }
        for (definition, key, start, end) in cases {
            var fx = definition.makeInstance()
            let result = try render(fx, strands)
            XCTAssertTrue(result.indices.allSatisfy { index in
                let c = result[index]
                return c.w == strands[index].w && c.x.isFinite && c.y.isFinite && c.z.isFinite &&
                    min(c.x, c.y, c.z) >= 0 && max(c.x, c.y, c.z) <= c.w + 0.002 && (c.w > 0 || c == .zero)
            }, definition.name)
            XCTAssertTrue(try render(fx, empty) == empty, definition.name)
            fx.params["mix"] = .number(Animated(0))
            XCTAssertTrue(try render(fx, strands) == strands, definition.name)
            fx = definition.makeInstance()
            var track = Animated(start)
            track.keyframes = [Keyframe(time: 0, value: start), Keyframe(time: 1, value: end)]
            fx.params[key] = .number(track)
            let saved = try JSONEncoder().encode(fx)
            let reopened = try JSONDecoder().decode(EffectInstance.self, from: saved)
            let before = try render(reopened, checker, time: 0.25)
            XCTAssertTrue(try render(reopened, checker, time: 1) != before, definition.name)
            XCTAssertTrue(try render(reopened, checker, time: 0.25) == before, definition.name)
            XCTAssertTrue(try render(fx, checker, time: 0.25) == before, definition.name)
        }
    }
}
