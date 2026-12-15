import XCTest

final class InlineToolsUITests: XCTestCase {
    func testRestoredTransportAndInlineRemoveBG() {
        continueAfterFailure = false
        let app = XCUIApplication(); app.launchArguments = ["-uiTesting", "-uiTesting-cutoutInline"]; app.launch()
        XCTAssertTrue(app.buttons["Auto Remove Background"].firstMatch.waitForExistence(timeout: 15))
        XCTAssertTrue(app.buttons["Auto Box"].firstMatch.exists)
        app.buttons["Auto Remove Background"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Restore Original"].firstMatch.waitForExistence(timeout: 5))
        app.buttons["Restore Original"].firstMatch.tap()
        XCTAssertFalse(app.buttons["Restore Original"].firstMatch.exists)
        for name in ["Undo", "Redo", "View options", "Go to Start", "Previous Frame", "Play", "Next Frame", "Go to End", "Key All", "Loop", "Select Multiple", "Layer Clipboard", "History"] {
            XCTAssertTrue(app.buttons[name].firstMatch.exists, "Missing one-tap transport control: \(name)")
        }
        XCTAssertFalse(app.buttons["Open Cutout Studio"].exists)
        save("inline-transport-header-remove-bg")
        let scroll = app.scrollViews["remove-bg-scroll"]
        let invert = scroll.switches["Invert"].firstMatch
        XCTAssertTrue(invert.waitForExistence(timeout: 5))
        let before = invert.frame.minY
        let needsScroll = !invert.isHittable
        for page in 0..<4 {
            // The middle contains Hold Original and scrubbers; use the panel gutter to scroll.
            let start = scroll.coordinate(withNormalizedOffset: CGVector(dx: 0.025, dy: 0.78))
            start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: -140)))
            if needsScroll && page == 1 { XCTAssertLessThan(invert.frame.minY, before - 20) }
            save("inline-remove-bg-\(page)")
        }
        XCTAssertTrue(invert.isHittable, "Lower edge controls must be reachable without expanding the inspector")
    }
    private func save(_ name: String) {
        let shot = XCUIScreen.main.screenshot()
        let a = XCTAttachment(screenshot: shot); a.name = name; a.lifetime = .keepAlways; add(a)
        try? FileManager.default.createDirectory(atPath: "/tmp/awi-ui", withIntermediateDirectories: true)
        try? shot.pngRepresentation.write(to: URL(fileURLWithPath: "/tmp/awi-ui/\(name).png"))
    }
}
