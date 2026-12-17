import XCTest
import CoreGraphics
import simd
@testable import AWIeffect

final class TextOutlineTests: XCTestCase {
    func testQuadraticsAndClosingHandlesSurviveWithoutFlattening() throws {
        let cg = CGMutablePath()
        cg.move(to: .zero)
        cg.addQuadCurve(to: CGPoint(x: 12, y: 0), control: CGPoint(x: 6, y: 9))
        cg.addCurve(to: .zero, control1: CGPoint(x: 9, y: -3), control2: CGPoint(x: 3, y: -5))
        cg.closeSubpath()
        let result = TextOutlines.paths(cg, centeredAt: .zero, matrix: matrix_identity_double3x3)
        let first = try XCTUnwrap(result.first)
        XCTAssertEqual(first.vertices.count, 2)
        XCTAssertEqual(first.vertices[0].outTangent, Vec2(4, -6))
        XCTAssertEqual(first.vertices[1].inTangent, Vec2(-4, -6))
        XCTAssertEqual(first.vertices[0].inTangent, Vec2(3, 5))
        XCTAssertEqual(first.vertices[1].outTangent, Vec2(-3, 3))
    }

    func testCountersKeepTheirOwnLetterAndRemainHollow() throws {
        var p = Project.new(name: "Proof", width: 640, height: 360, fps: 60)
        var layer = p.makeLayer(name: "Type", content: .text, size: Vec2(10, 10))
        layer.text = TextData(string: "OO", fontSize: 80)
        let items = try TextOutlines.snapshot(layer, at: 0)
        let draws = ShapeContentsRenderer.evaluate(items, time: 0)
        XCTAssertEqual(draws.count, 2)
        for draw in draws {
            let glyph = ShapeBoolean.cgPath(draw.paths)
            let box = glyph.boundingBoxOfPath
            XCTAssertEqual(draw.paths.count, 2)
            XCTAssertGreaterThan(box.width, 20)
            XCTAssertFalse(glyph.contains(CGPoint(x: box.midX, y: box.midY)))
            XCTAssertTrue(glyph.contains(CGPoint(x: box.minX + 2, y: box.midY)))
        }
        layer.text = TextData(string: "   ", fontSize: 80)
        XCTAssertThrowsError(try TextOutlines.snapshot(layer, at: 0))
        layer.text = TextData(string: "B", fontSize: 80)
        layer.isLocked = true
        XCTAssertThrowsError(try TextOutlines.snapshot(layer, at: 0))
    }

    @MainActor func testClipboardKeepsTheGuideOutOfTheClippingStack() throws {
        var p = Project.new(name: "Guide", width: 320, height: 180, fps: 30)
        let guide = LayerMask(path: Animated(.ellipse(size: Vec2(94, 54))))
        let matte = LayerMask(path: Animated(.rectangle(size: Vec2(210, 80))))
        var source = p.makeLayer(name: "Arc", content: .shape(.path), size: Vec2(100, 60))
        source.outlineText = TextData(string: "ARC", fontSize: 30)
        source.outlineText?.onPath = true
        source.outlineText?.pathMaskID = guide.id
        source.masks = [matte, guide]
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let payload = try LayerClipboardFiles.snapshot(layers: [source], precomps: [], source: root)
        let pasted = try XCTUnwrap(LayerClipboardFiles.imported(payload, destination: root).layers.first)
        XCTAssertNotEqual(pasted.textGuideMask?.id, guide.id)
        XCTAssertEqual(pasted.textGuideMask?.id, pasted.masks.last?.id)
        var target = p.makeLayer(name: "Other", content: .text, size: Vec2(100, 60))
        target.text = TextData(string: "OLD", fontSize: 24)
        target.masks = [matte]
        EditorState.replaceTitlePayload(pasted, on: &target)
        XCTAssertNil(target.text)
        XCTAssertEqual(target.masks.first, matte)
        XCTAssertEqual(target.masks.count, 2)
        XCTAssertEqual(target.textGuideMask?.path, guide.path)
        let photo = p.makeLayer(name: "Photo", content: .solid, size: Vec2(90, 60))
        EditorState.replaceTitlePayload(photo, on: &target)
        XCTAssertEqual(target.masks, [matte])
        XCTAssertNil(target.outlineText)
    }

    @MainActor func testOutlineEditsRestoreAndUndoAcrossSave() throws {
        var p = Project.new(name: "Proof", width: 640, height: 360, fps: 60)
        var l = p.makeLayer(name: "Title", content: .text, size: Vec2(10, 10))
        l.text = TextData(string: "G8", fontSize: 80)
        l.text?.tracking.keyframes = [Keyframe(time: 0, value: 0.0), Keyframe(time: 1, value: 8.0)]
        l.transform.rotation = Animated(11.0)
        p.layers = [l]
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = ProjectStore(root: dir)
        let state = EditorState(project: p, store: store)
        state.select(l.id)
        try state.createLetterOutlines()
        XCTAssertNil(state.selectedLayer?.text)
        XCTAssertEqual(state.selectedLayer?.content, .shape(.path))
        var expected = try XCTUnwrap(l.text)
        expected.migrateToCharIDs()
        XCTAssertEqual(expected.charIDs, [1, 2])
        XCTAssertEqual(state.selectedLayer?.outlineText, expected)
        let key = try XCTUnwrap(state.selectedShapeContentID)
        state.editShapeContent(key, "Move") { $0.component?.position = Animated(Vec2(8, 6)) }
        let encoded = try JSONEncoder().encode(state.project)
        let reopened = EditorState(project: try JSONDecoder().decode(Project.self, from: encoded), store: store)
        reopened.select(l.id)
        XCTAssertEqual(reopened.selectedLayer?.outlineText, expected)
        reopened.restoreOutlineText()
        XCTAssertEqual(reopened.selectedLayer?.text, expected)
        XCTAssertEqual(reopened.selectedLayer?.transform, l.transform)
        XCTAssertNil(reopened.selectedLayer?.shapeContents)
        reopened.undo()
        XCTAssertEqual(reopened.project.layers.first?.shapeContents, state.project.layers.first?.shapeContents)
    }
}
