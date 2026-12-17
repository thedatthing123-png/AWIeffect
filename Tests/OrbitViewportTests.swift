import XCTest
import simd
@testable import AWIeffect

@MainActor final class OrbitViewportTests: XCTestCase {
    private let fit = CGRect(x: 0, y: 0, width: 300, height: 300)

    private func editor() -> EditorState {
        var p = Project.new(name: "orbit", width: 300, height: 300, fps: 30, duration: 2, background: RGBA(0, 0, 0, 1))
        var near = p.makeLayer(name: "near", content: .solid, size: Vec2(120, 120))
        near.transform.position = Animated(Vec2(150, 150)); near.transform.positionZ = Animated(-200)
        var far = p.makeLayer(name: "far", content: .solid, size: Vec2(200, 200))
        far.transform.position = Animated(Vec2(150, 150)); far.transform.positionZ = Animated(300)
        var side = p.makeLayer(name: "side", content: .solid, size: Vec2(40, 40))
        side.transform.position = Animated(Vec2(40, 40))
        p.layers = [far, near, side]
        let s = EditorState(project: p, store: ProjectStore(root: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)))
        s.orbit = OrbitCamera(yaw: 0, pitch: 0, distance: 1.6, pan: .zero)
        return s
    }

    func testTapPicksTheFrontMostLayerAndEmptySpaceClears() throws {
        let s = editor()
        let projector = OrbitProjector(project: s.project, orbit: s.orbit, time: 0, fit: fit)
        let center = try XCTUnwrap(projector.point(SIMD3(150, 150, 0)))
        s.orbitSelect(at: center, fit: fit)
        XCTAssertEqual(s.selectedLayer?.name, "near", "both cover the middle; the nearer one wins")
        let corner = try XCTUnwrap(projector.point(SIMD3(40, 40, 0)))
        s.orbitSelect(at: corner, fit: fit)
        XCTAssertEqual(s.selectedLayer?.name, "side")
        s.orbitSelect(at: CGPoint(x: 299, y: 1), fit: fit)
        XCTAssertNil(s.selectedLayerID)
    }

    func testMoveHandleChangesOnlyItsAxisAndDepthMakesTheLayer3D() throws {
        let s = editor()
        s.selectedLayerID = s.project.layers[2].id
        let start = try XCTUnwrap(s.selectedLayer)
        XCTAssertFalse(start.is3D)
        s.applyGizmo(.move, axis: 0, amount: 25, from: start)
        XCTAssertEqual(s.selectedLayer?.transform.position.value(at: 0), Vec2(65, 40))
        s.applyGizmo(.move, axis: 2, amount: 120, from: try XCTUnwrap(s.selectedLayer))
        XCTAssertEqual(s.selectedLayer?.transform.positionZ.value(at: 0), 120)
        XCTAssertEqual(s.selectedLayer?.transform.position.value(at: 0), Vec2(65, 40))
        XCTAssertTrue(s.selectedLayer?.is3D == true)
    }

    func testRotateAndScaleHandles() throws {
        let s = editor()
        s.selectedLayerID = s.project.layers[1].id
        let start = try XCTUnwrap(s.selectedLayer)
        s.applyGizmo(.rotate, axis: 1, amount: 30, from: start)
        XCTAssertEqual(s.selectedLayer?.transform.rotationY.value(at: 0), 30)
        s.applyGizmo(.scale, axis: 0, amount: 0.5, from: start)
        XCTAssertEqual(s.selectedLayer?.transform.scale.value(at: 0), Vec2(150, 150))
    }

    func testAnimatedPropertyGetsAKeyAtThePlayhead() throws {
        let s = editor()
        s.selectedLayerID = s.project.layers[2].id
        s.mutateLayer { l in
            l.transform.position.insertKeyframe(Keyframe(time: 0, value: Vec2(40, 40)))
            l.transform.position.insertKeyframe(Keyframe(time: 1, value: Vec2(100, 40)))
        }
        s.seek(0.5)
        let start = try XCTUnwrap(s.selectedLayer)
        s.applyGizmo(.move, axis: 1, amount: 10, from: start)
        let keys = try XCTUnwrap(s.selectedLayer).transform.position.keyframeTimes
        XCTAssertEqual(keys, [0, 0.5, 1])
    }

    func testFrameSelectedCentersTheViewOnTheLayer() {
        let s = editor()
        s.selectedLayerID = s.project.layers[2].id
        s.frameSelectedInOrbit()
        XCTAssertEqual(s.orbit.pan, Vec2(40 - 150, 40 - 150))
        s.selectedLayerID = nil
        s.frameSelectedInOrbit()
        XCTAssertEqual(s.orbit, .home)
    }

    func testSideAndTopPanTrackTheFingerAtTheFramedDepth() throws {
        let s = editor()
        s.selectedLayerID = s.project.layers[1].id
        let target = SIMD3<Double>(150, 150, -200)
        let rect = CGRect(x: 12, y: 26, width: 216, height: 216)
        let drag = CGPoint(x: 38, y: -21)
        for (yaw, pitch) in [(-90.0, 0.0), (0, -89), (-35, -22)] {
            s.orbit = OrbitCamera(yaw: yaw, pitch: pitch)
            s.frameSelectedInOrbit()
            XCTAssertEqual(s.orbit.targetZ, -200)
            let start = s.orbit
            let before = OrbitProjector(project: s.project, orbit: start, time: 0, fit: rect)
            let center = try XCTUnwrap(before.point(target))
            XCTAssertEqual(center.x, rect.midX, accuracy: 1e-6)
            XCTAssertEqual(center.y, rect.midY, accuracy: 1e-6)
            s.orbit.pan(from: start, translation: drag, width: s.project.width, fit: rect)
            let after = OrbitProjector(project: s.project, orbit: s.orbit, time: 0, fit: rect)
            let moved = try XCTUnwrap(after.point(target))
            XCTAssertEqual(moved.x, rect.midX + drag.x, accuracy: 1e-6)
            XCTAssertEqual(moved.y, rect.midY + drag.y, accuracy: 1e-6)
            if yaw == -90 {
                let end = try XCTUnwrap(before.point(target + SIMD3(0, 0, before.handleReach(at: target))))
                XCTAssertEqual(abs(end.x - center.x), 70, accuracy: 1e-6)
            }
        }
    }

    func testChoosingOrbitWhileLookingThroughCameraUsesTheUnzoomedViewport() {
        let s = editor()
        var p = s.project
        var camera = p.makeLayer(name: "Shot", content: .camera, size: Vec2(1, 1))
        camera.camera = CameraOptions()
        p.layers.insert(camera, at: 0)
        s.project = p
        s.cameraView = true
        let pan = CGSize(width: 18, height: -20)
        let comp = CGRect(x: -132, y: -170, width: 600, height: 600)
        for _ in 0..<12 {
            XCTAssertEqual(s.canvasMode, .comp)
            XCTAssertEqual(s.canvasMode.overlayRect(base: fit, zoom: 2, pan: pan), comp)
            s.chooseViewport(.orbit)
            XCTAssertFalse(s.cameraView)
            XCTAssertEqual(s.canvasMode, .orbit)
            XCTAssertEqual(s.canvasMode.overlayRect(base: fit, zoom: 2, pan: pan), fit)
            s.cameraView = true
            XCTAssertTrue(s.looksThroughCamera)
        }
        XCTAssertEqual(s.project.layers.first, camera)
    }

    func testOverlayCameraMatchesRenderedOrbitWithExistingCamerasAndLayers() {
        var p = editor().project
        var camera = p.makeLayer(name: "Shot", content: .camera, size: Vec2(1, 1))
        camera.camera = CameraOptions(zoom: Animated(120))
        p.layers.insert(camera, at: 0)
        for i in 0..<100 {
            let layer = p.makeLayer(name: "Plane \(i)", content: .solid, size: Vec2(30, 30))
            p.layers.append(layer)
        }
        for distance in [0.15, 1.6, 8.0] {
            let orbit = OrbitCamera(yaw: 28, pitch: -61, distance: distance, pan: Vec2(-185, 73), targetZ: 634)
            let projector = OrbitProjector(project: p, orbit: orbit, time: 1, fit: fit)
            let rendered = Renderer.activeCamera(OrbitView.scene(p, orbit: orbit, time: 1), time: 1)
            XCTAssertEqual(projector.camera.center, rendered.center)
            XCTAssertEqual(projector.camera.zoom, rendered.zoom)
            for i in 0..<4 {
                XCTAssertLessThan(simd_length(projector.camera.world[i] - rendered.world[i]), 1e-8)
            }
        }
        XCTAssertEqual(p.layers.first?.id, camera.id)
        XCTAssertEqual(p.layers.count, 104)
    }

    func testGridClipsCrossingSegmentsBeforeDrawingAndDropsInvalidPoints() {
        let s = editor()
        let projector = OrbitProjector(project: s.project, orbit: s.orbit, time: 0, fit: fit)
        let eye = OrbitView.eye(s.project, orbit: s.orbit).pos
        let behind = eye + SIMD3(-10_000.0, 0, -5)
        let front = eye + SIMD3(0.0, 0, 400)
        for (a, b) in [(behind, front), (front, behind)] {
            let path = projector.segment(a, b, in: fit.size)
            XCTAssertEqual(path.boundingRect.minX, -4, accuracy: 1e-5)
            XCTAssertEqual(path.boundingRect.maxX, fit.midX, accuracy: 1e-5)
            XCTAssertEqual(path.boundingRect.midY, fit.midY, accuracy: 1e-5)
        }
        XCTAssertTrue(projector.segment(behind, eye, in: fit.size).isEmpty)
        XCTAssertTrue(projector.segment(SIMD3(.infinity, 0, 0), front, in: fit.size).isEmpty)
        XCTAssertNil(projector.point(eye))
    }

    func testDepthListUsesParentAnimationAndStableOrderForEqualDepth() {
        var p = editor().project
        var mount = p.makeLayer(name: "Mount", content: .solid, size: Vec2(1, 1))
        mount.isNull = true
        mount.transform.positionZ.insertKeyframe(Keyframe(time: 0, value: -500))
        mount.transform.positionZ.insertKeyframe(Keyframe(time: 1, value: 100))
        p.layers[0].parentID = mount.id
        p.layers[0].is3D = true
        p.layers[1].is3D = true
        p.layers[2].transform.positionZ = Animated(-9_000)
        p.layers.append(mount)
        let first = Scene3DPanel.depthOrder(in: p, time: 0)
        XCTAssertEqual(first.map(\.index), [0, 1, 2])
        XCTAssertEqual(first.map(\.depth), [-200, -200, 0])
        let last = Scene3DPanel.depthOrder(in: p, time: 1)
        XCTAssertEqual(last.map(\.index), [1, 2, 0])
        XCTAssertEqual(last.map(\.depth), [-200, 0, 400])
    }
}
