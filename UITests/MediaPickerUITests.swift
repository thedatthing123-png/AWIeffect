import XCTest

final class MediaPickerUITests: XCTestCase {
    func testPinBrowserIsReachableAndCancelPreservesInsertion() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-uiTesting"]
        app.launch()
        for label in ["Create New Project", "Create from scratch", "Add", "At playhead"] {
            let control = app.buttons[label].firstMatch
            XCTAssertTrue(control.waitForExistence(timeout: 20), label)
            control.tap()
        }
        let scroll = app.scrollViews["add-panel-scroll"].firstMatch
        let pins = app.buttons["add-panel-pinterest"].firstMatch
        XCTAssertTrue(scroll.waitForExistence(timeout: 8))
        for _ in 0..<5 where !pins.isHittable { scroll.swipeUp() }
        XCTAssertTrue(pins.isHittable)
        pins.tap()
        let search = app.textFields["pin-search"].firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 12))
        let close = app.buttons["close-pin-browser"].firstMatch
        XCTAssertTrue(close.isHittable)
        XCTAssertGreaterThanOrEqual(close.frame.height, 44)
        XCTAssertTrue(app.buttons["Open in Safari"].firstMatch.exists)
        let signIn = app.buttons["pin-login-here"].firstMatch
        XCTAssertEqual(signIn.label, "Pinterest sign-in")
        XCTAssertTrue(signIn.isHittable)
        XCTAssertGreaterThanOrEqual(signIn.frame.height, 44)
        XCTAssertFalse(app.buttons["pin-add-current"].firstMatch.exists)
        close.tap()
        XCTAssertTrue(search.waitForNonExistence(timeout: 8))
        for _ in 0..<5 where !app.buttons["At playhead"].firstMatch.isHittable { scroll.swipeDown() }
        XCTAssertTrue(app.buttons["At playhead"].firstMatch.isSelected)
    }

    func testAddMediaOffersFilesAndReturnsToSelectedStart() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-uiTesting", "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryXXXL"]
        app.launch()
        for label in ["Create New Project", "Create from scratch", "Add", "At playhead", "add-panel-media"] {
            let control = app.buttons[label].firstMatch
            XCTAssertTrue(control.waitForExistence(timeout: 20), label)
            control.tap()
        }
        let files = app.buttons["Choose from Files"].firstMatch
        XCTAssertTrue(files.waitForExistence(timeout: 8))
        let close = app.buttons["Close Media Picker"].firstMatch
        XCTAssertTrue(close.isHittable)
        XCTAssertGreaterThanOrEqual(close.frame.width, 44)
        XCTAssertTrue(files.isHittable)
        XCTAssertGreaterThanOrEqual(files.frame.height, 44)
        XCTAssertTrue(app.descendants(matching: .any)["media-insertion"].firstMatch.exists)
        close.tap()
        XCTAssertTrue(files.waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.buttons["At playhead"].firstMatch.isSelected)
    }
}
