import XCTest
import CoreText
import simd
@testable import AWIeffect

/// Text Studio Part 1: ids, migration, selectors, animated bounds, style stack, real per-letter 3D.
final class TextStudioEngineTests: XCTestCase {
    func testStudioPayloadKeepsLegacyCodingAndIndependentEdits() throws {
        var p = Project.new(name: "Snapshots", width: 540, height: 960, fps: 60)
        var layer = p.makeLayer(name: "Letters", content: .text, size: Vec2(480,160))
        var title = TextData(string: "ORBIT")
        title.migrateToCharIDs()
        title.style = TextStyleStack(frame: TextFrameStyle())
        title.text3D = Text3DOptions()
        title.letterRepeat = LetterRepeat()
        layer.text = title
        p.layers = [layer]
        var changed = p
        changed.layers[0].text?.style?.frame?.followsLetters = true
        changed.layers[0].text?.text3D?.planar = true
        changed.layers[0].text?.letterRepeat?.enabled = false
        XCTAssertEqual(p.layers[0].text, title)
        XCTAssertNotEqual(changed, p)
        let blob = try JSONEncoder().encode(changed)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: blob) as? [String: Any])
        let layers = try XCTUnwrap(json["layers"] as? [[String: Any]])
        let encoded = try XCTUnwrap(layers.first?["text"] as? [String: Any])
        XCTAssertEqual(encoded["string"] as? String, "ORBIT")
        XCTAssertNotNil(encoded["style"])
        XCTAssertNotNil(encoded["text3D"])
        XCTAssertEqual(try JSONDecoder().decode(Project.self, from: blob), changed)
        let legacy = try JSONDecoder().decode(TextData.self, from: Data(#"{"string":"Old"}"#.utf8))
        let flat = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(legacy)) as? [String: Any])
        XCTAssertNil(flat["style"])
        XCTAssertNil(flat["text3D"])
        XCTAssertNil(flat["letterRepeat"])
        XCTAssertEqual(MemoryLayout<StudioPayload<TextData>>.size, MemoryLayout<Int>.size)
        print("SKIP-INFO TEXT-SIZES layer=\(MemoryLayout<Layer>.stride) text=\(MemoryLayout<TextData>.stride)")
    }

    func testTextFrameFollowsVisibleLettersAndRetimes() throws {
        let text = TextData(string: "AB", fontSize: 96)
        let layout = TextEngine.shared.layout(text, time: 0)
        var states = TextEngine.glyphStates(text, layout: layout, time: 0, beats: [])
        XCTAssertEqual(states.count, 2)
        guard states.count == 2 else { return }
        var frame = TextFrameStyle()
        func rect() -> CGRect? {
            TextEngine.frameRect(frame, layout: layout, states: states, copies: [], track: nil, time: 0)
        }
        let full = try XCTUnwrap(rect())
        XCTAssertEqual(full.width, layout.bounds.width + 48, accuracy: 0.01)
        states[0].opacity = 0
        states[1].opacity = 0
        XCTAssertEqual(full, rect())
        frame.followsLetters = true
        XCTAssertNil(rect())
        states[0].opacity = 1
        let one = try XCTUnwrap(rect())
        states[1].opacity = 1
        states[1].offset = Vec2(160, -97)
        let both = try XCTUnwrap(rect())
        XCTAssertEqual(one.minX, both.minX, accuracy: 0.01)
        XCTAssertGreaterThan(both.maxX, one.maxX + 150)
        XCTAssertLessThan(both.minY, one.minY - 75)
        frame.horizontal.keyframes = [Keyframe(time: 0.25, value: 20), Keyframe(time: 0.75, value: 35)]
        var style = TextStyleStack(frame: frame)
        var traversal = AnimationTraversal(operation: .shift(1))
        style.traverse(&traversal)
        XCTAssertEqual(style.frame?.horizontal.keyframeTimes, [1.25, 1.75])
        XCTAssertEqual(try JSONDecoder().decode(TextStyleStack.self, from: JSONEncoder().encode(style)), style)
        let old = Data(#"{"fills":[],"strokes":[],"shadows":[]}"#.utf8)
        XCTAssertTrue(try JSONDecoder().decode(TextStyleStack.self, from: old).isEmpty)
    }

    @MainActor
    func testRepeatGripResolvesLayerAxisAndRetainsNegativeSpacing() throws {
        var p = Project.new(name: "Aim", width: 960, height: 540, fps: 60, duration: 2)
        var layer = p.makeLayer(name: "FREE", content: .text, size: Vec2(400, 100))
        let text = TextData(string: "FREE", fontSize: 80)
        layer.text = text
        layer.transform.rotation = Animated(37)
        layer.transform.scale = Animated(Vec2(80, 135))
        let fit = CGRect(x: 20, y: 60, width: 320, height: 180)
        for spatial in [false, true] {
            layer.is3D = spatial
            p.layers = [layer]
            let geo = TextCanvasGeometry(layer: layer, project: p, text: text, time: 0, fit: fit)
            for center in [CGPoint(x: fit.midX, y: fit.midY), CGPoint(x: fit.maxX - 4, y: fit.minY + 2)] {
                for spacing in [-72.0, 0, 72] {
                    for angle in [-147.0, -30, 0, 90, 160] {
                        let grip = try XCTUnwrap(geo.repeatGrip(from: center, direction: angle, spacing: spacing))
                        XCTAssertTrue(fit.insetBy(dx: 21, dy: 21).contains(grip.handle))
                        let actual = try XCTUnwrap(geo.repeatAngle(from: center, to: grip.tip, spacing: spacing))
                        XCTAssertEqual(actual, angle, accuracy: 0.001)
                    }
                }
                XCTAssertNil(geo.repeatAngle(from: center, to: center, spacing: 1))
            }
        }
    }

    func testRepeatHingeFollowsSpreadAndKeepsLocalKeys() throws {
        var text = TextData(string: "E", fontSize: 80)
        var copies = LetterRepeat()
        copies.count = Animated(2)
        copies.spread = Animated(50)
        let oldData = try JSONEncoder().encode(copies)
        XCTAssertNil(try JSONDecoder().decode(LetterRepeat.self, from: oldData).hinge)
        var h = LetterRepeat.Hinge()
        h.tiltX = Animated(30)
        h.tiltY.insertKeyframe(Keyframe(time: 0, value: -15))
        h.pivotY = Animated(-40)
        copies.hinge = h
        var local = LetterRepeat.Adjustment()
        local.hinge = LetterRepeat.Hinge()
        local.hinge?.tiltX.insertKeyframe(Keyframe(time: 0, value: -5))
        local.hinge?.pivotY = Animated(10)
        copies.adjustments[2] = local
        var shift = AnimationTraversal(operation: .shift(2))
        copies.traverse(&shift)
        text.letterRepeat = try JSONDecoder().decode(LetterRepeat.self, from: JSONEncoder().encode(copies))
        XCTAssertEqual(text.letterRepeat?.hinge?.tiltY.keyframeTimes, [2])
        XCTAssertEqual(text.letterRepeat?.adjustments[2]?.hinge?.tiltX.keyframeTimes, [2])
        let layout = TextEngine.shared.layout(text, time: 2)
        let states = TextEngine.glyphStates(text, layout: layout, time: 2)
        let instances = TextEngine.repeats(text, layout: layout, states: states, time: 2)
        XCTAssertEqual(instances.map { $0.state.rotX }, [25, 15])
        XCTAssertEqual(instances.map { $0.state.rotY }, [-15, -7.5])
        XCTAssertEqual(instances.map { $0.state.anchor.y }, [-30, -40])
        XCTAssertEqual(states.first?.anchor, Vec2.zero)
    }

    func testCascadeEditableTitleRoundTripAndMovie() async throws {
        guard Renderer.shared != nil else { throw XCTSkip("SKIP-GPU: no Metal device") }
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        let store = ProjectStore(root: root)
        let review = URL(fileURLWithPath: "/tmp/awi-authoring/cascade", isDirectory: true)
        try fm.createDirectory(at: review, withIntermediateDirectories: true)
        let ivory = RGBA(1, 0.976, 0.863)
        let lime = RGBA(0.82, 1, 0.21)
        var p = Project.new(name: "Afterimage", width: 1080, height: 1352, fps: 60,
                            duration: 3.6, background: RGBA(0.107, 0.122, 0.71))
        for (row, word) in ["AFTER", "IMAGE"].enumerated() {
            let sign = row == 0 ? 1.0 : -1.0
            let start = row == 0 ? 0.10 : 0.45
            var l = p.makeLayer(name: word, content: .text, size: Vec2(940, 380))
            l.transform.position = Animated(Vec2(540, 676 - sign * 129))
            var t = TextData(string: word, fontName: "HelveticaNeue-CondensedBlack", fontSize: 332)
            t.tracking = Animated(-8)
            t.fill = Animated(row == 0 ? ivory : lime)
            var enter = TextCascade.make(start: start, end: start + 1.20)
            enter.name = "Counterturn"
            enter.properties.position = Animated(Vec2(272 * sign, 305 * sign))
            enter.properties.rotation = Animated(108 * sign)
            enter.properties.rotationY = Animated(56 * sign)
            enter.cascade?.order = row == 0 ? .forward : .reverse
            enter.cascade?.spread = 56
            enter.cascade?.bounce = row == 0 ? 18 : 28
            var leave = TextCascade.make(start: 2.35 + start, end: 3.55)
            leave.name = "Split away"
            leave.cascade?.exit = true
            leave.cascade?.bounce = 0
            leave.cascade?.order = .centerOut
            leave.properties.rotation = Animated(-18 * sign)
            leave.properties.position = Animated(Vec2(36 * sign, -612 * sign))
            t.ensureCharIDs()
            t.animators = [enter, leave]
            l.text = t
            p.layers.append(l)
        }
        for (i, credit) in ["01   /   PERSISTENCE OF VISION", "A F T E R I M A G E     +     60 HZ"].enumerated() {
            var l = p.makeLayer(name: credit, content: .text, size: Vec2(950, 70))
            let y = i == 0 ? 118.0 : 1234.0
            let x = i == 0 ? 438.0 : 642.0
            var pos = Animated(Vec2(x, y))
            pos.insertKeyframe(Keyframe(time: 0, value: Vec2(x, y)))
            pos.insertKeyframe(Keyframe(time: 3.6, value: Vec2(1080 - x, y)))
            l.transform.position = pos
            var t = TextData(string: credit, fontName: "Menlo-Bold", fontSize: 23)
            t.tracking = Animated(2)
            t.fill = Animated(ivory)
            l.text = t
            p.layers.append(l)
        }
        let package = try ProjectPackage.export(p, store: store)
        defer { try? fm.removeItem(at: package) }
        let bytes = try Data(contentsOf: package)
        let opened = try ProjectPackage.importPackage(bytes, store: store)
        XCTAssertEqual(opened.layers.first?.text?.animators, p.layers.first?.text?.animators)
        try bytes.write(to: review.appendingPathComponent("Afterimage.awi"), options: .atomic)
        let settings = ExportSettings(scale: 0.5, format: .mp4, bitrateMbps: 10)
        let movie = try await Exporter().export(project: opened, settings: settings,
                                                 mediaURL: { URL(fileURLWithPath: $0) }) { _ in }
        defer { try? fm.removeItem(at: movie) }
        let output = try Data(contentsOf: movie)
        XCTAssertGreaterThan(output.count, 9000)
        try output.write(to: review.appendingPathComponent("Afterimage.mp4"), options: .atomic)
    }

    func testBatchedSelectionMatchesIndividualGlyphs() {
        var text = TextData(string: "GO NORTH\nONE TWO THREE", fontSize: 54)
        text.ensureCharIDs()
        let layout = TextEngine.shared.layout(text, time: 0)
        let beats = [0.3, 0.6]
        for unit in TextUnit.allCases {
            for kind in SelectorKind.allCases {
                var a = TextAnimator(name: "Study")
                a.selector.basedOn = unit
                a.selector.randomize = true
                a.selector.start = Animated(12.0)
                a.selector.end = Animated(68.0)
                a.selector.seed = -14
                var s = TextSelector()
                s.basedOn = unit
                s.kind = kind
                s.mode = .intersect
                var exact = TextSelector()
                exact.targetIDs = Array(text.resolvedCharIDs.prefix(3))
                exact.amount = Animated(60.0)
                exact.mode = .subtract
                a.selectors = [s, exact]
                let fast = TextEngine.selectionWeights(a, layout: layout, time: 0.32, beats: beats)
                let individually = layout.glyphs.map { TextEngine.selection(a, glyph: $0, layout: layout, time: 0.32, beats: beats) }
                XCTAssertEqual(fast, individually)
            }
        }
    }

    func testCascadePosesAt60HzAnd3DReopen() throws {
        var text = TextData(string: "FREE", fontSize: 60)
        text.ensureCharIDs()
        text.animators = [TextCascade.make(start: 0, end: 1)]
        let layout = TextEngine.shared.layout(text, time: 0)
        let frames = (0...60).map { frame in
            TextEngine.glyphStates(text, layout: layout, time: Double(frame) / 60)
        }
        XCTAssertEqual(frames[0].count, 4)
        let first = try XCTUnwrap(frames[0].first)
        XCTAssertEqual(first.offset, Vec2(500, 500))
        XCTAssertEqual(first.rotation, 180)
        XCTAssertEqual(first.scale, .zero)
        XCTAssertGreaterThan(try XCTUnwrap(frames[15].first?.scale.x), 1.2)
        XCTAssertEqual(frames[30].first?.offset, Vec2.zero)
        XCTAssertEqual(frames[30].last?.rotation, 180)
        XCTAssertTrue(frames[60].allSatisfy { $0.scale == Vec2(1, 1) && $0.offset == .zero && $0.rotation == 0 })
        for i in (0...60).reversed() {
            let back = TextEngine.glyphStates(text, layout: layout, time: Double(i) / 60)
            XCTAssertEqual(back.map(\.scale), frames[i].map(\.scale))
            XCTAssertEqual(back.map(\.offset), frames[i].map(\.offset))
        }
        var project = Project.new(name: "Cascade", width: 720, height: 720, fps: 60, duration: 4)
        var l = project.makeLayer(name: "title", content: .text, size: Vec2(300, 120))
        l.text = text
        var visit = AnimationTraversal(operation: .shift(2))
        l.traverseAnimations(&visit)
        let layer = try JSONDecoder().decode(Layer.self, from: JSONEncoder().encode(l))
        XCTAssertEqual(layer.text?.animators.first?.cascade?.progress.keyframes.map(\.time), [2, 3])
        XCTAssertTrue(Renderer.text3DGlyphs(layer, time: 2, beats: []).isEmpty)
        XCTAssertEqual(Renderer.text3DGlyphs(layer, time: 2.5, beats: []).count, 3)
        XCTAssertEqual(Renderer.text3DGlyphs(layer, time: 3, beats: []).count, 4)
    }

    func testTitleTemplateUsesClipLocalTimeAndKeepsDestinationType() throws {
        var project = Project.new(name: "Library", width: 1080, height: 1920, fps: 60, duration: 20)
        var source = project.makeLayer(name: "A", content: .text, size: Vec2(400, 300))
        source.inPoint = 2
        source.outPoint = 5
        var t = TextData(string: "HELLO", fontName: "Avenir", fontSize: 108)
        t.charIDs = [11, 12, 13, 14, 15]
        let red = RGBA(hex: 0xff4400)
        t.fill = Animated(red)
        t.charStyles = [12: TextCharStyle(fontName: "Avenir", fill: red)]
        t.colorSpans = [TextColorSpan(start: 0, end: 1, color: red)]
        t.text3D = Text3DOptions()
        var amount = Animated(0.0)
        amount.insertKeyframe(Keyframe(time: 3.5, value: 44.0))
        var fill = TextFillLayer()
        fill.angle = amount
        t.style = TextStyleStack(fills: [fill])
        var slot = Animated(-1.0)
        slot.insertKeyframe(Keyframe(time: 2, value: -1.0))
        slot.insertKeyframe(Keyframe(time: 3.5, value: 0.0))
        slot.insertKeyframe(Keyframe(time: 5, value: -1.0))
        t.fontCues = [TextFontCue(fonts: ["Menlo-Regular"], slot: slot)]
        var effect = EffectInstance(typeID: "awi.test", params: ["amount": .number(amount)])
        effect.imported = ImportedEffect(format: .alightMotion, matchName: "test.field", displayName: "Field",
                                         support: .nativeAdapter, phaseOrigin: 2.75, rateScale: -2, sourceDuration: 3)
        var a = TextCascade.make(start: 2, end: 3.5, targets: [12, 15])
        a.letterEffects = [effect]
        t.animators = [a]
        t.letterRepeat = LetterRepeat(targets: [15])
        source.text = t
        source.effects = [effect]
        let item = try XCTUnwrap(TitleTemplate(name: "Sunrise", layer: source))
        XCTAssertEqual(item.treatmentLabel, "1 animator  ·  2 effects")
        let bytes = try JSONEncoder().encode(item)
        XCTAssertFalse(String(decoding: bytes, as: UTF8.self).contains("HELLO"))
        let saved = try JSONDecoder().decode(TitleTemplate.self, from: bytes)
        var dest = project.makeLayer(name: "B", content: .text, size: Vec2(600, 240))
        dest.inPoint = 7
        dest.outPoint = 12
        var original = TextData(string: "A👋🏽B", fontName: "Georgia", fontSize: 188)
        original.charIDs = [66, 77, 88]
        original.charStyles = [77: TextCharStyle(fontName: "Courier", sizePercent: 80)]
        original.boxWidth = 560
        original.alignment = .right
        original.tracking = Animated(24)
        dest.text = original
        let puppet = EffectInstance(typeID: "awi18.puppet", params: [:])
        dest.effects = [puppet, EffectInstance(typeID: "replaceMe", params: [:])]
        for fit in [true, false] {
            var copy = dest
            XCTAssertTrue(saved.apply(to: &copy, fit: fit))
            let expected = fit ? 9.5 : 8.5
            let title = try XCTUnwrap(copy.text)
            XCTAssertEqual(title.string, original.string)
            XCTAssertEqual(title.fontName, original.fontName)
            XCTAssertEqual(title.fontSize, original.fontSize)
            XCTAssertEqual(title.charStyles?[77]?.fontName, "Courier")
            XCTAssertEqual(title.charStyles?[77]?.sizePercent, 80)
            XCTAssertEqual(title.charStyles?[77]?.fill, red)
            XCTAssertEqual(title.colorSpans.first?.ids, [66])
            XCTAssertEqual(title.tracking, original.tracking)
            XCTAssertEqual(title.alignment, original.alignment)
            XCTAssertEqual(title.boxWidth, original.boxWidth)
            XCTAssertEqual(title.animators.first?.selector.targetIDs, [77])
            XCTAssertEqual(title.animators.first?.cascade?.progress.keyframeTimes, [7, expected])
            let letter = try XCTUnwrap(title.animators.first?.letterEffects?.first)
            XCTAssertEqual(letter.keyframeTimes, [expected])
            XCTAssertEqual(letter.imported, copy.effects.last?.imported)
            let clock = try XCTUnwrap(letter.imported)
            XCTAssertEqual(clock.sourceID, "alightMotion:test.field")
            XCTAssertEqual(clock.sourceDuration, 3)
            // A reversed field should still show the same phase at the retimed key.
            let phase = (expected - (try XCTUnwrap(clock.phaseOrigin))) * (try XCTUnwrap(clock.rateScale))
            XCTAssertEqual(phase, -1.5, accuracy: 1e-8)
            XCTAssertEqual(title.style?.fills.first?.angle.keyframeTimes, [expected])
            XCTAssertEqual(title.fontCues?.first?.font(at: expected), "Menlo-Regular")
            XCTAssertNil(title.letterRepeat)
            XCTAssertNotNil(title.text3D)
            XCTAssertEqual(copy.effects.map(\.typeID), ["awi18.puppet", "awi.test"])
            XCTAssertEqual(copy.effects.first, puppet)
            XCTAssertEqual(copy.effects.last?.keyframeTimes, [expected])
            XCTAssertNotEqual(copy.effects.last?.id, effect.id)
            XCTAssertNotEqual(title.style?.fills.first?.angle.keyframes.first?.id, amount.keyframes.first?.id)
            XCTAssertTrue(saved.apply(to: &copy, fit: fit))
            XCTAssertEqual(copy.effects.count, 2)
            XCTAssertEqual(copy.text?.animators.count, 1)
        }
    }

    func testTitleTemplatePreviewRespectsSourcePhaseAndMemoryBudget() throws {
        for span in [0.01, 1.0, 3.0, 5.0, 8.0, 20.0, 86400.0] {
            let (count, width) = TitleTemplatePreview.samples(span: span, moving: true)
            XCTAssertLessThanOrEqual(count * width * (width / 2) * 4, 16 * 1024 * 1024)
            XCTAssertEqual(count, max(2, min(192, Int((span * 24).rounded()))))
            XCTAssertGreaterThanOrEqual(width, 192)
            XCTAssertEqual(TitleTemplatePreview.samples(span: span, moving: false).count, 1)
        }
        guard let renderer = Renderer.shared else { throw XCTSkip("Metal unavailable") }
        var p = Project.new(name: "Type", width: 960, height: 480, fps: 60, duration: 20)
        var layer = p.makeLayer(name: "Original", content: .text, size: Vec2(800, 180))
        layer.inPoint = 2
        layer.outPoint = 5
        var title = TextData(string: "TOKYO", fontSize: 108)
        title.fill.keyframes = [Keyframe(time: 2, value: RGBA(hex: 0x26345A)),
                                Keyframe(time: 3.5, value: RGBA(hex: 0xF26432)),
                                Keyframe(time: 5, value: RGBA(hex: 0x74DAC9))]
        var arrival = TextCascade.make(start: 2, end: 5)
        arrival.properties.position = Animated(Vec2(0, 48))
        arrival.properties.rotation = Animated(0)
        arrival.properties.scale = Animated(Vec2(75, 75))
        title.animators = [arrival]
        layer.text = title
        let saved = try XCTUnwrap(TitleTemplate(name: "City", layer: layer))
        layer.inPoint = 7
        layer.text = TextData(string: "OSAKA", fontName: "Helvetica-Bold", fontSize: 98)
        func preview(_ length: Double, _ fit: Bool) throws -> Project {
            var dest = layer
            dest.outPoint = 7 + length
            return try XCTUnwrap(TitleTemplatePreview.scene(saved, on: dest, fit: fit, markers: []))
        }
        func pixels(_ scene: Project, _ t: Double) throws -> [UInt8] {
            try XCTUnwrap(renderer.renderPixels(project: scene, time: 7 + t, renderScale: 0.25,
                preserveAlpha: true, mediaURL: { _ in URL(fileURLWithPath: "/dev/null") })).rgba
        }
        let original = try preview(3, false)
        let reference = try pixels(original, 1.5)
        XCTAssertTrue(reference.contains { $0 > 0 })
        XCTAssertFalse(try pixels(original, 0.75) == reference)
        for span in [5.0, 8.0] {
            let adapted = try preview(span, true)
            XCTAssertEqual(adapted.layers.first?.text?.string, "OSAKA")
            XCTAssertTrue(try pixels(adapted, span / 2) == reference)
            XCTAssertTrue(try pixels(preview(span, false), 1.5) == reference)
        }
    }

    func testTitleTemplateStaticLookPreviewAndIndependentAssets() throws {
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: tmp) }
        let library = TitleTemplateStore(root: tmp.appendingPathComponent("Templates"))
        let media = tmp.appendingPathComponent("Media")
        try fm.createDirectory(at: media, withIntermediateDirectories: true)
        var p = Project.new(name: "Title", width: 720, height: 1280, fps: 60, duration: 3)
        var layer = p.makeLayer(name: "One", content: .text, size: Vec2(440, 200))
        layer.text = TextData(string: "Hello")
        layer.text?.fill = Animated(RGBA(hex: 0x88ff33))
        let look = try XCTUnwrap(TitleTemplate(name: "Static", layer: layer))
        var dst = layer
        dst.text = TextData(string: "New")
        let scene = try XCTUnwrap(TitleTemplatePreview.scene(look, on: dst, fit: true, markers: []))
        XCTAssertEqual(scene.layers.first?.text?.string, "New")
        XCTAssertEqual(scene.layers.first?.text?.fill, layer.text?.fill)
        XCTAssertNotEqual(dst.text?.fill, layer.text?.fill)
        let bytes = Data([23, 44, 82])
        let original = media.appendingPathComponent("colors.cube")
        try bytes.write(to: original)
        layer.effects = [EffectInstance(typeID: "test", params: [:], text: ["file": "colors.cube"])]
        let item = try XCTUnwrap(TitleTemplate(name: "Keep", layer: layer))
        try library.save(item, media: media)
        try fm.removeItem(at: original)
        try library.rename(item, to: "New look")
        let reloaded = try XCTUnwrap(library.load().first)
        XCTAssertEqual(reloaded.name, "New look")
        let files = try library.prepare(reloaded, media: media)
        XCTAssertTrue(reloaded.apply(to: &dst, files: files))
        try library.delete(reloaded.id)
        let file = try XCTUnwrap(dst.effects.first?.text?["file"])
        XCTAssertNotEqual(file, "colors.cube")
        XCTAssertEqual(try Data(contentsOf: media.appendingPathComponent(file)), bytes)
        XCTAssertTrue(try library.load().isEmpty)
        dst.isLocked = true
        XCTAssertFalse(look.apply(to: &dst))
    }

    func testMotionShelfRetimeAndLetterTargetsAcrossProjects() throws {
        var project = Project.new(name: "Lyrics", width: 1080, height: 1350, fps: 60)
        var layer = project.makeLayer(name: "Phrase", content: .text, size: Vec2(900,300))
        layer.inPoint = 2
        layer.outPoint = 6
        var title = TextData(string: "A👋🏽BC", fontSize: 130)
        title.charIDs = [12, 55, 33, 28]
        var entry = TextCascade.make(start: 2, end: 3, targets: [55, 28])
        entry.cascade?.unit = .words
        entry.cascade?.bounce = 0
        entry.properties.rotation = Animated(0.0)
        var leave = TextCascade.make(start: 5, end: 6)
        leave.cascade?.exit = true
        leave.stagger = TextStagger(delay: 0.4, span: 1)
        title.animators = [entry, leave]
        layer.text = title
        XCTAssertNil(TextMotionTemplate(name: "  ", layer: layer))
        let item = try XCTUnwrap(TextMotionTemplate(name: " Float / exit ", layer: layer))
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let shelf = TextMotionLibrary(folder: dir)
        defer { try? FileManager.default.removeItem(at: dir) }
        try shelf.save(item)
        let motion = try XCTUnwrap(shelf.load().first)
        XCTAssertEqual(motion.name, "Float / exit")
        XCTAssertEqual(motion.animators.first?.selector.targetIDs, [1, 3])
        var target = TextData(string: "GO", fontSize: 80)
        target.charIDs = [7, 44]
        let original = TextAnimator(name: "Existing")
        target.animators = [original]
        let first = try XCTUnwrap(motion.apply(to: &target, start: 7, duration: 2, fit: true))
        XCTAssertEqual(target.animators.count, 3)
        XCTAssertEqual(target.animators.first, original)
        XCTAssertEqual(target.animators[1].selector.targetIDs, [44])
        XCTAssertEqual(target.animators[1].cascade?.progress.keyframeTimes, [7, 7.5])
        XCTAssertEqual(target.animators[2].cascade?.progress.keyframeTimes, [8.5, 9])
        XCTAssertEqual(target.animators[2].stagger?.delay, 0.2)
        XCTAssertEqual(target.animators[2].stagger?.span, 0.5)
        XCTAssertEqual(target.animators[1].cascade?.bounce, 0)
        let firstKey = try XCTUnwrap(target.animators[1].cascade?.progress.keyframes.first?.id)
        let second = try XCTUnwrap(motion.apply(to: &target, start: 7, duration: 2, fit: false, wholeTitle: true))
        XCTAssertNotEqual(first, second)
        XCTAssertEqual(target.animators.count, 3)
        XCTAssertNotEqual(firstKey, target.animators[1].cascade?.progress.keyframes.first?.id)
        XCTAssertNil(target.animators[1].selector.targetIDs)
        XCTAssertEqual(target.animators[2].cascade?.progress.keyframeTimes, [10, 11])
        XCTAssertEqual(target.string, "GO")
        XCTAssertEqual(target.fontSize, 80)
        XCTAssertEqual(layer.text, title)
        try shelf.delete(motion)
        XCTAssertTrue(try shelf.load().isEmpty)
        XCTAssertEqual(target.animators[2].cascade?.exit, true)
    }

    func testCascadeReuseMovesAllTimingWithoutChangingSourceTitle() throws {
        var project = Project.new(name: "Lyrics", width: 1080, height: 1350, fps: 60)
        var layer = project.makeLayer(name: "Phrase", content: .text, size: Vec2(900,300))
        var title = TextData(string: "AFTER IMAGE", fontSize: 130)
        title.ensureCharIDs()
        var entry = TextCascade.make(start: 0.125, end: 1)
        entry.properties.rotation = Animated(0.0)
        entry.cascade?.unit = .words
        entry.cascade?.bounce = 0
        entry.cascade?.spread = 0
        var exit = TextCascade.make(start: 2, end: 2.75)
        exit.cascade?.exit = true
        title.animators = [entry, exit]
        layer.text = title
        layer.outPoint = 3
        var reused = layer
        reused.shiftTiming(by: 4, duration: 10)
        reused.text?.setString("IN THE MORNING")
        let copied = try XCTUnwrap(reused.text)
        XCTAssertEqual(copied.animators.first?.cascade?.unit, .words)
        XCTAssertEqual(copied.animators.first?.cascade?.bounce, 0)
        XCTAssertEqual(copied.animators.first?.properties.rotation?.value(at: 4.5), 0)
        XCTAssertEqual(copied.animators.first?.cascade?.progress.keyframeTimes, [4.125, 5])
        XCTAssertEqual(copied.animators.last?.cascade?.progress.keyframeTimes, [6, 6.75])
        XCTAssertEqual(reused.keyframeTimes, [4.125, 5, 6, 6.75])
        XCTAssertEqual(layer.keyframeTimes, [0.125, 1, 2, 2.75])
        XCTAssertEqual(layer.text, title)
        XCTAssertEqual(try JSONDecoder().decode(Layer.self, from: JSONEncoder().encode(reused)), reused)
    }

    func testCascadeByWordAndSelectedLetters() throws {
        var text = TextData(string: "GO UP", fontSize: 60)
        text.ensureCharIDs()
        var a = TextCascade.make(start: 0, end: 1)
        a.cascade?.unit = .words
        a.cascade?.order = .reverse
        text.animators = [a]
        let layout = TextEngine.shared.layout(text, time: 0)
        let states = TextEngine.glyphStates(text, layout: layout, time: 0.5)
        let turns = zip(layout.glyphs, states).compactMap { g, s in g.isSpace ? nil : s.rotation }
        XCTAssertEqual(turns, [180, 180, 0, 0])
        a.selector.targetIDs = [text.resolvedCharIDs[1]]
        a.cascade?.exit = true
        a.cascade?.bounce = 0
        text.animators = [a]
        let mid = TextEngine.glyphStates(text, layout: layout, time: 0.5)
        XCTAssertEqual(mid.filter { $0.rotation != 0 }.map(\.rotation), [90])
        let end = TextEngine.glyphStates(text, layout: layout, time: 1)
        XCTAssertEqual(end.filter { $0.scale == .zero }.count, 1)
    }

    private let green = RGBA(0, 1, 0)

    func testFontAxisTimingCachesAndReopen() throws {
        let weight = 0x77676874
        var a = Animated(100.0)
        a.insertKeyframe(Keyframe(time: 0, value: 100, interpolation: .linear))
        a.insertKeyframe(Keyframe(time: 1, value: 900, interpolation: .linear))
        var text = TextData(string: "Wave")
        text.fontAxes = [weight: a]
        let saved = try JSONEncoder().encode(text)
        let restored = try JSONDecoder().decode(TextData.self, from: saved)
        XCTAssertEqual(restored.fontAxes?[weight]?.value(at: 0.5), 500)
        let first = TextEngine.shared.layout(restored, time: 0)
        let last = TextEngine.shared.layout(restored, time: 1)
        XCTAssertNotEqual(first.glyphs.first?.variationKey, last.glyphs.first?.variationKey)
        var project = Project.new(name: "axes", width: 500, height: 500, fps: 30, duration: 4, background: .black)
        var layer = project.makeLayer(name: "title", content: .text, size: Vec2(300, 120))
        layer.text = restored
        var visit = AnimationTraversal(operation: .scaleTime(0, 2))
        layer.traverseAnimations(&visit)
        XCTAssertEqual(layer.text?.fontAxes?[weight]?.keyframes.last?.time, 2)
        XCTAssertEqual(EditableFontAxis.key([1: 3, 2: 4]), EditableFontAxis.key([2: 4, 1: 3]))
    }

    func testInstalledVariableFontChangesGlyphOutline() throws {
        let weight = 0x77676874
        for name in CTFontManagerCopyAvailablePostScriptNames() as? [String] ?? [] {
            let font = CTFontCreateWithName(name as CFString, 100, nil)
            guard let axis = EditableFontAxis.available(font).first(where: { $0.id == weight }) else { continue }
            var ch = UniChar(65), glyph = CGGlyph(0)
            guard CTFontGetGlyphsForCharacters(font, &ch, &glyph, 1), glyph != 0 else { continue }
            let thin = EditableFontAxis.font(name, size: 100, coordinates: [weight: axis.range.lowerBound])
            let heavy = EditableFontAxis.font(name, size: 100, coordinates: [weight: axis.range.upperBound])
            XCTAssertNotEqual(EditableFontAxis.coordinates(thin), EditableFontAxis.coordinates(heavy), name)
            let a = try XCTUnwrap(CTFontCreatePathForGlyph(thin, glyph, nil))
            let b = try XCTUnwrap(CTFontCreatePathForGlyph(heavy, glyph, nil))
            XCTAssertFalse(a == b, name)
            return
        }
        throw XCTSkip("No installed variable Latin weight font")
    }

    // MARK: Stable ids

    func testWordStaggerDelaysExistingKeysWithoutChangingEasing() {
        var text = TextData(string: "AB CD")
        var animator = TextAnimator(name: "Word fade")
        var opacity = Animated(0.0)
        opacity.insertKeyframe(Keyframe(time: 0, value: 0, interpolation: .linear))
        opacity.insertKeyframe(Keyframe(time: 1, value: 100, interpolation: .linear))
        animator.properties.opacity = opacity
        animator.stagger = TextStagger(unit: .words, delay: 0.25)
        text.animators = [animator]
        let layout = TextEngine.shared.layout(text, time: 0.5)
        func opacities() -> [Double] {
            let states = TextEngine.glyphStates(text, layout: layout, time: 0.5)
            return layout.glyphs.indices.filter { !layout.glyphs[$0].isSpace }.map { states[$0].opacity }
        }
        XCTAssertEqual(opacities(), [0.5, 0.5, 0.25, 0.25])
        text.animators[0].stagger?.reversed = true
        XCTAssertEqual(opacities(), [0.25, 0.25, 0.5, 0.5])
        text.animators[0].stagger = nil
        XCTAssertEqual(opacities(), [0.5, 0.5, 0.5, 0.5])
    }

    func testFixedStaggerSpreadsWordKeysOverTheSameSpanAfterRetyping() throws {
        var text = TextData(string: "ONE TWO THREE")
        var animator = TextAnimator(name: "Reveal")
        var opacity = Animated(0.0)
        opacity.insertKeyframe(Keyframe(time: 0, value: 0, interpolation: .linear))
        opacity.insertKeyframe(Keyframe(time: 1, value: 100, interpolation: .linear))
        animator.properties.opacity = opacity
        animator.stagger = TextStagger(unit: .words, span: 0.8, curve: .easeIn)
        text.animators = [animator]
        func wordOpacities(_ text: TextData) -> [Double] {
            let layout = TextEngine.shared.layout(text, time: 1)
            let states = TextEngine.glyphStates(text, layout: layout, time: 1)
            var words = Set<Int>()
            return layout.glyphs.indices.compactMap { index in
                let glyph = layout.glyphs[index]
                guard !glyph.isSpace, words.insert(glyph.wordIndex).inserted else { return nil }
                return states[index].opacity
            }
        }
        let original = wordOpacities(text)
        guard original.count == 3 else { return XCTFail("Expected three rendered words") }
        XCTAssertEqual(original[0], 1, accuracy: 1e-6)
        XCTAssertEqual(original[1], 0.8, accuracy: 1e-6)
        XCTAssertEqual(original[2], 0.2, accuracy: 1e-6)
        text.setString("ONE NEW TWO EXTRA THREE")
        let saved = try JSONDecoder().decode(TextData.self, from: JSONEncoder().encode(text))
        let result = wordOpacities(saved)
        XCTAssertEqual(result.count, 5)
        XCTAssertEqual(result.first ?? -1, 1, accuracy: 1e-6)
        XCTAssertEqual(result.last ?? -1, 0.2, accuracy: 1e-6)
    }

    func testExplicitTextGuideKeepsOtherMasksAndCarriesScopedColorIntoExtrusion() throws {
        var project = Project.new(name: "Letter Path", width: 400, height: 300, fps: 30)
        var layer = project.makeLayer(name: "Title", content: .text, size: Vec2(100, 100))
        let mask = LayerMask(path: Animated(BezierPath.rectangle(size: Vec2(75, 75))))
        let guide = LayerMask(name: "Guide", path: Animated(BezierPath(vertices: [
            PathVertex(point: Vec2(0, 0)), PathVertex(point: Vec2(100, 0))
        ], closed: false)), mode: .none)
        layer.masks = [mask, guide]
        var text = TextData(string: "AB")
        text.onPath = true
        layer.text = text
        XCTAssertEqual(layer.textGuideMask?.id, mask.id)
        text.pathMaskID = guide.id
        text.setCharStyle(ids: TextStudioLogic.ids(text, range: 0..<1)) { $0.fill = green }
        layer.text = text
        let reopened = try JSONDecoder().decode(Layer.self, from: JSONEncoder().encode(layer))
        XCTAssertEqual(reopened.textGuideMask?.id, guide.id)
        XCTAssertEqual(reopened.masks.first, mask)
        let track = PathTrack.forText(text, layer: reopened, time: 0)
        XCTAssertEqual(track?.length, 100)
        let glyphs = Renderer.text3DGlyphs(reopened, time: 0, beats: [])
        XCTAssertEqual(glyphs.count, 2)
        XCTAssertEqual(glyphs.first?.frontColor, green)
        XCTAssertNil(glyphs.last?.frontColor)
    }

    func testScopedFontsPreserveImportedAnimationAndSurviveEdits() throws {
        let xml = """
        <scene title="Imported Title" width="320" height="180" fps="30" totalTime="2000">
          <text label="Title" startTime="0" endTime="2000">
            <effect id="com.alightcreative.effects.texttransform">
              <property name="start" type="float"><kf t="0" v="0"/><kf t="1" v="1"/></property>
              <property name="offset" type="vec2" value="12,8"/>
            </effect>
            <content>Night Train</content>
          </text>
        </scene>
        """
        let project = try AMImporter.load(data: Data(xml.utf8), fallbackName: "Title").project
        var text = try XCTUnwrap(project.layers.first?.text)
        let motion = text.animators
        XCTAssertFalse(motion.isEmpty)
        let word = TextStudioLogic.wordIDs(text, at: 6)
        let first = TextStudioLogic.ids(text, range: 0..<1)
        TextStudioLogic.applyFont("CourierNewPSMT", to: &text, ids: word)
        TextStudioLogic.applyFont("Georgia", to: &text, ids: first)
        TextStudioLogic.applyFont("Helvetica", to: &text, ids: [])
        XCTAssertNil(TextStudioLogic.fontName(text, ids: word + first))
        text.edit(replacing: 6..<6, with: "Late ")
        text.importedAnimationSpeed = 0.5
        let reopened = try JSONDecoder().decode(TextData.self, from: JSONEncoder().encode(text))
        XCTAssertEqual(reopened.fontName, "Helvetica")
        XCTAssertEqual(TextStudioLogic.letters(reopened, ids: word), "Train")
        XCTAssertEqual(TextStudioLogic.fontName(reopened, ids: word), "CourierNewPSMT")
        XCTAssertEqual(TextStudioLogic.fontName(reopened, ids: first), "Georgia")
        XCTAssertEqual(reopened.importedAnimationSpeed, 0.5)
        XCTAssertEqual(reopened.animators, motion)
    }

    func testStaggerOrdersPairSymmetricUnitsAndShuffleBySeed() throws {
        let units = [1, 2, 4, 6, 7, 8]
        let legacy = try JSONDecoder().decode(TextStagger.self, from: Data("""
        {"unit":"words","delay":0.1,"reversed":true}
        """.utf8))
        XCTAssertEqual(legacy.ranks(for: units)[8], 0)
        var settings = TextStagger(order: .centerOut)
        XCTAssertEqual(units.map { settings.ranks(for: units)[$0] }, [2, 1, 0, 0, 1, 2])
        settings.order = .edgesIn
        XCTAssertEqual(units.map { settings.ranks(for: units)[$0] }, [0, 1, 2, 2, 1, 0])
        settings.order = .shuffled
        let ranks = settings.ranks(for: units)
        XCTAssertEqual(Set(ranks.values), Set(units.indices))
        XCTAssertEqual(settings.ranks(for: units), ranks)
        settings.seed = 12
        XCTAssertNotEqual(settings.ranks(for: units), ranks)
    }

    func testLoopingPathTravelsBothWaysAndSmoothsWithoutMovingGuide() throws {
        var path = BezierPath(vertices: [Vec2(0,0), Vec2(100,0), Vec2(100,0), Vec2(100,100), Vec2(0,100)].map { PathVertex(point: $0) })
        let loop = PathTrack(path, offsetPercent: 0, loop: true, turn: 12)
        XCTAssertEqual(loop.point(at: -20).0, Vec2(0,20))
        XCTAssertEqual(loop.point(at: 900).0, Vec2(100,0))
        XCTAssertEqual(loop.point(at: 100).1, .pi / 4, accuracy: 0.00001)
        XCTAssertEqual(loop.point(at: 400).1, -.pi / 4, accuracy: 0.00001)
        XCTAssertEqual(PathTrack(path, offsetPercent: 0).point(at: 420).0, Vec2(0,-20))
        path.closed = false
        XCTAssertFalse(PathTrack(path, offsetPercent: 0, loop: true).loop)
        var t = TextData(string: "Loop", fontSize: 40)
        t.pathLoop = true
        t.pathLift = Animated(12)
        t.pathTurn = Animated(8)
        let decoded = try JSONDecoder().decode(TextData.self, from: JSONEncoder().encode(t))
        XCTAssertEqual(decoded.pathLift?.value(at: 0), 12)
        XCTAssertEqual(decoded.pathTurn?.value(at: 0), 8)
        XCTAssertEqual(decoded.pathLoop, true)
    }

    func testReversePathMirrorsDistanceAndFlipsTangent() {
        let path = BezierPath(vertices: [PathVertex(point: Vec2(0, 0)), PathVertex(point: Vec2(100, 0))], closed: false)
        let forward = PathTrack(path, offsetPercent: 25)
        let backward = PathTrack(path, offsetPercent: 25, reversed: true, alignment: .center, upright: true)
        XCTAssertEqual(backward.distance(for: 5, textWidth: 30), 65)
        XCTAssertTrue(backward.upright)
        XCTAssertEqual(forward.length, backward.length)
        XCTAssertEqual(forward.offset, backward.offset)
        XCTAssertEqual(forward.point(at: forward.offset).0, Vec2(25, 0))
        XCTAssertEqual(backward.point(at: backward.offset).0, Vec2(75, 0))
        XCTAssertEqual(abs(backward.point(at: backward.offset).1), .pi, accuracy: 0.0001)
    }

    func testSpanStaysOnItsLettersAfterEdits() {
        var t = TextData(string: "Hello World", fontSize: 40)
        t.colorSpans = [TextColorSpan(start: 6, end: 11, color: green)]
        t.edit(replacing: 6..<6, with: "Big ")                    // "Hello Big World"
        XCTAssertEqual(t.string, "Hello Big World")
        XCTAssertEqual(t.baseColor(forCharacter: 6, time: 0), t.fill.value(at: 0), "inserted letter took the span color")
        XCTAssertEqual(t.baseColor(forCharacter: 10, time: 0), green, "W lost its color")
        XCTAssertEqual(t.colorSpans.first?.start, 10)
        t.edit(replacing: 0..<6, with: "")                        // "Big World"
        XCTAssertEqual(t.baseColor(forCharacter: 4, time: 0), green)
        t.setString("Big Worlds")
        XCTAssertEqual(t.baseColor(forCharacter: 8, time: 0), green)
        XCTAssertNotEqual(t.baseColor(forCharacter: 9, time: 0), green)
        XCTAssertEqual(t.charIDs?.count, t.string.count)
        XCTAssertEqual(Set(t.charIDs ?? []).count, t.string.count, "ids must be unique")
    }

    func testDeletingAllSpanLettersRemovesSpan() {
        var t = TextData(string: "AB CD")
        t.colorSpans = [TextColorSpan(start: 3, end: 5, color: green)]
        t.edit(replacing: 3..<5, with: "")
        XCTAssertTrue(t.colorSpans.isEmpty)
    }

    func testOldProjectMigratesSpansAndLetterAnimators() throws {
        var old = TextData(string: "ABCD", fontSize: 40)
        old.colorSpans = [TextColorSpan(start: 1, end: 2, color: green)]
        var a = TextAnimator(name: TextData.styleAnimatorPrefix + "2-4")
        a.selector.shape = .square
        a.selector.start = Animated(50)
        a.selector.end = Animated(100)
        a.properties.scale = Animated(Vec2(150, 150))
        old.animators = [a]
        let data = try JSONEncoder().encode(old)
        let json = String(decoding: data, as: UTF8.self)
        XCTAssertFalse(json.contains("charIDs"), "old fixture must have no ids")
        var t = try JSONDecoder().decode(TextData.self, from: data)
        XCTAssertEqual(t.charIDs?.count, 4)
        XCTAssertEqual(t.colorSpans.first?.ids, [t.charIDs![1]])
        XCTAssertEqual(t.animators.first?.selector.targetIDs, [t.charIDs![2], t.charIDs![3]])
        // Same look as before migration: the same letters are picked.
        let lay = TextEngine.shared.layout(t, time: 0)
        let picked = lay.glyphs.map { TextEngine.selection(t.animators[0], glyph: $0, layout: lay, time: 0, beats: []) }
        XCTAssertEqual(picked, [0, 0, 1, 1])
        // And it stays on C/D after typing in front.
        t.setString("xxABCD")
        let lay2 = TextEngine.shared.layout(t, time: 0)
        let picked2 = lay2.glyphs.map { TextEngine.selection(t.animators[0], glyph: $0, layout: lay2, time: 0, beats: []) }
        XCTAssertEqual(picked2, [0, 0, 0, 0, 1, 1])
        // Round trip keeps everything.
        let again = try JSONDecoder().decode(TextData.self, from: JSONEncoder().encode(t))
        XCTAssertEqual(again, t)
    }

    // MARK: Selectors

    private func units(_ i: Int, _ n: Int) -> (TextSelector) -> (index: Int, count: Int) { { _ in (i, n) } }

    func testMultipleSelectorsCombine() {
        var a = TextAnimator(name: "x")
        a.selector.start = Animated(0); a.selector.end = Animated(50)
        var b = TextSelector()
        b.start = Animated(25); b.end = Animated(100)
        b.mode = .intersect
        a.selectors = [b]
        let v = (0..<4).map { SelectorMath.combinedAmount(a, units: units($0, 4), charID: 0, time: 0) }
        XCTAssertEqual(v, [0, 1, 0, 0])
        a.setSelector(1) { $0.mode = .subtract }
        let w = (0..<4).map { SelectorMath.combinedAmount(a, units: units($0, 4), charID: 0, time: 0) }
        XCTAssertEqual(w, [1, 0, -1, -1])
        XCTAssertEqual(a.allSelectors.count, 2)
    }

    func testRandomSelectorIsStableAndInRange() {
        var s = TextSelector()
        s.kind = .random
        s.minAmount = 20; s.maxAmount = 60
        let v = (0..<30).map { SelectorMath.amount(s, index: $0, count: 30, time: 0) }
        XCTAssertTrue(v.allSatisfy { $0 >= 0.2 - 1e-9 && $0 <= 0.6 + 1e-9 })
        XCTAssertGreaterThan(Set(v).count, 10)
        XCTAssertEqual(v, (0..<30).map { SelectorMath.amount(s, index: $0, count: 30, time: 3) })
    }

    func testBeatSelectorPulsesOnBeats() {
        var s = TextSelector()
        s.kind = .beat
        let beats = [1.0]
        XCTAssertEqual(SelectorMath.amount(s, index: 0, count: 1, time: 1.0, beats: beats), 1, accuracy: 1e-6)
        XCTAssertLessThan(SelectorMath.amount(s, index: 0, count: 1, time: 1.3, beats: beats), 0.5)
        XCTAssertEqual(SelectorMath.amount(s, index: 0, count: 1, time: 0.5, beats: beats), 0)
    }

    func testAnimatedSelectorValues() {
        var s = TextSelector()
        s.kind = .wiggly
        var maxA = Animated(0.0)
        maxA.insertKeyframe(Keyframe(time: 0, value: 0.0))
        maxA.insertKeyframe(Keyframe(time: 1, value: 100.0))
        s.maxAmountAnim = maxA
        s.minAmountAnim = Animated(0)
        XCTAssertEqual(SelectorMath.amount(s, index: 2, count: 5, time: 0), 0, accuracy: 1e-9)
    }

    // MARK: Bounds

    func testAnimatedBoundsContainMovedLetters() {
        var t = TextData(string: "AB", fontSize: 60)
        var a = TextAnimator(name: "Fly")
        a.properties.position = Animated(Vec2(0, -500))
        a.properties.scale = Animated(Vec2(300, 300))
        t.animators = [a]
        let lay = TextEngine.shared.layout(t, time: 0)
        let b = TextEngine.animatedBounds(t, layout: lay, time: 0)
        XCTAssertLessThan(b.minY, lay.bounds.minY - 400)
        XCTAssertTrue(b.contains(lay.bounds))
    }

    func testStyleStackWidensBounds() {
        var t = TextData(string: "A", fontSize: 60)
        let lay = TextEngine.shared.layout(t, time: 0)
        let plain = TextEngine.animatedBounds(t, layout: lay, time: 0)
        t.style = TextStyleStack(strokes: [TextStrokeLayer(width: 30)], shadows: [TextShadowLayer(distance: 40, blur: 4)])
        let styled = TextEngine.animatedBounds(t, layout: lay, time: 0)
        XCTAssertGreaterThan(styled.width, plain.width + 50)
    }

    // MARK: Real per-letter 3D

    func testLetterTurnedSixtyDegreesIsNarrowerAndTrapezoidal() throws {
        let t = TextData(string: "H", fontSize: 200)
        let lay = TextEngine.shared.layout(t, time: 0)
        let g = try XCTUnwrap(lay.glyphs.first)
        var st = Renderer.GlyphState()
        let flat = try XCTUnwrap(TextEngine.placement(g, st, layout: lay, track: nil))
        st.rotY = 60
        let turned = try XCTUnwrap(TextEngine.placement(g, st, layout: lay, track: nil))
        func project(_ H: simd_double3x3, _ x: Double, _ y: Double) -> SIMD2<Double> {
            let p = H * SIMD3(x, y, 1); return SIMD2(p.x, p.y) / p.z
        }
        let h = g.halfSize
        let w0 = project(flat, h.x, 0).x - project(flat, -h.x, 0).x
        let w1 = project(turned, h.x, 0).x - project(turned, -h.x, 0).x
        XCTAssertLessThan(abs(w1), abs(w0) * 0.7)
        let leftH = project(turned, -h.x, h.y).y - project(turned, -h.x, -h.y).y
        let rightH = project(turned, h.x, h.y).y - project(turned, h.x, -h.y).y
        XCTAssertGreaterThan(abs(leftH - rightH), 0.5, "no perspective: the turned letter is not a trapezoid")
        // No 3D -> plain affine (old projects look the same).
        XCTAssertEqual(flat[0][2], 0, accuracy: 1e-12)
        XCTAssertEqual(flat[2][2], 1, accuracy: 1e-12)
    }

    // MARK: Paragraph

    func testBoxWidthWrapsAndAutoFitShrinks() {
        var t = TextData(string: "one two three four five six", fontSize: 40)
        let single = TextEngine.shared.layout(t, time: 0)
        XCTAssertEqual(single.lineCount, 1)
        t.boxWidth = 200
        let wrapped = TextEngine.shared.layout(t, time: 0)
        XCTAssertGreaterThan(wrapped.lineCount, 1)
        XCTAssertLessThanOrEqual(wrapped.lineWidths.max() ?? 0, 201)
        t.autoFit = true
        let fit = TextEngine.shared.layout(t, time: 0)
        XCTAssertEqual(fit.lineCount, 1)
        XCTAssertLessThanOrEqual(fit.lineWidths.max() ?? 0, 205)
    }

    func testVerticalTextStacksDown() {
        var t = TextData(string: "AB漢", fontSize: 40)
        t.vertical = true
        let l = TextEngine.shared.layout(t, time: 0)
        XCTAssertEqual(l.glyphs.count, 3)
        XCTAssertLessThan(l.glyphs[0].center.y, l.glyphs[2].center.y)
        XCTAssertEqual(l.glyphs[0].baseRotation, .pi / 2, accuracy: 1e-9)
        XCTAssertEqual(l.glyphs[2].baseRotation, 0)
    }

    func testCharStyleSizeOverrideGrowsLetter() {
        var t = TextData(string: "AA", fontSize: 40)
        t.setCharStyle(1..<2) { $0.sizePercent = 200 }
        let l = TextEngine.shared.layout(t, time: 0)
        XCTAssertGreaterThan(l.glyphs[1].halfSize.y, l.glyphs[0].halfSize.y * 1.6)
    }

    // MARK: Keyframe tools see new fields

    func testTraversalVisitsNewAnimatedFields() {
        var p = Project.new(name: "t", width: 100, height: 100, fps: 30, duration: 2, background: .black)
        var l = p.makeLayer(name: "t", content: .text, size: Vec2(1, 1))
        var t = TextData(string: "Hi")
        var stroke = TextStrokeLayer()
        stroke.width.insertKeyframe(Keyframe(time: 0.7, value: 3.0))
        t.style = TextStyleStack(strokes: [stroke])
        var a = TextAnimator(name: "a")
        var sel = TextSelector()
        var ease = Animated(0.0)
        ease.insertKeyframe(Keyframe(time: 1.3, value: 50.0))
        sel.easeHighAnim = ease
        a.selectors = [sel]
        var glow = Animated(0.0)
        glow.insertKeyframe(Keyframe(time: 1.6, value: 80.0))
        a.properties.glow = glow
        t.animators = [a]
        l.text = t
        p.layers = [l]
        var visit = AnimationTraversal(operation: .inspect)
        p.layers[0].traverseAnimations(&visit)
        for time in [0.7, 1.3, 1.6] {
            XCTAssertTrue(visit.times.contains { abs($0 - time) < 1e-9 }, "keyframe at \(time) not visited")
        }
    }

    // MARK: Rendering (GPU)

    private func render(_ p: Project) throws -> [UInt8] {
        guard let r = Renderer.shared else { throw XCTSkip("SKIP-GPU: no Metal device") }
        return try XCTUnwrap(r.renderPixels(project: p, time: 0, mediaURL: { URL(fileURLWithPath: $0) })).rgba
    }

    private func project(_ t: TextData, width: Int = 320, height: Int = 160) -> Project {
        var p = Project.new(name: "t", width: width, height: height, fps: 30, duration: 1, background: .black)
        var l = p.makeLayer(name: "t", content: .text, size: Vec2(1, 1))
        l.text = t
        p.layers = [l]
        return p
    }

    func testStrokeStackRenders() throws {
        var t = TextData(string: "O", fontSize: 90)
        t.fill = Animated(RGBA(1, 1, 1))
        t.style = TextStyleStack(strokes: [TextStrokeLayer(color: RGBA(1, 0, 0), width: 6),
                                           TextStrokeLayer(color: RGBA(0, 0, 1), width: 14)])
        let px = try render(project(t))
        var red = 0, blue = 0, white = 0
        for i in stride(from: 0, to: px.count, by: 4) {
            if px[i] > 150 && px[i + 1] < 80 && px[i + 2] < 80 { red += 1 }
            if px[i + 2] > 150 && px[i] < 80 && px[i + 1] < 80 { blue += 1 }
            if px[i] > 200 && px[i + 1] > 200 && px[i + 2] > 200 { white += 1 }
        }
        XCTAssertGreaterThan(red, 50, "inner stroke missing")
        XCTAssertGreaterThan(blue, 50, "outer stroke missing")
        XCTAssertGreaterThan(white, 50, "fill missing")
    }

    func testGradientFillChangesAcrossText() throws {
        var t = TextData(string: "IIIIIIII", fontSize: 90)
        t.style = TextStyleStack(fills: [TextFillLayer(kind: .linear, colors: [RGBA(1, 0, 0), RGBA(0, 0, 1)], angle: 0)])
        let px = try render(project(t))
        let w = 320
        var leftRed = 0, rightBlue = 0
        for y in 0..<160 { for x in 0..<w {
            let i = (y * w + x) * 4
            if x < w / 3, px[i] > px[i + 2] + 60 { leftRed += 1 }
            if x > w * 2 / 3, px[i + 2] > px[i] + 60 { rightBlue += 1 }
        } }
        XCTAssertGreaterThan(leftRed, 30)
        XCTAssertGreaterThan(rightBlue, 30)
    }

    func testMovedLettersWithEffectDoNotClip() throws {
        // A blurred text layer goes through the local buffer; a letter flown far up must still draw.
        var t = TextData(string: "AB", fontSize: 40)
        var a = TextAnimator(name: "Up")
        a.selector.start = Animated(50); a.selector.end = Animated(100)
        a.properties.position = Animated(Vec2(0, -75))
        t.animators = [a]
        var p = project(t, width: 200, height: 200)
        p.layers[0].effects = [EffectRegistry.glow.makeInstance()]
        let px = try render(p)
        // Rows well above the layout box (layout box is ~40 px tall around the center).
        let topRows = (0..<60).contains { y in (0..<200).contains { px[(y * 200 + $0) * 4] > 100 } }
        XCTAssertTrue(topRows, "the moved letter was clipped by the layer buffer")
    }
}
