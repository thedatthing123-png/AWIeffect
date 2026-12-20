import XCTest
@testable import AWIeffect

final class AssistantNativeControlsTests: XCTestCase {
    func testBatchResolvesTypedResultsAndReportsNativeFailures() throws {
        let steps = try AssistantEditBatch.steps(["steps": [["id": "base", "tool": "add_layer"]]])
        XCTAssertEqual(steps.first?.id, "base")
        let reply = try AssistantEditBatch.payload("HTTP 200: {\"layer\":\"base-id\",\"position\":[32,48]}")
        let resolved = try XCTUnwrap(AssistantEditBatch.resolve(
            ["id": "$base.layer", "x": "$base.position.0", "label": "$$base"], values: ["base": reply]
        ) as? [String: Any])
        XCTAssertEqual(resolved["id"] as? String, "base-id")
        XCTAssertEqual(resolved["x"] as? Int, 32)
        XCTAssertEqual(resolved["label"] as? String, "$base")
        XCTAssertThrowsError(try AssistantEditBatch.resolve("$base.missing", values: ["base": reply]))
        XCTAssertThrowsError(try AssistantEditBatch.payload("HTTP 409: {\"error\":\"stale\"}"))
    }

    @MainActor
    func testBatchUndoPreservesEditsMadeOutsideTheBatch() {
        let project = Project.new(name: "Before", width: 64, height: 64, fps: 30)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let editor = EditorState(project: project, store: ProjectStore(root: root))
        AssistantEditOrigin.$batchID.withValue(UUID()) {
            editor.mutate("Step 1") { $0.name = "First pass" }
            editor.mutate("Step 2") { $0.name = "Second pass" }
        }
        XCTAssertEqual(editor.undoStack.count, 1)
        editor.mutate("Owner") { $0.name = "Owner's edit" }
        editor.undo()
        XCTAssertEqual(editor.project.name, "Second pass")
        editor.undo()
        XCTAssertEqual(editor.project.name, "Before")
    }

    @MainActor
    func testNativeGradientMigratesEllipseAndKeepsItsTransform() throws {
        var project = Project.new(name: "Gradient", width: 640, height: 640, fps: 30)
        var circle = project.makeLayer(name: "Circle", content: .shape(.ellipse), size: Vec2(400, 400))
        circle.transform.position = Animated(Vec2(190, 220))
        project.layers = [circle]
        let store = ProjectStore(root: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        let editor = EditorState(project: project, store: store)
        let args: [String: Any] = ["layer": circle.id.uuidString, "first": "#8B5CF6", "last": "#22D3EE"]
        let request = HTTPRequest(method: "POST", path: "/layers/shape-gradient", query: [:], headers: [:], body: Data())
        let response = try XCTUnwrap(AILink.shared.handleAdvancedEditor(request, args, editor))
        XCTAssertEqual(response.status, 200)
        let layer = try XCTUnwrap(editor.project.layers.first)
        let path = try XCTUnwrap(layer.shapeContents?.first?.component)
        let gradient = try XCTUnwrap(path.fillGradient)
        XCTAssertEqual(layer.transform, circle.transform)
        XCTAssertEqual(path.kind, .ellipse)
        XCTAssertEqual(gradient.first.value(at: 0), RGBA(hex: 0x8B5CF6))
        XCTAssertEqual(gradient.last.value(at: 0), RGBA(hex: 0x22D3EE))
        XCTAssertLessThan(gradient.start.value(at: 0).x, gradient.end.value(at: 0).x)
        editor.undo()
        XCTAssertEqual(editor.project.layers.first, circle)
    }
}
