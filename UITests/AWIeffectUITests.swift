import XCTest

/// Drives the real app in the simulator and saves screenshots of each main screen (CI artifact).
final class AWIeffectUITests: XCTestCase {
    private var app: XCUIApplication!
    private var shot = 0

    override func setUp() {
        // These tours capture dozens of screenshots across multiple editors.
        // Individual interaction timeouts stay short even on slower CI hosts.
        executionTimeAllowance = 480
        continueAfterFailure = true
        app = XCUIApplication()
        // Looping previews never let the app go idle, which stalls UI testing: run them as stills.
        app.launchArguments = ["-uiTesting"]
        app.launch()
    }

    private func snap(_ name: String) {
        shot += 1
        let s = XCUIScreen.main.screenshot()
        let a = XCTAttachment(screenshot: s)
        a.name = String(format: "%02d-%@", shot, name)
        a.lifetime = .keepAlways
        add(a)
        try? FileManager.default.createDirectory(atPath: "/tmp/awi-ui", withIntermediateDirectories: true)
        try? s.pngRepresentation.write(to: URL(fileURLWithPath: String(format: "/tmp/awi-ui/%02d-%@.png", shot, name)))
    }

    private func onScreen(_ e: XCUIElement) -> Bool {
        let f = e.frame, w = app.windows.firstMatch.frame
        return w.contains(CGPoint(x: f.midX, y: f.midY))
    }

    /// Taps a button by label; scrolls the bottom category strip sideways if the item is off-screen.
    private func tap(_ label: String, timeout: TimeInterval = 5) {
        let e = app.buttons[label].firstMatch
        if e.waitForExistence(timeout: timeout) {
            var tries = 0
            let strip = app.scrollViews["editor-tool-strip"].firstMatch
            if strip.exists, abs(strip.frame.midY - e.frame.midY) < 12 {
                // Part of an off-screen label may be hittable even though its
                // center lands on the fixed Browse button outside the strip.
                while tries < 8 {
                    let bounds = strip.frame.insetBy(dx: 4, dy: 0)
                    let center = CGPoint(x: e.frame.midX, y: e.frame.midY)
                    if bounds.contains(center), e.isHittable { break }
                    let goLeft = center.x > bounds.midX
                    let distance = min(bounds.width * 0.60, max(68, abs(center.x - bounds.midX) * 0.7))
                    let a = strip.coordinate(withNormalizedOffset: CGVector(dx: goLeft ? 0.84 : 0.16, dy: 0.5))
                    a.press(forDuration: 0.05, thenDragTo: a.withOffset(CGVector(dx: goLeft ? -distance : distance, dy: 0)),
                            withVelocity: .slow, thenHoldForDuration: 0.15)
                    tries += 1
                }
                guard strip.frame.contains(CGPoint(x: e.frame.midX, y: e.frame.midY)), e.isHittable else {
                    snap("strip-unreachable-" + label)
                    return XCTFail("Could not reach " + label + " in the scrolling strip")
                }
            }
            e.tap()
        } else {
            let t = app.staticTexts[label].firstMatch
            if t.waitForExistence(timeout: 2) { t.tap() }
        }
    }

    func testTourAndScreenshots() {
        snap("home")
        tap("Create New Project")
        snap("create-sheet")
        tap("Create from scratch")
        sleep(1)
        snap("editor-empty")

        tap("Add")
        snap("add-panel")
        tap("Star")
        sleep(1)
        snap("transform-panel")

        tap("Effects")
        snap("effects-panel")
        tap("Add Effect")
        sleep(2)
        snap("effect-browser")
        tap("Close")

        tap("Presets")
        snap("presets")
        tap("Zoom Blur In")

        tap("Masks")
        snap("masks")
        tap("Border & Shadow")
        snap("border-shadow")
        tap("Motion Blur")
        snap("motion-blur")
        tap("3D")
        snap("3d-panel")
        tap("Physics")
        snap("physics-lab")
        tap("Layer")
        snap("layer-menu")
        tap("Select Many")
        sleep(1)
        snap("multi-select")
        tap("Done")

        tap("Deselect Layer")
        tap("3D view")
        sleep(1)
        snap("orbit-view")
        tap("2D view")

        tap("Deselect Layer")
        tap("Scene Settings")
        sleep(1)
        snap("scene-settings")

        // Text Studio
        tap("Deselect Layer")
        sleep(1)
        snap("nav-empty")
        tap("Text")
        sleep(1)
        snap("text-studio")
        tap("Animate")
        sleep(2)
        snap("text-presets")

        // Draw Studio
        tap("Deselect Layer")
        tap("Draw")
        sleep(2)
        snap("draw-studio")
        tap("Close Art Studio")

        // Export (project bar shows once nothing is selected)
        tap("Deselect Layer")
        tap("Export")
        sleep(1)
        snap("export")
        app.swipeUp()
        sleep(1)
        snap("export-more")

        XCTAssertTrue(app.state == .runningForeground, "app crashed during the tour")
    }

    /// Walks through every newer feature panel, screenshots each step, and checks the app never crashes.
    func testNewFeatureTour() {
        tap("Create New Project")
        tap("Create from scratch")
        // First launch may still be preparing Metal after the sheet closes.
        guard app.buttons["Add"].firstMatch.waitForExistence(timeout: 45) else {
            snap("new-editor-timeout")
            return XCTFail("Editor never became ready after project creation")
        }
        tap("Add")
        guard app.buttons["Star"].firstMatch.waitForExistence(timeout: 10) else {
            snap("new-add-missing-star")
            return XCTFail("The Add panel did not expose its shape grid")
        }
        tap("Shapes")
        let star = app.buttons["Star"].firstMatch
        guard app.buttons["Shapes"].firstMatch.isSelected, !app.buttons["Add"].firstMatch.isSelected,
              star.waitForExistence(timeout: 5), star.isHittable else {
            snap("new-shapes-missing-star")
            return XCTFail("Shapes needs a separate selected tool and a reachable Star")
        }
        snap("new-shapes")
        star.tap()

        // Puppet: open, drop two pins on the canvas.
        tap("Puppet")
        XCTAssertTrue(app.staticTexts["Puppet Studio"].firstMatch.waitForExistence(timeout: 5))
        let placePin = app.buttons["Add Pin"].firstMatch
        XCTAssertTrue(placePin.isHittable)
        placePin.tap()
        let canvas = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.2))
        canvas.tap()
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.17)).tap()
        snap("new-puppet")
        app.buttons["Puppet Workspace Pose"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["Swipe to move the selected pin"].firstMatch.waitForExistence(timeout: 5))
        snap("puppet-pose")

        // CC Studio: add a grade, visit every tab.
        tap("CC Studio")
        sleep(1)
        tap("Add Grade to This Layer")
        sleep(1)
        snap("new-cc-basic")
        for tab in ["Wheels", "Curves", "HSL", "LUT", "Looks"] {
            tap(tab)
            sleep(1)
            snap("new-cc-" + tab.lowercased())
        }

        tap("Rig Studio")
        sleep(1)
        snap("new-rig")
        tap("Blending")
        sleep(1)
        snap("new-blending")
        tap("Edit Shape")
        sleep(1)
        snap("new-shape")
        app.swipeUp()
        sleep(1)
        snap("new-shape-operators")

        tap("Masks")
        tap("Rectangle")
        sleep(1)
        snap("new-masks")

        tap("Color & Fill")
        sleep(1)
        let well = app.buttons["Color"].firstMatch
        if well.waitForExistence(timeout: 3) { well.tap(); sleep(1); snap("new-color-picker"); app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.05)).tap() }

        // Group the star (layer options menu).
        tap("Layer Options")
        sleep(1)
        snap("new-layer-options")
        tap("Group (keeps parts in this timeline)")
        sleep(1)
        snap("new-group")

        // 3D Scene + Particles from the Add strip.
        tap("Deselect Layer")
        sleep(1)
        tap("3D Scene")
        sleep(1)
        snap("new-3d-scene")
        // Scene settings do not select a layer. Scroll the actual Add
        // inspector to materialize the last row of the lazy tools grid.
        tap("Add")
        let addPanel = app.scrollViews["add-panel-scroll"].firstMatch
        guard addPanel.waitForExistence(timeout: 8) else { return XCTFail("Add did not open") }
        let particles = addPanel.buttons["Particles"].firstMatch
        for _ in 0..<4 {
            if particles.exists, particles.isHittable,
               addPanel.frame.contains(CGPoint(x: particles.frame.midX, y: particles.frame.midY)) { break }
            addPanel.swipeUp()
        }
        guard particles.exists, particles.isHittable else { return XCTFail("Particles is unreachable in Add") }
        particles.tap()
        guard app.buttons["Add Effect"].firstMatch.waitForExistence(timeout: 10) else {
            return XCTFail("Adding particles did not open the effect controls")
        }
        snap("new-particles")

        // Art Studio Select tool.
        tap("Deselect Layer")
        tap("Draw")
        sleep(2)
        tap("Select")
        sleep(1)
        snap("new-draw-select")
        tap("Close Art Studio")

        XCTAssertTrue(app.state == .runningForeground, "app crashed during the new feature tour")
    }

    /// Every on-screen button must sit fully inside the window (catches off-screen / overlapping chrome).
    func testNoButtonsOffscreen() {
        tap("Create New Project")
        tap("Create from scratch")
        tap("Add")
        tap("Star")
        sleep(2)   // let the panel finish sliding in
        let window = app.windows.firstMatch.frame
        // Fixed chrome (top bar + transport) must sit fully inside the window and must not overlap each other.
        let chrome = ["Deselect Layer", "Rename Layer", "Duplicate Layer", "Delete Layer", "Layer Options", "Play", "Key All", "Panel Back"]
        var frames: [(String, CGRect)] = []
        for label in chrome {
            let e = app.buttons[label].firstMatch
            guard e.exists else { continue }
            XCTAssertTrue(window.insetBy(dx: -1, dy: -1).contains(e.frame), "\(label) is (partly) off-screen: \(e.frame)")
            frames.append((label, e.frame))
        }
        for i in frames.indices { for j in frames.indices where j > i {
            XCTAssertFalse(frames[i].1.insetBy(dx: 2, dy: 2).intersects(frames[j].1.insetBy(dx: 2, dy: 2)), "\(frames[i].0) overlaps \(frames[j].0)")
        } }
    }

    /// The overhaul: transform tools, Graph (Flow curves), tap-a-clip tiles, typing on the canvas, the new Text
    /// Studio sections, camera view / free view and the glitch pack. Screenshots each, and must never crash.
    func testOverhaulTour() {
        tap("Create New Project")
        tap("Create from scratch")
        sleep(1)
        tap("Add")
        tap("Star")
        sleep(1)
        snap("ov-transform-position")
        for t in ["Z tool", "Rotate tool", "Scale tool", "Opacity tool", "Link tool"] {
            tap(t)
            sleep(1)
            snap("ov-" + t.replacingOccurrences(of: " ", with: "-").lowercased())
        }
        tap("Position tool")
        // Swipe pad drag.
        let pad = app.coordinate(withNormalizedOffset: CGVector(dx: 0.45, dy: 0.86))
        pad.press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.6, dy: 0.84)))
        sleep(1)
        snap("ov-after-swipe")

        tap("Key All")
        tap("Graph")
        sleep(1)
        snap("ov-graph")
        tap("Motion")
        let graphScroll = app.scrollViews["graph-scroll"].firstMatch
        if graphScroll.exists {
            for _ in 0..<7 {
                let bounce = app.buttons["Bounce"].firstMatch
                if bounce.exists && graphScroll.frame.contains(CGPoint(x: bounce.frame.midX, y: bounce.frame.midY)) { break }
                let start = graphScroll.coordinate(withNormalizedOffset: CGVector(dx: 0.01, dy: 0.6))
                start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: -70)))
            }
        }
        tap("Bounce")
        sleep(1)
        snap("ov-graph-bounce")

        tap("Effects")
        tap("Add Effect")
        sleep(2)
        snap("ov-effect-browser")
        tap("Slice Glitch")
        sleep(1)
        snap("ov-slice-glitch")

        // Text: typing on the canvas, then the one-panel studio.
        tap("Deselect")
        sleep(1)
        tap("Text")
        sleep(2)
        snap("ov-typing")
        tap("Done Typing")
        sleep(1)
        snap("ov-text-studio")
        for s in ["Animate", "Presets", "3D"] {
            tap("Text Studio Tab " + s)
            sleep(1)
            snap("ov-text-" + s.lowercased())
        }

        // Camera: add one, switch to free view.
        tap("Deselect")
        sleep(1)
        tap("Add")
        tap("Camera")
        sleep(1)
        snap("ov-camera")
        tap("Camera view (tap for free view)")
        sleep(1)
        snap("ov-free-view")

        XCTAssertTrue(app.state == .runningForeground, "app crashed during the overhaul tour")
    }
}
