import Metal
import UIKit
import XCTest
@testable import AWIeffect

/// A flat opaque star has neither a contaminated edge nor isolated matte
/// defects. Use this same editable plate in the catalog-wide slider checks.
enum MatteProcessFixtures {
    static func damagedCutout(_ effect: EffectInstance?) -> Project {
        var art = Project.new(name: "Cutout", width: 160, height: 112, fps: 30, duration: 2,
                              background: RGBA(0, 0, 0, 0))
        func patch(_ name: String, _ size: Vec2, _ position: Vec2, _ color: RGBA, opacity: Double = 100) {
            var layer = art.makeLayer(name: name, content: .solid, size: size)
            layer.fill = Animated(color)
            layer.transform.position = Animated(position)
            layer.transform.opacity = Animated(opacity)
            art.layers.append(layer)
        }
        let ink = RGBA(0.95, 0.19, 0.08)
        patch("Opaque core", Vec2(108, 46), Vec2(80, 56), ink)
        patch("Screen contamination", Vec2(118, 56), Vec2(80, 56), RGBA(0.09, 0.91, 0.21), opacity: 48)
        // White dust disappears against the white review plate even before
        // repair. Midtone specks stay visible on both review backgrounds.
        let dust = RGBA(0.125, 0.5, 0.875)
        for row in [11, 101] {
            for i in 0..<12 {
                patch("Dust", Vec2(3, 3), Vec2(8.5 + 13 * Double(i), Double(row) + 0.5), dust)
            }
        }
        var p = Project.new(name: "Edge test", width: 160, height: 112, fps: 30, duration: 2,
                            background: RGBA(0.045, 0.06, 0.13))
        p.precomps = [art]
        var layer = p.makeLayer(name: "Foreground", content: .precomp(id: art.id), size: Vec2(160, 112))
        if let effect { layer.effects = [effect] }
        p.layers = [layer]
        return p
    }
}

final class MatteProcessesTests: XCTestCase {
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

    func testCleanPlateUsesCoverageOnceAndRecoversColorOnlyInTheTransition() throws {
        let background = plate { _, _ in SIMD4(0.25, 0.25, 0.25, 1) }
        let source = plate { x, y in
            if x == 64 && y == 40 { return SIMD4(0.1875, 0.1875, 0.1875, 0.5) }
            if x > 96 { return SIMD4(0.5, 0.5, 0.5, 0.5) }
            return SIMD4(0.125, 0.125, 0.125, 0.5)
        }
        var e = EffectRegistry.cleanPlateKey.makeInstance()
        e.params["tolerance"] = .number(Animated(0))
        e.params["softness"] = .number(Animated(25))
        e.params["recover"] = .number(Animated(100))
        let result = try apply(e, source, plate: background)
        XCTAssertEqual(read(result, 20, 20), .zero)
        XCTAssertEqual(read(result, 106, 20), read(source, 106, 20))
        // Observed 0.375 is halfway between a 0.25 plate and a 0.5 subject.
        XCTAssertEqual(read(result, 64, 40).w, 0.25, accuracy: 0.001)
        XCTAssertEqual(read(result, 64, 40).x, 0.125, accuracy: 0.001)
        e.params["recover"] = .number(Animated(0))
        XCTAssertEqual(read(try apply(e, source, plate: background), 64, 40).x, 0.09375, accuracy: 0.001)
        e.params["inspect"] = .toggle(true)
        let matte = try apply(e, source, plate: background)
        XCTAssertEqual(read(matte, 64, 40).x, 0.25, accuracy: 0.001)
        XCTAssertEqual(read(matte, 64, 40).w, 0.5)
        e.params["inspect"] = .toggle(false)
        e.params["noise"] = .number(Animated(1))
        let filtered = try apply(e, source, plate: background)
        XCTAssertLessThan(read(filtered, 64, 40).w, 0.03)
        e.params["noise"] = .number(Animated(0))
        e.params["luma"] = .number(Animated(0))
        XCTAssertLessThan(read(try apply(e, source, plate: background), 106, 20).w, 0.001)
    }

    func testPlateAlignmentScalesWithPreviewAndUncoveredReferenceRegionsPassThrough() throws {
        func patch(_ x: Int, _ y: Int) -> SIMD4<Float> {
            let level: Float = x >= 30 && y >= 20 ? 0.5 : 0.125
            return SIMD4(level, level, level, 1)
        }
        let lit = plate(patch)
        let source = plate { x, y in patch(x - 6, y - 4) }
        for definition in [EffectRegistry.cleanPlateKey, EffectRegistry.shadowExtract] {
            var e = definition.makeInstance()
            let wrong = try apply(e, source, plate: lit, unit: 0.5)
            XCTAssertGreaterThan(read(wrong, 32, 48).w, 0.6)
            XCTAssertGreaterThan(read(wrong, 74, 21).w, 0.6)
            e.params["offsetX"] = .number(Animated(12))
            e.params["offsetY"] = .number(Animated(8))
            let aligned = try apply(e, source, plate: lit, unit: 0.5)
            XCTAssertEqual(read(aligned, 32, 48), .zero)
            XCTAssertEqual(read(aligned, 74, 21), .zero)
            XCTAssertEqual(read(aligned, 0, 0), read(source, 0, 0))
            e.params["exposure"] = .number(Animated(1))
            let bright = try apply(e, source, plate: lit, unit: 0.5)
            XCTAssertGreaterThan(read(bright, 90, 50).w, 0.4)
        }
    }

    func testShadowFitsLightLossOnTintedSurfacesAndRejectsUnrelatedChanges() throws {
        let lit = plate { x, _ in x < 64 ? SIMD4(0.75, 0.5, 0.25, 1) : SIMD4(0.25, 0.5, 0.75, 1) }
        let source = plate { x, y in
            if y < 10 { return SIMD4(0.6, 0.05, 0, 1) }
            if y >= 70 { return .zero }
            return x < 64 ? SIMD4(0.1875, 0.125, 0.0625, 0.5) : SIMD4(0.0625, 0.125, 0.1875, 0.5)
        }
        var e = EffectRegistry.shadowExtract.makeInstance()
        e.params["floor"] = .number(Animated(0))
        e.params["tint"] = .color(Animated(RGBA(0.25, 0.5, 0.75)))
        let out = try apply(e, source, plate: lit)
        for x in [10, 100] {
            let pixel = read(out, x, 40)
            XCTAssertEqual(pixel.w, 0.25, accuracy: 0.001)
            XCTAssertEqual(pixel.z, 0.1875, accuracy: 0.001)
            XCTAssertEqual(read(out, x, 4), .zero)
            XCTAssertEqual(read(out, x, 76), .zero)
        }
        e.params["density"] = .number(Animated(200))
        XCTAssertEqual(read(try apply(e, source, plate: lit), 20, 40).w, 0.375, accuracy: 0.001)
        e.params["inspect"] = .toggle(true)
        let mask = try apply(e, source, plate: lit)
        XCTAssertEqual(read(mask, 20, 40).x, 0.375, accuracy: 0.001)
        XCTAssertEqual(read(mask, 20, 40).w, 0.5)
        e.params["tolerance"] = .number(Animated(100))
        XCTAssertGreaterThan(read(try apply(e, source, plate: lit), 100, 4).x, 0.5)
    }

    func testFringePullsInteriorColorWithoutHardeningOrRecoloringAnIsolatedVeil() throws {
        let source = plate { x, _ in
            if x < 50 { return SIMD4(0.875, 0.125, 0.125, 1) }
            if x < 55 { return SIMD4(0, 0.5, 0, 0.5) }
            if x > 85 { return SIMD4(0, 0.25, 0.125, 0.25) }
            return .zero
        }
        var e = EffectRegistry.fringeRebuild.makeInstance()
        e.params["detail"] = .number(Animated(0))
        let out = try apply(e, source)
        XCTAssertEqual(read(out, 30, 40), read(source, 30, 40))
        XCTAssertEqual(read(out, 102, 40), read(source, 102, 40))
        XCTAssertEqual(read(out, 72, 40), .zero)
        XCTAssertGreaterThan(read(out, 53, 40).x, 0.3)
        XCTAssertLessThan(read(out, 53, 40).y, 0.12)
        XCTAssertTrue(stride(from: 3, to: out.count, by: 4).allSatisfy { out[$0] == source[$0] })
        e.params["reach"] = .number(Animated(2))
        XCTAssertEqual(read(try apply(e, source), 53, 40), read(source, 53, 40))
    }

    func testSpotRepairFillsHolesRemovesDustAndLeavesFineLinesAndCounters() throws {
        let source = plate { x, y in
            if (x == 16 && y == 40) || x == 30 { return SIMD4(0, 0.5, 0, 0.5) }
            if x < 45 || (x == 70 && y == 40) || (90...112).contains(x) { return .zero }
            return SIMD4(0.25, 0.5, 0.75, 1)
        }
        for mode in 0...2 {
            var e = EffectRegistry.matteRepair.makeInstance()
            e.params["mode"] = .choice(mode)
            let out = try apply(e, source)
            XCTAssertEqual(read(out, 16, 40).w, mode == 1 ? 0.5 : 0)
            XCTAssertEqual(read(out, 70, 40), mode == 2 ? .zero : SIMD4(0.25, 0.5, 0.75, 1))
            for x in [30, 44, 45, 89, 90, 101, 112, 113] {
                XCTAssertEqual(read(out, x, 40), read(source, x, 40), "Unexpected change at x=\(x)")
            }
        }
    }

    func testAmountKeyframesNeutralFramesReverseSeekAndMissingPlate() throws {
        let blank = plate { _, _ in .zero }
        let lit = plate { _, _ in SIMD4(0.5, 0.5, 0.5, 1) }
        let source = plate { x, y in
            if x == 20 && y == 40 { return SIMD4(0.5, 0.5, 0.5, 1) }
            if x < 40 { return .zero }
            if x < 44 { return SIMD4(0, 0.45, 0.1, 0.5) }
            if x < 80 { return SIMD4(0.9, 0.17, 0.1, 1) }
            return SIMD4(0.5, 0.5, 0.5, 1)
        }
        for def in EffectRegistry.matteProcesses {
            var e = def.makeInstance()
            var amount = Animated(0.0)
            amount.keyframes = [Keyframe(time: 0, value: 0, interpolation: .linear), Keyframe(time: 1, value: 100)]
            e.params["amount"] = .number(amount)
            let restored = try JSONDecoder().decode(EffectInstance.self, from: JSONEncoder().encode(e))
            let full = try apply(restored, source, plate: lit, time: 1)
            let half = try apply(restored, source, plate: lit, time: 0.5)
            XCTAssertTrue(try apply(restored, source, plate: lit, time: 0) == source, def.name)
            XCTAssertTrue(try apply(restored, source, plate: lit, time: 0.5) == half, def.name)
            XCTAssertTrue(half != source && half != full, def.name)
            XCTAssertTrue(half.indices.allSatisfy {
                abs(Float(half[$0]) - (Float(full[$0]) + Float(source[$0])) / 2) < 0.001
            }, def.name)
            XCTAssertTrue(try apply(restored, blank, plate: lit, time: 1) == blank, def.name)
            if def.id == "awi.cleanPlateKey" || def.id == "awi.shadowExtract" {
                XCTAssertTrue(try apply(restored, source, time: 1) == source, def.name)
                XCTAssertTrue(try apply(restored, source, plate: blank, time: 1) == source, def.name)
            }
        }
    }

    func testHiddenPlateIsMappedIntoOffCenterLayersAndAdjustmentsAndDeletionRestoresInput() throws {
        let r = try renderer()
        for def in [EffectRegistry.cleanPlateKey, EffectRegistry.shadowExtract] {
            XCTAssertTrue(EffectRegistry.layerRefIDs.contains(def.id))
            for adjustment in [false, true] {
                var p = Project.new(name: "Aligned", width: 160, height: 112, fps: 30, duration: 2,
                                    background: RGBA(0, 0, 0, 0))
                var shot = p.makeLayer(name: "Shot", content: .solid, size: Vec2(100, 64))
                shot.fill = Animated(RGBA(0.7, 0.5, 0.35))
                shot.transform.position = Animated(Vec2(66, 65))
                var clean = p.makeLayer(name: "Empty plate", content: .solid, size: Vec2(40, 48))
                clean.transform.position = Animated(Vec2(42, 65))
                clean.fill = shot.fill
                clean.isVisible = false
                var e = def.makeInstance()
                e.text = ["layer": clean.id.uuidString]
                if adjustment {
                    var key = p.makeLayer(name: "Key", content: .adjustment, size: Vec2(160, 112))
                    key.effects = [e]
                    p.layers = [key, shot, clean]
                } else {
                    shot.effects = [e]
                    p.layers = [shot, clean]
                }
                func frame(_ project: Project) throws -> [UInt8] {
                    try XCTUnwrap(r.renderPixels(project: project, time: 0.25, preserveAlpha: true,
                                                 mediaURL: { URL(fileURLWithPath: $0) })).rgba
                }
                let key = try frame(p)
                let left = (65 * 160 + 42) * 4 + 3, right = (65 * 160 + 92) * 4 + 3
                XCTAssertLessThan(key[left], 3, def.name)
                XCTAssertGreaterThan(key[right], 250, def.name)
                p.layers.removeLast()
                let unlinked = try frame(p)
                XCTAssertGreaterThan(unlinked[left], 250, def.name)
                p.layers[0].effects = []
                XCTAssertTrue(try frame(p) == unlinked, def.name)
            }
        }
    }

    @MainActor
    func testEditableCutoutReviewComparesBeforeAndAfterOnLightAndDarkBackgrounds() throws {
        let r = try renderer()
        let output = URL(fileURLWithPath: "/tmp/awi-authoring/matte-processes", isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        for (label, color) in [("light", RGBA.white), ("dark", RGBA.black)] {
            var p = MatteProcessFixtures.damagedCutout(nil)
            p.background = color
            func review(_ project: Project, _ name: String) throws -> Data {
                let image = try XCTUnwrap(r.renderInspectorImage(project: project, time: 0.4, renderScale: 2,
                                                                 mediaURL: { URL(fileURLWithPath: $0) }))
                // Inspect every speck center at 2x. Fringe Rebuild should leave
                // solid specks intact, then Spot Repair should clear all of them.
                let cg = try XCTUnwrap(image.cgImage)
                let bytes = try XCTUnwrap(cg.dataProvider?.data) as Data
                let expected = name == "repaired" ? Int(color.g * 255) : 128
                for y in [23, 203] {
                    for i in 0..<12 {
                        let green = bytes[y * cg.bytesPerRow + (17 + 26 * i) * 4 + 1]
                        XCTAssertLessThanOrEqual(abs(Int(green) - expected), 2, "\(label) \(name) speck \(i), row \(y)")
                    }
                }
                let png = try XCTUnwrap(image.pngData())
                try png.write(to: output.appendingPathComponent("\(label)-\(name).png"), options: .atomic)
                return png
            }
            let before = try review(p, "original")
            p.layers[0].effects = [EffectRegistry.fringeRebuild.makeInstance()]
            let clean = try review(p, "fringe")
            XCTAssertNotEqual(before, clean)
            p.layers[0].effects.append(EffectRegistry.matteRepair.makeInstance())
            let repaired = try review(p, "repaired")
            XCTAssertNotEqual(clean, repaired)
            let reopened = try JSONDecoder().decode(Project.self, from: JSONEncoder().encode(p))
            let url = try Exporter.renderFrame(project: reopened, time: 0.4, scale: 2, format: .png,
                                               mediaURL: { URL(fileURLWithPath: $0) })
            defer { try? FileManager.default.removeItem(at: url) }
            XCTAssertEqual(try Data(contentsOf: url), repaired)
        }
    }

    func testBrowserPlatesShowARealCorrectionAndLeaveAppliedSettingsUntouched() throws {
        let r = try renderer()
        let folder = URL(fileURLWithPath: "/tmp/awi-authoring/matte-processes", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for definition in EffectRegistry.matteProcesses {
            let instance = definition.makeInstance()
            let demo = EffectThumbnails.previewProject(effect: instance)
            let example = try XCTUnwrap(demo.layers.first?.effects.first)
            XCTAssertEqual(example.number("amount", 0.1), 0)
            XCTAssertEqual(example.number("amount", 0.37), 100, accuracy: 0.001)
            XCTAssertEqual(instance.params["amount"]?.keyframeTimes, [])
            XCTAssertNil(instance.text?["layer"])
            if EffectRegistry.layerRefIDs.contains(definition.id) {
                let id = try XCTUnwrap(example.text?["layer"])
                XCTAssertTrue(demo.layers.contains { !$0.isVisible && $0.id.uuidString == id })
            }
            func sample(_ time: Double, _ name: String) throws -> Data {
                let image = try XCTUnwrap(r.renderInspectorImage(project: demo, time: time, maxDimension: 180,
                                                                 mediaURL: { URL(fileURLWithPath: $0) }))
                let bytes = try XCTUnwrap(image.pngData())
                try bytes.write(to: folder.appendingPathComponent("\(definition.id)-\(name).png"), options: .atomic)
                return bytes
            }
            let before = try sample(0.1, "before")
            XCTAssertNotEqual(before, try sample(0.37, "after"), definition.name)
            XCTAssertEqual(before, try sample(0.1 + 13.0 / 12, "loop"), definition.name)
        }
    }
}
