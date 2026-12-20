import XCTest
@testable import AWIeffect

final class AssistantNativeControlsTests: XCTestCase {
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
