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
