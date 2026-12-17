import XCTest
import simd
@testable import AWIeffect

final class Model3DSceneTests: XCTestCase {
    private func scene(rotationY: Double = 0, cameraX: Double? = nil) -> Project {
        var p = Project.new(name: "m", width: 240, height: 240, fps: 30, duration: 1, background: .black)
        var l = p.makeLayer(name: "bar", content: .model, size: Vec2(160, 160))
        var o = Model3DOptions()
        o.text = "I"; o.extrusion = 120; o.chamfer = 0; o.yaw = Animated(0); o.pitch = Animated(0); o.color = Animated(RGBA(1, 1, 1))
        l.model3D = o; l.is3D = true
        l.transform.position = Animated(Vec2(120, 120))
        l.transform.rotationY = Animated(rotationY)
        p.layers = [l]
        if let cameraX {
            var cam = p.makeLayer(name: "cam", content: .camera, size: Vec2(240, 240))
            cam.camera = CameraOptions(); cam.camera?.zoom = Animated(330)
            cam.transform.position = Animated(Vec2(cameraX, 120))
            cam.transform.positionZ = Animated(-330)
            p.layers.insert(cam, at: 0)
        }
        return p
    }

    private func litColumns(_ p: Project) throws -> (count: Int, pixels: [UInt8]) {
        guard let r = Renderer.shared, ModelRenderer.shared != nil else { throw XCTSkip("SKIP-GPU") }
        let px = try XCTUnwrap(r.renderPixels(project: p, time: 0, mediaURL: { URL(fileURLWithPath: $0) })).rgba
        var columns = 0
        for x in 0..<240 where (0..<240).contains(where: { px[($0 * 240 + x) * 4] > 30 }) { columns += 1 }
        return (columns, px)
    }

    func testProjectedModelMorphUsesHiddenArtworkAndKeepsTheSourceIfDeleted() throws {
        var p = scene()
        let initial = try litColumns(p)
        var target = p.makeLayer(name: "Mark", content: .shape(.ellipse), size: Vec2(22, 22))
        target.fill = Animated(.white)
        target.transform.position = Animated(Vec2(42, 54))
        target.isVisible = false
        var effect = LandmarkMorph.definition.makeInstance()
        effect.text = ["layer": target.id.uuidString]
        effect.params["progress"] = .number(Animated(100))
        p.layers[0].effects = [effect]
        p.layers.append(target)
        let pixels = try litColumns(p).pixels
        XCTAssertGreaterThan(pixels[(54 * 240 + 42) * 4], 220)
        XCTAssertLessThan(pixels[(120 * 240 + 120) * 4], 10)
        p.layers.removeLast()
        XCTAssertEqual(try litColumns(p).count, initial.count)
    }

    func testSceneTargetPreservesCameraAspectAt4K() {
        for (w, h) in [(3840, 2160), (2160, 3840), (1080, 1920), (3072, 3072), (3503, 1181)] {
            let (x, y) = Renderer.sceneTarget(width: w, height: h)
            XCTAssertEqual(max(x, y), min(2048, max(w, h)))
            XCTAssertLessThanOrEqual(abs(x * h - y * w), max(w, h) / 2)
        }
    }

    /// A flat picture turned 90° is a line. A real object shows its side, which is deep here.
    func testTurningAModelShowsItsSideInsteadOfALine() throws {
        let front = try litColumns(scene()).count
        XCTAssertGreaterThan(front, 0, "the model must render")
        let side = try litColumns(scene(rotationY: 90)).count
        XCTAssertGreaterThan(side, 20, "edge-on, a flat plane would be only a few pixels wide")
    }

    func testCameraMoveSeesTheModelFromAnotherAngle() throws {
        let center = try litColumns(scene(cameraX: 120))
        XCTAssertGreaterThan(center.count, 0, "the model must render")
        let moved = try litColumns(scene(cameraX: 220))
        XCTAssertNotEqual(center.pixels, moved.pixels)
        XCTAssertGreaterThan(moved.count, 0, "the model stays in view")
    }

    /// The model must land where a flat 3D layer's plane would, so the two line up in a scene.
    func testPlacementMatchesTheFlatLayerProjection() {
        var p = scene(rotationY: 25)
        p.layers[0].transform.positionZ = Animated(80)
        p.layers[0].transform.rotationX = Animated(-15)
        let l = p.layers[0], camera = CameraState.defaultCamera(for: p)
        let placement = Renderer.modelPlacement(l, project: p, camera: camera, time: 0)
        // Model point (0.5, 0.25, 0) is layer-local (40, -20) at fit 80: model y is up, layer y is down.
        let q = placement.modelToCamera * SIMD4<Float>(0.5, 0.25, 0, 1)
        let scale = Float(camera.zoom)
        let x = q.x / -q.z * scale + 120, y = -q.y / -q.z * scale + 120
        let h = Renderer.layerHomography(l, camera: camera, time: 0, renderScale: 1) * SIMD3(40.0, -20.0, 1)
        XCTAssertEqual(Double(x), h.x / h.z, accuracy: 0.5)
        XCTAssertEqual(Double(y), h.y / h.z, accuracy: 0.5)
    }

    func testFlatLayersAndTwoDModelsKeepTheirOldPath() throws {
        var p = scene()
        p.layers[0].is3D = false
        let flat = try litColumns(p)
        XCTAssertGreaterThan(flat.count, 0, "the model must render")
        XCTAssertGreaterThan(flat.count, 3)
    }

    func testLensPresetsMatchRealFocalLengths() {
        XCTAssertEqual(EditorState.zoom(forFocalLength: 50, compWidth: 1920), 2666.67, accuracy: 0.01)
        XCTAssertEqual(EditorState.focalLength(zoom: EditorState.zoom(forFocalLength: 85, compWidth: 1080), compWidth: 1080), 85, accuracy: 1e-9)
    }

    @MainActor func testFocusOnALayerSetsItsDistance() throws {
        var p = scene()
        var cam = p.makeLayer(name: "cam", content: .camera, size: Vec2(240, 240))
        cam.camera = CameraOptions(); cam.camera?.zoom = Animated(330)
        cam.transform.position = Animated(Vec2(120, 120)); cam.transform.positionZ = Animated(-330)
        p.layers.insert(cam, at: 0)
        p.layers[1].transform.positionZ = Animated(170)
        let s = EditorState(project: p, store: ProjectStore(root: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)))
        s.selectedLayerID = cam.id
        s.focusCamera(on: p.layers[1].id)
        XCTAssertEqual(try XCTUnwrap(s.project.layers[0].camera).focusDistance.value(at: 0), 500, accuracy: 1)
        XCTAssertTrue(s.project.layers[0].camera?.depthOfField == true)
    }

    @MainActor func testFocusPullUsesSelectedCameraAndMovingParentAtLandingFrame() throws {
        var project = scene(cameraX: 120)
        let otherCamera = project.layers[0]
        var camera = otherCamera
        camera.id = UUID()
        camera.transform.positionZ = Animated(-500)
        camera.transform.positionZ.insertKeyframe(Keyframe(time: 0, value: -500))
        camera.transform.positionZ.insertKeyframe(Keyframe(time: 0.5, value: -450))
        camera.camera?.focusDistance = Animated(240)
        var parent = project.makeLayer(name: "Moving rig", content: .solid, size: Vec2(1, 1))
        parent.isNull = true
        parent.transform.positionZ.insertKeyframe(Keyframe(time: 0, value: 20))
        parent.transform.positionZ.insertKeyframe(Keyframe(time: 0.5, value: 100))
        var subject = project.layers[1]
        subject.parentID = parent.id
        subject.transform.positionZ = Animated(30)
        project.layers = [otherCamera, camera, subject, parent]
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let editor = EditorState(project: project, store: ProjectStore(root: root))
        editor.selectedLayerID = camera.id
        XCTAssertTrue(editor.focusCamera(on: subject.id))
        XCTAssertEqual(editor.selectedLayer?.camera?.focusDistance.staticValue, 550)
        editor.undo()
        XCTAssertTrue(editor.focusCamera(on: subject.id, pullDuration: 0.49))
        let reopened = try JSONDecoder().decode(Project.self, from: JSONEncoder().encode(editor.project))
        let focus = try XCTUnwrap(reopened.layers[1].camera?.focusDistance)
        XCTAssertEqual(focus.keyframeTimes, [0, 0.5])
        XCTAssertEqual(focus.value(at: 0), 240)
        XCTAssertEqual(focus.value(at: 0.5), 580, accuracy: 0.001)
        XCTAssertGreaterThan(focus.value(at: 0.25), 240)
        XCTAssertLessThan(focus.value(at: 0.25), 580)
        XCTAssertEqual(reopened.layers[0].camera, otherCamera.camera)
        XCTAssertEqual(reopened.layers[1].transform, camera.transform)
        editor.undo()
        XCTAssertEqual(editor.selectedLayer?.camera, camera.camera)
    }

    @MainActor func testFocusPullProtectsExistingKeysAndRejectsInvalidSubjects() {
        var project = scene(cameraX: 120)
        let cameraID = project.layers[0].id, subjectID = project.layers[1].id
        project.layers[0].camera?.focusDistance.insertKeyframe(Keyframe(time: 0.4, value: 300))
        project.layers[1].transform.positionZ = Animated(-900)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let editor = EditorState(project: project, store: ProjectStore(root: root))
        editor.selectedLayerID = cameraID
        XCTAssertNil(editor.focusPullEnd(for: project.layers[0], duration: 0.5))
        XCTAssertFalse(editor.focusCamera(on: subjectID, pullDuration: 0.25))
        XCTAssertFalse(editor.focusCamera(on: subjectID, pullDuration: .infinity))
        XCTAssertFalse(editor.focusCamera(on: subjectID, pullDuration: 1))
        XCTAssertFalse(editor.canUndo)
        XCTAssertEqual(editor.selectedLayer?.camera, project.layers[0].camera)
    }

    func testImportedMaterialsStayUnlessOverridden() {
        var o = Model3DOptions()
        XCTAssertNil(o.overrideMaterial)
        o.overrideMaterial = true; o.emission = 0.5
        let data = try? JSONEncoder().encode(o)
        let back = data.flatMap { try? JSONDecoder().decode(Model3DOptions.self, from: $0) }
        XCTAssertEqual(back?.overrideMaterial, true); XCTAssertEqual(back?.emission, 0.5)
        let plain = (try? JSONEncoder().encode(Model3DOptions())).flatMap { try? JSONDecoder().decode(Model3DOptions.self, from: $0) }
        XCTAssertNil(plain?.emission); XCTAssertNil(plain?.overrideMaterial)
    }

    func testMaskCutsAThreeDModel() throws {
        var p = scene()
        let whole = try litColumns(p).count
        XCTAssertGreaterThan(whole, 0, "the model must render")
        // Keep only the left half of the layer's own plane.
        let mask = LayerMask(path: Animated(BezierPath(vertices: [PathVertex(point: Vec2(-200, -200)), PathVertex(point: Vec2(0, -200)),
                                                   PathVertex(point: Vec2(0, 200)), PathVertex(point: Vec2(-200, 200))], closed: true)))
        p.layers[0].masks = [mask]
        let cut = try litColumns(p).count
        XCTAssertGreaterThan(cut, 0)
        XCTAssertLessThan(cut, whole, "the mask removes part of the model")
    }

    func testAnimationSettingsSaveAndOldModelsStillPlay() {
        var o = Model3DOptions(); o.fileName = "robot.usdz"
        XCTAssertNil(o.playAnimation, "imported animations play unless turned off")
        o.playAnimation = false; o.animationSpeed = 2; o.animationOffset = 1.5
        let back = (try? JSONEncoder().encode(o)).flatMap { try? JSONDecoder().decode(Model3DOptions.self, from: $0) }
        XCTAssertEqual(back?.playAnimation, false); XCTAssertEqual(back?.animationSpeed, 2); XCTAssertEqual(back?.animationOffset, 1.5)
    }
}
