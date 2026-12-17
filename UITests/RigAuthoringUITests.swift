import XCTest

final class RigAuthoringUITests: XCTestCase {
    func testArtworkRigUsesOneLayerAndKeepsIKAndWeightsOnCanvas() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-uiTesting", "-uiTesting-artworkRigStudio"]
        app.launch()
        XCTAssertTrue(app.staticTexts["Rig Studio"].firstMatch.waitForExistence(timeout: 15))
        let output = URL(fileURLWithPath: "/tmp/awi-ui")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        for mode in ["Setup", "Weights", "Animate"] {
            let tab = app.buttons["Rig Studio " + mode].firstMatch
            XCTAssertTrue(tab.isHittable, mode)
            tab.tap()
            try XCUIScreen.main.screenshot().pngRepresentation.write(to: output.appendingPathComponent("artwork-rig-\(mode).png"))
            if mode == "Weights" {
                XCTAssertTrue(app.descendants(matching: .any)["Paint Rig Weights"].firstMatch.exists)
            }
        }
        let target = app.descendants(matching: .any)["Artwork IK Target"].firstMatch
        XCTAssertTrue(target.waitForExistence(timeout: 5))
        XCTAssertTrue(target.isHittable)
        XCTAssertFalse(app.buttons["Bone / Weight"].exists)
        XCTAssertFalse(app.buttons["Existing Rig Tools"].exists)
        let pad = app.descendants(matching: .any)["artwork-rig-ik-pad"].firstMatch
        XCTAssertTrue(pad.isHittable)
        let padStart = pad.coordinate(withNormalizedOffset: CGVector(dx: 0.35, dy: 0.35))
        let beforePad = target.frame.midX
        padStart.press(forDuration: 0.1, thenDragTo: padStart.withOffset(CGVector(dx: -45, dy: 12)))
        XCTAssertLessThan(target.frame.midX, beforePad - 1)
        let before = target.frame.midX
        let handle = target.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        handle.press(forDuration: 0.1, thenDragTo: handle.withOffset(CGVector(dx: -24, dy: 14)))
        XCTAssertLessThan(target.frame.midX, before - 5)
        try XCUIScreen.main.screenshot().pngRepresentation.write(to: output.appendingPathComponent("artwork-rig-posed.png"))
    }

    func testPoseOriginDragMovesTheJointWithoutEnteringRestMode() {
        continueAfterFailure = false
        let app = XCUIApplication(); app.launchArguments = ["-uiTesting","-uiTesting-rigAuthoring","-uiTesting-boneAuthoring"]; app.launch()
        let draw = app.buttons["Draw Bones"].firstMatch; XCTAssertTrue(draw.waitForExistence(timeout: 15)); draw.tap()
        let canvas = app.descendants(matching: .any)["Draw connected bones"].firstMatch
        XCTAssertTrue(canvas.waitForExistence(timeout: 5))
        canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.35,dy: 0.5)).press(forDuration: 0.1,thenDragTo: canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.65,dy: 0.5)))
        app.buttons["Done"].firstMatch.tap()
        let head = app.descendants(matching: .any)["Select Bone 1"].firstMatch
        XCTAssertTrue(head.waitForExistence(timeout: 5))
        let before = head.frame.midX
        let point = head.coordinate(withNormalizedOffset: CGVector(dx: 0.5,dy: 0.5))
        point.press(forDuration: 0.1,thenDragTo: point.withOffset(CGVector(dx: 35,dy: -15)))
        XCTAssertGreaterThan(head.frame.midX,before+5)
        XCTAssertTrue(app.staticTexts["Joint origin · parent X/Y"].firstMatch.exists)
        let image = XCUIScreen.main.screenshot(); let attachment = XCTAttachment(screenshot: image)
        attachment.name = "joint-origin-pose"; attachment.lifetime = .keepAlways; add(attachment)
        try? FileManager.default.createDirectory(atPath: "/tmp/awi-ui",withIntermediateDirectories: true)
        try? image.pngRepresentation.write(to: URL(fileURLWithPath: "/tmp/awi-ui/joint-origin-pose.png"))
    }

    func testPieceControllerShowsArtworkBindingInsteadOfAnEmptyWeightPanel() {
        continueAfterFailure = false
        let app = XCUIApplication(); app.launchArguments = ["-uiTesting","-uiTesting-rigAuthoring","-uiTesting-pieceWeight"]; app.launch()
        let bind = app.buttons["bone-weight-bind-mesh"].firstMatch
        XCTAssertTrue(bind.waitForExistence(timeout: 15))
        for _ in 0..<6 where !bind.isHittable { app.scrollViews["bone-weight-panel-scroll"].swipeUp() }
        XCTAssertTrue(bind.isHittable); bind.tap()
        XCTAssertTrue(app.buttons["Weights"].firstMatch.waitForExistence(timeout: 12), app.debugDescription)
        let image = XCUIScreen.main.screenshot(); let attachment = XCTAttachment(screenshot: image)
        attachment.name = "piece-controller-weights"; attachment.lifetime = .keepAlways; add(attachment)
        try? FileManager.default.createDirectory(atPath: "/tmp/awi-ui",withIntermediateDirectories: true)
        try? image.pngRepresentation.write(to: URL(fileURLWithPath: "/tmp/awi-ui/piece-controller-weights.png"))
    }

    func testWeightBrushEditsTheMeshAndKeepsControlsInPanel() {
        continueAfterFailure = false
        let app = XCUIApplication(); app.launchArguments = ["-uiTesting","-uiTesting-boneWeights"]; app.launch()
        let canvas = app.descendants(matching: .any)["Paint bone weights"].firstMatch
        XCTAssertTrue(canvas.waitForExistence(timeout: 15))
        let before = canvas.value as? String
        let point = canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.5,dy: 0.5))
        point.press(forDuration: 0.1,thenDragTo: point.withOffset(CGVector(dx: 40,dy: 0)))
        XCTAssertNotEqual(canvas.value as? String,before,"Erasing a bound influence must change actual mesh weights")
        XCTAssertTrue(app.buttons["Done"].firstMatch.exists)
        XCTAssertFalse(app.buttons["Draw Bones"].firstMatch.exists)
        let screenshot = XCUIScreen.main.screenshot()
        let attachment = XCTAttachment(screenshot: screenshot); attachment.name = "weight-brush-panel"; attachment.lifetime = .keepAlways; add(attachment)
        try? FileManager.default.createDirectory(atPath: "/tmp/awi-ui",withIntermediateDirectories: true)
        try? screenshot.pngRepresentation.write(to: URL(fileURLWithPath: "/tmp/awi-ui/weight-brush-panel.png"))
    }

    func testSelectEarlierBoneAndBranchWithoutLeavingAuthoringPanel() {
        continueAfterFailure = false
        let app = XCUIApplication(); app.launchArguments = ["-uiTesting","-uiTesting-rigAuthoring","-uiTesting-boneAuthoring"]; app.launch()
        let draw = app.buttons["Draw Bones"].firstMatch; XCTAssertTrue(draw.waitForExistence(timeout: 15)); draw.tap()
        let canvas = app.descendants(matching: .any)["Draw connected bones"].firstMatch
        XCTAssertTrue(canvas.waitForExistence(timeout: 5))
        canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.35,dy: 0.5)).press(forDuration: 0.1,thenDragTo: canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.5,dy: 0.5)))
        canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.5,dy: 0.5)).press(forDuration: 0.1,thenDragTo: canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.65,dy: 0.6)))
        app.buttons["Done"].firstMatch.tap()
        app.buttons["Bone hierarchy"].firstMatch.tap()
        let first = app.buttons["Select bone Bone 1"].firstMatch
        XCTAssertTrue(first.waitForExistence(timeout: 5)); first.tap()
        let branch = app.buttons["Branch"].firstMatch; XCTAssertTrue(branch.waitForExistence(timeout: 5)); branch.tap()
        XCTAssertTrue(canvas.waitForExistence(timeout: 5))
        canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.5,dy: 0.5)).press(forDuration: 0.1,thenDragTo: canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.65,dy: 0.35)))
        app.buttons["Done"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Select bone Bone 3"].firstMatch.waitForExistence(timeout: 5))
        let image = XCUIScreen.main.screenshot(); let attachment = XCTAttachment(screenshot: image)
        attachment.name = "branch-earlier-joint"; attachment.lifetime = .keepAlways; add(attachment)
        try? FileManager.default.createDirectory(atPath: "/tmp/awi-ui",withIntermediateDirectories: true)
        try? image.pngRepresentation.write(to: URL(fileURLWithPath: "/tmp/awi-ui/branch-earlier-joint.png"))
    }

    func testDrawConnectedBoneChainAndPoseItOnCanvas() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-uiTesting", "-uiTesting-rigAuthoring", "-uiTesting-boneAuthoring"]
        app.launch()
        let draw = app.buttons["Draw Bones"].firstMatch
        XCTAssertTrue(draw.waitForExistence(timeout: 15)); draw.tap()
        let canvas = app.descendants(matching: .any)["Draw connected bones"].firstMatch
        XCTAssertTrue(canvas.waitForExistence(timeout: 5))
        let a = canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.35, dy: 0.45))
        let b = canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.6, dy: 0.45))
        let c = canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.6, dy: 0.7))
        a.press(forDuration: 0.1, thenDragTo: b)
        b.press(forDuration: 0.1, thenDragTo: c)
        app.buttons["Done"].firstMatch.tap()
        let tip = app.descendants(matching: .any)["Pose Bone 2"].firstMatch
        XCTAssertTrue(tip.waitForExistence(timeout: 5))
        let before = tip.value as? String
        let handle = tip.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        handle.press(forDuration: 0.1, thenDragTo: handle.withOffset(CGVector(dx: 35, dy: -15)))
        XCTAssertNotEqual(tip.value as? String, before)
        let image = XCUIScreen.main.screenshot()
        let attachment = XCTAttachment(screenshot: image)
        attachment.name = "bone-chain-authoring"; attachment.lifetime = .keepAlways; add(attachment)
        try? FileManager.default.createDirectory(atPath: "/tmp/awi-ui", withIntermediateDirectories: true)
        try? image.pngRepresentation.write(to: URL(fileURLWithPath: "/tmp/awi-ui/bone-chain-authoring.png"))
    }

    func testRigPrecisionPadPositionsRestEndpointWithoutMovingArtwork() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-uiTesting", "-uiTesting-rigAuthoring"]
        app.launch()
        let pad = app.descendants(matching: .any)["rig-position-swipe-pad"].firstMatch
        XCTAssertTrue(pad.waitForExistence(timeout: 15), "The native X/Y SwipePad belongs in Rig")
        for _ in 0..<4 where !pad.isHittable { app.scrollViews.firstMatch.swipeUp() }
        XCTAssertTrue(pad.isHittable, "Precision pad must be reachable within the tool panel")
        let endpoint = app.descendants(matching: .any)["Limb end joint"].firstMatch
        XCTAssertTrue(endpoint.waitForExistence(timeout: 5))
        let before = endpoint.value as? String
        let origin = pad.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        origin.press(forDuration: 0.1, thenDragTo: origin.withOffset(CGVector(dx: 80, dy: -30)))
        XCTAssertNotEqual(endpoint.value as? String, before, "Swipe pad must move the selected rest joint")
        XCTAssertTrue(app.buttons["Make IK"].firstMatch.exists, "Rest editing remains in Rig, not in a separate studio")
    }

    func testSelectedTextHasColorAndCoordinatesInAnimate() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-uiTesting", "-uiTesting-letterAuthoring"]
        app.launch()
        let animate = app.buttons["Text Studio Tab Animate"]
        XCTAssertTrue(animate.waitForExistence(timeout: 15))
        animate.tap()
        XCTAssertTrue(app.staticTexts["Selected Color"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.descendants(matching: .any)["text-selection-X"].firstMatch.exists)
        XCTAssertTrue(app.descendants(matching: .any)["text-selection-Y"].firstMatch.exists)
        let output = URL(fileURLWithPath: "/tmp/awi-ui")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        try XCUIScreen.main.screenshot().pngRepresentation.write(to: output.appendingPathComponent("text-studio-selection.png"))
    }

    func testSelectionOpensAnimatorWithKeyAllControl() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-uiTesting", "-uiTesting-letterAuthoring"]
        app.launch()
        let animate = app.buttons["Text Studio Tab Animate"]
        XCTAssertTrue(animate.waitForExistence(timeout: 15))
        animate.tap()
        let add = app.buttons["Animate Selected Letters"].firstMatch
        XCTAssertTrue(add.waitForExistence(timeout: 5))
        add.tap()
        let keyAll = app.buttons["text-animator-key-all"]
        XCTAssertTrue(keyAll.waitForExistence(timeout: 5))
        XCTAssertTrue(keyAll.isHittable)
        keyAll.tap()
        let graph = app.buttons["text-animator-graph"]
        let enabled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true"), object: graph)
        XCTAssertEqual(XCTWaiter.wait(for: [enabled], timeout: 5), .completed)
        graph.tap()
        XCTAssertTrue(app.staticTexts["text-easing-needs-keys"].waitForExistence(timeout: 5))
        let output = URL(fileURLWithPath: "/tmp/awi-ui")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        try XCUIScreen.main.screenshot().pngRepresentation.write(to: output.appendingPathComponent("text-studio-animator.png"))
    }

    func testLettersRotateDirectlyWithoutOpeningAnotherPanel() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-uiTesting", "-uiTesting-letterAuthoring"]
        app.launch()
        let handle = app.descendants(matching: .any)["Rotate selected letters"].firstMatch
        XCTAssertTrue(handle.waitForExistence(timeout: 15))
        XCTAssertGreaterThanOrEqual(handle.frame.width, 44)
        let before = handle.value as? String
        let start = handle.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        start.press(forDuration: 0.1, thenDragTo: start.withOffset(CGVector(dx: 45, dy: 15)))
        XCTAssertNotEqual(handle.value as? String, before)
        let image = XCUIScreen.main.screenshot()
        let attachment = XCTAttachment(screenshot: image)
        attachment.name = "letter-authoring-direct-rotation"; attachment.lifetime = .keepAlways; add(attachment)
        try? FileManager.default.createDirectory(atPath: "/tmp/awi-ui", withIntermediateDirectories: true)
        try? image.pngRepresentation.write(to: URL(fileURLWithPath: "/tmp/awi-ui/letter-authoring-direct-rotation.png"))
    }

    func testEndpointBindingAndDirectTargetAreOnCanvas() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-uiTesting", "-uiTesting-rigAuthoring"]
        app.launch()
        let endpoint = app.descendants(matching: .any)["Limb end joint"].firstMatch
        XCTAssertTrue(endpoint.waitForExistence(timeout: 15))
        XCTAssertGreaterThanOrEqual(endpoint.frame.width, 44)
        XCTAssertLessThanOrEqual(endpoint.frame.width, 45)
        XCTAssertLessThanOrEqual(endpoint.frame.height, 45)
        let originalTip = endpoint.value as? String
        let start = endpoint.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        start.press(forDuration: 0.1, thenDragTo: start.withOffset(CGVector(dx: 34, dy: -15)))
        XCTAssertNotEqual(endpoint.value as? String, originalTip, "Dragging the joint must edit its rest point, not move or deselect the image")
        let makeIK = app.buttons["Make IK"].firstMatch
        for _ in 0..<5 where !makeIK.exists || !makeIK.isHittable { app.scrollViews.firstMatch.swipeUp() }
        XCTAssertTrue(makeIK.exists)
        makeIK.tap()
        let target = app.descendants(matching: .any)["Pose Forearm Controller"].firstMatch
        XCTAssertTrue(target.waitForExistence(timeout: 5))
        XCTAssertFalse(endpoint.exists)
        XCTAssertGreaterThanOrEqual(target.frame.width, 44)
        XCTAssertLessThanOrEqual(target.frame.width, 45)
        XCTAssertLessThanOrEqual(target.frame.height, 45)
        let before = target.value as? String
        let hand = target.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        hand.press(forDuration: 0.1, thenDragTo: hand.withOffset(CGVector(dx: -30, dy: 25)))
        XCTAssertNotEqual(target.value as? String, before, "Direct posing must move the target")
        XCTAssertTrue(app.buttons["Remove IK"].firstMatch.exists, "Posing must keep the existing Rig panel available")
        let image = XCUIScreen.main.screenshot()
        let attachment = XCTAttachment(screenshot: image)
        attachment.name = "rig-authoring-direct-pose"; attachment.lifetime = .keepAlways; add(attachment)
        try? FileManager.default.createDirectory(atPath: "/tmp/awi-ui", withIntermediateDirectories: true)
        try? image.pngRepresentation.write(to: URL(fileURLWithPath: "/tmp/awi-ui/rig-authoring-direct-pose.png"))
    }
}


final class TextWorkspaceUITests: XCTestCase {
    func testPremadeApplyStaysVisibleWhileBrowsing() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-uiTesting", "-uiTesting-letterAuthoring"]
        app.launch()
        let presets = app.buttons["Text Studio Tab Presets"]
        XCTAssertTrue(presets.waitForExistence(timeout: 15))
        app.buttons["Expand Text Studio"].tap()
        presets.tap()
        let browser = app.scrollViews["text-premades-scroll"]
        XCTAssertTrue(browser.waitForExistence(timeout: 6))
        let apply = app.buttons["text-premade-apply"]
        XCTAssertTrue(apply.exists)
        // Select before scrolling the lazy grid. Swiping back by one screen
        // is not guaranteed to restore the same row on every simulator.
        let first = app.buttons["Page Rise"].firstMatch
        XCTAssertTrue(first.waitForExistence(timeout: 6))
        for _ in 0..<4 where !first.isHittable {
            let start = browser.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.85))
            start.press(forDuration: 0.08, thenDragTo: browser.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.55)))
        }
        XCTAssertTrue(first.isHittable)
        first.tap()
        XCTAssertTrue(apply.isEnabled)
        let footerY = apply.frame.midY
        browser.swipeUp()
        XCTAssertEqual(apply.frame.midY, footerY, accuracy: 1)
        XCTAssertTrue(apply.isHittable && apply.isEnabled)
        try capture("text-premades-motion")
        apply.tap()
        XCTAssertTrue(app.buttons["Remove"].firstMatch.isEnabled)
    }

    func testSaveRenamePreviewAndApplyTitleTemplate() throws {
        continueAfterFailure = false
        addTeardownBlock { [weak self] in
            if (self?.testRun?.failureCount ?? 0) > 0 { try self?.capture("text-template-failure") }
        }
        let app = XCUIApplication()
        app.launchArguments = ["-uiTesting", "-uiTesting-letterAuthoring"]
        app.launch()
        let tab = app.buttons["Text Studio Tab Presets"]
        XCTAssertTrue(tab.waitForExistence(timeout: 15))
        app.buttons["Expand Text Studio"].tap()
        tab.tap()
        let templates = app.buttons["My Templates"].firstMatch
        XCTAssertTrue(templates.waitForExistence(timeout: 8))
        let motion = app.buttons["Page Rise"].firstMatch
        XCTAssertTrue(motion.waitForExistence(timeout: 6))
        let browser = app.scrollViews["text-premades-scroll"]
        // A full swipe can fling the first row entirely past the viewport.
        for _ in 0..<4 where !motion.isHittable {
            let start = browser.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.85))
            start.press(forDuration: 0.08, thenDragTo: browser.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.55)))
        }
        XCTAssertTrue(motion.isHittable)
        motion.tap()
        app.buttons["text-premade-apply"].tap()
        for _ in 0..<3 where !templates.isHittable { browser.swipeDown() }
        XCTAssertTrue(templates.isHittable)
        templates.tap()
        let save = app.buttons["Save Current Title"].firstMatch
        XCTAssertTrue(save.waitForExistence(timeout: 7))
        let name = "Rise " + String(UUID().uuidString.prefix(5))
        save.tap()
        let field = app.alerts.textFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 4))
        field.tap()
        field.typeText(String(name))
        app.alerts.buttons["Save"].tap()
        let adapt = app.buttons["Adapt to new duration"].firstMatch
        XCTAssertTrue(adapt.waitForExistence(timeout: 10))
        let menu = app.buttons["Manage \(name)"].firstMatch
        XCTAssertTrue(menu.waitForExistence(timeout: 5))
        menu.tap()
        app.buttons["Rename"].firstMatch.tap()
        XCTAssertTrue(field.waitForExistence(timeout: 4))
        field.coordinate(withNormalizedOffset: CGVector(dx: 0.75, dy: 0.5)).tap()
        field.typeText(" II")
        app.alerts.buttons["Rename"].tap()
        XCTAssertTrue(app.buttons["Manage \(name) II"].firstMatch.waitForExistence(timeout: 5))
        let apply = app.buttons["Apply Template"].firstMatch
        XCTAssertTrue(apply.isHittable && adapt.isHittable)
        let y = apply.frame.midY
        adapt.tap()
        XCTAssertEqual(adapt.value as? String, "Off")
        XCTAssertTrue(app.sliders["Preview time"].firstMatch.waitForExistence(timeout: 45))
        XCTAssertEqual(apply.frame.midY, y, accuracy: 1)
        try capture("text-my-templates")
        apply.tap()
        XCTAssertTrue(templates.waitForExistence(timeout: 8))
    }

    func testScopedFontsAndWorkspaceTabsKeepOneTextLayer() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-uiTesting", "-uiTesting-letterAuthoring"]
        app.launch()

        let style = app.buttons["Text Studio Tab Style"]
        XCTAssertTrue(style.waitForExistence(timeout: 15))
        style.tap()
        let target = app.buttons["Choose Text Range"]
        XCTAssertTrue(target.isHittable)
        target.tap()
        let word = app.buttons["HELLO"].firstMatch
        XCTAssertTrue(word.waitForExistence(timeout: 5))
        try capture("text-studio-range")
        word.tap()
        let rangePicked = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "HELLO"), object: target)
        XCTAssertEqual(XCTWaiter.wait(for: [rangePicked], timeout: 5), .completed)
        let selectedFont = app.buttons["Selection Font"]
        XCTAssertTrue(selectedFont.waitForExistence(timeout: 5))

        let expand = app.buttons["Expand Text Studio"]
        XCTAssertTrue(expand.isHittable)
        expand.tap()
        XCTAssertTrue(app.buttons["Shrink Text Studio"].waitForExistence(timeout: 5))
        XCTAssertTrue(selectedFont.isHittable)
        try capture("text-studio-typography")
        selectedFont.tap()
        XCTAssertTrue(app.navigationBars["Fonts"].waitForExistence(timeout: 5))
        app.buttons["Done"].firstMatch.tap()

        let layout = app.buttons["Text Studio Tab Layout"]
        layout.tap()
        let path = app.buttons["Layout Path"]
        XCTAssertTrue(path.isHittable)
        path.tap()
        XCTAssertTrue(app.descendants(matching: .any)["text-layout-on-path"].firstMatch.exists)
        try capture("text-studio-path")
        app.buttons["Draw Path"].tap()
        let canvas = app.descendants(matching: .any)["pen-canvas"].firstMatch
        XCTAssertTrue(canvas.waitForExistence(timeout: 5))
        let start = canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.18, dy: 0.65))
        let finish = canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.82, dy: 0.38))
        start.press(forDuration: 0.1, thenDragTo: finish)
        let done = app.buttons["Done"]
        XCTAssertTrue(done.isEnabled)
        done.tap()
        XCTAssertTrue(app.descendants(matching: .any)["text-layout-on-path"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Guide Path"].exists)
        app.buttons["Text Studio Tab 3D"].tap()
        let extrusion = app.descendants(matching: .any)["text-studio-enable-extrusion"].firstMatch
        XCTAssertTrue(extrusion.waitForExistence(timeout: 5))
        try capture("text-studio-3d")
    }

    private func capture(_ name: String) throws {
        let output = URL(fileURLWithPath: "/tmp/awi-ui")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        try XCUIScreen.main.screenshot().pngRepresentation.write(to: output.appendingPathComponent(name + ".png"))
    }
}
