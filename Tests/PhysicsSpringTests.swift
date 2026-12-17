import XCTest
@testable import AWIeffect

@MainActor final class PhysicsSpringTests: XCTestCase {
    private func scene() -> Project {
        var project = Project.new(name: "Linked art", width: 800, height: 600, fps: 30, duration: 2)
        project.autoLength = false
        let inside = Project.new(name: "Piece", width: 80, height: 80, fps: 30, duration: 2)
        project.precomps = [inside]
        var owner = project.makeLayer(name: "Arm", content: .solid, size: Vec2(150, 120))
        owner.transform.anchor = Animated(Vec2(14, -7))
        var pivot = ArtworkBone(name: "Elbow", start: Vec2(10, 4), end: Vec2(45, 4))
        var rotation = Animated(0.0)
        rotation.keyframes = [Keyframe(time: 0, value: 10, interpolation: .linear),
                              Keyframe(time: 1, value: 100, interpolation: .linear)]
        pivot.rotation = rotation
        var tip = ArtworkBone(name: "Tip", start: pivot.end, end: Vec2(72, 12), parentID: pivot.id)
        tip.follow = FollowMotion()
        tip.followDriver = .parent
        owner.artworkRig = ArtworkRig(bones: [pivot, tip])
        var child = project.makeLayer(name: "Hand", content: .precomp(id: inside.id), size: Vec2(80, 80))
        child.transform.position = Animated(Vec2(52, 10))
        child.parentID = owner.id
        child.artworkRigBoneID = pivot.id
        project.layers = [child, owner]
        return project
    }

    func testRigidBakeKeepsAnimatedBoneAttachmentOnLinkedPrecomp() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let p = scene()
        let state = EditorState(project: p, store: ProjectStore(root: root))
        let initial = Renderer.resolveParenting(p, time: 0).layers[0].transform
        var settings = PhysicsSettings()
        settings.duration = 1
        settings.airDrag = 0
        settings.gravity = 0
        settings.keepMotion = false
        settings.launch = Vec2(80, 0)
        state.bakePhysics(dynamicIDs: [p.layers[0].id], settings: settings)
        let saved = try JSONDecoder().decode(Project.self, from: JSONEncoder().encode(state.project))
        XCTAssertEqual(saved.layers[1], p.layers[1])
        XCTAssertEqual(saved.precomps, p.precomps)
        XCTAssertEqual(saved.layers[0].artworkRigBoneID, p.layers[0].artworkRigBoneID)
        for time in [1.0, 0.5, 0.0, 0.8, 0.2] {
            let pose = Renderer.resolveParenting(saved, time: time).layers[0].transform
            let point = pose.position.value(at: time)
            XCTAssertEqual(point.x, initial.position.value(at: 0).x + 80 * time, accuracy: 0.01)
            XCTAssertEqual(point.y, initial.position.value(at: 0).y, accuracy: 0.01)
            XCTAssertEqual(pose.rotation.value(at: time), initial.rotation.value(at: 0), accuracy: 0.01)
        }
        state.undo()
        XCTAssertEqual(state.project.layers, p.layers)
    }

    func testBoneHandoffAndBakeOnlyChangeTipRotationAndFollow() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let p = scene()
        let rig = try XCTUnwrap(p.layers[1].artworkRig)
        let tip = rig.bones[1]
        let state = EditorState(project: p, store: ProjectStore(root: root))
        state.select(p.layers[1].id)
        state.panel = .rig
        state.artworkRigSelectedBone = tip.id
        state.panel = .physics
        XCTAssertEqual(state.physicsTarget, .bone(tip.id))
        state.artworkRigSelectedBone = nil
        state.bakeBoneSpring(tip.id)
        let saved = try JSONDecoder().decode(Project.self, from: JSONEncoder().encode(state.project))
        let baked = try XCTUnwrap(saved.layers[1].artworkRig)
        XCTAssertNil(baked.bones[1].follow)
        XCTAssertEqual(baked.bones[0], rig.bones[0])
        XCTAssertEqual(saved.layers[1].transform, p.layers[1].transform)
        XCTAssertEqual(saved.layers[0], p.layers[0])
        for t in [1.0, 0.6, 0.1, 0.9] {
            XCTAssertEqual(baked.authoredRotation(baked.bones[1], at: t), rig.authoredRotation(tip, at: t), accuracy: 0.001)
        }
        state.undo()
        XCTAssertEqual(state.project.layers, p.layers)
        state.panel = .rig
        XCTAssertEqual(state.physicsTarget, .bone(tip.id))
        state.select(p.layers[0].id)
        XCTAssertNil(state.physicsTarget)
        state.panel = .physics
        XCTAssertNil(state.physicsTarget)
    }

    func testGroupedPinsCannotBakeInvisibleIndividualSprings() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let p = scene()
        let state = EditorState(project: p, store: ProjectStore(root: root))
        state.select(p.layers[0].id)
        state.panel = .puppet
        state.ensurePuppet()
        state.mutateLayer {
            for i in 0...3 {
                let track = Animated(Vec2(0, Double(i * 8)))
                $0.effects[0].params["pinR\(i)"] = .point(track)
                $0.effects[0].params["pinD\(i)"] = .point(track)
            }
        }
        let group = PuppetPinGroup(name: "Fringe", pins: [0, 1, 2], driver: 1, root: 0, motion: FollowMotion(sway: 8))
        state.editPuppetGroups("Add group") { $0 = [group] }
        for i in [0, 2, 3] { state.setPuppetFollow(i, settings: FollowMotion(sway: 5)) }
        state.selectedPuppetPin = 2
        state.panel = .physics
        XCTAssertEqual(state.physicsTarget, .pin(2))
        XCTAssertEqual(state.controllingGroup(of: 0)?.id, group.id)
        XCTAssertEqual(state.controllingGroup(of: 2)?.id, group.id)
        XCTAssertNil(state.controllingGroup(of: 1))
        let before = state.project.layers
        state.bakePinSpring(0)
        state.bakePinSpring(2)
        XCTAssertEqual(state.project.layers, before)
        let original = try XCTUnwrap(state.puppetEffect)
        state.bakePinSpring(3)
        let baked = try XCTUnwrap(state.puppetEffect)
        XCTAssertNil(baked.params["pinSpring3"])
        XCTAssertEqual(original.puppetGroups, baked.puppetGroups)
        for time in [1.0, 0.6, 0.1, 0.5] {
            XCTAssertEqual(EffectRegistry.puppetPins(original, time)[3].w,
                           EffectRegistry.puppetPins(baked, time)[3].w, accuracy: 0.001)
        }
        state.undo()
        XCTAssertEqual(state.project.layers, before)
        state.panel = .puppet
        state.selectedPuppetPin = 0
        state.panel = .physics
        XCTAssertEqual(state.physicsTarget, .group(group.id))
        state.panel = .puppet
        state.physicsTarget = .group(group.id)
        state.panel = .physics
        XCTAssertEqual(state.physicsTarget, .group(group.id))
        state.panel = .transform
        state.panel = .physics
        XCTAssertNil(state.physicsTarget)
    }
}
