import XCTest
import SceneKit
@testable import AWIeffect

final class PriorityEditingTests: XCTestCase {
    private func scene() -> Project {
        var project = Project.new(name: "editing", width: 128, height: 128, fps: 30, duration: 3, background: RGBA(0,0,0,0))
        var first = project.makeLayer(name: "first", content: .solid, size: Vec2(20,20))
        first.transform.position = Animated(Vec2(40,64)); first.fill = Animated(.white)
        var second = first; second.id = UUID(); second.name = "second"; second.transform.position = Animated(Vec2(80,64))
        project.layers = [first,second]; return project
    }
    @MainActor private func editor(_ project: Project) -> EditorState {
        EditorState(project: project, store: ProjectStore(root: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)))
    }

    @MainActor func testMultiScaleResizesBothLayersAndTheirSpacing() {
        let state = editor(scene())
        state.selectedLayerID = state.project.layers[0].id
        state.multiSelection = Set(state.project.layers.map(\.id))
        state.beginEdit("scale")
        state.mutateLayer { $0.transform.scale.set(Vec2(200,200), at: 0) }
        state.endEdit()
        XCTAssertEqual(state.project.layers[0].transform.scale.value(at: 0), Vec2(200,200))
        XCTAssertEqual(state.project.layers[1].transform.scale.value(at: 0), Vec2(200,200))
        XCTAssertEqual(state.project.layers[1].transform.position.value(at: 0).x, 120, accuracy: 0.01)
    }

    @MainActor func testPositionAndDepthShareKeyframeTimesAndUndo() {
        let state = editor(scene()); state.selectedLayerID = state.project.layers[0].id
        state.currentTime = 0; state.toggleKeyframe(.position)
        state.currentTime = 1
        state.beginEdit("depth"); state.mutateLayer { $0.transform.positionZ.set(120, at: 1) }; state.endEdit()
        let transform = state.project.layers[0].transform
        XCTAssertEqual(transform.position.keyframeTimes, transform.positionZ.keyframeTimes)
        XCTAssertEqual(transform.positionZ.value(at: 0), 0)
        XCTAssertEqual(transform.positionZ.value(at: 1), 120)
        state.toggleKeyframe(.position)
        XCTAssertFalse(state.project.layers[0].transform.position.hasKeyframe(at: 1))
        XCTAssertFalse(state.project.layers[0].transform.positionZ.hasKeyframe(at: 1))
    }

    @MainActor func testPuppetPinKeyframesAndEasingUseExistingGraph() throws {
        let state = editor(scene()); state.selectedLayerID = state.project.layers[0].id
        state.ensurePuppet()
        state.mutateLayer {
            $0.effects[0].params["pinR0"] = .point(Animated(Vec2.zero))
            $0.effects[0].params["pinD0"] = .point(Animated(Vec2.zero))
        }
        let effect = try XCTUnwrap(state.selectedLayer?.effects.first)
        state.toggleEffectKeyframe(effect.id, "pinD0")
        state.currentTime = 1; state.setPuppetPin(0, local: Vec2(20,10))
        let animated = try XCTUnwrap(state.selectedLayer?.effects.first?.params["pinD0"])
        XCTAssertEqual(animated.keyframeTimes, [0,1])
        XCTAssertTrue(state.effectGraphTargets.contains { $0.target.key == "pinD0" })
        XCTAssertEqual(state.puppetPins[0].current, Vec2(20,10))
    }

    @MainActor func testPuppetPlacementIsOneUndoAndKeepsPinControlsWhenRemovingAnEarlierPin() throws {
        let state = editor(scene())
        state.selectedLayerID = state.project.layers[0].id
        let point = try XCTUnwrap(state.compPoint(fromLocal: .zero))
        state.addPuppetPin(atComp: point)
        XCTAssertEqual(state.puppetPins.count, 1)
        XCTAssertTrue(state.puppetUsesLocalDeformation)
        state.undo()
        XCTAssertNil(state.puppetEffect)
        state.addPuppetPin(atComp: point)
        state.addPuppetPin(atComp: point + Vec2(20, 10), kind: .advanced)
        state.beginEdit("Rotate Pin")
        state.setPuppetNumber("pinA1", 25)
        state.endEdit()
        state.removePuppetPin(0)
        XCTAssertEqual(state.puppetKind(0), .advanced)
        XCTAssertEqual(state.puppetEffect?.params["pinA0"]?.number(at: state.currentTime), 25)
        XCTAssertNil(state.puppetEffect?.params["pinA1"])
    }

    @MainActor func testQuickPuppetSpringKeepsItsPinRolesWhenParented() throws {
        let state = editor(scene())
        state.select(state.project.layers[0].id)
        state.ensurePuppet()
        state.mutateLayer {
            for pin in 0..<3 {
                let rest = Animated(Vec2(0, Double(pin * 5)))
                $0.effects[0].params["pinR\(pin)"] = .point(rest)
                $0.effects[0].params["pinD\(pin)"] = .point(rest)
            }
        }
        let groupID = try XCTUnwrap(state.addPuppetSpringGroup())
        state.mutateLayer {
            var driver = Animated(Vec2(0, 5))
            driver.keyframes = [Keyframe(time: 0, value: Vec2(0, 5), interpolation: .linear),
                                Keyframe(time: 0.6, value: Vec2(16, 5), interpolation: .linear)]
            $0.effects[0].params["pinD1"] = .point(driver)
        }
        let effect = try XCTUnwrap(state.puppetEffect)
        let group = try XCTUnwrap(effect.puppetGroups?.first)
        XCTAssertEqual(group.id, groupID)
        XCTAssertEqual(group.root, 0)
        XCTAssertEqual(group.driver, 1)
        XCTAssertTrue(state.ungroupedPuppetPositionPins.isEmpty)
        let child = try XCTUnwrap(state.selectedLayerID)
        let parent = state.project.layers[1].id
        state.setParent(parent)
        XCTAssertEqual(state.selectedLayer?.parentID, parent)
        XCTAssertEqual(state.puppetEffect, effect)
        state.select(parent)
        state.mutateLayer {
            var travel = Animated(Vec2(80, 64))
            travel.keyframes = [Keyframe(time: 0, value: Vec2(80, 64), interpolation: .linear),
                                Keyframe(time: 0.4, value: Vec2(110, 64), interpolation: .linear)]
            $0.transform.position = travel
        }
        let composed = Renderer.resolveParenting(state.project, time: 0.4)
        let placement = try XCTUnwrap(composed.layers.first { $0.id == child })
        XCTAssertEqual(placement.transform.position.value(at: 0.4).x, 70, accuracy: 0.01)
        XCTAssertEqual(placement.effects.first, effect)

        state.select(child)
        let pins = EffectRegistry.puppetPins(effect, 0.4)
        XCTAssertEqual(pins[0].x, pins[0].z)
        XCTAssertNotEqual(pins[2].x, pins[2].z)
        state.bakePuppetGroup(group)
        let baked = try XCTUnwrap(state.puppetEffect)
        XCTAssertNil(baked.puppetGroups?.first?.motion)
        XCTAssertEqual(EffectRegistry.puppetPins(baked, 0.4)[2].z, pins[2].z, accuracy: 0.001)
        XCTAssertEqual(state.selectedLayer?.parentID, parent)
    }

    @MainActor func testPuppetOnPrecompBendsBothPiecesWithoutEditingTheirPins() throws {
        let renderer = try XCTUnwrap(Renderer.shared)
        var contents = scene()
        contents.layers[0].fill = Animated(RGBA(1, 0.1, 0.2))
        contents.layers[1].fill = Animated(RGBA(0.1, 0.35, 1))
        var project = scene()
        project.precomps = [contents]
        let layer = project.makeLayer(name: "Two Pieces", content: .precomp(id: contents.id), size: Vec2(128, 128))
        project.layers = [layer]
        let state = editor(project)
        state.select(layer.id)
        let media: (String) -> URL = { URL(fileURLWithPath: $0) }
        let before = try XCTUnwrap(renderer.renderPixels(project: state.project, time: 0.4, preserveAlpha: true, mediaURL: media)).rgba

        state.ensurePuppet()
        state.mutateLayer {
            $0.effects[0].params["pinR0"] = .point(Animated(.zero))
            $0.effects[0].params["pinD0"] = .point(Animated(Vec2(0, 28)))
            $0.effects[0].params["pinF0"] = .number(Animated(70))
        }
        let after = try XCTUnwrap(renderer.renderPixels(project: state.project, time: 0.4, preserveAlpha: true, mediaURL: media)).rgba
        for x in [40, 80] {
            let column = (0..<128).map { ($0 * 128 + x) * 4 + 3 }
            XCTAssertTrue(column.contains { before[$0] != after[$0] }, "Artwork at x=\(x) should move")
        }
        XCTAssertEqual(state.project.precomps.first?.layers, contents.layers)
    }

    @MainActor func testGroupedPuppetKeepsRootsAndDriverStableAndBakesFollowers() throws {
        let state = editor(scene())
        state.selectedLayerID = state.project.layers[0].id
        state.ensurePuppet()
        var drive = Animated(Vec2(0, 20))
        drive.insertKeyframe(Keyframe(time: 0, value: Vec2(0, 20)))
        drive.insertKeyframe(Keyframe(time: 0.5, value: Vec2(40, 20)))
        let fringe = PuppetPinGroup(name: "Fringe", pins: [0, 1, 2], driver: 1, root: 0,
                                    motion: FollowMotion(sway: 9, bias: Vec2(0, 7)), origin: 0, weights: [2: 35])
        let bow = PuppetPinGroup(name: "Bow", pins: [3], motion: FollowMotion(sway: 3), origin: 0)
        state.mutateLayer { layer in
            for pin in 0..<4 {
                let rest = Vec2(Double(pin * 10), 20)
                layer.effects[0].params["pinR\(pin)"] = .point(Animated(rest))
                layer.effects[0].params["pinD\(pin)"] = .point(pin == 1 ? drive : Animated(rest))
            }
            layer.effects[0].puppetGroups = [fringe, bow]
        }
        let original = try XCTUnwrap(state.puppetEffect)
        let restored = try JSONDecoder().decode(EffectInstance.self, from: JSONEncoder().encode(original))
        XCTAssertEqual(restored.puppetGroups, [fringe, bow])
        var shifted = state.project.layers[0]
        var retime = AnimationTraversal(operation: .shift(3))
        shifted.traverseAnimations(&retime)
        XCTAssertEqual(shifted.effects[0].puppetGroups?.first?.origin, 3)
        let time = 0.5
        let pins = EffectRegistry.puppetPins(restored, time)
        XCTAssertEqual(pins[0].z, pins[0].x)
        XCTAssertEqual(pins[0].w, pins[0].y)
        XCTAssertEqual(pins[1].z, Float(drive.value(at: time).x), accuracy: 0.001)
        XCTAssertNotEqual(pins[2].w, pins[2].y)
        XCTAssertNotEqual(pins[2].w - pins[2].y, pins[3].w - pins[3].y)
        state.bakePuppetGroup(fringe)
        let baked = try XCTUnwrap(state.puppetEffect)
        XCTAssertNil(baked.puppetGroups?.first?.motion)
        XCTAssertEqual(EffectRegistry.puppetPins(baked, time)[2].z, pins[2].z, accuracy: 0.001)
        XCTAssertEqual(EffectRegistry.puppetPins(baked, time)[2].w, pins[2].w, accuracy: 0.001)
        XCTAssertEqual(baked.puppetGroups?.last, bow)
        state.undo()
        XCTAssertEqual(state.puppetEffect, original)
        state.removePuppetPin(0)
        let remapped = try XCTUnwrap(state.puppetEffect?.puppetGroups?.first)
        XCTAssertEqual(remapped.pins, [0, 1])
        XCTAssertEqual(remapped.driver, 0)
        XCTAssertNil(remapped.root)
        XCTAssertEqual(remapped.influence(of: 1), 0.35, accuracy: 1e-8)
    }

    @MainActor func testMoveToPlayheadPreservesLengthAndMovesAnimation() {
        var project = scene(); project.layers[0].inPoint = 1; project.layers[0].outPoint = 3
        project.layers[0].transform.position.insertKeyframe(Keyframe(time: 2, value: Vec2(60,64), interpolation: .linear))
        let state = editor(project); state.selectedLayerID = project.layers[0].id
        state.moveClip(project.layers[0], by: 3)
        XCTAssertEqual(state.project.layers[0].inPoint, 4)
        XCTAssertEqual(state.project.layers[0].outPoint, 6)
        XCTAssertEqual(state.project.layers[0].transform.position.keyframeTimes, [5])
    }

    func testPreRenderSignatureIgnoresCacheMetadataButInvalidatesOnEdits() {
        var comp = scene(); let signature = PrecompRenderCache.signature(comp, library: [comp])
        comp.preRenderProxy = PrecompProxy(file: "cached.mov", signature: signature)
        XCTAssertEqual(PrecompRenderCache.signature(comp, library: [comp]), signature)
        comp.layers[0].transform.position.staticValue.x += 1
        XCTAssertNotEqual(PrecompRenderCache.signature(comp, library: [comp]), signature)
    }

    func testPreRenderSignatureSurvivesProjectDateEncoding() throws {
        let comp = scene(), encoder = JSONEncoder(), decoder = JSONDecoder()
        encoder.dateEncodingStrategy = .iso8601; decoder.dateDecodingStrategy = .iso8601
        let reopened = try decoder.decode(Project.self, from: encoder.encode(comp))
        XCTAssertEqual(PrecompRenderCache.signature(comp, library: [comp]), PrecompRenderCache.signature(reopened, library: [reopened]))
    }

    func testPixelBlurQualitySurvivesBeingDisabledAndSaved() throws {
        var settings = LayerTimeFX()
        settings.pixelBlurSamples = 24; settings.pixelBlurLimit = 0.25
        settings.pixelMotionBlur = 0
        XCTAssertFalse(settings.isEmpty)
        let reopened = try JSONDecoder().decode(LayerTimeFX.self, from: JSONEncoder().encode(settings))
        XCTAssertEqual(reopened.pixelBlurSamples, 24)
        XCTAssertEqual(reopened.pixelBlurLimit, 0.25)
    }

    @MainActor func testUngroupKeepsTransformedMembersInPlaceAndMovesGroupTimingTogether() throws {
        let state = editor(scene()); state.selectedLayerID = state.project.layers[0].id
        state.multiSelection = Set(state.project.layers.map(\.id)); state.groupSelected()
        let group = try XCTUnwrap(state.selectedLayer)
        state.moveClip(group, by: 1)
        XCTAssertTrue(state.project.layers.allSatisfy { abs($0.inPoint-1) < 0.00001 })
        state.mutateLayer {
            $0.transform.position = Animated(Vec2(80,50))
            $0.transform.rotation = Animated(30)
            $0.transform.scale = Animated(Vec2(150,150))
        }
        state.ungroupSelected()
        XCTAssertFalse(state.project.layers.contains(where: \.isGroup))
        let first = try XCTUnwrap(state.project.layers.first { $0.name == "first" })
        XCTAssertEqual(first.transform.position.value(at: 1).x, 80-36*cos(.pi/6), accuracy: 0.01)
        XCTAssertEqual(first.transform.position.value(at: 1).y, 32, accuracy: 0.01)
        XCTAssertEqual(first.transform.scale.value(at: 1), Vec2(150,150))
    }

    @MainActor func testSelectedParentAndChildScaleOnlyOnce() throws {
        var project = scene()
        project.layers[1].parentID = project.layers[0].id
        project.layers[1].transform.position = Animated(Vec2(20,0))
        let state = editor(project); state.selectedLayerID = project.layers[0].id
        state.multiSelection = Set(project.layers.map(\.id))
        state.mutateLayer { $0.transform.scale.set(Vec2(200,200), at: 0) }
        XCTAssertEqual(state.project.layers[1].transform.scale.value(at: 0), Vec2(100,100))
        let resolved = Renderer.resolveParenting(state.project, time: 0)
        XCTAssertEqual(resolved.layers[1].transform.scale.value(at: 0), Vec2(200,200))
    }

    func testLayerScratchReuseDoesNotChangePreviouslyCompositedPixels() throws {
        guard let renderer = Renderer.shared else { throw XCTSkip("SKIP-GPU") }
        var project = scene()
        project.layers[0].fill = Animated(RGBA(1,0,0))
        project.layers[1].fill = Animated(RGBA(0,0,1))
        var blur = EffectRegistry.gaussianBlur.makeInstance()
        blur.params["blurriness"] = .number(Animated(1))
        project.layers[0].effects = [blur]; project.layers[1].effects = [blur]
        let pixels = try XCTUnwrap(renderer.renderPixels(project: project, time: 0, preserveAlpha: true, mediaURL: { URL(fileURLWithPath: $0) })).rgba
        XCTAssertGreaterThan(pixels[(64 * 128 + 40) * 4], 240)
        XCTAssertLessThan(pixels[(64 * 128 + 40) * 4 + 2], 10)
        XCTAssertGreaterThan(pixels[(64 * 128 + 80) * 4 + 2], 240)
    }

    @MainActor func testUnpackPrecompRestoresEditableMembersWithoutLosingContainerEffects() throws {
        let state = editor(scene()); state.selectedLayerID = state.project.layers[0].id
        state.multiSelection = Set(state.project.layers.map(\.id)); state.precomposeMulti()
        guard let container = state.selectedLayer else { return XCTFail("No precomp") }
        XCTAssertTrue(container.name.contains("Precomp"))
        state.unpackSelectedPrecomp()
        let group = try XCTUnwrap(state.selectedLayer)
        XCTAssertTrue(group.isGroup)
        XCTAssertEqual(state.project.layers.filter { $0.groupID == group.id }.count, 2)
        XCTAssertEqual(group.groupCanvasSize, Vec2(128,128))
        let bytes = try JSONEncoder().encode(state.project)
        XCTAssertEqual(try JSONDecoder().decode(Project.self, from: bytes), state.project)
    }

    func testGLTFAndFBXImportRealMeshGeometry() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        var binary = Data()
        for value: Float in [-1,-1,0, 1,-1,0, 0,1,0] {
            var bits = value.bitPattern.littleEndian; withUnsafeBytes(of: &bits) { binary.append(contentsOf: $0) }
        }
        let json = """
        {"asset":{"version":"2.0"},"scene":0,"scenes":[{"nodes":[0]}],"nodes":[{"mesh":0}],"meshes":[{"primitives":[{"attributes":{"POSITION":0}}]}],"buffers":[{"byteLength":36,"uri":"data:application/octet-stream;base64,\(binary.base64EncodedString())"}],"bufferViews":[{"buffer":0,"byteLength":36}],"accessors":[{"bufferView":0,"componentType":5126,"count":3,"type":"VEC3","min":[-1,-1,0],"max":[1,1,0]}]}
        """
        let gltf = directory.appendingPathComponent("triangle.gltf"); try Data(json.utf8).write(to: gltf)
        let fbx = directory.appendingPathComponent("triangle.fbx")
        try Data("""
        ; FBX 7.4.0 project file
        FBXHeaderExtension: { FBXHeaderVersion: 1003
            FBXVersion: 7400
        }
        Objects: {
            Geometry: 1, "Geometry::Triangle", "Mesh" {
                Vertices: *9 { a: -1,-1,0,1,-1,0,0,1,0 }
                PolygonVertexIndex: *3 { a: 0,1,-3 }
            }
            Model: 2, "Model::Triangle", "Mesh" { Version: 232 }
        }
        Connections: { C: "OO",1,2
            C: "OO",2,0
        }
        """.utf8).write(to: fbx)
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String:Any])
        object["buffers"] = [["byteLength":36]]
        var chunk = try JSONSerialization.data(withJSONObject: object)
        while chunk.count % 4 != 0 { chunk.append(32) }
        var glbData = Data()
        func append(_ number: UInt32) { var value = number.littleEndian; withUnsafeBytes(of: &value) { glbData.append(contentsOf: $0) } }
        append(0x46546c67); append(2); append(UInt32(12 + 8 + chunk.count + 8 + binary.count))
        append(UInt32(chunk.count)); append(0x4e4f534a); glbData.append(chunk)
        append(UInt32(binary.count)); append(0x004e4942); glbData.append(binary)
        let glb = directory.appendingPathComponent("triangle.glb"); try glbData.write(to: glb)
        for file in [gltf,glb,fbx] {
            let scene = try ModelImport.load(url: file)
            var count = 0
            scene.rootNode.enumerateHierarchy { node, _ in count += node.geometry?.sources(for: .vertex).first?.vectorCount ?? 0 }
            XCTAssertGreaterThanOrEqual(count, 3, "\(file.pathExtension) imported a blank scene")
            let archive = directory.appendingPathComponent(file.pathExtension + ".scn")
            XCTAssertTrue(scene.write(to: archive, options: nil, delegate: nil, progressHandler: nil))
            let reopened = try ModelImport.load(url: archive)
            var reopenedCount = 0
            reopened.rootNode.enumerateHierarchy { node, _ in reopenedCount += node.geometry?.sources(for: .vertex).first?.vectorCount ?? 0 }
            XCTAssertEqual(reopenedCount, count, "Converting \(file.pathExtension) lost the mesh")
        }
    }
}
