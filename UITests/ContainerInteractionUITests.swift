import XCTest

final class ContainerInteractionUITests: XCTestCase {
    private func launch() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-uiTesting", "-uiTesting-containerInteractions"]
        app.launch(); return app
    }

    func testMediaAndCameraOverviewShortcuts() {
        for camera in [false, true] {
            let app = XCUIApplication()
            app.launchArguments = ["-uiTesting"] + (camera ? ["-uiTesting-smoothScene", "-uiTesting-smoothSceneCamera"] : ["-uiTesting-relight"])
            app.launch()
            let name = camera ? "Camera" : "Artwork"
            let clip = app.descendants(matching: .any)["timeline-clip-" + name].firstMatch
            XCTAssertTrue(clip.waitForExistence(timeout: 20))
            clip.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.5)).withOffset(CGVector(dx: 35, dy: 0)).tap()
            let overview = app.scrollViews["layer-overview"].firstMatch
            XCTAssertTrue(overview.waitForExistence(timeout: 6))
            let shortcut = overview.buttons[camera ? "overview-Lens & 3D" : "overview-Replace Media"].firstMatch
            XCTAssertTrue(shortcut.isHittable)
            save(camera ? "overview-camera" : "overview-artwork")
            if camera {
                XCTAssertTrue(overview.buttons["overview-Motion Path"].firstMatch.isHittable)
                XCTAssertFalse(overview.buttons["overview-Replace Media"].firstMatch.exists)
            } else {
                shortcut.tap()
                XCTAssertTrue(app.buttons["Photo Library"].firstMatch.waitForExistence(timeout: 5))
                XCTAssertTrue(app.buttons["Files"].firstMatch.exists)
                let cancel = app.buttons["replace-media-cancel"].firstMatch
                XCTAssertTrue(cancel.waitForExistence(timeout: 4))
                XCTAssertTrue(cancel.isHittable)
                save("media-choice")
                cancel.tap()
                XCTAssertTrue(cancel.waitForNonExistence(timeout: 4))
                XCTAssertTrue(shortcut.isHittable)
            }
            app.terminate()
        }
    }

    func testGroupShowsOneRowAndOpensItsChildren() {
        let app = launch()
        let group = app.descendants(matching: .any)["timeline-clip-Group Test"].firstMatch
        XCTAssertTrue(group.waitForExistence(timeout: 15))
        XCTAssertFalse(app.otherElements["timeline-row-Inside"].exists)
        group.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.5)).withOffset(CGVector(dx: 35, dy: 0)).doubleTap()
        XCTAssertTrue(app.otherElements["timeline-row-Inside"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.otherElements["timeline-row-Outside"].exists)
        save("group-inside")
        let close = app.buttons["Close Group"].firstMatch
        XCTAssertTrue(close.exists); close.tap()
        XCTAssertTrue(app.otherElements["timeline-row-Group Test"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.otherElements["timeline-row-Inside"].exists)
        save("group-outside")
    }

    func testPositionFieldSelectsPadWithoutExtraButtonsAndNumberStillEdits() {
        let app = launch()
        let outside = app.descendants(matching: .any)["timeline-clip-Outside"].firstMatch
        XCTAssertTrue(outside.waitForExistence(timeout: 15)); outside.tap()
        let transform = app.buttons["overview-Move & Transform"].firstMatch
        XCTAssertTrue(transform.waitForExistence(timeout: 5)); transform.tap()
        let z = app.descendants(matching: .any)["position-field-Z"].firstMatch
        XCTAssertTrue(z.waitForExistence(timeout: 5))
        z.coordinate(withNormalizedOffset: CGVector(dx: 0.08, dy: 0.5)).tap()
        XCTAssertTrue(app.staticTexts["Swipe to adjust Z position"].waitForExistence(timeout: 3))
        XCTAssertFalse(app.keyboards.firstMatch.exists)
        save("position-z-mode")
        func depthReadout() -> Double? {
            let number = app.staticTexts["number-Z"].firstMatch
            guard number.waitForExistence(timeout: 3) else { return nil }
            let bounds = number.frame
            XCTAssertTrue(z.frame.contains(CGPoint(x: bounds.midX, y: bounds.midY)))
            return Double(number.label)
        }
        guard let originalDepth = depthReadout() else {
            XCTFail("Z field must expose its numeric readout")
            return
        }
        let pad = app.descendants(matching: .any)["position-z-swipe-pad"].firstMatch
        XCTAssertTrue(pad.waitForExistence(timeout: 3))
        XCTAssertGreaterThanOrEqual(pad.frame.height, 60)
        let from = pad.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.72))
        let to = pad.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.30))
        from.press(forDuration: 0.05, thenDragTo: to)
        let movedDepth = depthReadout()
        XCTAssertNotNil(movedDepth)
        XCTAssertNotEqual(movedDepth, originalDepth)
        XCTAssertFalse(app.keyboards.firstMatch.exists)
        save("position-z-after-swipe")
        let x = app.descendants(matching: .any)["position-field-X"].firstMatch
        x.coordinate(withNormalizedOffset: CGVector(dx: 0.08, dy: 0.5)).tap()
        XCTAssertTrue(app.staticTexts["Swipe here to move the layer"].waitForExistence(timeout: 3))
        XCTAssertFalse(app.buttons["XY"].exists)
        save("position-xy-mode")
        z.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(app.staticTexts["Swipe to adjust Z position"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.textFields.firstMatch.waitForExistence(timeout: 3))
    }

    private func save(_ name: String) {
        let image = XCUIScreen.main.screenshot()
        let attachment = XCTAttachment(screenshot: image); attachment.name = name; attachment.lifetime = .keepAlways
        add(attachment)
        try? FileManager.default.createDirectory(atPath: "/tmp/awi-ui", withIntermediateDirectories: true)
        try? image.pngRepresentation.write(to: URL(fileURLWithPath: "/tmp/awi-ui/interaction-\(name).png"))
    }
}
