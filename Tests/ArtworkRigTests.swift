import XCTest
@testable import AWIeffect

final class ArtworkRigTests: XCTestCase {
    @MainActor func testNewShapeUsesArtworkStudioAndBindsWithoutTimelineBones() throws {
        var project = Project.new(name: "Shape Rig", width: 160, height: 160, fps: 30, duration: 2, background: RGBA(0, 0, 0, 0))
        let rectangle = project.makeLayer(name: "Rectangle", content: .shape(.rectangle), size: Vec2(41, 105))
        project.layers = [rectangle]
        let store = ProjectStore(root: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        let state = EditorState(project: project, store: store)
        state.select(rectangle.id)
        XCTAssertTrue(state.usesArtworkRigStudio)
        XCTAssertFalse(state.usesLegacyRigStudio)
        state.addArtworkBone(rectangle.id, from: Vec2(0, 0), to: Vec2(0, -42))
        state.bindArtworkRig(try XCTUnwrap(state.selectedLayer), radius: nil)
        XCTAssertEqual(state.project.layers.map(\.id), [rectangle.id])
        let rig = try XCTUnwrap(state.selectedLayer?.artworkRig)
        XCTAssertEqual(rig.mesh?.boneIDs, [rectangle.id] + rig.bones.map(\.id))

        if let renderer = Renderer.shared {
            let artwork = state.project
            let media: (String) -> URL = { URL(fileURLWithPath: $0) }
            let rest = try XCTUnwrap(renderer.renderPixels(project: artwork, time: 0, preserveAlpha: true, mediaURL: media)).rgba
            state.mutateLayer { $0.artworkRig?.bones[0].rotation = Animated(40) }
            let pose = try XCTUnwrap(renderer.renderPixels(project: state.project, time: 0, preserveAlpha: true, mediaURL: media)).rgba
            XCTAssertNotEqual(rest, pose)
        }
    }

    func testRigGazeAndBlinkStayIndependentAndEditable() throws {
        let left = ArtworkBone(name: "Left Eye", start: .zero, end: Vec2(20, 0),
                               controllerBinding: ArtworkRigBinding(moveX: 12, expressionScaleY: -80))
        let right = ArtworkBone(name: "Right Eye", start: Vec2(40, 0), end: Vec2(60, 0),
                                controllerBinding: ArtworkRigBinding(moveX: 8, expressionMoveY: 6))
        var blink = Animated(0.0)
        blink.insertKeyframe(Keyframe(time: 0, value: 0, interpolation: .linear))
        blink.insertKeyframe(Keyframe(time: 1, value: 100, interpolation: .linear))
        let control = ArtworkRigController(position: Animated(Vec2(50, 0)), expression: blink)
        let rig = ArtworkRig(bones: [left, right], controller: control)
        let closed = rig.pose(at: 1)
        assertPoint(try XCTUnwrap(closed[left.id]).apply(Vec2(0, 10)), Vec2(6, 2))
        assertPoint(try XCTUnwrap(closed[right.id]).apply(right.start), Vec2(44, 6))
        let open = rig.pose(at: 0)
        assertPoint(try XCTUnwrap(open[left.id]).apply(Vec2(0, 10)), Vec2(6, 10))
        assertPoint(try XCTUnwrap(open[right.id]).apply(right.start), Vec2(44, 0))
        let restored = try JSONDecoder().decode(ArtworkRig.self, from: JSONEncoder().encode(rig))
        XCTAssertEqual(restored.controller?.expression?.keyframeTimes, [0, 1])
    }

    func testFKCarriesChildAndReparentPreservesCurrentPose() throws {
        let shoulder = ArtworkBone(name: "Shoulder", start: .zero, end: Vec2(40, 0), rotation: Animated(90))
        let elbow = ArtworkBone(name: "Elbow", start: shoulder.end, end: Vec2(80, 0), parentID: shoulder.id)
        var rig = ArtworkRig(bones: [shoulder, elbow])
        let posed = try XCTUnwrap(rig.pose(at: 0)[elbow.id]).apply(elbow.end)
        assertPoint(posed, Vec2(0, 80))
        rig.reparent(elbow.id, to: nil)
        assertPoint(try XCTUnwrap(rig.pose(at: 0)[elbow.id]).apply(elbow.end), posed)
    }

    func testIKBendsConnectedArtworkAndCanBlendBackToFK() throws {
        let shoulder = ArtworkBone(name: "Shoulder", start: .zero, end: Vec2(40, 0))
        let elbow = ArtworkBone(name: "Elbow", start: shoulder.end, end: Vec2(80, 0), parentID: shoulder.id)
        var rig = ArtworkRig(bones: [shoulder, elbow])
        XCTAssertTrue(rig.enableIK(on: elbow.id, time: 0))
        assertPoint(try XCTUnwrap(rig.pose(at: 0)[elbow.id]).apply(elbow.end), elbow.end)
        let target = Vec2(36, 16)
        rig.editIK(on: elbow.id) { $0.target = Animated(target) }
        let frames = rig.pose(at: 0)
        assertPoint(try XCTUnwrap(frames[elbow.id]).apply(elbow.end), target)
        assertPoint(try XCTUnwrap(frames[shoulder.id]).apply(shoulder.end),
                    try XCTUnwrap(frames[elbow.id]).apply(elbow.start))
        rig.editIK(on: elbow.id) { $0.mix = Animated(0) }
        assertPoint(try XCTUnwrap(rig.pose(at: 0)[elbow.id]).apply(elbow.end), elbow.end)
    }

    func testLongIKChainKeepsAllSegmentsConnected() throws {
        let first = ArtworkBone(name: "Root", start: .zero, end: Vec2(30, 0))
        let second = ArtworkBone(name: "Middle", start: first.end, end: Vec2(60, 0), parentID: first.id)
        let third = ArtworkBone(name: "Tip", start: second.end, end: Vec2(90, 0), parentID: second.id)
        var rig = ArtworkRig(bones: [first, second, third])
        XCTAssertTrue(rig.enableIK(on: third.id, root: first.id, time: 0))
        let target = Vec2(53, 22)
        rig.editIK(on: third.id) { $0.target = Animated(target) }
        let frames = rig.pose(at: 0)
        let end = try XCTUnwrap(frames[third.id]).apply(third.end)
        XCTAssertLessThan(hypot(end.x - target.x, end.y - target.y), 0.1)
        for (parent, child) in [(first, second), (second, third)] {
            let joint = try XCTUnwrap(frames[parent.id]).apply(parent.end)
            let start = try XCTUnwrap(frames[child.id]).apply(child.start)
            assertPoint(joint, start)
        }
    }

    func testLocalBindKeepsFarArtworkStationaryAndWeightsSurviveSave() throws {
        let bone = ArtworkBone(name: "Wrist", start: .zero, end: Vec2(20, 0), rotation: Animated(45))
        var rig = ArtworkRig(bones: [bone])
        rig.bind(halfSize: Vec2(60, 60), artworkID: UUID(), detail: 20, radius: 24, amount: 1)
        var mesh = try XCTUnwrap(rig.mesh)
        XCTAssertEqual(mesh.vertices.first?.weights, [BoneMeshWeight(bone: 0, amount: 1)])
        XCTAssertTrue(mesh.paint([BoneWeightDab(center: Vec2(12, 12), amount: 1)], selected: 1, radius: 18, mode: .paint))
        rig.mesh = mesh
        let restored = try JSONDecoder().decode(ArtworkRig.self, from: JSONEncoder().encode(rig))
        XCTAssertEqual(restored.mesh?.vertices, mesh.vertices)
        XCTAssertEqual(restored.palette(for: mesh, at: 0)[0], .identity)
        assertPoint(restored.palette(for: mesh, at: 0)[1].apply(bone.end),
                    Vec2(sqrt(200.0), sqrt(200.0)))
    }

    func testAlphaMeshOmitsTransparentCellsAndKeepsPaintGrid() throws {
        let bone = ArtworkBone(name: "Bone", start: Vec2(-12, -12), end: .zero)
        var rig = ArtworkRig(bones: [bone])
        rig.bind(halfSize: Vec2(32, 32), artworkID: UUID(), detail: 8, radius: nil, amount: 1)
        let full = try XCTUnwrap(rig.mesh)
        var alpha = Array(repeating: UInt8(0), count: 64 * 64)
        alpha[16 * 64 + 16] = 255
        rig.trimTransparentCells(alpha: alpha, width: 64, height: 64)
        let trimmed = try XCTUnwrap(rig.mesh)
        XCTAssertTrue(trimmed.isValid)
        XCTAssertLessThan(trimmed.indices.count, full.indices.count)
        XCTAssertEqual(trimmed.vertices, full.vertices)
    }

    func testArtworkBoneRotationUsesNormalTimelineGraphLane() throws {
        var project = Project.new(name: "Rig", width: 100, height: 100, fps: 30, duration: 2)
        var artwork = project.makeLayer(name: "Artwork", content: .solid, size: Vec2(100, 100))
        var rotation = Animated(0.0)
        rotation.insertKeyframe(Keyframe(time: 0, value: 0))
        rotation.insertKeyframe(Keyframe(time: 1, value: 45))
        let bone = ArtworkBone(name: "Wrist", start: .zero, end: Vec2(20, 0), rotation: rotation)
        artwork.artworkRig = ArtworkRig(bones: [bone])
        let lane = try XCTUnwrap(artwork.propertyLanes().first { $0.id == "artworkRig.\(bone.id).rotation" })
        XCTAssertEqual(lane.times, [0, 1])
        guard case .scalar(let get, let set) = lane.values else { return XCTFail("Expected a rotation graph") }
        rotation.keyframes[1].value = 90
        set(&artwork, rotation)
        XCTAssertEqual(get(artwork)?.value(at: 1), 90)
    }

    private func assertPoint(_ point: Vec2, _ expected: Vec2, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(point.x, expected.x, accuracy: 1e-6, file: file, line: line)
        XCTAssertEqual(point.y, expected.y, accuracy: 1e-6, file: file, line: line)
    }

    func testBranchDragIsSeekStableAndBakesInOnePoseSpace() throws {
        var root = ArtworkBone(name: "Root", start: .zero, end: Vec2(0, 24))
        var keys = Animated(0.0)
        keys.insertKeyframe(Keyframe(time: 0, value: 0))
        keys.insertKeyframe(Keyframe(time: 0.25, value: 45))
        keys.insertKeyframe(Keyframe(time: 1, value: -10))
        root.rotation = keys
        let mid = ArtworkBone(name: "Mid", start: root.end, end: Vec2(0, 48), parentID: root.id)
        let tip = ArtworkBone(name: "Tip", start: mid.end, end: Vec2(0, 65), parentID: mid.id)
        let other = ArtworkBone(name: "Other", start: .zero, end: Vec2(5, 1))
        var rig = ArtworkRig(bones: [root, mid, tip, other])
        rig.setChainDrag(from: root.id, strength: 0.85, tipFrequency: 1.5)
        XCTAssertEqual(rig.bones[0], root)
        XCTAssertEqual(rig.bones[3], other)
        let midSpring = try XCTUnwrap(rig.bones[1].follow)
        let tipSpring = try XCTUnwrap(rig.bones[2].follow)
        XCTAssertGreaterThan(midSpring.frequency, tipSpring.frequency)
        XCTAssertEqual(midSpring.mix + tipSpring.mix, 0.85, accuracy: 1e-8)
        XCTAssertLessThan(rig.authoredRotation(rig.bones[2], at: 0.2), 0)
        let baked = try XCTUnwrap(rig.bakingBranch(root.id, from: 0, to: 1, fps: 60))
        XCTAssertNil(baked.bones[1].follow)
        XCTAssertEqual(baked.bones[2].rotation?.keyframes.count, 61)
        for frame in (0...60).reversed() {
            let time = Double(frame) / 60
            let reference = try XCTUnwrap(rig.pose(at: time)[tip.id])
            let actual = try XCTUnwrap(baked.pose(at: time)[tip.id])
            assertPoint(actual.apply(tip.end), reference.apply(tip.end))
        }
        rig.bones[0].parentID = tip.id
        XCTAssertTrue(rig.chainDepths(from: root.id).isEmpty)
    }

    @MainActor func testRebindAndReleasePropPreserveStaticPoseAndMotionHandles() throws {
        var p = Project.new(name: "Attachment", width: 400, height: 400, fps: 30)
        var owner = p.makeLayer(name: "Body", content: .solid, size: Vec2(180, 180))
        let left = ArtworkBone(name: "Left", start: Vec2(-20, 0), end: Vec2(-40, 20), rotation: Animated(27))
        let right = ArtworkBone(name: "Right", start: Vec2(20, 0), end: Vec2(40, 30), rotation: Animated(-41))
        owner.artworkRig = ArtworkRig(bones: [left, right])
        var prop = p.makeLayer(name: "Prop", content: .solid, size: Vec2(20, 25))
        prop.transform.position.insertKeyframe(Keyframe(time: 0, value: Vec2(188, 175), spatialOut: Vec2(4, -20)))
        prop.transform.position.insertKeyframe(Keyframe(time: 1, value: Vec2(250, 180), spatialIn: Vec2(-30, -18)))
        p.layers = [owner, prop]
        let state = EditorState(project: p, store: ProjectStore(root: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)))
        state.select(owner.id)
        state.attachArtworkLayer(prop.id, owner: owner.id, bone: left.id)
        XCTAssertEqual(state.project.layers[1].artworkRigBoneID, left.id)
        let linked = state.project
        state.switchArtworkAttachment(prop.id, owner: owner.id, to: right.id)
        XCTAssertEqual(state.project.layers[1].artworkRigBoneID, right.id)
        let switched = state.project
        state.switchArtworkAttachment(prop.id, owner: owner.id, to: nil)
        XCTAssertNil(state.project.layers[1].artworkRigBoneID)
        XCTAssertEqual(state.project.layers[1].parentID, owner.id)
        for sample in [linked, switched, state.project] {
            for time in [0.0, 0.35, 0.65, 1] {
                let posed = Renderer.resolveParenting(sample, time: time).layers[1]
                assertPoint(posed.transform.position.value(at: time), prop.transform.position.value(at: time))
                XCTAssertEqual(posed.transform.rotation.value(at: time), 0, accuracy: 0.001)
            }
        }
        state.undo()
        XCTAssertEqual(state.project.layers, switched.layers)
    }

    func testArtworkRigRoundTripsWithoutAddingTimelineLayers() throws {
        var project = Project.new(name: "Rig", width: 200, height: 200, fps: 30, duration: 2)
        var artwork = project.makeLayer(name: "Artwork", content: .image(fileName: "arm.png", pixelWidth: 200, pixelHeight: 200), size: Vec2(200, 200))
        let upper = ArtworkBone(name: "Upper arm", start: Vec2(0, 0), end: Vec2(0, 40))
        let lower = ArtworkBone(name: "Forearm", start: Vec2(0, 40), end: Vec2(20, 70))
        var rig = ArtworkRig(bones: [upper, lower])
        rig.reparent(lower.id, to: upper.id)
        XCTAssertFalse(rig.canParent(upper.id, to: lower.id))
        artwork.artworkRig = rig
        project.layers = [artwork]
        let restored = try JSONDecoder().decode(Project.self, from: JSONEncoder().encode(project))
        XCTAssertEqual(restored.layers.count, 1)
        XCTAssertEqual(restored.layers.first?.artworkRig, rig)
    }
}
