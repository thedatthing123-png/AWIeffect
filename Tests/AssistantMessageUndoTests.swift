import XCTest
@testable import AWIeffect

final class AssistantMessageUndoTests: XCTestCase {
    @MainActor
    func testRevertsAssistantChangeAndKeepsLaterUserFieldsAndLayers() throws {
        var before = Project.new(name: "Example", width: 640, height: 640, fps: 30)
        before.layers = [before.makeLayer(name: "Original", content: .solid, size: Vec2(100, 100))]
        var after = before
        after.layers[0].name = "Assistant rename"
        after.layers.insert(after.makeLayer(name: "Assistant layer", content: .solid, size: Vec2(100, 100)), at: 0)

        var current = after
        current.layers[1].transform.position = Animated(Vec2(30, 40))
        let userLayer = current.makeLayer(name: "User layer", content: .solid, size: Vec2(100, 100))
        current.layers.insert(userLayer, at: 0)

        let restored = try AssistantMessageUndo.revert(before: before, after: after, current: current)
        XCTAssertEqual(restored.layers.map(\.id), [userLayer.id, before.layers[0].id])
        XCTAssertEqual(restored.layers[1].name, "Original")
        XCTAssertEqual(restored.layers[1].transform.position, current.layers[2].transform.position)
    }

    @MainActor
    func testRejectsOverlappingUserChange() throws {
        var before = Project.new(name: "Example", width: 640, height: 640, fps: 30)
        before.layers = [before.makeLayer(name: "Original", content: .solid, size: Vec2(100, 100))]
        var after = before
        after.layers[0].name = "Assistant rename"
        var current = after
        current.layers[0].name = "User rename"
        XCTAssertThrowsError(try AssistantMessageUndo.revert(before: before, after: after, current: current))
    }
}
