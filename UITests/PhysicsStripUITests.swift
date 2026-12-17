import XCTest

final class PhysicsStripUITests: XCTestCase {
    private let app = XCUIApplication()

    override func setUp() {
        continueAfterFailure = false
        app.launchArguments = ["-uiTesting", "-uiTesting-artworkRigStudio"]
        app.launch()
        XCTAssertTrue(app.buttons["Rig Studio Setup"].waitForExistence(timeout: 20))
    }

    /// Leave the requested button partially exposed, then tap the portion
    /// inside the strip. The fixed browser button must never intercept it.
    private func choose(_ name: String, atRight: Bool) {
        let strip = app.scrollViews["editor-tool-strip"].firstMatch
        let button = strip.buttons[name].firstMatch
        XCTAssertTrue(button.waitForExistence(timeout: 5), name)
        for _ in 0..<12 {
            let frame = strip.frame
            let item = button.frame
            let visible = frame.intersection(item)
            let cut = atRight ? item.maxX - frame.maxX : frame.minX - item.minX
            // Do not continue dragging once the required edge is clipped.
            // A redundant 10 pt gesture can turn into a tap or a long coast.
            if visible.width > 10, cut > 2 { break }
            let wanted = atRight ? frame.maxX - 28 : frame.minX + 28
            let amount = wanted - (atRight ? item.minX : item.maxX)
            let length = min(frame.width * 0.55, max(16, abs(amount)))
            let a = strip.coordinate(withNormalizedOffset: CGVector(dx: amount < 0 ? 0.85 : 0.15, dy: 0.5))
            a.press(forDuration: 0.05,
                    thenDragTo: a.withOffset(CGVector(dx: amount < 0 ? -length : length, dy: 0)),
                    withVelocity: .slow, thenHoldForDuration: 0.2)
        }
        let hit = strip.frame.intersection(button.frame)
        XCTAssertGreaterThan(hit.width, 10, name + " item " + String(describing: button.frame)
                             + " strip " + String(describing: strip.frame))
        if atRight { XCTAssertGreaterThan(button.frame.maxX, strip.frame.maxX + 2) }
        else { XCTAssertLessThan(button.frame.minX, strip.frame.minX - 2) }
        XCTAssertLessThan(hit.width, button.frame.width - 2, name)
        strip.coordinate(withNormalizedOffset: CGVector(dx: (hit.midX - strip.frame.minX) / strip.frame.width, dy: 0.5)).tap()
        let selected = XCTNSPredicateExpectation(predicate: NSPredicate(format: "selected == true"), object: button)
        XCTAssertEqual(XCTWaiter.wait(for: [selected], timeout: 5), .completed)
        XCTAssertGreaterThanOrEqual(button.frame.minX, strip.frame.minX - 1)
        XCTAssertLessThanOrEqual(button.frame.maxX, strip.frame.maxX + 1)
        XCTAssertFalse(app.textFields["Find a panel"].exists)
    }

    func testRigPhysicsAndPuppetRoundTripAtBothStripEdges() {
        let shoulder = app.buttons["Upper Arm"].firstMatch
        XCTAssertTrue(shoulder.waitForExistence(timeout: 5))
        shoulder.tap()
        choose("Physics", atRight: true)
        let springs = app.buttons["Physics Studio Springs"]
        XCTAssertTrue(springs.waitForExistence(timeout: 5))
        XCTAssertTrue(springs.isSelected)
        let target = app.buttons["Spring Target"].firstMatch
        XCTAssertTrue(target.waitForExistence(timeout: 5))
        XCTAssertTrue((target.value as? String)?.contains("Upper Arm") == true)
        app.buttons["physics-open-studio"].tap()
        XCTAssertTrue(shoulder.waitForExistence(timeout: 5))
        XCTAssertTrue(shoulder.isSelected)
        XCTAssertTrue(app.buttons["Rig Studio Dynamics"].isSelected)
        choose("Puppet", atRight: false)
        let add = app.buttons["Add Pin"].firstMatch
        XCTAssertTrue(add.waitForExistence(timeout: 5))
        let panel = app.scrollViews["puppet-studio-scroll"]
        for _ in 0..<3 where !add.isHittable { panel.swipeUp() }
        XCTAssertTrue(add.isHittable)
        add.tap()
        choose("Physics", atRight: true)
        XCTAssertTrue(target.waitForExistence(timeout: 5))
        XCTAssertEqual(target.value as? String, "Pin 1")
        app.buttons["physics-open-studio"].tap()
        let pin = app.buttons["puppet-pin-select-0"]
        XCTAssertTrue(pin.waitForExistence(timeout: 5))
        XCTAssertTrue(pin.isSelected)
    }
}
