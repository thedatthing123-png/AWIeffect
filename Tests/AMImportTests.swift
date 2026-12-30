import XCTest
import QuartzCore
@testable import AWIeffect

/// Real Alight Motion project exports (Tests/Fixtures/am) must import with their layers, timing, keyframes and effects.
final class AMImportTests: XCTestCase {
    private func load(_ name: String) throws -> AEPImportResult {
        guard let u = Bundle(for: Self.self).url(forResource: name, withExtension: "xml") else { throw XCTSkip("fixture \(name) missing") }
        return try AMImporter.load(data: Data(contentsOf: u), fallbackName: name)
    }

    func testSceneIdentityLateRootCDATAAndFractionalClock() throws {
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!-- \(String(repeating: "x", count: 950)) -->
        <scene width="1080" height="1080" totalTime="42" fps="23.976">
          <text orientation="vertical"><content><![CDATA[A < B & C]]></content></text>
          <shape label="Bad" startTime="50" endTime="50"/>
        </scene>
        """
        let data = Data(xml.utf8)
        XCTAssertTrue(AMImporter.isAMProject(data))
        XCTAssertFalse(AMImporter.isAMProject(Data("<unrelated><!-- Alight Motion --><scene/></unrelated>".utf8)))
        let result = try AMImporter.load(data: data, fallbackName: "Short")
        XCTAssertEqual(result.project.fps, 23.976, accuracy: 1e-6)
        XCTAssertEqual(result.project.duration, 0.042, accuracy: 1e-8)
        XCTAssertEqual(result.project.layers.count, 1)
        XCTAssertEqual(result.project.layers.first?.text?.string, "A < B & C")
        XCTAssertEqual(result.project.layers.first?.text?.vertical, true)
        XCTAssertTrue(result.report.entries.contains { $0.item == "Layer timing" && $0.status == .missing })
        XCTAssertThrowsError(try AMImporter.load(data: Data("<scene totalTime=\"0\"/>".utf8), fallbackName: "Bad"))
    }

    func testAMNestedScopesSameBasenameAndReverseTrim() throws {
        let xml = """
        <scene totalTime="3000" fps="59.94" width="1080" height="1080">
          <media uri="outer/card.png" name="card.png"/>
          <image src="outer/card.png" label="Outside"/>
          <embedScene id="g" startTime="0" endTime="2000" inTime="1700" speed="-0.5">
            <scene totalTime="2000" fps="23.976">
              <media uri="inner/card.png" name="card.png" width="720" height="480"/>
              <video src="inner/card.png" id="v" parent="root"/>
              <nullobj id="root"><transform><scale value="-1,1"/></transform></nullobj>
            </scene>
          </embedScene>
        </scene>
        """
        let p = try AMImporter.load(data: Data(xml.utf8), fallbackName: "Nested").project
        let group = try XCTUnwrap(p.layers.first { if case .precomp = $0.content { return true }; return false })
        XCTAssertEqual(group.sourceTime(at: 1), 1.2, accuracy: 1e-8)
        let inner = try XCTUnwrap(p.precomps.first)
        XCTAssertEqual(inner.fps, 23.976, accuracy: 1e-8)
        let child = try XCTUnwrap(inner.layers.first { $0.importedFootage != nil })
        let parent = try XCTUnwrap(inner.layers.first { $0.isNull })
        XCTAssertEqual(child.parentID, parent.id)
        XCTAssertEqual(parent.transform.scale.staticValue, Vec2(-100,100))
        XCTAssertEqual(child.size.staticValue, Vec2(720,480))
        XCTAssertEqual(p.missingFootageBatches(includeLibrary: true).count, 2)
        let reopened = try JSONDecoder().decode(Project.self, from: JSONEncoder().encode(p))
        XCTAssertEqual(reopened.missingFootageBatches(includeLibrary: true).count, 2)
    }

    func testImportedParentGraphDropsOnlyBrokenLinks() throws {
        var invalid: [Int] = []
        let graph: [Int?] = [1, 2, 0, 1, 4, nil, 42]
        let result = ImportedParentLinks.resolved(graph) { invalid.append($0) }
        XCTAssertEqual(result, [1, 2, nil, 1, nil, nil, nil])
        XCTAssertEqual(invalid, [2, 4, 6])
        let xml = """
        <scene totalTime="2000">
          <nullobj id="a" parent="b"/><nullobj id="b" parent="a"/>
          <nullobj id="c" parent="a"/><nullobj id="d" parent="missing"/>
        </scene>
        """
        let imported = try AMImporter.load(data: Data(xml.utf8), fallbackName: "Parents")
        XCTAssertEqual(imported.project.layers.filter { $0.parentID != nil }.count, 2)
        XCTAssertEqual(imported.report.entries.filter { $0.item == "Parent" }.count, 2)
    }

    func testAmbiguousDrawingCannotAdoptUnrelatedChildren() throws {
        let xml = """
        <scene totalTime="2000">
            <nullobj id="origin"/><nullobj id="duplicate"/>
            <drawing id="duplicate" parent="origin" label="Pen">
                <stroke points="2,3;4,5;6,7"/><stroke points="3,4;5,6;7,8"/>
            </drawing>
            <nullobj label="Orphan" id="orphan" parent="duplicate"/>
        </scene>
        """
        let imported = try AMImporter.load(data: Data(xml.utf8), fallbackName: "Collision")
        let layers = imported.project.layers
        XCTAssertEqual(layers.filter { $0.name.hasPrefix("Pen stroke") && $0.parentID != nil }.count, 2)
        let orphan = try XCTUnwrap(layers.first { $0.name == "Orphan" })
        XCTAssertNil(orphan.parentID)
        XCTAssertEqual(imported.report.entries.filter { $0.item == "Parent" }.count, 1)
    }

    func testAudioPlaceholdersRelinkIndependentlyOfSharedVideoURI() throws {
        let xml = """
        <scene width="1080" height="1350" totalTime="5000" fps="60">
          <media uri="source.mp4" name="Reference.mp4"/>
          <shape label="Film" fillType="media" fillVideo="source.mp4" startTime="0" endTime="5000"/>
          <audio src="source.mp4" startTime="250" endTime="1250" inTime="500" speed="1.5">
            <gain><kf t="0" v="0.1"/><kf t="1" v="0.75"/></gain>
          </audio>
          <audio src="source.mp4" startTime="3000" endTime="4000" inTime="1200"/>
        </scene>
        """
        let p = try AMImporter.load(data: Data(xml.utf8), fallbackName: "Cues").project
        var copy = try JSONDecoder().decode(Project.self, from: JSONEncoder().encode(p))
        let batches = copy.missingFootageBatches(includeLibrary: true)
        XCTAssertEqual(batches.count, 2)
        let sound = try XCTUnwrap(batches.first { $0.id.soundOnly })
        let video = try XCTUnwrap(batches.first { !$0.id.soundOnly })
        XCTAssertEqual(sound.targets.count, 2)
        XCTAssertEqual(video.targets.count, 1)
        XCTAssertFalse(copy.layers.contains { $0.hasAudio })
        let file = LayerContent.audio(fileName: "cue.mp4", duration: 5)
        XCTAssertEqual(copy.relink(video, with: file), 0)
        XCTAssertEqual(copy.relink(sound, with: .image(fileName: "bad.png", pixelWidth: 12, pixelHeight: 12)), 0)
        XCTAssertEqual(copy.relink(sound, with: file), 2)
        XCTAssertEqual(copy.layers.filter { $0.hasAudio }.count, 2)
        let clip = try XCTUnwrap(copy.layers.first { $0.inPoint == 0.25 })
        XCTAssertEqual(clip.sourceTime(at: 0.75), 1.25, accuracy: 0.0001)
        XCTAssertEqual(clip.volume.value(at: 0.25), 10, accuracy: 0.001)
        XCTAssertEqual(clip.volume.value(at: 1.25), 75, accuracy: 0.001)
        XCTAssertEqual(copy.missingFootageBatches(includeLibrary: true), [video])
        let real = try load("am_text").project
        let track = try XCTUnwrap(real.layers.first { $0.importedFootage?.soundOnly == true })
        XCTAssertEqual(track.volume.keyframes.count, 6)
        XCTAssertEqual(track.fill.staticValue.a, 0)
    }

    @MainActor func testOneLinkRestoresFourCutsAndUndoRetainsEverySourceOffset() throws {
        let original = try load("am_shakes").project
        let editor = EditorState(project: original)
        let batches = original.missingFootageBatches(includeLibrary: true)
        XCTAssertEqual(batches.count, 1)
        let batch = try XCTUnwrap(batches.first)
        XCTAssertEqual(batch.targets.count, 4)
        let footage = LayerContent.video(fileName: "relinked.mp4", pixelWidth: 1080, pixelHeight: 1350, hasAudio: true)
        editor.mutate("Relink") { project in
            XCTAssertEqual(project.relink(batch, with: footage), 4)
        }
        let reopened = try JSONDecoder().decode(Project.self, from: JSONEncoder().encode(editor.project))
        XCTAssertTrue(reopened.missingFootageBatches(includeLibrary: true).isEmpty)
        XCTAssertEqual(reopened.layers.map(\.sourceStart).sorted(), [5.784, 6.367, 10.417, 11.0])
        for (now, before) in zip(reopened.layers, original.layers) {
            XCTAssertEqual(now.content, footage)
            XCTAssertEqual(now.inPoint, before.inPoint)
            XCTAssertEqual(now.outPoint, before.outPoint)
            XCTAssertEqual(now.size, before.size)
            XCTAssertEqual(now.transform, before.transform)
            XCTAssertEqual(now.effects, before.effects)
            XCTAssertEqual(now.volume, before.volume)
        }
        editor.undo()
        XCTAssertEqual(editor.project.layers, original.layers)
        editor.redo()
        XCTAssertTrue(editor.project.layers.allSatisfy { $0.content == footage })
    }

    func testLiveShapeDefaultsUseLocalHandlesBeforeLayerScale() throws {
        let xml = """
        <scene width="1080" height="1350" fps="30" totalTime="1000">
          <shape id="1" label="Box" s=".rect" fillType="color" startTime="0" endTime="1000">
            <transform><scale value="9,9"/></transform>
          </shape>
          <shape id="2" label="Photo" s="com.alightcreative.shapes.circle" fillType="media" fillImage="pic.png" startTime="0" endTime="1000"/>
          <shape id="3" label="Card" s=".roundrect" startTime="0" endTime="1000">
            <property name="size"><kf t="0" v="155,40"/><kf t="1" v="215,90"/></property>
            <property name="cornerRadius" value="17"/>
          </shape>
          <shape id="4" label="Default corners" s=".roundrect" startTime="0" endTime="1000"/>
        </scene>
        """
        let p = try AMImporter.load(data: Data(xml.utf8), fallbackName: "Shapes").project
        func layer(_ name: String) throws -> Layer { try XCTUnwrap(p.layers.first { $0.name == name }) }
        XCTAssertEqual(try layer("Box").size.value(at: 0), Vec2(200, 200))
        XCTAssertEqual(try layer("Box").transform.scale.value(at: 0), Vec2(900, 900))
        XCTAssertEqual(try layer("Photo").size.value(at: 0), Vec2(200, 200))
        XCTAssertEqual(try layer("Card").size.value(at: 0.5), Vec2(370, 130))
        XCTAssertEqual(try layer("Card").cornerRadius.value(at: 0), 17)
        XCTAssertEqual(try layer("Default corners").cornerRadius.value(at: 0), 25)
        let imported = try load("am_effects").project
        let lifts = imported.layers.filter { $0.transform.scale.value(at: 1).x > 960 }
        XCTAssertFalse(lifts.isEmpty)
        XCTAssertTrue(lifts.contains { $0.size.value(at: 1) == Vec2(200, 200) })
    }

    func testExtendedBlendModesStayEditable() {
        let expected: [String: BlendMode] = ["lighter-color": .lighterColor, "darker-color": .darkerColor,
            "linear-dodge": .linearDodge, "linear-light": .linearLight, "vivid-light": .vividLight,
            "pin-light": .pinLight, "hard-mix": .hardMix, "HARD_MIX": .hardMix, "add": .add]
        for (token, mode) in expected { XCTAssertEqual(AMImporter.blend(token), mode) }
        XCTAssertEqual(AMImporter.blend(nil), .normal)
    }

    func testShakeEditImports() throws {
        let r = try load("am_shakes")
        XCTAssertEqual(r.project.width, 1080); XCTAssertEqual(r.project.height, 1350)
        XCTAssertEqual(r.project.fps, 60)
        XCTAssertEqual(r.project.duration, 2.283, accuracy: 0.01)
        XCTAssertEqual(r.project.layers.count, 4)
        let ids = Set(r.project.layers.flatMap { $0.effects.map(\.typeID) })
        XCTAssertTrue(ids.contains("source.am.v1.com.alightcreative.effects.shake2"), "source shake missing: \(ids)")
        XCTAssertTrue(ids.contains("source.am.v1.com.alightcreative.effects.oscillate3"))
        XCTAssertTrue(r.project.layers.contains { $0.motionBlur })
        let first = try XCTUnwrap(r.project.layers.min(by: { $0.inPoint < $1.inPoint }))
        let tile = try XCTUnwrap(first.effects.first { $0.typeID == "source.am.v1.com.alightcreative.effects.tile" && !$0.keyframeTimes.isEmpty })
        XCTAssertEqual(tile.number("scale", 0), 1.015, accuracy: 1e-9)
        XCTAssertTrue(tile.bool("mirror"))
        XCTAssertEqual(tile.keyframeTimes.last ?? -1, 0.582 * 1.003239, accuracy: 1e-8)
        let shake = try XCTUnwrap(r.project.layers.flatMap(\.effects).first {
            $0.typeID == "source.am.v1.com.alightcreative.effects.shake2"
        })
        let magnitudes = r.project.layers.flatMap(\.effects).filter { $0.typeID == shake.typeID }
            .flatMap { $0.imported?.properties.flatMap(\.children) ?? [] }.filter { $0.attributes?["name"] == "mag" }
        XCTAssertTrue(magnitudes.contains { $0.children.count >= 2 && $0.children.contains { $0.attributes?["e"]?.hasPrefix("cubicBezier") == true } })
        XCTAssertNotNil(EffectRegistry.definition(shake.typeID))
        let all = r.project.layers.flatMap(\.effects)
        XCTAssertEqual(all.filter { $0.typeID == shake.typeID && $0.imported?.support == .approximation }.count, 12)
        XCTAssertEqual(all.filter { $0.typeID == "source.am.v1.com.alightcreative.effects.scaleassist" }.count, 2)
        XCTAssertTrue(all.contains { $0.typeID == shake.typeID && !$0.keyframeTimes.isEmpty })
        // Layers are back-to-back in time (AM startTime/endTime in ms).
        let sorted = r.project.layers.sorted { $0.inPoint < $1.inPoint }
        XCTAssertEqual(sorted.first?.inPoint ?? -1, 0, accuracy: 0.001)
        XCTAssertEqual(sorted.last?.outPoint ?? 0, 2.283, accuracy: 0.01)
    }

    func testSourceAxisAndDirectionalShake() throws {
        let xml = """
        <scene width="1080" height="1080" fps="60" totalTime="2000">
          <text id="1" startTime="0" endTime="2000"><content>Test</content>
            <effect id="com.alightcreative.effects.scaleassist">
              <property name="axis" value="3"/><property name="scale" value="1.4"/><property name="damp" value="0.5"/>
            </effect>
            <effect id="com.alightcreative.effects.shake2">
              <property name="angle" value="90"/><property name="slack" value="0"/>
              <property name="zshake" value="20"/><property name="seed" value="0.37"/>
            </effect>
          </text>
        </scene>
        """
        let project = try AMImporter.load(data: Data(xml.utf8), fallbackName: "Motion").project
        var layer = try XCTUnwrap(project.layers.first)
        let a = Renderer.transformOffsets(layer, time: 0.3)
        XCTAssertEqual(a.ds, 1.4, accuracy: 1e-7)
        XCTAssertEqual(a.sy, 0.8, accuracy: 1e-7)
        XCTAssertEqual(a.dx, 0, accuracy: 1e-7)
        XCTAssertNotEqual(a.dy, Renderer.transformOffsets(layer, time: 0.6).dy)
        XCTAssertNotEqual(a.dz, 0)
        XCTAssertEqual(a.dy, Renderer.transformOffsets(layer, time: 0.3).dy)
        for i in layer.effects.indices { layer.effects[i].isEnabled = false }
        let off = Renderer.transformOffsets(layer, time: 0.3)
        XCTAssertEqual(off.sy, 1)
        XCTAssertEqual(off.dy, 0)
        XCTAssertEqual(off.dz, 0)
    }

    func testLetterboxKeepsAlphaAndScalesFromLayerHeight() throws {
        let gpu = try XCTUnwrap(Renderer.shared)
        var p = Project.new(name: "Black bars", width: 192, height: 144, fps: 60, duration: 2, background: RGBA(0,0,0,0))
        var layer = p.makeLayer(name: "Matte", content: .shape(.rectangle), size: Vec2(160,100))
        layer.transform.position = Animated(Vec2(96,72))
        layer.fill = Animated(.white)
        var e = ImportedEffectRenderers.sourceBlackBars.makeInstance()
        e.params["size"] = .number(Animated(12.5))
        layer.effects = [e]
        p.layers = [layer]
        let pixels = try XCTUnwrap(gpu.renderPixels(project: p, time: 0, preserveAlpha: true,
                                                     mediaURL: { URL(fileURLWithPath: $0) })).rgba
        func channel(_ y: Int, _ c: Int = 0) -> UInt8 { pixels[(y * 192 + 96) * 4 + c] }
        XCTAssertEqual(channel(10, 3), 0)
        for y in [27, 116] {
            XCTAssertLessThan(channel(y), 8)
            XCTAssertGreaterThan(channel(y, 3), 245)
        }
        for y in [40, 72, 103] { XCTAssertGreaterThan(channel(y), 245) }
    }

    func testMasksAndExclusionAreScopedToTheirImportedScenes() throws {
        let project = try load("am_effects").project
        let masks = project.precomps.flatMap(\.layers).filter { $0.maskBelow != .none }
        XCTAssertEqual(masks.filter { $0.maskBelow == .alpha }.count, 4)
        XCTAssertEqual(masks.filter { $0.maskBelow == .alphaInverted }.count, 1)
        XCTAssertTrue(masks.allSatisfy { $0.blendMode == .normal })
        XCTAssertFalse(project.layers.contains { $0.maskBelow != .none })
    }

    func testBigEffectsEditImportsMostEffects() throws {
        let r = try load("am_effects")
        let bars = (r.project.layers + r.project.precomps.flatMap(\.layers)).flatMap(\.effects)
            .filter { $0.imported?.matchName == "com.customfx.effects.blackbars" }
        XCTAssertEqual(bars.count, 2)
        for e in bars {
            XCTAssertEqual(e.typeID, "source.am.v1.com.customfx.effects.blackbars")
            XCTAssertEqual(e.imported?.support, .approximation)
            XCTAssertEqual(e.keyframeTimes.count, 3)
            let peak = try XCTUnwrap(e.keyframeTimes.sorted().dropFirst().first)
            XCTAssertEqual(e.number("size", peak), 12.7, accuracy: 0.001)
        }
        XCTAssertGreaterThan(r.project.layers.count, 50)
        let missing = r.report.entries.filter { $0.status == .missing && $0.item != "Media" && $0.item != "Audio" }
        let total = r.report.entries.filter { $0.item != "Media" && $0.item != "Audio" }.count
        XCTAssertLessThan(missing.count, total, "Known effects should still import")
        XCTAssertTrue((r.project.layers + r.project.precomps.flatMap(\.layers)).flatMap(\.effects)
            .contains { $0.imported?.format == .alightMotion })
        XCTAssertFalse(r.project.precomps.isEmpty, "groups should become pre-comps")
        XCTAssertTrue(r.project.layers.contains { $0.content == .camera })
        XCTAssertFalse(r.project.markers.isEmpty, "bookmarks should become beat markers")
    }

    func testImportedTextOverlapUsesSelectorUnitAndExactEndpoints() throws {
        let p = try load("am_text").project
        let selectors = (p.layers + p.precomps.flatMap(\.layers)).compactMap(\.text)
            .flatMap(\.animators).map(\.selector)
        let selected = try XCTUnwrap(selectors.first { abs(($0.unitOverlap?.value(at: 0) ?? 0) - 485) < 0.001 })
        var s = try JSONDecoder().decode(TextSelector.self, from: JSONEncoder().encode(selected))
        XCTAssertEqual(s.easeLowValue(at: 0), 88, accuracy: 0.001)
        XCTAssertEqual(s.easeHighValue(at: 0), -100, accuracy: 0.001)
        s.start = Animated(0)
        s.end = Animated(100)
        for i in 0..<10 { XCTAssertEqual(SelectorMath.amount(s, index: i, count: 10, time: 0), 1, accuracy: 1e-6) }
        s.start = Animated(50)
        let mid = (0..<10).map { SelectorMath.amount(s, index: $0, count: 10, time: 0) }
        XCTAssertGreaterThan(mid.filter { $0 > 0 && $0 < 1 }.count, 2)
        XCTAssertEqual(mid, mid.sorted())
        s.start = Animated(100)
        XCTAssertEqual(SelectorMath.amount(s, index: 0, count: 1, time: 0), 0)
        s.unitOverlap = nil
        s.start = Animated(50)
        XCTAssertEqual(SelectorMath.amount(s, index: 4, count: 10, time: 0), 0)
        XCTAssertEqual(SelectorMath.amount(s, index: 5, count: 10, time: 0), 1)
    }

    func testSourceCamerasFrameTheirOriginalPortraitAndLandscapeCanvases() throws {
        for (fixture, count) in [("am_effects", 10), ("am_text", 2)] {
            let project = try load(fixture).project
            let cameras = project.layers.filter { $0.content == .camera }
            XCTAssertEqual(cameras.count, count)
            for camera in cameras {
                let lens = try XCTUnwrap(camera.camera)
                let distance = -camera.transform.positionZ.staticValue
                // These unzoomed 60° cameras carry independent position and focus
                // distances in the source XML. Both must put Z=0 at 1:1 scale.
                XCTAssertEqual(lens.zoom.staticValue, distance, accuracy: 0.001, fixture)
                XCTAssertEqual(lens.focusDistance.staticValue, distance, accuracy: 0.001, fixture)
            }
        }
    }

    func testFlatLocationKeysStayPlanarWhileDollyKeysRetainDepth() throws {
        let effects = try load("am_effects").project
        let groups = effects.layers.filter { $0.name.hasPrefix("Group and Mask ") && $0.transform.position.isAnimated }
        XCTAssertEqual(groups.count, 4)
        for group in groups {
            XCTAssertFalse(group.is3D)
            XCTAssertFalse(group.transform.positionZ.isAnimated)
            XCTAssertGreaterThanOrEqual(group.transform.position.keyframes.count, 2)
        }
        let xml = """
        <scene width="300" height="600" totalTime="3000">
          <shape label="Dolly" s=".rect" startTime="1000" endTime="3000">
            <transform><location>
              <kf t="0" v="150,300,0"/><kf t="0.5" v="150,300,90"/><kf t="1" v="150,300,0"/>
            </location></transform>
          </shape>
          <camera startTime="1000" endTime="3000">
            <transform><location value="150,300,-300"/></transform>
            <fov><kf t="0" v="90"/><kf t="0.5" v="60" e="hold"/><kf t="1" v="90"/></fov>
          </camera>
        </scene>
        """
        let project = try AMImporter.load(data: Data(xml.utf8), fallbackName: "Dolly").project
        let reopened = try JSONDecoder().decode(Project.self, from: JSONEncoder().encode(project))
        let moving = try XCTUnwrap(reopened.layers.first { $0.name == "Dolly" })
        XCTAssertTrue(moving.is3D)
        XCTAssertEqual(moving.transform.positionZ.keyframes.map(\.value), [0, 90, 0])
        let camera = try XCTUnwrap(reopened.layers.first { $0.content == .camera }?.camera)
        XCTAssertEqual(camera.zoom.keyframes.map(\.time), [1, 2, 3])
        XCTAssertEqual(camera.zoom.value(at: 2), 519.615242, accuracy: 0.001)
        XCTAssertEqual(camera.zoom.value(at: 1.99), 300, accuracy: 0.001)
        XCTAssertEqual(camera.zoom.value(at: 3), 300, accuracy: 0.001)
        let at75 = 300.0 / tan(75 * Double.pi / 360)
        XCTAssertEqual(camera.lensZoom(at: 1.99), 300, accuracy: 0.001)
        XCTAssertEqual(camera.lensZoom(at: 2.5), at75, accuracy: 0.001)
        XCTAssertEqual(Renderer.activeCamera(reopened, time: 2.5).zoom, at75, accuracy: 0.001)
        var native = camera
        native.sourceHalfGate = nil
        XCTAssertEqual(native.lensZoom(at: 2.5), (519.615242 + 300) / 2, accuracy: 0.001)
    }

    func testPortraitCamerasKeepEdgesVisibleBeforeAndAfterCut() throws {
        guard let renderer = Renderer.shared else { throw XCTSkip("SKIP-GPU") }
        let xml = """
        <scene width="96" height="160" totalTime="2000" fps="30" bgcolor="#00000000">
          <shape id="1" s=".rect" fillType="color">
            <transform><location value="48,80,0"/></transform>
            <property name="size" value="48,80"/><fillColor value="#ffff3300"/>
          </shape>
          <camera id="2" startTime="0" endTime="1000">
            <transform><location value="48,80,-138.564065"/></transform>
          </camera>
          <camera id="3" startTime="1000" endTime="2000">
            <transform><location value="48,80,-80"/></transform><fov value="90"/>
          </camera>
        </scene>
        """
        let project = try AMImporter.load(data: Data(xml.utf8), fallbackName: "Portrait").project
        for t in [0.5, 1.0, 0.5] {
            let frame = try XCTUnwrap(renderer.renderPixels(project: project, time: t, preserveAlpha: true,
                                                            mediaURL: { URL(fileURLWithPath: $0) }))
            XCTAssertEqual(frame.width, 96)
            XCTAssertEqual(frame.height, 160)
            for (x, y) in [(4, 4), (91, 4), (4, 155), (91, 155), (48, 80)] {
                let alpha = frame.rgba[(y * frame.width + x) * 4 + 3]
                XCTAssertGreaterThan(alpha, 245, "Lost coverage at (\(x), \(y)), t=\(t)")
            }
        }
    }

    func testTextNullsDrawingsAndParents() throws {
        let r = try load("am_text")
        let texts = r.project.layers.filter { $0.content == .text }
        XCTAssertGreaterThan(texts.count, 5)
        XCTAssertTrue(texts.contains { $0.text?.string == "My" }, "text content: \(texts.compactMap { $0.text?.string }.prefix(5))")
        XCTAssertTrue(r.project.layers.contains { $0.isNull })
        XCTAssertTrue(r.project.layers.contains { $0.parentID != nil }, "parent links")
        XCTAssertTrue(r.project.layers.contains { if case .shape(.path) = $0.content { return $0.stroke.enabled }; return false }, "drawing strokes")
        XCTAssertTrue(r.project.layers.contains { $0.text?.animators.isEmpty == false }, "text progress → typewriter")
    }

    func testImportedAMProjectRenders() throws {
        guard let renderer = Renderer.shared else { throw XCTSkip("SKIP-GPU") }
        for name in ["am_shakes", "am_text"] {
            let p = try load(name).project
            XCTAssertNotNil(renderer.renderPixels(project: p, time: min(1, p.duration / 2), renderScale: 0.2, mediaURL: { URL(fileURLWithPath: $0) }))
        }
    }

    func testAEPluginsSwapIn() {
        XCTAssertEqual(PluginSwap.lookup("Videocopilot Twitch")?.id, "awi.jitter")
        XCTAssertEqual(PluginSwap.lookup("VIDEOCOPILOT OpticalFlares")?.id, "ae.lensFlare")
        XCTAssertEqual(PluginSwap.lookup("S_Glow")?.id, "awi.deepGlow")
        for (_, sub) in PluginSwap.table { XCTAssertNotNil(EffectRegistry.definition(sub.id), "\(sub.plugin) → missing \(sub.id)") }
    }
}

/// Frame-time budget for real imported edits (CI GPU is slower than an iPhone 16 Pro Max, so this is a ceiling).
final class RenderSpeedTests: XCTestCase {
    func testTiledOverscanBudgetOnlyDuringInteractivePreview() {
        func density(_ samples: Int?, tiles: Bool = true) -> Double {
            Renderer.playbackDensity(1, extent: Vec2(1215,1350), width: 1080, height: 1350,
                                     previewSamples: samples, tiles: tiles)
        }
        XCTAssertEqual(density(nil), 1)
        XCTAssertEqual(density(12), 1)
        XCTAssertEqual(density(4, tiles: false), 1)
        XCTAssertLessThan(density(4), density(6))
        XCTAssertEqual(density(4) * density(4) * 2430 * 2700, 1080.0 * 1350 * 1.75, accuracy: 1e-5)
    }

    func testZoomedSourceStacksBoundScratchOnlyWhileInteracting() {
        func density(_ samples: Int?, _ extent: Vec2, imported: Bool = true) -> Double {
            Renderer.playbackDensity(1.5, extent: extent, width: 432, height: 540,
                                     previewSamples: samples, tiles: false, imported: imported)
        }
        let huge = Vec2(1280, 960)
        XCTAssertEqual(density(4, Vec2(160, 180)), 1.5)
        XCTAssertEqual(density(4, huge, imported: false), 1.5)
        XCTAssertEqual(density(12, huge), 1.5)
        XCTAssertEqual(density(nil, huge), 1.5)
        XCTAssertLessThan(density(4, huge), density(6, huge))
        XCTAssertEqual(density(4, huge) * density(4, huge) * 2560 * 1920, 432.0 * 540 * 4, accuracy: 1e-5)
    }

    private func msPerFrame(_ p: Project, _ renderer: Renderer) -> Double {
        _ = renderer.renderPixels(project: p, time: 1, renderScale: 0.4, mediaURL: { URL(fileURLWithPath: $0) })
        let t0 = CACurrentMediaTime(), frames = 10
        for i in 0..<frames {
            _ = renderer.renderPixels(project: p, time: 0.5 + Double(i) * (p.duration - 1) / Double(frames), renderScale: 0.4,
                                      mediaURL: { URL(fileURLWithPath: $0) })
        }
        return (CACurrentMediaTime() - t0) / Double(frames) * 1000
    }

    func testInactiveXMLBlurPreservesSinglePixelDetail() throws {
        guard let renderer = Renderer.shared else { throw XCTSkip("SKIP-GPU") }
        var p = Project.new(name: "Ink", width: 128, height: 96, fps: 60, duration: 2, background: .black)
        var ink = p.makeLayer(name: "Line", content: .shape(.rectangle), size: Vec2(75, 1))
        ink.fill = Animated(.white)
        ink.transform.position = Animated(Vec2(64.5, 48.5))
        p.layers = [ink]
        func frame(_ t: Double) throws -> [UInt8] {
            try XCTUnwrap(renderer.renderPixels(project: p, time: t, mediaURL: { URL(fileURLWithPath: $0) })).rgba
        }
        let base = try frame(0)
        let key = "com.alightcreative.effects.gaussianblur"
        let def = try XCTUnwrap(ReferenceFragmentCatalog.bySourceID[key])
        var fx = def.definition.makeInstance()
        fx.typeID = ImportedEffectRenderers.alightMotionTypeID(key)
        var strength = Animated(0.0)
        strength.insertKeyframe(Keyframe(time: 0, value: 0))
        strength.insertKeyframe(Keyframe(time: 1, value: 0.75))
        fx.params["strength"] = .number(strength)
        p.layers[0].effects = [fx]
        let quiet = try frame(0)
        let active = try frame(1)
        XCTAssertTrue(stride(from: 0, to: base.count, by: 4).contains { base[$0] > 127 })
        XCTAssertTrue(base == quiet)
        XCTAssertTrue(quiet != active)
    }

    func testHeavyAMEditRendersFast() throws {
        guard let renderer = Renderer.shared,
              let u = Bundle(for: Self.self).url(forResource: "am_effects", withExtension: "xml") else { throw XCTSkip("SKIP-GPU") }
        let p = try AMImporter.load(data: Data(contentsOf: u), fallbackName: "speed").project
        let full = msPerFrame(p, renderer)
        var noMB = p; noMB.motionBlurEnabled = false
        var noFX = p; for i in noFX.layers.indices { noFX.layers[i].effects = [] }; noFX.motionBlurEnabled = false
        var bare = noFX; bare.layers = bare.layers.map { var l = $0; l.content = .solid; return l }
        let a = msPerFrame(noMB, renderer), b = msPerFrame(noFX, renderer), c = msPerFrame(bare, renderer)
        // "SKIP-INFO" lines are kept by the CI log filter.
        print(String(format: "SKIP-INFO RENDER-SPEED full %.1f | no motion blur %.1f | no effects %.1f | solids only %.1f ms/frame (%d layers)",
                     full, a, b, c, p.layers.count))
        XCTAssertLessThan(full, 900, "preview frames are far too slow")
    }
}

/// A real community AE edit full of third-party plugins (Twitch, Optical Flares, BCC, Sapphire, Universe…).
final class RealAEPTests: XCTestCase {
    func testNineNestedSourceSectionsReachTheOutput() throws {
        guard let renderer = Renderer.shared else { throw XCTSkip("SKIP-GPU") }
        func section(_ name: String) -> Project {
            var p = Project.new(name: name, width: 48, height: 48, fps: 24, duration: 1)
            p.importedFormat = .afterEffects
            return p
        }
        var child = section("Core")
        var mark = child.makeLayer(name: "Content", content: .solid, size: Vec2(28,28))
        mark.fill = Animated(RGBA(0,1,0,1))
        child.layers = [mark]
        var library = [Project]()
        for level in 1...9 {
            library.append(child)
            var outer = section("Level \(level)")
            outer.layers = [outer.makeLayer(name: child.name, content: .precomp(id: child.id), size: Vec2(48,48))]
            child = outer
        }
        child.precomps = library
        // Only the inner backgrounds are discarded. Preserve the authored
        // outer backing and check the transparent case independently.
        let opaque = try XCTUnwrap(renderer.renderPixels(project: child, time: 0.25, preserveAlpha: true,
                                                         mediaURL: { URL(fileURLWithPath: $0) }))
        XCTAssertEqual(opaque.rgba[3], 255)
        child.background = RGBA(0,0,0,0)
        let frame = try XCTUnwrap(renderer.renderPixels(project: child, time: 0.25, preserveAlpha: true,
                                                        mediaURL: { URL(fileURLWithPath: $0) }))
        let center = (24 * 48 + 24) * 4
        XCTAssertGreaterThan(frame.rgba[center + 1], 245)
        XCTAssertGreaterThan(frame.rgba[center + 3], 245)
        XCTAssertLessThan(frame.rgba[3], 5)
    }

    func testPluginHeavyEditImports() throws {
        guard let u = Bundle(for: Self.self).url(forResource: "yuta_edit", withExtension: "aep") else { throw XCTSkip("fixture missing") }
        let base = try AEPImporter.load(url: u)
        XCTAssertEqual(base.report.compName, "Comp 1")
        XCTAssertEqual(base.report.selectedCompositionID, 1)
        XCTAssertEqual(base.project.layers.count, 6)
        XCTAssertEqual(base.project.precomps.count, 131)
        let sounds = base.project.missingFootageBatches(includeLibrary: true).filter { $0.id.soundOnly }
        XCTAssertFalse(sounds.isEmpty)
        XCTAssertTrue(sounds.contains { $0.label.lowercased().hasSuffix(".mp3") })
        XCTAssertTrue(sounds.allSatisfy { !$0.label.contains("/") && !$0.label.contains("\\") })
        let names = Set(base.project.precomps.map(\.name))
        XCTAssertTrue(names.contains("Pre-comp 819"))
        let library = Set(base.project.precomps.map(\.id))
        for comp in [base.project] + base.project.precomps {
            for layer in comp.layers {
                if case .precomp(let id) = layer.content { XCTAssertTrue(library.contains(id)) }
            }
        }
        XCTAssertTrue(names.isSuperset(of: ["audio","intro","Pre-comp 904","loop"]))
        XCTAssertEqual(base.report.effectUsage["S_BlurMoCurves"], 26)
        XCTAssertEqual(base.report.effectUsage["BCC Fast Lens Blur"], 29)
        let section = try AEPImporter.load(url: u, compName: "Pre-comp 904")
        XCTAssertEqual(section.project.layers.count, 234)
        print("SKIP-INFO YUTA comps: \(base.report.comps.prefix(12)) layers=\(base.project.layers.count)")
        let swapped = base.report.entries.filter { $0.detail.contains("replaced by the built-in") }
        print("SKIP-INFO YUTA swapped \(swapped.count): \(Set(swapped.map(\.item)).sorted())")
        print("SKIP-INFO YUTA missing: \(Set(base.report.entries.filter { $0.status == .missing }.map(\.item)).sorted().prefix(30))")
        XCTAssertGreaterThan(base.project.layers.count, 0)
        if let r = Renderer.shared {
            XCTAssertNotNil(r.renderPixels(project: base.project, time: min(2, base.project.duration / 2), renderScale: 0.2, mediaURL: { URL(fileURLWithPath: $0) }))
        }
    }
}

/// Long playback of a heavy import with constantly changing preview size must not grow GPU memory without bound.
final class MemoryTests: XCTestCase {
    func testPoolMemoryStaysBoundedDuringPlayback() throws {
        guard let r = Renderer.shared,
              let u = Bundle(for: Self.self).url(forResource: "am_effects", withExtension: "xml") else { throw XCTSkip("SKIP-GPU") }
        let p = try AMImporter.load(data: Data(contentsOf: u), fallbackName: "mem").project
        let pool = r.makePool()
        var peak = 0, allocationPeak = 0
        var elapsed: [Double] = []
        for i in 0..<90 {
            let frameStart = CACurrentMediaTime()
            // Simulate adaptive preview resolution changing frame to frame.
            let scale = [0.4, 0.3, 0.2, 0.35, 0.25][i % 5]
            // Mirror MetalPreview's playing path. A fixed-size output did not
            // exercise composition reallocations or the tiled playback budget.
            let w = Int((Double(p.width) * scale).rounded())
            let h = Int((Double(p.height) * scale).rounded())
            let comp = try XCTUnwrap(r.makeCompTexture(width: w, height: h))
            let cb = try XCTUnwrap(r.queue.makeCommandBuffer())
            pool.recycle()
            r.encode(project: p, time: Double(i) / 30, renderScale: scale, into: comp, commandBuffer: cb, pool: pool,
                     mediaURL: { URL(fileURLWithPath: $0) }, previewSamples: 4)
            cb.commit(); cb.waitUntilCompleted()
            XCTAssertEqual(cb.status, .completed, cb.error?.localizedDescription ?? "Playback GPU failure")
            XCTAssertFalse(pool.allocationFailed)
            XCTAssertNil(r.fx.failure(for: cb))
            peak = max(peak, pool.spareBytes)
            allocationPeak = max(allocationPeak, pool.allocatedThisFrame)
            elapsed.append((CACurrentMediaTime() - frameStart) * 1000)
        }
        elapsed.sort()
        print(String(format: "SKIP-INFO PREVIEW XML p50 %.1f ms p95 %.1f ms, peak new scratch %.1f MB",
                     elapsed[45], elapsed[85], Double(allocationPeak) / 1_048_576))
        print(String(format: "SKIP-INFO MEMORY peak spare %.1f MB", Double(peak) / 1_048_576))
        XCTAssertLessThanOrEqual(peak, TexturePool.budgetBytes + 64 * 1024 * 1024, "texture pool keeps growing")
    }
}
