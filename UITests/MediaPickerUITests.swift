import XCTest

final class MediaPickerUITests: XCTestCase {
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
