import XCTest
@testable import AWIeffect

final class PhysicsModelTests: XCTestCase {
    private func body(_ x: Double, _ y: Double, r: Double = 20, isStatic: Bool = false) -> PhysicsLab.Body {
        .init(id: UUID(), p: Vec2(x, y), v: .zero, angle: 0, w: 0, r: r, invMass: isStatic ? 0 : 1 / (r * r), isStatic: isStatic)
    }

    func testFallsAndRestsOnFloor() {
        let b = body(100, 50)
        var s = PhysicsSettings(); s.duration = 4
        let out = PhysicsLab.simulate([b], width: 400, height: 400, settings: s, fps: 30)[b.id]!
        XCTAssertGreaterThan(out[10].position.y, 50, "did not fall")
        XCTAssertEqual(out.last!.position.y, 380, accuracy: 2, "should rest on the floor")
    }

    func testBounceLosesEnergy() {
        let b = body(100, 50)
        var s = PhysicsSettings(); s.bounciness = 0.6; s.duration = 3
        let ys = PhysicsLab.simulate([b], width: 400, height: 400, settings: s, fps: 60)[b.id]!.map(\.position.y)
        // Find apexes after the first floor hit: each lower than the previous (heights shrink).
        var apexes: [Double] = []
        for i in 1..<(ys.count - 1) where ys[i] < ys[i - 1] && ys[i] <= ys[i + 1] { apexes.append(ys[i]) }
        XCTAssertGreaterThanOrEqual(apexes.count, 2)
        if apexes.count >= 2 { XCTAssertGreaterThan(apexes[1], apexes[0]) }
    }

    func testBodiesCollideAndDontOverlap() {
        let a = body(100, 300), b = body(100, 100)
        var s = PhysicsSettings(); s.duration = 3
        let out = PhysicsLab.simulate([a, b], width: 400, height: 400, settings: s, fps: 30)
        let pa = out[a.id]!.last!.position, pb = out[b.id]!.last!.position
        let d = ((pa.x - pb.x) * (pa.x - pb.x) + (pa.y - pb.y) * (pa.y - pb.y)).squareRoot()
        XCTAssertGreaterThan(d, 36, "bodies overlap")
    }

    func testStaticObstacleStaysPut() {
        let ground = body(100, 300, r: 40, isStatic: true), ball = body(100, 50)
        let out = PhysicsLab.simulate([ground, ball], width: 400, height: 400, settings: PhysicsSettings(), fps: 30)
        XCTAssertEqual(out[ground.id]!.last!.position, Vec2(100, 300))
        XCTAssertLessThan(out[ball.id]!.map(\.position.y).max()!, 300, "ball passed through the obstacle")
    }

    @MainActor
    func testBakeWritesKeyframes() {
        var p = Project.new(name: "p", width: 400, height: 400, fps: 30, duration: 4)
        var l = p.makeLayer(name: "ball", content: .shape(.ellipse), size: Vec2(40, 40))
        l.transform.position = Animated(Vec2(200, 40))
        p.layers = [l]
        let s = EditorState(project: p, store: ProjectStore(root: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)))
        s.bakePhysics(dynamicIDs: [l.id], settings: PhysicsSettings())
        let pos = s.project.layers[0].transform.position
        XCTAssertGreaterThan(pos.keyframes.count, 30)
        XCTAssertGreaterThan(pos.value(at: 1).y, 40)
        s.undo()
        XCTAssertFalse(s.project.layers[0].transform.position.isAnimated)
    }

    @MainActor
    func testLinkedPrecompAndParentBakeOnceInEitherOrder() throws {
        var p = Project.new(name: "linked", width: 1000, height: 1000, fps: 60, duration: 3)
        let comp = Project.new(name: "Art", width: 40, height: 40, fps: 60, duration: 3)
        p.precomps = [comp]
        var parent = p.makeLayer(name: "driver", content: .solid, size: Vec2(30, 30))
        parent.transform.position = Animated(Vec2(300, 200))
        var joint = p.makeLayer(name: "joint", content: .solid, size: Vec2(4, 4))
        joint.parentID = parent.id
        joint.isNull = true
        joint.transform.position = Animated(Vec2(50, 0))
        var art = p.makeLayer(name: "art", content: .precomp(id: comp.id), size: Vec2(40, 40))
        art.parentID = joint.id
        art.transform.position = Animated(Vec2(100, 0))
        art.transform.position.insertKeyframe(Keyframe(time: 0, value: Vec2(100, 0), interpolation: .linear))
        art.transform.position.insertKeyframe(Keyframe(time: 2, value: Vec2(100, 0), interpolation: .linear))
        for order in [[art, joint, parent], [parent, joint, art]] {
            p.layers = order
            let state = EditorState(project: p, store: ProjectStore(root: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)))
            var settings = PhysicsSettings()
            settings.duration = 1
            settings.gravity = 0
            settings.airDrag = 0
            settings.launch = Vec2(120, 0)
            settings.keepMotion = false
            state.bakePhysics(dynamicIDs: [parent.id, art.id], settings: settings)
            let saved = try JSONDecoder().decode(Project.self, from: JSONEncoder().encode(state.project))
            let track = try XCTUnwrap(saved.layers.first(where: { $0.id == art.id })).transform.position
            XCTAssertEqual(track.keyframes.last?.time, 2)
            for t in [1.0, 0.5, 0, 0.75] {
                let world = Renderer.resolveParenting(saved, time: t)
                let point = try XCTUnwrap(world.layers.first(where: { $0.id == art.id })).transform.position.value(at: t)
                XCTAssertEqual(point.x, 450 + 120 * t, accuracy: 0.1)
                XCTAssertEqual(track.value(at: t).x, 100, accuracy: 0.1)
            }
            state.undo()
            XCTAssertEqual(state.project.layers, order)
        }
    }

    @MainActor
    func testBakeOnlyWritesUnlockedBodiesAndKeepsRigWalls() async throws {
        var p = Project.new(name: "walls", width: 400, height: 400, fps: 30, duration: 2)
        var wall = p.makeLayer(name: "wall", content: .solid, size: Vec2(200, 20))
        wall.isCollider = true
        wall.isLocked = true
        let camera = p.makeLayer(name: "camera", content: .camera, size: Vec2(10, 10))
        var ball = p.makeLayer(name: "ball", content: .shape(.ellipse), size: Vec2(30, 30))
        ball.transform.position = Animated(Vec2(200, 50))
        p.layers = [wall, camera, ball]
        let choices = PhysicsSelection(p, moving: [wall.id, camera.id, ball.id, UUID()], solid: [ball.id])
        XCTAssertEqual(choices.moving, [ball.id])
        XCTAssertEqual(choices.solid, [wall.id])
        let state = EditorState(project: p, store: ProjectStore(root: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)))
        await state.bakePhysicsInBackground(choices, settings: PhysicsSettings())
        XCTAssertEqual(state.project.layers[0], wall)
        XCTAssertEqual(state.project.layers[1], camera)
        XCTAssertTrue(state.project.layers[2].transform.position.isAnimated)
    }

    @MainActor
    func testHangBakesInOneUndoAndRejectsLockedArt() {
        var p = Project.new(name: "Cloth", width: 400, height: 400, fps: 30, duration: 2)
        var art = p.makeLayer(name: "flag", content: .solid, size: Vec2(100, 100))
        for locked in [false, true] {
            art.isLocked = locked
            p.layers = [art]
            let state = EditorState(project: p, store: ProjectStore(root: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)))
            state.selectedLayerID = art.id
            state.bakeHang(swing: 100, wind: 10, stiffness: 0.5, duration: 0.5)
            XCTAssertEqual(state.project.layers[0].effects.count, locked ? 0 : 1)
            if !locked { state.undo() }
            XCTAssertEqual(state.project.layers, [art])
        }
    }

    func testThreeDTextRenders() throws {
        guard let r = Renderer.shared, ModelRenderer.shared != nil else { throw XCTSkip("SKIP-GPU: no Metal device") }
        var p = Project.new(name: "m", width: 200, height: 200, fps: 30, duration: 1, background: .black)
        var l = p.makeLayer(name: "t", content: .model, size: Vec2(180, 180))
        l.model3D = Model3DOptions()
        l.model3D?.color = Animated(RGBA(1, 1, 1))
        p.layers = [l]
        let px = try XCTUnwrap(r.renderPixels(project: p, time: 0, mediaURL: { URL(fileURLWithPath: $0) })).rgba
        let lit = stride(from: 0, to: px.count, by: 4).filter { px[$0] > 40 || px[$0 + 1] > 40 || px[$0 + 2] > 40 }.count
        guard lit > 0 else { throw XCTSkip("SceneKit offscreen rendering unavailable in this simulator") }
        XCTAssertGreaterThan(lit, 500, "3D text barely visible")
    }

    // MARK: Box physics

    private func box(_ x: Double, _ y: Double, w: Double = 40, h: Double = 40, angle: Double = 0, isStatic: Bool = false) -> PhysicsLab.Body {
        .init(id: UUID(), p: Vec2(x, y), v: .zero, angle: angle, w: 0, r: min(w, h) / 2, invMass: isStatic ? 0 : 1, isStatic: isStatic,
              shape: [Vec2(-w / 2, -h / 2), Vec2(w / 2, -h / 2), Vec2(w / 2, h / 2), Vec2(-w / 2, h / 2)])
    }

    func testBoxLandsFlatOnItsSide() {
        let b = box(200, 60, w: 80, h: 30)
        var s = PhysicsSettings(); s.duration = 4
        let last = PhysicsLab.simulate([b], width: 400, height: 400, settings: s, fps: 30)[b.id]!.last!
        XCTAssertEqual(last.position.y, 385, accuracy: 3, "box should rest with its bottom on the floor")
    }

    func testTiltedBoxTopplesFlat() {
        let b = box(200, 100, w: 60, h: 60, angle: 30)
        var s = PhysicsSettings(); s.duration = 5; s.bounciness = 0.1
        let last = PhysicsLab.simulate([b], width: 400, height: 400, settings: s, fps: 30)[b.id]!.last!
        let r = last.rotation.truncatingRemainder(dividingBy: 90)
        XCTAssertLessThan(min(abs(r), 90 - abs(r)), 4, "box should settle on a face, got \(last.rotation)°")
        XCTAssertEqual(last.position.y, 370, accuracy: 4)
    }

    func testBoxesStack() {
        let a = box(200, 300), b = box(205, 200)
        var s = PhysicsSettings(); s.duration = 4; s.bounciness = 0.1
        let out = PhysicsLab.simulate([a, b], width: 400, height: 400, settings: s, fps: 30)
        let pa = out[a.id]!.last!.position, pb = out[b.id]!.last!.position
        XCTAssertGreaterThan(pa.y - pb.y, 34, "top box sank into the bottom one")
    }
}
