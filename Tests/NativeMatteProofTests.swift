import XCTest
@testable import AWIeffect

final class NativeMatteProofTests: XCTestCase {
    private func key(_ id: String) throws -> EffectInstance {
        try XCTUnwrap(EffectRegistry.definition("awi11." + id)).makeInstance()
    }

    private func plate(_ effect: EffectInstance?, color: RGBA = RGBA(1, 0.12, 0.02),
                       width: Double = 36) -> Project {
        var project = Project.new(name: "Ink and screen", width: 128, height: 96, fps: 60,
                                  duration: 2, background: RGBA(0, 0, 0, 0))
        var layer = project.makeLayer(name: "Ink", content: .shape(.rectangle), size: Vec2(width, 64))
        layer.fill = Animated(color)
        layer.transform.position = Animated(Vec2(64, 48))
        if let effect { layer.effects = [effect] }
        project.layers = [layer]
        return project
    }

    private func render(_ p: Project, time: Double = 0, scale: Double = 1) throws -> [UInt8] {
        guard let renderer = Renderer.shared else { throw XCTSkip("SKIP-GPU") }
        return try XCTUnwrap(renderer.renderPixels(project: p, time: time, renderScale: scale,
            preserveAlpha: true, mediaURL: { URL(fileURLWithPath: $0) })).rgba
    }

    private func pixel(_ data: [UInt8], x: Int = 64, y: Int = 48, channel: Int = 3) -> Int {
        Int(data[(y * 128 + x) * 4 + channel])
    }

    func testSmearIntegratesCoverageOnEachChannel() throws {
        var e = try XCTUnwrap(EffectRegistry.definition("awi18.channelSmear")).makeInstance()
        e.params["spread"] = .number(Animated(100))
        for method in [1,2] {
            e.params["shutter"] = .choice(method)
            let out = try render(plate(e, color: RGBA(0,0,1), width: 4))
            XCTAssertGreaterThan(pixel(out),246)
            XCTAssertGreaterThan(pixel(out, channel: 2),246)
            XCTAssertGreaterThan(pixel(out,x: 78),0)
            XCTAssertEqual(pixel(out,x: 78,channel: 2),0)
        }
    }

    func testNewAndLegacyMethodsRemainDistinctWhenSaved() throws {
        for (name, method) in [("advancedChromaKey", "screenModel"), ("matteChoker", "footprint"),
                               ("edgeRefine", "edgeModel"), ("spillCleaner", "scope")] {
            var effect = try key(name)
            XCTAssertEqual(effect.choice(method), 1)
            effect.params.removeValue(forKey: method)
            let data = try JSONEncoder().encode(effect)
            let old = try JSONDecoder().decode(EffectInstance.self, from: data)
            XCTAssertEqual(old.choice(method), 0)
        }
    }

    func testColoredBackingKeysThroughExposureChangeWithoutLosingInk() throws {
        var k = try key("advancedChromaKey")
        k.params["shadows"] = .number(Animated(100))
        for exposure in [0.16, 0.19, 0.25, 0.45, 0.75, 1] {
            let swatch = RGBA(0.1 * exposure, 0.9 * exposure, 0.2 * exposure)
            XCTAssertLessThan(pixel(try render(plate(k, color: swatch))), 4)
        }
        for ink in [RGBA(0, 0, 0), RGBA(0.025,0.025,0.025), RGBA(1, 1, 1), RGBA(1, 0.3, 0.2)] {
            XCTAssertGreaterThan(pixel(try render(plate(k, color: ink))), 249)
        }
        let dim = RGBA(0.025, 0.225, 0.05)
        k.params["screenModel"] = .choice(0)
        XCTAssertGreaterThan(pixel(try render(plate(k, color: dim))), 90)
    }

    func testNegativeEdgeShiftCannotPaintIntoEmptySurroundings() throws {
        var k = try key("edgeRefine")
        k.params["shift"] = .number(Animated(-100))
        k.params["smooth"] = .number(Animated(16))
        k.params["contrast"] = .number(Animated(0))
        let sub = plate(nil, width: 28)
        var p = plate(k)
        p.precomps = [sub]
        p.layers[0].content = .precomp(id: sub.id)
        p.layers[0].size = Animated(Vec2(128, 96))
        let pixels = try render(p)
        XCTAssertLessThan(pixel(pixels, x: 10), 4)
        XCTAssertGreaterThan(pixel(pixels), 249)
        k.params["edgeModel"] = .choice(0)
        p.layers[0].effects = [k]
        let old = try render(p)
        XCTAssertGreaterThan(pixel(old, x: 10), 100)
        k.params["smooth"] = .number(Animated(0))
        k.params["shift"] = .number(Animated(0))
        k.params["edgeModel"] = .choice(1)
        let flat = try render(plate(k))
        XCTAssertEqual(pixel(flat), 255)
        XCTAssertEqual(pixel(flat, x: 30), 0)
    }

    func testDetailRetainsNarrowStrokesAndChokeDoesNotSkipThem() throws {
        var k = try key("edgeRefine")
        k.params["smooth"] = .number(Animated(10))
        k.params["detail"] = .number(Animated(100))
        let fine = try render(plate(k, width: 2))
        k.params["detail"] = .number(Animated(0))
        let plain = try render(plate(k, width: 2))
        XCTAssertGreaterThan(pixel(fine), pixel(plain) + 65)

        var choke = try key("matteChoker")
        choke.params["softness"] = .number(Animated(0))
        for footprint in [1, 2] {
            choke.params["footprint"] = .choice(footprint)
            choke.params["choke"] = .number(Animated(-15))
            let grown = try render(plate(choke, width: 2))
            for x in 52...75 {
                XCTAssertGreaterThan(pixel(grown, x: x), 110)
                XCTAssertGreaterThan(pixel(grown, x: x, channel: 0), pixel(grown, x: x, channel: 2))
            }
            XCTAssertLessThan(pixel(grown, x: 42), 2)
            choke.params["choke"] = .number(Animated(3))
            XCTAssertLessThan(pixel(try render(plate(choke, width: 2))), 2)
        }
    }

    func testAnimatedMatteReopensAndSeeksInBothDirectionsAtTwoScales() throws {
        var k = try key("matteChoker")
        var radius = Animated(-15.0)
        radius.insertKeyframe(Keyframe(time: 0, value: -15))
        radius.insertKeyframe(Keyframe(time: 1, value: 8))
        k.params["choke"] = .number(radius)
        let p = plate(k)
        let q = try JSONDecoder().decode(Project.self, from: JSONEncoder().encode(p))
        for scale in [1.0, 0.5] {
            let a = try render(p, time: 0.15, scale: scale)
            let b = try render(q, time: 0.8, scale: scale)
            XCTAssertNotEqual(a, b)
            XCTAssertEqual(try render(q, time: 0.15, scale: scale), a)
        }
    }

    func testSpillScopeRespectsOpaqueForegroundAndBypass() throws {
        var k = try key("spillCleaner")
        let green = RGBA(0.25, 0.86, 0.35)
        let raw = try render(plate(nil, color: green))
        let all = try render(plate(k, color: green))
        XCTAssertLessThan(pixel(all, channel: 1), pixel(raw, channel: 1) - 12)
        k.params["scope"] = .choice(2)
        let thin = try render(plate(k, color: green))
        XCTAssertEqual(pixel(thin, channel: 1), pixel(raw, channel: 1))
        k.params["amount"] = .number(Animated(0))
        let bypass = try render(plate(k, color: green))
        for channel in 0...3 {
            XCTAssertEqual(pixel(bypass, channel: channel), pixel(raw, channel: channel), accuracy: 1)
        }
    }
}
