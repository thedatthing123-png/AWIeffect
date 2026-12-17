import XCTest

/// Strict navigation and assertions for the reported interactions; missing controls fail the test.
final class EssentialUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchArguments = ["-uiTesting"]
        app.launch()
    }

    private func tap(_ name: String) {
        let button = app.buttons[name].firstMatch
        XCTAssertTrue(button.waitForExistence(timeout: 10), "Missing button: \(name)")
        button.tap()
    }

    private func createProject() {
        tap("Create New Project")
        tap("Create from scratch")
        XCTAssertTrue(app.buttons["Add"].firstMatch.waitForExistence(timeout: 10))
    }

    func testFindNativeWarpByItsInsetControlAndOpenItOnTheCurrentLayer() throws {
        createProject()
        tap("Add")
        tap("Star")
        tap("Effects")
        tap("Add Effect")
        tap("New 100")
        let search = app.searchFields.firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 10))
        search.tap()
        search.typeText("nine slice left inset")
        let tile = app.buttons.containing(.staticText, identifier: "Nine-Slice Resize").firstMatch
        XCTAssertTrue(tile.waitForExistence(timeout: 10))
        XCTAssertTrue(tile.isHittable)
        let output = URL(fileURLWithPath: "/tmp/awi-ui")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        try XCUIScreen.main.screenshot().pngRepresentation.write(to: output.appendingPathComponent("effect-discovery.png"))
        tile.tap()
        let width = app.descendants(matching: .any)["effect-param-awi.nineSlice-width"].firstMatch
        XCTAssertTrue(width.waitForExistence(timeout: 10))
    }

    func testExpandedEffectDragChangesValueWithoutDeletingAndCollapsedSwipeDeletes() {
        createProject()
        tap("Add")
        tap("Star")
        tap("Effects")
        tap("Add Effect")
        let search = app.searchFields.firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 10))
        search.tap(); search.typeText("Gaussian Blur")
        let effect = app.buttons.containing(.staticText, identifier: "Gaussian Blur").firstMatch
        XCTAssertTrue(effect.waitForExistence(timeout: 10))
        effect.tap()
        let slider = app.descendants(matching: .any)["effect-param-ae.gaussianBlur-blurriness"].firstMatch
        XCTAssertTrue(slider.waitForExistence(timeout: 10), "New effect must open its settings")
        let before = slider.value as? String
        let from = slider.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5))
        let to = from.withOffset(CGVector(dx: -260, dy: 0))
        from.press(forDuration: 0.1, thenDragTo: to)
        XCTAssertTrue(slider.exists, "Parameter drag deleted the effect")
        XCTAssertNotEqual(slider.value as? String, before, "Parameter did not change")
        let expand = app.buttons["effect-expand-ae.gaussianBlur"]
        XCTAssertTrue(expand.exists)
        expand.tap()
        XCTAssertTrue(slider.waitForNonExistence(timeout: 3), "Collapsing must hide the settings")
        let header = expand.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.5)).withOffset(CGVector(dx: 200, dy: 0))
        header.press(forDuration: 0.1, thenDragTo: header.withOffset(CGVector(dx: -270, dy: 0)))
        XCTAssertTrue(expand.waitForNonExistence(timeout: 5), "Collapsed effect swipe should still delete")
    }

    func testTextAnimatePanelOpensWithoutCrashing() {
        createProject()
        tap("Text")
        tap("Done Typing")
        tap("Text Studio Tab Animate")
        XCTAssertTrue(app.buttons["Add Animator"].firstMatch.waitForExistence(timeout: 15), "Animate tab did not open")
        tap("Text Studio Tab Presets")
        XCTAssertEqual(app.state, .runningForeground)
    }
    func testGroupOpensItsOwnEditorAndReturnsToParent() {
        createProject(); tap("Add"); tap("Star")
        tap("Layer Options"); tap("Group Layers")
        tap("Layer Options"); tap("Open Group")
        XCTAssertTrue(app.buttons["Close Group"].firstMatch.waitForExistence(timeout: 10))
        tap("Add"); tap("Star"); tap("Deselect Layer")
        tap("Close Group")
        XCTAssertTrue(app.buttons["Layer Options"].firstMatch.waitForExistence(timeout: 10))
        XCTAssertEqual(app.state, .runningForeground)
    }

}
