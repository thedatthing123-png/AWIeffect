import XCTest
@testable import AWIeffect

final class SourceProjectImportTests: XCTestCase {
    func testSourceLayerControlFollowsIdentityAndHandlesDeletedTargets() throws {
        var p = Project.new(name: "Link", width: 640, height: 360, fps: 60, duration: 2, background: .black)
        var source = p.makeLayer(name: "Source", content: .solid, size: Vec2(12,12))
        var target = p.makeLayer(name: "Target", content: .solid, size: Vec2(32,32))
        target.transform.position = Animated(Vec2(78, 90))
        var report = ImportReport()
        var link = AEPImporter.importEffect(AEProp(matchName: "ADBE Layer Control", kind: .group([])),
            timebase: 24576, layerStart: 0, layer: "Source", report: &report)
        link.text = ["ae.layerSlot": "3"]
        source.effects = [link]
        source.transform.rotation.expression = #"var target = effect(1)("Layer"); target ? target.transform.position[0] : -15"#
        p.layers = [source, target]
        AEPImporter.resolveLayerControls(&p.layers, slots: [1: source.id, 3: target.id])
        XCTAssertEqual(p.layers[0].effects[0].text?["layer"], target.id.uuidString)
        p.layers.swapAt(0, 1)
        let copy = try JSONDecoder().decode(Project.self, from: JSONEncoder().encode(p))
        XCTAssertEqual(ExpressionResolver.resolve(copy, time: 0).layers[1].transform.rotation.value(at: 0), 78)
        p.layers.removeFirst()
        XCTAssertEqual(ExpressionResolver.resolve(p, time: 0).layers[0].transform.rotation.value(at: 0), -15)
    }

    func testSourceExpressionControlsResolveByLayerNameAndStackIndex() throws {
        var p = Project.new(name: "Pick whip", width: 640, height: 360, fps: 60, duration: 2, background: .black)
        var rig = p.makeLayer(name: "Timing", content: .solid, size: Vec2(320, 180))
        var art = p.makeLayer(name: "Ink", content: .solid, size: Vec2(30, 40))
        func effect(_ name: String) -> EffectInstance {
            var report = ImportReport()
            return AEPImporter.importEffect(AEProp(matchName: "ADBE " + name + " Control", kind: .group([])),
                                            timebase: 24576, layerStart: 0, layer: "Timing", report: &report)
        }
        var slider = effect("Slider")
        slider.imported?.displayName = "Beat"
        var amount = Animated(0.0)
        amount.insertKeyframe(Keyframe(time: 0, value: 10))
        amount.insertKeyframe(Keyframe(time: 1, value: 90))
        slider.params["value"] = .number(amount)
        var duplicate = effect("Slider")
        duplicate.imported?.displayName = "Beat"
        duplicate.params["value"] = .number(Animated(3.0))
        var point = effect("Point")
        point.params["value"] = .point(Animated(Vec2(0.25,0.75)))
        var check = effect("Checkbox")
        check.params["value"] = .toggle(true)
        var color = effect("Color")
        color.params["value"] = .color(Animated(RGBA(0.1,0.5,0.2,1)))
        var angle = effect("Angle")
        angle.params["value"] = .number(Animated(37))
        var point3D = effect("Point3D")
        point3D.params["value"] = .point(Animated(Vec2(0.25, 0.75)))
        point3D.params["depth"] = .number(Animated(-50))
        rig.effects = [slider, duplicate, point, check, color, angle, point3D]
        let fields = try XCTUnwrap(ExpressionResolver.sourceProperties(rig, time: 0).last?["fields"] as? [String: Any])
        XCTAssertEqual(fields["n:3D Point"] as? [Double], [80,135,-90])
        XCTAssertEqual(fields["i:1"] as? [Double], [80,135,-90])
        rig.transform.rotation.expression = #"effect("Beat")("Slider").value + thisLayer.effect(2)(1)"#
        art.transform.position.expression = #"thisComp.layer("Timing").effect("Point Control")("Point")"#
        art.transform.opacity.expression = #"thisComp.layer(1).effect("Beat")(1)"#
        art.transform.rotation.expression = #"thisComp.layer("Timing").effect(4)(1) ? thisComp.layer(1).effect(6)("Angle") : -1"#
        art.fill.expression = #"thisComp.layer("Timing").effect("Color Control")("Color").value"#
        p.layers = [rig, art]
        let copy = try JSONDecoder().decode(Project.self, from: JSONEncoder().encode(p))
        let evaluated = ExpressionResolver.resolve(copy, time: 0.5)
        XCTAssertEqual(evaluated.layers[0].transform.rotation.value(at: 0.5), 53, accuracy: 0.001)
        let title = evaluated.layers[1]
        XCTAssertEqual(title.transform.position.value(at: 0.5), Vec2(80,135))
        XCTAssertEqual(title.transform.opacity.value(at: 0.5), 50, accuracy: 0.001)
        XCTAssertEqual(title.transform.rotation.value(at: 0.5), 37, accuracy: 0.001)
        XCTAssertEqual(title.fill.value(at: 0.5).g, 0.5, accuracy: 0.001)
        XCTAssertEqual(ExpressionResolver.resolve(copy, time: 1).layers[1].transform.opacity.value(at: 1), 90)
        XCTAssertEqual(copy.layers[0].effects[0].number("value", 0), 10)
        XCTAssertTrue(copy.layers[1].transform.opacity.hasActiveExpression)
    }

    func testImportedTextRepeatFollowsOnlyLastEAcrossSaveRetimeAnd3D() throws {
        let xml = """
        <scene width="1080" height="1080" fps="60" totalTime="2000">
          <text id="3" label="Title" startTime="0" endTime="2000" size="42" wrapWidth="900">
            <content>FREE</content>
          </text>
        </scene>
        """
        let project = try AMImporter.load(data: Data(xml.utf8), fallbackName: "Letters").project
        var layer = try XCTUnwrap(project.layers.first { $0.content == .text })
        var text = try XCTUnwrap(layer.text)
        XCTAssertEqual(text.string, "FREE")
        text.ensureCharIDs()
        let id = try XCTUnwrap(text.resolvedCharIDs.last)
        var r = LetterRepeat(targets: [id])
        r.count = Animated(2.5)
        r.spacing = Animated(90)
        r.depth = Animated(12)
        r.rotation = Animated(-5)
        r.falloff = Animated(0)
        r.spread.insertKeyframe(Keyframe(time: 0, value: 0))
        r.spread.insertKeyframe(Keyframe(time: 1, value: 100))
        var adjustment = LetterRepeat.Adjustment()
        adjustment.y.insertKeyframe(Keyframe(time: 0.5, value: 22))
        r.adjustments[2] = adjustment
        text.letterRepeat = r
        layer.text = text
        var saved = try JSONDecoder().decode(Layer.self, from: JSONEncoder().encode(layer))
        let restored = try XCTUnwrap(saved.text)
        XCTAssertEqual(restored.letterRepeat, r)
        let layout = TextEngine.shared.layout(restored, time: 1)
        let states = TextEngine.glyphStates(restored, layout: layout, time: 1)
        let draws = TextEngine.repeats(restored, layout: layout, states: states, time: 1)
        XCTAssertEqual(draws.map(\.copy), [3,2,1])
        XCTAssertTrue(draws.allSatisfy { layout.glyphs[$0.source].charID == id })
        let second = try XCTUnwrap(draws.first { $0.copy == 2 })
        XCTAssertEqual(second.state.offset.x, 180, accuracy: 0.001)
        XCTAssertEqual(second.state.offset.y, 22, accuracy: 0.001)
        XCTAssertEqual(second.state.z, 24, accuracy: 0.001)
        XCTAssertEqual(second.state.rotation, -10, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(draws.first).state.opacity, 0.5, accuracy: 0.001)
        XCTAssertTrue(TextEngine.repeats(restored, layout: layout, states: states, time: 0).isEmpty)
        XCTAssertEqual(Renderer.text3DGlyphs(saved, time: 1, beats: []).count, 7)
        // The imported 900 px wrap box already contains the 270 px fan.
        // Force a real overflow independently of font and paragraph alignment.
        let contained = TextEngine.animatedBounds(restored, layout: layout, time: 1)
        XCTAssertGreaterThanOrEqual(contained.maxX, layout.bounds.maxX)
        var wide = restored
        wide.letterRepeat?.spacing = Animated(Double(layout.bounds.width) + 100)
        let bounds = TextEngine.animatedBounds(wide, layout: layout, time: 1)
        XCTAssertGreaterThan(bounds.maxX, layout.bounds.maxX + 100)
        XCTAssertGreaterThan(bounds.maxX, contained.maxX + 100)
        var shift = AnimationTraversal(operation: .shift(2))
        saved.traverseAnimations(&shift)
        let moved = try XCTUnwrap(saved.text?.letterRepeat)
        XCTAssertEqual(moved.spread.keyframeTimes, [2,3])
        XCTAssertEqual(moved.adjustments[2]?.y.keyframeTimes, [2.5])
        XCTAssertEqual(saved.text?.string, "FREE")
    }

    func testImportedStackTitleAndOriginalXMLDoNotChangeOnEdit() throws {
        let xml = """
        <scene width="320" height="240" fps="30" totalTime="2000">
          <shape startTime="0" endTime="2000">
            <effect id="com.customfx.effects.sourceExample">
              <property name="amount" value="0.40"/>
              <property name="offset" type="float">
                <kf t="0.2" v="0.125" e="cubicBezier 0.1 0 0.3 1"/>
                <kf t="0.95" v="0.79"/>
              </property>
              <property name="amount" value="0.30"/>
            </effect>
          </shape>
        </scene>
        """
        let project = try AMImporter.load(data: Data(xml.utf8), fallbackName: "Inspect").project
        var slot = try XCTUnwrap(project.layers.first?.effects.first)
        slot.isEnabled.toggle()
        let data = try JSONEncoder().encode(slot)
        let saved = try JSONDecoder().decode(EffectInstance.self, from: data)
        var source = try XCTUnwrap(saved.imported)
        XCTAssertEqual(source.stackTitle, "Source Example")
        XCTAssertEqual(source.matchName, "com.customfx.effects.sourceExample")
        let controls = source.xmlControls
        XCTAssertEqual(controls.compactMap { $0.attributes?["name"] }, ["amount", "offset", "amount"])
        XCTAssertEqual(controls.compactMap { $0.attributes?["value"] }, ["0.40", "0.30"])
        let keys = try XCTUnwrap(controls.first { $0.attributes?["name"] == "offset" }).children
        XCTAssertEqual(keys.compactMap { $0.attributes?["t"] }, ["0.2", "0.95"])
        XCTAssertEqual(keys.first?.attributes?["e"], "cubicBezier 0.1 0 0.3 1")
        source.displayName = "FX.1"
        XCTAssertEqual(source.stackTitle, "FX.1")
        source.format = .afterEffects
        XCTAssertTrue(source.xmlControls.isEmpty)
    }

    func testAESourceFilterUnitsAndChannelsSurviveReopening() throws {
        func read(_ match: String, _ index: Int, _ value: Double) throws -> EffectInstance {
            var bits = value.bitPattern.bigEndian
            let data = withUnsafeBytes(of: &bits) { Data($0) }
            let cdat = RIFXChunk(id: "cdat", listType: nil, data: data, children: [])
            let list = RIFXChunk(id: "LIST", listType: "tdbs", data: Data(), children: [cdat])
            let property = AEProp(matchName: match + String(format: "-%04d", index), kind: .value(list))
            var report = ImportReport()
            let instance = AEPImporter.importEffect(AEProp(matchName: match, kind: .group([property])),
                timebase: 24576, layerStart: 0, layer: "Art", report: &report)
            XCTAssertEqual(instance.imported?.support, .approximation)
            XCTAssertEqual(instance.typeID, "source.ae.v2." + match)
            XCTAssertEqual(EffectRegistry.definition(instance.typeID)?.id, instance.typeID)
            return try JSONDecoder().decode(EffectInstance.self, from: JSONEncoder().encode(instance))
        }
        XCTAssertEqual(try read("ADBE Lens Flare", 4, 3).choice("lens"), 2)
        XCTAssertEqual(try read("ADBE Lens Flare", 3, 67).number("blend", 0), 67)
        XCTAssertFalse(try read("ADBE Lumetri", 3, 0).bool("basic"))
        XCTAssertEqual(try read("ADBE Lumetri", 20, 122).number("saturation", 0), 122)
        XCTAssertEqual(try read("ADBE Lumetri", 31, 116).number("creativeSat", 0), 116)
        XCTAssertEqual(try read("ADBE Lumetri", 51, -1.4).number("vAmount", 0), -1.4)
        XCTAssertEqual(try read("ADBE WRPMESH", 1, 12).choice("style"), 11)
        XCTAssertEqual(try read("ADBE WRPMESH", 2, 2).choice("axis"), 1)
        XCTAssertEqual(try read("ADBE WRPMESH", 3, -100).number("bend", 0), -100)
        XCTAssertEqual(try read("ADBE WRPMESH", 4, -70).number("horizontal", 0), -70)
        XCTAssertEqual(try read("ADBE WRPMESH", 5, 25).number("vertical", 0), 25)
        XCTAssertEqual(try read("ADBE Bevel Alpha", 2, -60).number("angle", 0), -60)
        XCTAssertEqual(try read("ADBE Bevel Alpha", 4, 0.4).number("intensity", 0), 0.4, accuracy: 0.001)
        XCTAssertEqual(try read("ADBE Color Balance (HLS)", 2, -3).number("lightness", 0), -3)
        XCTAssertEqual(try read("ADBE Color Balance (HLS)", 3, 12).number("saturation", 0), 12)
        XCTAssertEqual(try read("ADBE 4ColorGradient", 14, 5).choice("mode"), 3)
        XCTAssertEqual(try read("ADBE 4ColorGradient", 14, 22).choice("mode"), 17)
        XCTAssertEqual(try read("ADBE Linear Color Key2", 5, 4).number("tolerance", 0), 4)
        XCTAssertEqual(try read("ADBE Minimax", 1, 4).choice("operation"), 3)
        XCTAssertEqual(try read("ADBE Minimax", 2, 31).number("radius", 0), 31)
        XCTAssertEqual(try read("ADBE Fill", 5, 0.61).number("opacity", 0), 61, accuracy: 0.001)
        XCTAssertFalse(try read("ADBE Geometry2", 11, 0).bool("uniform"))
        XCTAssertEqual(try read("ADBE Turbulent Displace", 1, 9).choice("mode"), 6)
        XCTAssertEqual(try read("ADBE Turbulent Displace", 12, 11).choice("pin"), 8)
        XCTAssertEqual(try read("ADBE Turbulent Displace", 2, -54).number("amount", 0), -54)
        XCTAssertEqual(try read("ADBE Geometry2", 3, 80).number("height", 0), 80)
        XCTAssertEqual(try read("ADBE Geometry2", 4, -72).number("width", 0), -72)
        XCTAssertEqual(try read("ADBE Geometry2", 8, 62).number("opacity", 0), 62)
        XCTAssertEqual(try read("ADBE Geometry2", 12, 2).choice("sampling"), 1)
        XCTAssertEqual(try read("ADBE CM WigglePosition", 2, 15).number("amount", 0), 15)
        XCTAssertEqual(try read("ADBE Tile", 4, 444).number("outW", 0), 444)
        XCTAssertTrue(try read("ADBE Tile", 6, 1).bool("mirror"))
        XCTAssertEqual(try read("ADBE Exposure2", 3, -0.5).number("stops", 0), -0.5)
        XCTAssertEqual(try read("ADBE Tint", 3, 72).number("amount", 0), 72)
        XCTAssertEqual(try read("ADBE Simple Choker", 2, 1.2).number("choke", 0), 1.2, accuracy: 0.001)
        XCTAssertEqual(try read("ADBE Invert", 1, 16).choice("channel"), 12)
        XCTAssertEqual(try read("ADBE Invert", 1, 12).choice("channel"), 9)
        XCTAssertEqual(try read("ADBE Drop Shadow", 2, 127.5).number("opacity", 0), 50, accuracy: 0.001)
        XCTAssertEqual(try read("ADBE Drop Shadow", 2, 255).number("opacity", 0), 100, accuracy: 0.001)
        XCTAssertEqual(try read("ADBE Brightness & Contrast 2", 1, 115).number("brightness", 0), 115)
        XCTAssertEqual(try read("ADBE Optics Compensation", 1, 64.8).number("fov", 0), 64.8, accuracy: 0.001)
        XCTAssertEqual(try read("ADBE Unsharp Mask2", 3, 17).number("threshold", 0), 17)
    }


    func testAEPositionPresetReadsControlsInPixelsAcrossSaveAndReorder() throws {
        var p = Project.new(name: "Preset", width: 480, height: 320, fps: 60, duration: 2, background: .black)
        var art = p.makeLayer(name: "Card", content: .solid, size: Vec2(200, 100))
        var control = try XCTUnwrap(ImportedEffectRenderers.afterEffects("ADBE CM WigglePosition")).makeInstance()
        control.params["speed"] = .number(Animated(5))
        control.params["amount"] = .number(Animated(15))
        var transform = try XCTUnwrap(ImportedEffectRenderers.afterEffects("ADBE Geometry2")).makeInstance()
        var point = Animated(Vec2(0.45, 0.62))
        point.expression = #"wiggle(effect("Wiggle - position")("Wiggle Speed (wigs/sec)"), effect("Wiggle - position")("Wiggle Amount (pixels)"))"#
        transform.params["position"] = .point(point)
        transform.text = ["ae.positionSeed": "249"]
        art.effects = [control, transform]
        p.layers = [art]
        p = try JSONDecoder().decode(Project.self, from: JSONEncoder().encode(p))
        func position(_ t: Double) -> Vec2 {
            ExpressionResolver.resolve(p, time: t).layers[0].effects.last!.point("position", t)
        }
        let first = position(0.18)
        XCTAssertNotEqual(first, point.staticValue)
        XCTAssertNotEqual(position(0.38), first)
        XCTAssertLessThanOrEqual(abs(first.x - 0.45), 15.0 / 200)
        XCTAssertLessThanOrEqual(abs(first.y - 0.62), 15.0 / 100)
        p.layers[0].effects[0].params["amount"] = .number(Animated(30))
        let twice = position(0.18)
        XCTAssertEqual(twice.x - 0.45, 2 * (first.x - 0.45), accuracy: 1e-9)
        XCTAssertEqual(twice.y - 0.62, 2 * (first.y - 0.62), accuracy: 1e-9)
        p.layers[0].effects[0].isEnabled = false
        XCTAssertEqual(position(0.18), point.staticValue)
        p.layers[0].effects.removeFirst()
        XCTAssertEqual(position(0.18), point.staticValue)
        p.layers[0].effects = [transform, control]
        XCTAssertEqual(ExpressionResolver.resolve(p, time: 0.18).layers[0].effects[0].point("position", 0.18), first)
    }

    func testAETurbulenceIsStaticUntilDrivenAndRespectsCycle() throws {
        guard let renderer = Renderer.shared else { throw XCTSkip("SKIP-GPU") }
        var project = Project.new(name: "Evolution", width: 96, height: 96, fps: 30, duration: 2, background: RGBA(0,0,0,0))
        var card = project.makeLayer(name: "Card", content: .solid, size: Vec2(64, 64))
        card.fill = Animated(.white)
        var effect = try XCTUnwrap(ImportedEffectRenderers.afterEffects("ADBE Turbulent Displace")).makeInstance()
        effect.params["pin"] = .choice(0)
        effect.params["amount"] = .number(Animated(18))
        effect.params["size"] = .number(Animated(22))
        func frame(_ t: Double) throws -> [UInt8] {
            card.effects = [effect]
            project.layers = [card]
            return try XCTUnwrap(renderer.renderPixels(project: project, time: t, preserveAlpha: true,
                                                       mediaURL: { URL(fileURLWithPath: $0) })).rgba
        }
        let initial = try frame(0)
        XCTAssertTrue(try frame(1) == initial)
        effect.params["evolution"] = .number(Animated(360))
        XCTAssertTrue(try frame(0) != initial)
        effect.params["cycle"] = .toggle(true)
        XCTAssertTrue(try frame(1) == initial)
        effect.params["turns"] = .number(Animated(2))
        XCTAssertTrue(try frame(0) != initial)
        effect.params["evolution"] = .number(Animated(-720))
        XCTAssertTrue(try frame(0) == initial)
        effect.params["amount"] = .number(Animated(0))
        let neutral = try frame(0)
        XCTAssertTrue(neutral != initial)
        XCTAssertGreaterThan(neutral[(48 * 96 + 20) * 4 + 3], 245)
    }

    func testAEUpscalePreservesPlacementAndCleanAlpha() throws {
        let renderer = try XCTUnwrap(Renderer.shared)
        var p = Project.new(name: "Scale", width: 192, height: 128, fps: 60, duration: 2, background: RGBA(0,0,0,0))
        var layer = p.makeLayer(name: "Disc", content: .shape(.ellipse), size: Vec2(42, 42))
        layer.transform.position = Animated(Vec2(87,58))
        layer.fill = Animated(RGBA(0.8, 0.2, 0.4, 0.7))
        var up = ImportedEffectRenderers.aeUpscale.makeInstance()
        func render(_ scale: Double, alpha: Int) throws -> [UInt8] {
            up.params["scale"] = .number(Animated(scale))
            up.params["alpha"] = .choice(alpha)
            layer.effects = [up]
            p.layers = [layer]
            return try XCTUnwrap(renderer.renderPixels(project: p, time: 0, preserveAlpha: true,
                                                       mediaURL: { URL(fileURLWithPath: $0) })).rgba
        }
        let base = try render(100, alpha: 1)
        let far = (58*192+119)*4+3
        XCTAssertEqual(base[far], 0)
        up.params["noise"] = .number(Animated(100))
        up.params["detail"] = .number(Animated(100))
        for mode in 0...1 {
            let image = try render(200, alpha: mode)
            XCTAssertEqual(Int(image[far]), 179, accuracy: 3)
            XCTAssertEqual(Int(image[(58*192+55)*4+3]), 179, accuracy: 3)
            XCTAssertEqual(image[(58*192+139)*4+3], 0)
            XCTAssertEqual(image[3], 0)
        }
    }

    func testAELensFlareFollowsTheLayerAndRespectsSourceMix() throws {
        let renderer = try XCTUnwrap(Renderer.shared)
        var p = Project.new(name: "Optics", width: 240, height: 144, fps: 60, duration: 2, background: RGBA(0,0,0,0))
        var card = p.makeLayer(name: "Slate", content: .solid, size: Vec2(160, 96))
        card.fill = Animated(.black)
        var report = ImportReport()
        var flare = AEPImporter.importEffect(AEProp(matchName: "ADBE Lens Flare", kind: .group([])),
            timebase: 24576, layerStart: 0, layer: "Slate", report: &report)
        XCTAssertEqual(flare.point("center", 0), Vec2(0.4, 0.4))
        var path = Animated(Vec2(0.25, 0.5))
        path.insertKeyframe(Keyframe(time: 0, value: Vec2(0.25, 0.5)))
        path.insertKeyframe(Keyframe(time: 1, value: Vec2(0.75, 0.5)))
        flare.params["center"] = .point(path)
        func frame(_ effects: [EffectInstance], _ time: Double = 0) throws -> [UInt8] {
            card.effects = effects
            p.layers = [card]
            return try XCTUnwrap(renderer.renderPixels(project: p, time: time, preserveAlpha: true,
                                                       mediaURL: { URL(fileURLWithPath: $0) })).rgba
        }
        let base = try frame([])
        let left = (72 * 240 + 80) * 4, right = (72 * 240 + 160) * 4
        var previous: [UInt8] = []
        for index in 0...2 {
            flare.params["lens"] = .choice(index)
            let a = try frame([flare]), b = try frame([flare], 1)
            XCTAssertGreaterThan(a[left], 210)
            XCTAssertGreaterThan(b[right], 210)
            XCTAssertLessThan(a[right], 100)
            XCTAssertLessThan(b[left], 100)
            XCTAssertTrue(a != previous)
            XCTAssertTrue(stride(from: 3, to: a.count, by: 4).allSatisfy { a[$0] == base[$0] })
            previous = a
        }
        flare.params["blend"] = .number(Animated(100))
        XCTAssertTrue(try frame([flare]) == base)
        flare.params["blend"] = .number(Animated(0))
        flare.params["brightness"] = .number(Animated(0))
        XCTAssertTrue(try frame([flare]) == base)
    }

    func testSourceLumetriRetainsAlphaTimingAndVignetteCenter() throws {
        let renderer = try XCTUnwrap(Renderer.shared)
        var p = Project.new(name: "SDR", width: 128, height: 96, fps: 60, duration: 2, background: RGBA(0,0,0,0))
        var art = p.makeLayer(name: "Test card", content: .solid, size: Vec2(96, 64))
        art.fill = Animated(RGBA(0.4, 0.4, 0.4, 0.65))
        var report = ImportReport()
        var grade = AEPImporter.importEffect(AEProp(matchName: "ADBE Lumetri", kind: .group([])),
            timebase: 24576, layerStart: 0, layer: "Test card", report: &report)
        func frame(_ effects: [EffectInstance], _ time: Double = 0) throws -> [UInt8] {
            art.effects = effects
            p.layers = [art]
            return try XCTUnwrap(renderer.renderPixels(project: p, time: time, preserveAlpha: true,
                                                       mediaURL: { URL(fileURLWithPath: $0) })).rgba
        }
        let base = try frame([])
        XCTAssertTrue(try frame([grade]) == base)
        var temp = Animated(0.0)
        temp.insertKeyframe(Keyframe(time: 0, value: -50))
        temp.insertKeyframe(Keyframe(time: 1, value: 50))
        grade.params["temperature"] = .number(temp)
        let cool = try frame([grade])
        let warm = try frame([grade], 1)
        let center = (48 * 128 + 64) * 4
        XCTAssertGreaterThan(cool[center + 2], cool[center])
        XCTAssertGreaterThan(warm[center], warm[center + 2])
        XCTAssertTrue(try frame([grade]) == cool)
        grade.params["basic"] = .toggle(false)
        XCTAssertTrue(try frame([grade]) == base)
        grade.params["vAmount"] = .number(Animated(-1.5))
        let shaded = try frame([grade])
        let edge = (20 * 128 + 20) * 4
        XCTAssertLessThan(shaded[edge], base[edge])
        XCTAssertEqual(shaded[center], base[center])
        XCTAssertTrue(stride(from: 3, to: base.count, by: 4).allSatisfy { shaded[$0] == base[$0] && warm[$0] == base[$0] })
    }

    func testAEWarpPreservesNeutralPixelsAndScrubsBothWays() throws {
        guard let renderer = Renderer.shared else { throw XCTSkip("SKIP-GPU") }
        var p = Project.new(name: "Warp", width: 192, height: 128, fps: 60, duration: 2, background: RGBA(0, 0, 0, 0))
        var ink = p.makeLayer(name: "Source", content: .shape(.star), size: Vec2(128, 96))
        ink.fill = Animated(.white)
        func frame(_ effects: [EffectInstance]) throws -> [UInt8] {
            ink.effects = effects
            p.layers = [ink]
            return try XCTUnwrap(renderer.renderPixels(project: p, time: 0, preserveAlpha: true,
                mediaURL: { URL(fileURLWithPath: $0) })).rgba
        }
        let base = try frame([])
        var report = ImportReport()
        var warp = AEPImporter.importEffect(AEProp(matchName: "ADBE WRPMESH", kind: .group([])),
            timebase: 24576, layerStart: 0, layer: "Source", report: &report)
        warp.params["bend"] = .number(Animated(0))
        XCTAssertTrue(ImportedEffectRenderers.isNeutralWarp(warp))
        XCTAssertEqual(try frame([warp]), base)
        var perspective = Animated(0.0)
        perspective.insertKeyframe(Keyframe(time: 0, value: 0))
        perspective.insertKeyframe(Keyframe(time: 1, value: 50))
        warp.params["horizontal"] = .number(perspective)
        XCTAssertFalse(ImportedEffectRenderers.isNeutralWarp(warp))
        warp.params["horizontal"] = .number(Animated(0))
        for style in 0..<15 {
            warp.params["style"] = .choice(style)
            warp.params["bend"] = .number(Animated(-100))
            let inward = try frame([warp])
            warp.params["bend"] = .number(Animated(100))
            let outward = try frame([warp])
            XCTAssertNotEqual(inward, outward)
            XCTAssertEqual(inward[3], 0)
            XCTAssertEqual(outward[3], 0)
            XCTAssertTrue(inward.contains { $0 > 140 })
            XCTAssertTrue(outward.contains { $0 > 140 })
            warp.params["bend"] = .number(Animated(-100))
            XCTAssertEqual(try frame([warp]), inward)
        }
    }

    func testAETileAndFillUseSourceBoundsAndAlpha() throws {
        guard let renderer = Renderer.shared else { throw XCTSkip("SKIP-GPU") }
        var project = Project.new(name: "Source tiles", width: 96, height: 96, fps: 30,
                                  duration: 1, background: RGBA(0, 0, 0, 0))
        var art = project.makeLayer(name: "Ink", content: .solid, size: Vec2(32, 32))
        art.fill = Animated(.white)
        var report = ImportReport()
        func source(_ match: String) -> EffectInstance {
            AEPImporter.importEffect(AEProp(matchName: match, kind: .group([])), timebase: 24576,
                                     layerStart: 0, layer: "Ink", report: &report)
        }
        func pixels(_ stack: [EffectInstance]) throws -> [UInt8] {
            art.effects = stack
            project.layers = [art]
            return try XCTUnwrap(renderer.renderPixels(project: project, time: 0, preserveAlpha: true,
                                                       mediaURL: { URL(fileURLWithPath: $0) })).rgba
        }
        let center = (48 * 96 + 48) * 4
        var curve = source(SourceCurves.match)
        var table = (0..<1280).map { UInt8($0 % 256) }
        table[511] = 0 // Red white point
        table[1279] = 128 // Alpha white point
        curve.imported?.sourceCurves = table
        curve.imported?.support = .approximation
        curve.params["amount"] = .number(Animated(100))
        let mapped = try pixels([curve])
        XCTAssertLessThan(mapped[center], 3)
        XCTAssertGreaterThan(mapped[center+1], 120)
        XCTAssertEqual(Int(mapped[center+3]), 128, accuracy: 2)
        XCTAssertEqual(mapped[3], 0)
        curve.params["amount"] = .number(Animated(0))
        XCTAssertTrue(try pixels([curve]) == pixels([]))
        var balance = source("ADBE Color Balance (HLS)")
        balance.params["hue"] = .number(Animated(120))
        art.fill = Animated(RGBA(1,0,0,1))
        let rotated = try pixels([balance])
        XCTAssertLessThan(rotated[center], 5)
        XCTAssertGreaterThan(rotated[center+1], 245)
        balance.params["saturation"] = .number(Animated(-100))
        let gray = try pixels([balance])
        XCTAssertEqual(gray[center], gray[center+1])
        XCTAssertEqual(gray[center], gray[center+2])
        XCTAssertEqual(gray[3], 0)
        let hueDefinition = try XCTUnwrap(ImportedEffectRenderers.afterEffects(SourceHueRanges.match))
        var selective = hueDefinition.makeInstance()
        selective.params["band1.sat"] = .number(Animated(-100))
        let redBand = try pixels([selective])
        XCTAssertEqual(redBand[center], redBand[center + 1])
        XCTAssertGreaterThan(redBand[center], 60)
        XCTAssertEqual(redBand[3], 0)
        art.fill = Animated(RGBA(0,0,1,1))
        let blueBand = try pixels([selective])
        XCTAssertGreaterThan(blueBand[center+2], 245)
        XCTAssertLessThan(blueBand[center], 8)
        art.fill = Animated(.white)
        var bevel = source("ADBE Bevel Alpha")
        bevel.params["angle"] = .number(Animated(0))
        bevel.params["thickness"] = .number(Animated(3))
        bevel.params["intensity"] = .number(Animated(1))
        let right = try pixels([bevel])
        bevel.params["angle"] = .number(Animated(180))
        let left = try pixels([bevel])
        let edge = (48 * 96 + 32) * 4
        XCTAssertLessThan(right[edge], left[edge])
        XCTAssertGreaterThan(right[center], 250)
        XCTAssertEqual(left[edge+3], right[edge+3])
        XCTAssertEqual(left[edge-1], 0)
        XCTAssertEqual(right[edge-1], 0)

        var move = source("ADBE Geometry2")
        move.params["position"] = .point(Animated(Vec2(0.75, 0.5)))
        move.params["opacity"] = .number(Animated(50))
        for sample in [0, 1] {
            move.params["sampling"] = .choice(sample)
            let shifted = try pixels([move])
            XCTAssertEqual(shifted[(48 * 96 + 35) * 4 + 3], 0)
            XCTAssertEqual(Double(shifted[(48 * 96 + 48) * 4 + 3]), 128, accuracy: 2)
        }
        move.params["height"] = .number(Animated(0))
        XCTAssertEqual(try pixels([move])[(48 * 96 + 48) * 4 + 3], 0)

        var key = source("ADBE Linear Color Key2")
        key.params["key"] = .color(Animated(.white))
        key.params["tolerance"] = .number(Animated(1))
        var keep = key
        keep.params["operation"] = .choice(1)
        let removed = try pixels([key])
        let restored = try pixels([key,keep])
        XCTAssertLessThan(removed[center + 3], 5)
        XCTAssertGreaterThan(restored[center + 3], 250)
        XCTAssertLessThan(restored[3], 5)
        var gradient = source("ADBE 4ColorGradient")
        gradient.params["mode"] = .choice(3) // Multiply over white
        gradient.params["c1"] = .color(Animated(RGBA(1,0,0)))
        let ramp = try pixels([gradient])
        let stop = (40 * 96 + 40) * 4
        XCTAssertGreaterThan(ramp[stop], 245)
        XCTAssertLessThan(ramp[stop + 1], 8)
        XCTAssertLessThan(ramp[stop + 2], 8)
        XCTAssertEqual(ramp[3], 0)
        var minimum = source("ADBE Minimax")
        minimum.params["operation"] = .choice(0)
        minimum.params["channel"] = .choice(5)
        minimum.params["direction"] = .choice(1)
        minimum.params["radius"] = .number(Animated(5))
        let matte = try pixels([minimum])
        XCTAssertLessThan(matte[(48 * 96 + 34) * 4 + 3], 8)
        XCTAssertGreaterThan(matte[(34 * 96 + 48) * 4 + 3], 245)
        XCTAssertGreaterThan(matte[center + 3], 245)
        minimum.params["direction"] = .choice(2)
        let vertical = try pixels([minimum])
        XCTAssertLessThan(vertical[(34 * 96 + 48) * 4 + 3], 8)
        XCTAssertGreaterThan(vertical[(48 * 96 + 34) * 4 + 3], 245)
        minimum.params["edges"] = .toggle(true)
        let pinned = try pixels([minimum])
        XCTAssertGreaterThan(pinned[(34 * 96 + 48) * 4 + 3], 245)

        var tile = source("ADBE Tile")
        XCTAssertFalse(tile.bool("mirror"))
        tile.params["outW"] = .number(Animated(200))
        tile.params["mirror"] = .toggle(true)
        let fill = source("ADBE Fill")
        let a = try pixels([tile, fill])
        let repeatPixel = (48 * 96 + 21) * 4
        XCTAssertGreaterThan(a[repeatPixel], 245)
        XCTAssertLessThan(a[repeatPixel + 1], 8)
        XCTAssertGreaterThan(a[repeatPixel + 3], 245)
        XCTAssertLessThan(a[(21 * 96 + 48) * 4 + 3], 8)
        XCTAssertLessThan(a[(48 * 96 + 10) * 4 + 3], 8)
        var tint = source("ADBE Tint")
        tint.params["white"] = .color(Animated(RGBA(0, 1, 0)))
        let b = try pixels([tint, source("ADBE Exposure2")])
        XCTAssertLessThan(b[(48 * 96 + 48) * 4], 8)
        XCTAssertGreaterThan(b[(48 * 96 + 48) * 4 + 1], 245)
        XCTAssertLessThan(b[repeatPixel + 3], 8)
        var choker = source("ADBE Simple Choker")
        choker.params["choke"] = .number(Animated(4))
        let thin = try pixels([choker])
        choker.params["choke"] = .number(Animated(-4))
        let thick = try pixels([choker])
        XCTAssertLessThan(thin[(48 * 96 + 33) * 4 + 3], 8)
        XCTAssertGreaterThan(thick[(48 * 96 + 30) * 4 + 3], 245)
        XCTAssertGreaterThan(thick[(48 * 96 + 30) * 4], 245)
    }

    func testXMLBackdropAndHostEffectsUseTheOriginalStack() throws {
        let xml = """
        <scene width="96" height="96" fps="30" totalTime="3000">
          <shape s="rect" startTime="500" endTime="2500">
            <property name="size" type="vec2" value="32,32"/>
            <effect id="com.alightcreative.effects.lift"/>
            <effect id="com.alightcreative.effects.softglow">
              <property name="brightness" type="float" value="0.67"/>
              <property name="outsideAlpha" type="float" value="0.5"/>
            </effect>
            <effect id="com.alightcreative.effects.blink2"/>
            <effect id="com.alightcreative.effects.fade"/>
            <effect id="com.alightcreative.effects.chromakey"/>
            <effect id="com.alightcreative.replacecolor">
              <property name="alpha" type="float" value="1.0"/>
            </effect>
            <effect id="com.alightcreative.effects.colorhot">
              <property name="tint" type="vec3"><kf t="0" v="40,0.75,-0.1"/><kf t="1" v="400,1,0.4"/></property>
            </effect>
            <effect id="com.alightcreative.internal.smoothbevel"><property name="radius" type="float" value="12"/></effect>
          </shape>
        </scene>
        """
        let loaded = try AMImporter.load(data: Data(xml.utf8), fallbackName: "Backdrop").project
        let restored = try JSONDecoder().decode(Project.self, from: JSONEncoder().encode(loaded))
        let stack = try XCTUnwrap(restored.layers.first?.effects)
        XCTAssertEqual(stack.count, 8)
        guard stack.count == 8 else { return }
        for effect in stack {
            XCTAssertNotNil(EffectRegistry.definition(effect.typeID), effect.typeID)
            XCTAssertNotEqual(effect.imported?.support, .unavailable)
        }
        XCTAssertEqual(stack[1].number("brightness", 1), 67, accuracy: 0.001)
        XCTAssertEqual(stack[1].number("outsideAlpha", 1), 50, accuracy: 0.001)
        XCTAssertEqual(stack[5].number("alpha", 1), 100, accuracy: 0.001)
        XCTAssertEqual(stack[6].number("tint_hue", 2.5), 400, accuracy: 0.001)
        XCTAssertEqual(stack[6].number("tint_saturation", 0.5), 0.75, accuracy: 0.001)
        XCTAssertEqual(stack[6].number("tint_bias", 0.5), -0.1, accuracy: 0.001)
        XCTAssertEqual(stack[7].number("radius", 1), 12)
        let renderer = try XCTUnwrap(Renderer.shared)
        var project = Project.new(name: "Paste", width: 96, height: 96, fps: 30, duration: 3, background: RGBA(0,0,0,0))
        var swatch = project.makeLayer(name: "Moving", content: .solid, size: Vec2(32,32))
        swatch.transform.position = Animated(Vec2(72,48))
        var below = project.makeLayer(name: "Underlying", content: .solid, size: Vec2(16,32))
        below.transform.position = Animated(Vec2(64,48))
        below.fill = Animated(RGBA(0,1,0))
        func pixels(_ effects: [EffectInstance], _ time: Double = 1, background: Bool = false) throws -> [UInt8] {
            swatch.effects = effects
            project.layers = background ? [swatch, below] : [swatch]
            return try XCTUnwrap(renderer.renderPixels(project: project, time: time, preserveAlpha: true,
                                                       mediaURL: { URL(fileURLWithPath: $0) })).rgba
        }
        let left = (48 * 96 + 64) * 4
        let right = (48 * 96 + 80) * 4
        swatch.fill = Animated(RGBA(1,0,0))
        let copied = try pixels([stack[0]], background: true)
        XCTAssertGreaterThan(copied[left+1], 245)
        XCTAssertLessThan(copied[right+3], 5)
        let shifted = try pixels([stack[5]])
        XCTAssertGreaterThan(shifted[right+2], 245)
        XCTAssertLessThan(shifted[right], 5)
        XCTAssertLessThan(try pixels([stack[2]], 0.875)[right+3], 5)
        XCTAssertGreaterThan(try pixels([stack[2]], 0.625)[right+3], 245)
        for t in [0.75,2.25] {
            XCTAssertEqual(Int(try pixels([stack[3]], t)[right+3]), 128, accuracy: 2)
        }
        swatch.fill = Animated(RGBA(0,1,0))
        XCTAssertLessThan(try pixels([stack[4]])[right+3], 5)
        swatch.fill = Animated(RGBA(0.3,0.3,0.3))
        let plain = try pixels([])
        let lit = try pixels([stack[1]], background: true)
        XCTAssertGreaterThan(lit[right], plain[right])
    }

    func testXMLDrawingProgressKeepsSourceAndHonorsDisabledFlag() throws {
        let xml = """
        <scene width="96" height="96" fps="30" totalTime="3000">
          <drawing startTime="0" endTime="2000">
            <stroke points="0,0;16,16;36,16"/>
            <effect id="com.alightcreative.effects.drawing.progress">
              <property name="end" type="float"><kf t="0" v="0"/><kf t="1" v="80"/></property>
            </effect>
            <effect id="com.alightcreative.effects.drawing.progress" enabled="false">
              <property name="end" type="float" value="33"/>
            </effect>
          </drawing>
        </scene>
        """
        let p = try AMImporter.load(data: Data(xml.utf8), fallbackName: "Ink").project
        let line = try XCTUnwrap(p.layers.first)
        XCTAssertEqual(line.stroke.trimEnd.keyframes.last?.value, 80)
        XCTAssertEqual(line.effects.first?.imported?.support, .layerSettings)
        XCTAssertEqual(line.effects.last?.isEnabled, false)
    }

    func testXMLFlameResolvesExactIDAndRestoresItsOwnUnits() throws {
        let xml = """
        <scene width="64" height="64" fps="30" totalTime="2000">
          <shape s="rect" startTime="0" endTime="2000">
            <property name="size" type="vec2" value="32,32"/>
            <effect id="com.alightcreative.effects.flame">
              <property name="progress" type="float"><kf t="0" v="0.2"/><kf t="1" v="1.4"/></property>
              <property name="scale" type="float" value="1.15"/>
              <property name="angle" type="float" value="53"/>
              <property name="blendMode" type="int" value="2"/>
            </effect>
          </shape>
        </scene>
        """
        let p = try AMImporter.load(data: Data(xml.utf8), fallbackName: "Flame").project
        let result = try JSONDecoder().decode(Project.self, from: JSONEncoder().encode(p))
        let flame = try XCTUnwrap(result.layers.first?.effects.first)
        XCTAssertEqual(flame.typeID, "source.am.v1.com.alightcreative.effects.flame")
        let ref = try XCTUnwrap(ImportedEffectRenderers.xmlFragments["com.alightcreative.effects.flame"])
        XCTAssertEqual(EffectRegistry.definition(flame.typeID)?.id, ref.id)
        XCTAssertEqual(flame.number("progress", 0), 20, accuracy: 0.001)
        XCTAssertEqual(flame.number("progress", 2), 140, accuracy: 0.001)
        XCTAssertEqual(flame.number("scale", 0), 115, accuracy: 0.001)
        XCTAssertEqual(flame.number("angle", 0), 53, accuracy: 0.001)
        XCTAssertEqual(flame.choice("blendMode"), 2)
    }

    func testXMLTextShadowUsesSourceOffsetAndNeverInventsDefaultBlur() throws {
        let xml = """
        <scene width="320" height="240" fps="30" totalTime="2000">
          <text startTime="0" endTime="2000">
            <shadow direction="outside"><hardness value="1"/><offset value="0,0"/></shadow>
            <shadow direction="outside"><offset><kf t="0" v="-8,0"/><kf t="1" v="8,0"/></offset>
              <color value="#FF00FF00"/><alpha value="0.5"/></shadow>
            <content>Studio</content>
          </text>
        </scene>
        """
        let project = try AMImporter.load(data: Data(xml.utf8), fallbackName: "Shadow").project
        let layer = try XCTUnwrap(project.layers.first)
        XCTAssertTrue(layer.effects.isEmpty)
        let shadows = try XCTUnwrap(layer.text?.style?.shadows)
        XCTAssertEqual(shadows.count, 1)
        let shadow = try XCTUnwrap(shadows.first)
        XCTAssertEqual(shadow.offset(at: 0).x, -8, accuracy: 0.001)
        XCTAssertEqual(shadow.offset(at: 1).x, 0, accuracy: 0.001)
        XCTAssertEqual(shadow.offset(at: 2).x, 8, accuracy: 0.001)
        XCTAssertEqual(shadow.blur.staticValue, 0)
        XCTAssertEqual(shadow.color.staticValue, RGBA(0, 1, 0, 1))
        XCTAssertEqual(shadow.opacity.staticValue, 50)
    }

    func testNestedXMLKeepsOneLibraryAndAnimatedMediaGain() throws {
        let xml = """
        <scene width="320" height="240" fps="30" totalTime="4000">
          <embedScene label="Parent"><scene totalTime="4000">
            <bookmark t="375"/>
            <embedScene label="Inner"><scene totalTime="3000">
              <bookmark t="850"/>
              <shape startTime="500" endTime="2500" fillType="media" fillVideo="clip">
                <gain><kf t="0" v="0"/><kf t="1" v="0.8"/></gain>
              </shape>
            </scene></embedScene>
          </scene></embedScene>
        </scene>
        """
        let project = try AMImporter.load(data: Data(xml.utf8), fallbackName: "Nested").project
        let saved = try JSONEncoder().encode(project)
        let decoded = try JSONDecoder().decode(Project.self, from: saved)
        XCTAssertEqual(decoded.precomps.count, 2)
        XCTAssertTrue(decoded.precomps.allSatisfy { $0.precomps.isEmpty })
        let parent = decoded.precomps[0], child = decoded.precomps[1]
        XCTAssertEqual(parent.markers, [0.375])
        XCTAssertEqual(child.markers, [0.85])
        XCTAssertEqual(parent.layers.first?.content, .precomp(id: child.id))
        let clip = try XCTUnwrap(child.layers.first)
        XCTAssertEqual(clip.volume.value(at: 1.5), 40, accuracy: 0.001)
        XCTAssertEqual(clip.volume.value(at: 2.5), 80, accuracy: 0.001)
    }

    func testAlightMotionOscillateUsesSourceWaveSelector() throws {
        let xml = """
        <scene width="640" height="480" fps="30" totalTime="2000">
          <shape s="rect">
            <effect id="com.alightcreative.effects.oscillate3">
              <property name="type" type="int" value="1"/>
              <property name="angle" value="0"/><property name="freq" value="1"/><property name="mag" value="20"/>
            </effect>
          </shape>
        </scene>
        """
        let project = try AMImporter.load(data: Data(xml.utf8), fallbackName: "Wave").project
        let layer = try XCTUnwrap(project.layers.first)
        XCTAssertEqual(layer.effects.first?.choice("wave"), 1)
        XCTAssertEqual(Renderer.transformOffsets(layer, time: 0.125).dx, 10, accuracy: 1e-6)
    }

    func testAlightMotionTilesFillsShakeEdges() throws {
        guard let renderer = Renderer.shared else { throw XCTSkip("SKIP-GPU") }
        let xml = """
        <scene width="64" height="64" fps="30" totalTime="2000" bgcolor="#FF000000">
          <shape s="rect">
            <transform><location value="32,32,0"/></transform>
            <fillColor value="#FFFFFFFF"/>
            <property name="size" type="vec2" value="32,32"/>
            <effect id="com.alightcreative.effects.tile"><property name="mirror" value="true"/></effect>
            <effect id="com.alightcreative.effects.oscillate3">
              <property name="angle" value="0"/><property name="freq" value="1"/><property name="mag" value="16"/>
            </effect>
          </shape>
        </scene>
        """
        let project = try AMImporter.load(data: Data(xml.utf8), fallbackName: "Tiles").project
        let layer = try XCTUnwrap(project.layers.first)
        XCTAssertEqual(Renderer.transformOffsets(layer, time: 0.25).dx, 16, accuracy: 1e-6)
        let pixels = try XCTUnwrap(renderer.renderPixels(project: project, time: 0.25, mediaURL: { URL(fileURLWithPath: $0) })).rgba
        XCTAssertGreaterThan(pixels[(32 * 64 + 6) * 4], 230)
    }

    func testXMLRejectsUnsafeSceneSettingsAndSkipsInvalidLayerTiming() throws {
        let invalid = Data("<scene width=\"100000\" height=\"1080\" fps=\"60\"/>".utf8)
        XCTAssertThrowsError(try AMImporter.load(data: invalid, fallbackName: "Invalid"))
        let xml = """
        <scene width="640" height="480" fps="30" totalTime="2000">
          <shape label="Invalid" startTime="nan"/>
          <shape label="Valid" s="rect"/>
        </scene>
        """
        let result = try AMImporter.load(data: Data(xml.utf8), fallbackName: "Timing")
        XCTAssertEqual(result.project.layers.map(\.name), ["Valid"])
        XCTAssertEqual(result.report.missingCount, 1)
    }

    func testXMLPreservesTextBoxDisabledEffectsAndCameraParent() throws {
        let xml = """
        <scene width="1440" height="1080" totalTime="2000" fps="60">
          <nullobj id="1" label="Rig" hidden="true"><transform><location value="720,540,0"/></transform></nullobj>
          <camera id="2" label="Lens" parent="1" type="perspective">
            <transform><location value="0,0,-1247.076581"/></transform><fov value="60"/>
          </camera>
          <text id="3" label="Title" size="18" align="left" wrapWidth="295" font="imported?name=ArialMT.ttf">
            <content>  Title  </content>
            <effect id="com.alightcreative.effects.texttransform" hidden="true">
               <property name="offset" type="vec2" value="12,8"/>
            </effect>
            <effect id="com.alightcreative.effects.randomdisplace">
               <property name="evolution" type="float"><kf t="0" v="0"/><kf t="1" v="3.5"/></property>
               <property name="mag" type="float" value="20"/>
            </effect>
          </text>
        </scene>
        """
        let project = try AMImporter.load(data: Data(xml.utf8), fallbackName: "Test").project
        let rig = try XCTUnwrap(project.layers.first { $0.isNull })
        let camera = try XCTUnwrap(project.layers.first { $0.content == .camera })
        XCTAssertFalse(rig.isVisible)
        XCTAssertEqual(camera.parentID, rig.id)
        XCTAssertEqual(try XCTUnwrap(camera.camera).zoom.staticValue, 1247.076581, accuracy: 0.001)
        XCTAssertEqual(camera.camera?.affects2D, true)
        let title = try XCTUnwrap(project.layers.first { $0.content == .text })
        XCTAssertEqual(title.text?.string, "  Title  ")
        XCTAssertEqual(title.text?.boxWidth, 295)
        XCTAssertEqual(title.text?.importedFontReference, "imported?name=ArialMT.ttf")
        XCTAssertEqual(title.text?.animators.count, 0)
        XCTAssertEqual(title.effects.first?.isEnabled, false)
        let displacement = try XCTUnwrap(title.effects.last)
        XCTAssertEqual(displacement.imported?.sourceID, "alightMotion:com.alightcreative.effects.randomdisplace")
        XCTAssertEqual(displacement.imported?.support, .approximation)
        XCTAssertEqual(displacement.typeID, "source.am.v2.com.alightcreative.effects.randomdisplace")
        XCTAssertNotNil(EffectRegistry.definition(displacement.typeID))
        let evolution = displacement.imported?.properties.flatMap(\.children).first { $0.attributes?["name"] == "evolution" }
        XCTAssertEqual(evolution?.children.last?.attributes?["v"], "3.5")
        XCTAssertNotNil(EffectRegistry.definition("source.am.v1.com.alightcreative.effects.randomdisplace"))
    }

    func testAEAttachmentsKeepOriginalMatchNamesAndUnresolvedPluginSlots() throws {
        var report = ImportReport()
        let unknown = AEProp(matchName: "PEDG2", kind: .effect(
            RIFXChunk(id: "LIST", listType: "sspc", data: Data([1, 3, 5, 7]), children: [])))
        let instance = AEPImporter.importEffect(unknown, timebase: 24576, layerStart: 0, layer: "Art", report: &report)
        XCTAssertEqual(instance.imported?.sourceID, "afterEffects:PEDG2")
        XCTAssertEqual(instance.imported?.support, .unavailable)
        XCTAssertEqual(instance.imported?.properties.first?.bytes, Data([1, 3, 5, 7]))
        XCTAssertNil(EffectRegistry.definition(instance.typeID))
        XCTAssertNotEqual(instance.typeID, EffectRegistry.deepGlow.id)
        XCTAssertEqual(report.missingCount, 1)
        XCTAssertEqual(try JSONDecoder().decode(EffectInstance.self, from: JSONEncoder().encode(instance)), instance)

        let fixture = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "2_gaussian_animated", withExtension: "aep"))
        let project = try AEPImporter.load(url: fixture).project
        XCTAssertEqual(project.name, fixture.deletingPathExtension().lastPathComponent)
        XCTAssertEqual(project.importedFormat, .afterEffects)
        XCTAssertFalse(project.autoLength)
        let effect = try XCTUnwrap(project.layers.flatMap(\.effects).first { !$0.keyframeTimes.isEmpty })
        XCTAssertTrue(effect.imported?.sourceID.hasPrefix("afterEffects:ADBE Gaussian Blur") == true)
        XCTAssertFalse(effect.imported?.properties.isEmpty ?? true)
    }

    func testAMKeepsUnknownEffectBetweenSupportedEffects() throws {
        let xml = """
        <scene title="Slots" width="200" height="120" fps="30" totalTime="2000">
          <shape s="rect" startTime="0" endTime="2000">
            <effect id="com.alightcreative.effects.invert"/>
            <effect id="com.customfx.effects.unknown">
              <property name="amount" type="float"><kf t="0" v="1"/><kf t="1" v="4" e="hold"/></property>
            </effect>
            <effect id="com.alightcreative.effects.oscillate3">
              <property name="angle" value="0"/><property name="freq" value="1"/><property name="mag" value="20"/>
            </effect>
          </shape>
        </scene>
        """
        let project = try AMImporter.load(data: Data(xml.utf8), fallbackName: "Slots").project
        let effects = try XCTUnwrap(project.layers.first?.effects)
        XCTAssertEqual(effects.count, 3)
        XCTAssertEqual(effects[1].imported?.support, .unavailable)
        XCTAssertEqual(effects[1].imported?.properties.first?.children.first?.children.last?.attributes?["e"], "hold")
        XCTAssertEqual(effects[2].imported?.sourceID, "alightMotion:com.alightcreative.effects.oscillate3")
        let layer = try XCTUnwrap(project.layers.first)
        XCTAssertEqual(Renderer.transformOffsets(layer, time: 0.25).dx, 20, accuracy: 1e-7)
    }

    func testAMTextTransformAndDeepGlowKeepSourceIdentityAndKeys() throws {
        let xml = """
        <scene title="Titles" width="200" height="120" fps="30" totalTime="2000">
          <text label="Title" startTime="0" endTime="2000">
            <effect id="com.alightcreative.effects.texttransform">
              <property name="start" type="float"><kf t="0" v="0"/><kf t="1" v="1"/></property>
              <property name="offset" type="vec2" value="12,8"/>
              <property name="overlap" type="float" value="4"/>
            </effect>
            <effect id="com.alightcreative.effects.deepglow">
              <property name="rrr" type="float"><kf t="0" v="1"/><kf t="1" v="2"/></property>
            </effect>
            <content>Title</content>
          </text>
        </scene>
        """
        let result = try AMImporter.load(data: Data(xml.utf8), fallbackName: "Titles")
        let text = try XCTUnwrap(result.project.layers.first)
        let animator = try XCTUnwrap(text.text?.animators.first)
        XCTAssertEqual(animator.selector.start.keyframeTimes, [0, 2])
        XCTAssertEqual(animator.properties.position?.staticValue, Vec2(12, 8))
        XCTAssertEqual(text.effects.first?.imported?.support, .layerSettings)
        XCTAssertEqual(text.effects.first?.imported?.properties.first?.children.last?.attributes?["name"], "overlap")
        let glow = try XCTUnwrap(text.effects.last)
        XCTAssertNotNil(EffectRegistry.definition(glow.typeID))
        XCTAssertEqual(glow.imported?.matchName, "com.alightcreative.effects.deepglow")
        XCTAssertEqual(try XCTUnwrap(glow.params["rrr"]).number(at: 2), 200, accuracy: 0.00001)
        XCTAssertEqual(result.report.missingCount, 0)
    }

    @MainActor
    func testSourceShaderSurvivesCopyAndEditsBesideSameNamedEffect() throws {
        let xml = """
        <scene title="Source Colors" width="80" height="80" fps="30" totalTime="1000">
          <shape s="rect" startTime="0" endTime="1000">
            <effect id="com.alightcreative.effects.tritone">
              <property name="highlights" type="color">
                <kf t="0" v="#FFFF0000"/><kf t="1" v="#FF0000FF" e="cubicBezier 0.25 0 0.75 1"/>
              </property>
            </effect>
            <effect id="com.customfx.effects.tritone"/>
            <effect id="com.customfx.effects.shake2"/>
          </shape>
        </scene>
        """
        let source = try AMImporter.load(data: Data(xml.utf8), fallbackName: "Imported").project
        XCTAssertEqual(source.name, "Source Colors")
        XCTAssertEqual(source.importedFormat, .alightMotion)
        let layer = try XCTUnwrap(source.layers.first)
        let original = try XCTUnwrap(layer.effects.first)
        let reference = try XCTUnwrap(ReferenceFragmentCatalog.bySourceID["com.alightcreative.effects.tritone"])
        XCTAssertEqual(original.typeID, "source.am.v1.com.alightcreative.effects.tritone")
        XCTAssertEqual(EffectRegistry.definition(original.typeID)?.id, reference.id)
        XCTAssertEqual(layer.effects.dropFirst().map { $0.imported?.support }, [.unavailable, .unavailable])
        let native = EffectRegistry.tritone
        XCTAssertEqual(EffectRegistry.definition(original.typeID)?.name, native.name)
        XCTAssertNotEqual(original.typeID, native.id)
        var report = ImportReport()
        let ae = AEPImporter.importEffect(AEProp(matchName: "ADBE Tritone", kind: .group([])),
                                          timebase: 24576, layerStart: 0, layer: "Art", report: &report)
        XCTAssertEqual(ae.imported?.sourceID, "afterEffects:ADBE Tritone")
        XCTAssertEqual(ae.typeID, "source.ae.v2.ADBE Tritone")
        XCTAssertEqual(EffectRegistry.definition(ae.typeID)?.id, ae.typeID)
        XCTAssertEqual(EffectRegistry.definition("source.ae.v1.ADBE Tritone")?.id, native.id)
        XCTAssertNotEqual(ae.typeID, original.typeID)
        guard case .color(let colors)? = original.params["highlights"] else { return XCTFail("Missing source color track") }
        XCTAssertEqual(colors.keyframeTimes, [0, 1])
        XCTAssertEqual(colors.keyframes.first?.interpolation, .bezier)

        let root = FileManager.default.temporaryDirectory.appendingPathComponent("source-shader-\(UUID())", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ProjectStore(root: root)
        let sourceEditor = EditorState(project: source, store: store)
        sourceEditor.select(layer.id)
        sourceEditor.copyEffects([original.id])

        var project = Project.new(name: "Destination", width: 80, height: 80, fps: 30, duration: 3)
        var art = project.makeLayer(name: "Art", content: .solid, size: Vec2(80, 80))
        art.inPoint = 1
        art.outPoint = 3
        art.fill = Animated(.white)
        art.effects = [native.makeInstance()]
        art.effects[0].isEnabled = false
        project.layers = [art]
        let editor = EditorState(project: project, store: store)
        editor.select(art.id)
        editor.pasteEffects()
        let pasted = try XCTUnwrap(editor.selectedLayer?.effects.last)
        XCTAssertEqual(pasted.typeID, original.typeID)
        XCTAssertEqual(pasted.imported?.sourceID, original.imported?.sourceID)
        XCTAssertEqual(pasted.keyframeTimes, [1, 3])

        guard let renderer = Renderer.shared else { return XCTFail("Metal renderer unavailable") }
        func frame(_ project: Project) throws -> [UInt8] {
            try XCTUnwrap(renderer.renderPixels(project: project, time: 1.5, mediaURL: { store.mediaURL($0, projectID: project.id) })).rgba
        }
        let before = try frame(editor.project)
        editor.setEffectParam(pasted.id, "highlights") { value, _ in
            value = .color(Animated(RGBA(0, 1, 0)))
        }
        let reopened = try JSONDecoder().decode(Project.self, from: JSONEncoder().encode(editor.project))
        XCTAssertEqual(reopened.layers.first?.effects.last?.typeID, original.typeID)
        XCTAssertEqual(reopened.layers.first?.effects.last?.imported?.properties, original.imported?.properties)
        XCTAssertNotEqual(try frame(reopened), before)
    }

    @MainActor
    func testPasteSourceMotionIntoAnotherProjectAndReopen() async throws {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "am_shakes", withExtension: "xml"))
        let source = try AMImporter.load(data: Data(contentsOf: url), fallbackName: "Shake").project
        let sourceLayer = try XCTUnwrap(source.layers.first { layer in
            layer.effects.contains { $0.typeID == "source.am.v1.com.alightcreative.effects.oscillate3" && !$0.keyframeTimes.isEmpty }
        })
        let original = try XCTUnwrap(sourceLayer.effects.first { $0.typeID == "source.am.v1.com.alightcreative.effects.oscillate3" && !$0.keyframeTimes.isEmpty })
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("source-import-\(UUID())", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ProjectStore(root: root)
        let sourceEditor = EditorState(project: source, store: store)
        sourceEditor.select(sourceLayer.id)
        sourceEditor.copyEffects([original.id])

        var destination = Project.new(name: "Destination", width: 200, height: 120, fps: 30, duration: 4)
        var artwork = destination.makeLayer(name: "Art", content: .solid, size: Vec2(24, 24))
        artwork.inPoint = 0.5
        artwork.outPoint = 3.5
        destination.layers = [artwork]
        let editor = EditorState(project: destination, store: store)
        editor.select(artwork.id)
        editor.pasteEffects()
        let restored = try JSONDecoder().decode(Project.self, from: JSONEncoder().encode(editor.project))
        let pasted = try XCTUnwrap(restored.layers.first?.effects.first)
        XCTAssertNotEqual(pasted.id, original.id)
        XCTAssertEqual(pasted.imported?.sourceID, original.imported?.sourceID)
        XCTAssertEqual(pasted.imported?.properties, original.imported?.properties)
        XCTAssertNil(restored.importedFormat)
        var carrier = sourceLayer
        carrier.effects = [original]
        for progress in [0.0, 0.17, 0.36, 0.72, 0.9] {
            let sourceTime = sourceLayer.inPoint + progress * (sourceLayer.outPoint - sourceLayer.inPoint)
            let targetTime = artwork.inPoint + progress * (artwork.outPoint - artwork.inPoint)
            let before = Renderer.transformOffsets(carrier, time: sourceTime)
            let after = Renderer.transformOffsets(restored.layers[0], time: targetTime)
            XCTAssertEqual(before.dx, after.dx, accuracy: 1e-5)
            XCTAssertEqual(before.dy, after.dy, accuracy: 1e-5)
        }

        if Renderer.shared != nil {
            let output = URL(fileURLWithPath: "/tmp/awi-authoring/source-import", isDirectory: true)
            try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
            let export = try await Exporter().export(project: restored, settings: ExportSettings(format: .mp4),
                                                     mediaURL: { store.mediaURL($0, projectID: restored.id) }) { _ in }
            defer { try? FileManager.default.removeItem(at: export) }
            try Data(contentsOf: export).write(to: output.appendingPathComponent("alight-oscillate-pasted.mp4"), options: .atomic)
        }
    }
}
