import XCTest

final class AnimationTimingUITests: XCTestCase {
    private func launch() -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication(); app.launchArguments = ["-uiTesting", "-uiTesting-animationTiming"]
        app.launch(); return app
    }

    func testMotionPathDrawCommitsEditablePositionKeys() {
        let app = launch()
        let tool = app.buttons["Motion Path"].firstMatch
        XCTAssertTrue(tool.waitForExistence(timeout: 15))
        tool.tap()
        let draw = app.buttons["Draw"].firstMatch
        XCTAssertTrue(draw.waitForExistence(timeout: 5))
        draw.tap()
        XCTAssertTrue(app.staticTexts["Draw on the canvas"].waitForExistence(timeout: 5))
        let capture = app.descendants(matching: .any)["motion-path-capture"].firstMatch
        XCTAssertTrue(capture.waitForExistence(timeout: 5))
        let start = capture.coordinate(withNormalizedOffset: CGVector(dx: 0.25, dy: 0.35))
        let end = capture.coordinate(withNormalizedOffset: CGVector(dx: 0.72, dy: 0.58))
        start.press(forDuration: 0.06, thenDragTo: end)
        XCTAssertTrue(capture.waitForNonExistence(timeout: 5), "Drawing should commit and exit capture mode")
        let keys = app.staticTexts["motion-path-key-count"].firstMatch
        XCTAssertTrue(keys.waitForExistence(timeout: 5))
        XCTAssertGreaterThan(Int(keys.label.split(separator: " ").first ?? "") ?? 0, 2)
    }

    func testTimeRemapEditorEditsSourceAndUsesSharedGraph() {
        let app = launch()
        let remap = app.buttons["Time Remap"].firstMatch
        XCTAssertTrue(remap.waitForExistence(timeout: 15))
        let scroll = app.scrollViews["clip-settings-scroll"].firstMatch
        for _ in 0..<8 { if remap.isHittable { break }; scrollPanel(scroll, up: true) }
        remap.tap()
        let sourceGraph = app.buttons["Source Time"].firstMatch
        for _ in 0..<8 where !sourceGraph.isHittable { scrollPanel(scroll, up: true) }
        XCTAssertTrue(sourceGraph.isHittable)
        sourceGraph.tap()
        let key = app.buttons["Add source time keyframe"].firstMatch
        for _ in 0..<20 {
            let viewport = scroll.frame.insetBy(dx: 0, dy: 28)
            if key.exists && key.isHittable && viewport.contains(CGPoint(x: key.frame.midX, y: key.frame.midY)) { break }
            scrollPanel(scroll, up: true)
        }
        XCTAssertTrue(key.waitForExistence(timeout: 8))
        XCTAssertTrue(scroll.frame.insetBy(dx: 0, dy: 20).contains(CGPoint(x: key.frame.midX, y: key.frame.midY)), "Add Key must be inside the visible panel before tapping")
        key.tap()
        XCTAssertTrue(app.buttons["1.000s → 1.000s"].waitForExistence(timeout: 3))
        let source = app.descendants(matching: .any)["number-Source seconds"].firstMatch
        XCTAssertTrue(source.waitForExistence(timeout: 3))
        for _ in 0..<8 {
            let viewport = scroll.frame.insetBy(dx: 0, dy: 12)
            let position = CGPoint(x: source.frame.midX, y: source.frame.midY)
            if source.isHittable, viewport.contains(position) { break }
            scrollPanel(scroll, up: true)
        }
        XCTAssertTrue(scroll.frame.contains(CGPoint(x: source.frame.midX, y: source.frame.midY)))
        source.tap()
        let field = app.textFields["number-input-Source seconds"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 8), "Tapping the number should focus its input.")
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 12) + "2\n")
        XCTAssertTrue(app.buttons["1.000s → 2.000s"].waitForExistence(timeout: 5))
        let point = app.descendants(matching: .any)["Source key at 1.000 seconds"].firstMatch
        XCTAssertTrue(point.exists)
        // AX can call an offscreen graph key hittable through a clipped SwiftUI ScrollView.
        // Require its actual touch position to be inside the panel, not merely in the AX tree.
        for _ in 0..<8 {
            let y = point.frame.midY, viewport = scroll.frame.insetBy(dx: 0, dy: 28)
            if viewport.contains(CGPoint(x: point.frame.midX, y: y)) { break }
            let delta = min(60, max(-60, y - viewport.midY))
            let start = scroll.coordinate(withNormalizedOffset: CGVector(dx: 0.01, dy: 0.5))
            start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: -delta)))
        }
        save("remap-before-drag")
        XCTAssertTrue(scroll.frame.insetBy(dx: 0, dy: 20).contains(CGPoint(x: point.frame.midX, y: point.frame.midY)), "key=\(point.frame), scroll=\(scroll.frame)")
        let center = point.coordinate(withNormalizedOffset: CGVector(dx: 0.5,dy: 0.5))
        center.press(forDuration: 0.1,thenDragTo: center.withOffset(CGVector(dx: 0,dy: -20)))
        XCTAssertFalse(app.buttons["1.000s → 2.000s"].exists, "Dragging the source key must edit its value, not scroll the sheet")
        save("remap-value")
        let speed = app.buttons["Playback Speed"].firstMatch
        for _ in 0..<8 { if speed.isHittable { break }; scrollPanel(scroll, up: false) }
        XCTAssertTrue(speed.isHittable, "The inline graph picker must remain reachable")
        speed.tap()
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label BEGINSWITH 'Speed in'")).firstMatch.waitForExistence(timeout: 3))
        save("remap-speed")
        let easing = app.buttons["Edit Segment Easing"].firstMatch
        for _ in 0..<8 { if easing.isHittable { break }; scrollPanel(scroll, up: true) }
        easing.tap()
        XCTAssertTrue(app.staticTexts["Graph"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Time Remap"].firstMatch.exists)
        save("remap-easing")
        let graph = app.descendants(matching: .any)["bezier-editor"].firstMatch
        let graphScroll = app.scrollViews["graph-scroll"].firstMatch
        if !graph.exists {
            let custom = app.buttons["Edit Bézier Handles"].firstMatch
            for _ in 0..<8 where !custom.isHittable { scrollPanel(graphScroll, up: true) }
            XCTAssertTrue(custom.isHittable, "Custom easing should be reachable for a linear segment")
            custom.tap()
            for _ in 0..<16 where !graph.isHittable { scrollPanel(graphScroll, up: false) }
        }
        XCTAssertTrue(graph.waitForExistence(timeout: 5))
        for label in ["Outgoing easing handle", "Incoming easing handle"] {
            let handle = app.descendants(matching: .any)[label].firstMatch
            XCTAssertTrue(handle.exists)
            XCTAssertTrue(graph.frame.contains(CGPoint(x: handle.frame.midX,y: handle.frame.midY)), "Steep easing handles must stay inside the new graph: graph=\(graph.frame), \(label)=\(handle.frame)")
        }
        save("remap-easing")
    }

    func testExistingKeyframeMoverMovesSelectionAsOneBlock() {
        let app = launch()
        let options = app.buttons["Layer Options"].firstMatch
        XCTAssertTrue(options.waitForExistence(timeout: 15)); options.tap()
        let mover = app.buttons["Move Keyframes…"].firstMatch
        XCTAssertTrue(mover.waitForExistence(timeout: 5)); mover.tap()
        let all = app.buttons["Select All"].firstMatch
        XCTAssertTrue(all.waitForExistence(timeout: 5)); all.tap()
        let selection = app.staticTexts["keyframe-mover-selection"].firstMatch
        XCTAssertTrue(selection.waitForExistence(timeout: 10))
        XCTAssertEqual(selection.label, "2 selected")
        let move = app.buttons["To Playhead"].firstMatch
        XCTAssertTrue(move.isHittable)
        move.tap()
        XCTAssertTrue(app.buttons["1.000 s"].waitForExistence(timeout: 10), "Visible times: \(app.scrollViews["keyframe-mover-scroll"].buttons.allElementsBoundByIndex.map(\.label))")
        XCTAssertTrue(app.buttons["3.000 s"].exists)
        save("keyframe-selection")
    }

    private func scrollPanel(_ scroll: XCUIElement, up: Bool) {
        // Short gutter drags avoid both value scrubbers and overshooting a 200pt panel.
        let start = scroll.coordinate(withNormalizedOffset: CGVector(dx: 0.01, dy: 0.5))
        start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: up ? -60 : 60)))
    }

    private func save(_ name: String) {
        let screenshot = XCUIScreen.main.screenshot()
        let attachment = XCTAttachment(screenshot: screenshot); attachment.name = name; attachment.lifetime = .keepAlways; add(attachment)
        try? FileManager.default.createDirectory(atPath: "/tmp/awi-ui", withIntermediateDirectories: true)
        try? screenshot.pngRepresentation.write(to: URL(fileURLWithPath: "/tmp/awi-ui/timing-\(name).png"))
    }
}
