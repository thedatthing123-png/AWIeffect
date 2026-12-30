import XCTest
import simd
@testable import AWIeffect

final class MaskExchangeTests: XCTestCase {
    func testSplitFeatherRoundtripTravelAndLegacySymmetry() throws {
        var p = Project.new(name: "Alpha", width: 240, height: 200, fps: 30)
        var layer = p.makeLayer(name: "Ink", content: .solid, size: Vec2(240,200))
        var mask = LayerMask(path: Animated(.rectangle(size: Vec2(60,40))))
        mask.feather = Animated(40)
        mask.expansion = Animated(-4)
        let legacy = try JSONDecoder().decode(LayerMask.self, from: JSONEncoder().encode(mask))
        XCTAssertNil(legacy.outsideFeatherStore)
        XCTAssertEqual(legacy.coverageBand(at: 0).width, 40)
        XCTAssertEqual(legacy.coverageBand(at: 0).shift, -4)
        mask.outsideFeather = Animated(120)
        let band = mask.coverageBand(at: 0)
        XCTAssertEqual(band.width, 80)
        XCTAssertEqual(band.shift, 16)
        mask.outsideFeather.insertKeyframe(Keyframe(time: 1, value: 120))
        mask.outsideFeather.insertKeyframe(Keyframe(time: 2, value: 40))
        layer.masks = [mask]
        p.layers = [layer]
        XCTAssertEqual(try JSONDecoder().decode(Project.self, from: JSONEncoder().encode(p)), p)
        XCTAssertTrue(layer.propertyLanes().contains { $0.title == mask.name && $0.times == [1,2] })
        var traversal = AnimationTraversal(operation: .shift(2))
        layer.traverseAnimations(&traversal)
        XCTAssertEqual(layer.masks[0].outsideFeather.keyframeTimes, [3,4])
    }

    func testMergedHoleStillCutsWithinAnOuterPositiveContour() throws {
        var p = Project.new(name: "Holes", width: 256, height: 256, fps: 30)
        var l = p.makeLayer(name: "Letter O", content: .shape(.path), size: Vec2(160,160))
        var inner = ShapeComponent()
        inner.kind = .ellipse
        inner.size = Animated(Vec2(66,66))
        var outer = inner
        outer.size = Animated(Vec2(150,150))
        let merge = ShapeContent(name: "Ring", merge: .subtract)
        l.shapeContents = [ShapeContent(name: "Counter", component: inner), ShapeContent(name: "Outside", component: outer), merge]
        let result = try XCTUnwrap(MaskExchange.snapshot(l, content: merge.id, time: 0, matrix: matrix_identity_double3x3))
        XCTAssertEqual(result.map(\.mode), [.add,.subtract])
        XCTAssertGreaterThan(result[0].path.staticValue.bounds.max.x, result[1].path.staticValue.bounds.max.x)
        XCTAssertNotEqual(result[0].id, result[1].id)
    }

    func testProjectedContourRejectsSingularAndPreservesHandles() throws {
        let ellipse = BezierPath.ellipse(size: Vec2(50,60))
        let identity = try XCTUnwrap(MaskExchange.project(ellipse, using: matrix_identity_double3x3))
        for (a,b) in zip(ellipse.vertices, identity.vertices) {
            XCTAssertEqual(a.point,b.point)
            XCTAssertEqual(a.inTangent.x,b.inTangent.x,accuracy: 1e-9)
            XCTAssertEqual(a.outTangent.y,b.outTangent.y,accuracy: 1e-9)
        }
        XCTAssertNil(MaskExchange.project(ellipse, using: simd_double3x3(diagonal: SIMD3(1,0,1))))
        var crossing = matrix_identity_double3x3
        crossing.columns.0.z = 0.3
        XCTAssertNil(MaskExchange.project(ellipse, using: crossing))
    }

    @MainActor func testCopiesBetweenLayerSpacesAreIndependentAndUndoable() throws {
        var p = Project.new(name: "Paths", width: 500, height: 500, fps: 30)
        var icon = p.makeLayer(name: "Icon", content: .shape(.ellipse), size: Vec2(90,70))
        icon.transform.position = Animated(Vec2(210,260))
        var plate = p.makeLayer(name: "Picture", content: .solid, size: Vec2(380,390))
        plate.transform.position = Animated(Vec2(300,190))
        p.layers = [icon,plate]
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let state = EditorState(project: p, store: ProjectStore(root: root))
        state.select(icon.id)
        state.copyShapeAsMask(icon.id, to: plate.id)
        XCTAssertEqual(state.selectedLayerID, plate.id)
        let m = try XCTUnwrap(state.selectedLayer?.masks.first)
        let b = m.path.staticValue.bounds
        XCTAssertEqual((b.min.x+b.max.x)/2,-90,accuracy: 1e-6)
        XCTAssertEqual((b.min.y+b.max.y)/2,70,accuracy: 1e-6)
        state.editMask(m.id,"Animate") { $0.path.insertKeyframe(Keyframe(time: 0.5, value: m.path.staticValue)) }
        state.duplicateMask(m.id)
        let copy = try XCTUnwrap(state.selectedLayer?.masks.last)
        XCTAssertNotEqual(copy.id,m.id)
        state.shiftMask(copy.id,by: -1)
        XCTAssertEqual(state.selectedLayer?.masks.first?.id,copy.id)
        state.promoteMask(copy.id)
        XCTAssertEqual(state.selectedLayer?.transform,plate.transform)
        XCTAssertEqual(state.selectedLayer?.path?.keyframeTimes,[0.5])
        XCTAssertEqual(state.project.layers.count,3)
        state.undo()
        XCTAssertEqual(state.project.layers.count,2)
        XCTAssertEqual(state.project.layers[1].masks.map(\.id),[copy.id,m.id])
        XCTAssertEqual(state.project.layers[0],icon)
    }

    @MainActor func testLastRowDropAndLockedLayerRejection() throws {
        var p = Project.new(name: "Order", width: 256, height: 256, fps: 30)
        let icon = p.makeLayer(name: "Icon", content: .shape(.rectangle), size: Vec2(60,60))
        var target = p.makeLayer(name: "Plate", content: .solid, size: Vec2(200,200))
        target.isLocked = true
        p.layers = [icon,target]
        let state = EditorState(project: p, store: ProjectStore(root: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)))
        state.select(icon.id)
        state.copyShapeAsMask(icon.id, to: target.id)
        XCTAssertTrue(state.project.layers[1].masks.isEmpty)
        state.duplicateShapeContent(icon.id)
        let id = try XCTUnwrap(state.selectedShapeContentID)
        XCTAssertTrue(state.dropShapeContent(icon.id, onto: id))
        XCTAssertEqual(state.selectedLayer?.editableShapeContents.map(\.id), [id,icon.id])
        XCTAssertFalse(state.dropShapeContent(icon.id, onto: icon.id))
        state.undo()
        XCTAssertEqual(state.selectedLayer?.editableShapeContents.map(\.id), [icon.id,id])
    }
}
