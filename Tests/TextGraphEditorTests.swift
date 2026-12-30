import XCTest
@testable import AWIeffect

/// The graph editor for text: easing on animator properties and on selector timing (Start / End / Offset / Amount).
@MainActor final class TextGraphEditorTests: XCTestCase {
    private func editor() -> (EditorState, UUID) {
        var p = Project.new(name: "g", width: 400, height: 200, fps: 30, duration: 4)
        var l = p.makeLayer(name: "t", content: .text, size: Vec2(1, 1))
        var td = TextData(string: "Hello", fontSize: 60)
        var a = TextAnimator(name: "Move")
        var pos = Animated(Vec2(0, 80)); pos.insertKeyframe(Keyframe(time: 0, value: Vec2(0, 80))); pos.insertKeyframe(Keyframe(time: 1, value: Vec2(0, 0)))
        a.properties.position = pos
        var start = Animated(0.0); start.insertKeyframe(Keyframe(time: 0, value: 0)); start.insertKeyframe(Keyframe(time: 2, value: 100))
        a.selector.start = start
        td.animators = [a]
        l.text = td
        p.layers = [l]
        let s = EditorState(project: p, store: ProjectStore(root: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)))
        s.selectedLayerID = l.id
        return (s, a.id)
    }

    func testCascadeStepsAndUndoOnlyAffectProgress() throws {
        let (s, id) = editor()
        s.editText("Add motion") { $0.animators[0].cascade = TextCascade.make(start: 0, end: 1).cascade }
        var steps = EaseCurve(.steps)
        steps.a = 4
        s.setTextEase(id, .cascade, segment: 0, interpolation: .bezier, out: .linearOut, into: .linearIn, curve: steps)
        let a = try XCTUnwrap(s.selectedLayer?.text?.animators.first)
        let progress = try XCTUnwrap(a.cascade?.progress)
        XCTAssertEqual(progress.value(at: 0.45), 25)
        XCTAssertEqual(progress.value(at: 1), 100)
        XCTAssertEqual(a.properties.position?.value(at: 0.5).y, 40)
        s.undo()
        let restored = try XCTUnwrap(s.selectedLayer?.text?.animators.first?.cascade)
        XCTAssertEqual(restored.progress.value(at: 0.45), 45, accuracy: 0.001)
    }

    func testCascadeIIKeepsTravelWhenSpacingChangesAndPinsBeat() throws {
        let a = TextCascade.editorial(start: 1, limit: 4, fontSize: 80, count: 9)
        var cascade = try XCTUnwrap(a.cascade)
        let initial = try XCTUnwrap(cascade.window)
        XCTAssertEqual(initial.spacing, 0.2, accuracy: 1e-8)
        XCTAssertEqual(initial.travel, 0.3, accuracy: 1e-8)
        XCTAssertEqual(try XCTUnwrap(a.properties.position?.staticValue.y), 25.6, accuracy: 1e-8)
        XCTAssertNil(a.properties.rotation)
        cascade.progress.insertKeyframe(Keyframe(time: 1.25, value: 40, interpolation: .bezier))
        let ids = cascade.progress.keyframes.map(\.id)
        cascade.set(.spacing, seconds: 0.7, limits: 0...4, frame: 1 / 30)
        XCTAssertEqual(try XCTUnwrap(cascade.window?.travel), 0.3, accuracy: 1e-8)
        XCTAssertEqual(cascade.progress.keyframes[1].time, 1.5, accuracy: 1e-8)
        cascade.timing?.pinEnd = true
        cascade.set(.spacing, seconds: 14 / 30, limits: 0...4, frame: 1 / 30)
        let pinned = try XCTUnwrap(cascade.window)
        XCTAssertEqual(pinned.end, 2, accuracy: 1e-8)
        XCTAssertEqual(pinned.travel * 30, 16, accuracy: 1e-7)
        cascade.set(.start, seconds: 0.2, limits: 0...4, frame: 1 / 30)
        XCTAssertEqual(try XCTUnwrap(cascade.window?.end), 2, accuracy: 1e-8)
        XCTAssertEqual(cascade.progress.keyframes.map(\.id), ids)
        XCTAssertEqual(cascade.progress.keyframes[1].interpolation, .bezier)
        XCTAssertEqual(cascade.progress.keyframes[1].value, 40)
        let restored = try JSONDecoder().decode(TextCascade.self, from: JSONEncoder().encode(cascade))
        XCTAssertEqual(restored, cascade)
        let classic = try XCTUnwrap(TextCascade.make(start: 0, end: 1).cascade)
        let legacy = try JSONDecoder().decode(TextCascade.self, from: JSONEncoder().encode(classic))
        XCTAssertNil(legacy.timing)
        XCTAssertEqual(legacy, classic)
    }

    func testCascadeIIGlyphPosesKeepRestAndSurviveReverseScrub() throws {
        var title = TextData(string: "AB CD", fontSize: 100)
        title.ensureCharIDs()
        let ids = title.resolvedCharIDs
        var a = TextCascade.editorial(start: 0, limit: 1, fontSize: 100, count: 2, targets: [ids[1], ids[3]])
        a.cascade?.timing?.opacitySpan = 0.5
        title.animators = [a]
        let layout = TextEngine.shared.layout(title, time: 0)
        let first = try XCTUnwrap(layout.glyphs.firstIndex { $0.charID == ids[1] })
        let second = try XCTUnwrap(layout.glyphs.firstIndex { $0.charID == ids[3] })
        let frames = (0...60).map { TextEngine.glyphStates(title, layout: layout, time: Double($0) / 120) }
        XCTAssertEqual(frames[0][first].opacity, 0, accuracy: 1e-8)
        XCTAssertEqual(frames[0][first].offset.y, 32, accuracy: 1e-8)
        XCTAssertEqual(frames[0][0].offset, .zero)
        XCTAssertGreaterThan(frames[2][first].opacity, frames[2][second].opacity)
        XCTAssertEqual(frames[20][first].opacity, 1, accuracy: 1e-8)
        XCTAssertGreaterThan(frames[20][first].offset.y, 0)
        XCTAssertTrue(frames[60].allSatisfy { $0.offset == .zero && $0.opacity == 1 })
        for frame in (0...60).reversed() {
            let replay = TextEngine.glyphStates(title, layout: layout, time: Double(frame) / 120)
            XCTAssertEqual(replay.map(\.opacity), frames[frame].map(\.opacity))
            XCTAssertEqual(replay.map(\.offset), frames[frame].map(\.offset))
        }
    }

    func testCascadeIIResponseEndpointsAcrossCurvesAndFrameRates() throws {
        var c = try XCTUnwrap(TextCascade.editorial(start: 0, limit: 1, fontSize: 96, count: 9).cascade)
        c.bounce = 55
        for curve in TextStagger.Curve.allCases {
            c.timing?.distribution = curve
            for response in TextCascade.Timing.Response.allCases {
                c.timing?.response = response
                for exit in [false, true] {
                    c.exit = exit
                    for rank in 0...8 {
                        XCTAssertEqual(c.pose(progress: 0, rank: rank, last: 8).travel, exit ? 0 : 1)
                        XCTAssertEqual(c.pose(progress: 100, rank: rank, last: 8).travel, exit ? 1 : 0)
                        for fps in [23.976, 24, 25, 30, 50, 59.94, 60] {
                            for i in 0...Int(fps) {
                                let pose = c.pose(progress: 100 * Double(i) / fps, rank: rank, last: 8)
                                XCTAssertTrue(pose.travel.isFinite && pose.turn.isFinite && pose.size.isFinite)
                            }
                        }
                    }
                }
            }
        }
    }

    func testMirrorEaseKeepsEndpointsAndReversesTime() {
        for interpolation in [Interpolation.bezier, .hold, .linear] {
            let ease = SavedEase(name: "Test", interpolation: interpolation,
                                 out: EaseHandle(x: 0.2, y: -0.2), into: EaseHandle(x: 0.5, y: 1.1))
            let mirrored = ease.mirroredTiming()
            for frame in 0...30 {
                let t = Double(frame) / 30
                XCTAssertEqual(mirrored.progress(t), 1 - ease.progress(1 - t), accuracy: 1e-5)
            }
        }
    }

    func testRemapIndependentTangentsReverseAndFrozenContact() throws {
        var a = Animated(0.0)
        for (i, source) in [0.0, 1, 0, 0, 4].enumerated() {
            a.insertKeyframe(Keyframe(time: Double(i), value: source))
        }
        a.keyframes[3].interpolation = .hold
        let edit = RemapSpeedEditing.settingRate(-2, at: 1, in: a, side: .outgoing)
        XCTAssertEqual(try XCTUnwrap(RemapSpeedEditing.rate(edit, at: 1, side: .incoming)), 1, accuracy: 0.005)
        XCTAssertEqual(try XCTUnwrap(RemapSpeedEditing.rate(edit, at: 1, side: .outgoing)), -2, accuracy: 0.005)
        XCTAssertEqual(RemapSpeedEditing.settingRate(8, at: 3, in: edit), edit)
        XCTAssertEqual(RemapSpeedEditing.rate(atTime: 3.9999, in: edit, side: .both), 0)
        XCTAssertEqual(RemapSpeedEditing.rate(atTime: 4, in: edit, side: .incoming), 0)
        XCTAssertEqual(edit.keyframes.map(\.value), a.keyframes.map(\.value))
        XCTAssertEqual(edit.keyframes.map(\.time), a.keyframes.map(\.time))
    }

    func testRepeatContactShowsForwardSpeedWithoutFalseReverseSpike() throws {
        var curve = EaseCurve(.cycleRepeat)
        curve.a = 4; curve.b = 0
        var a = Animated(0.0)
        a.insertKeyframe(Keyframe(time: 0, value: 0, interpolation: .bezier))
        a.insertKeyframe(Keyframe(time: 2, value: 3))
        a.keyframes[0].curve = curve
        for t in [0.0, 0.49999, 0.5, 0.50001, 1, 1.5, 2] {
            XCTAssertEqual(RemapSpeedEditing.rate(atTime: t, in: a, side: .both), 6, accuracy: 1e-7)
        }
        var ease = SavedEase(name: "Loop", interpolation: .bezier, out: .linearOut, into: .linearIn, curve: curve)
        XCTAssertEqual(ease.velocity(at: 0.5, valueDelta: 3, duration: 2), 6, accuracy: 1e-7)
        curve.b = 1
        ease.curve = curve
        XCTAssertEqual(ease.mirroredTiming().velocity(at: 0.5, valueDelta: 3, duration: 2), 0, accuracy: 1e-7)
        curve.window = EaseCurve.Window(start: 0, end: 0.125)
        XCTAssertEqual(try XCTUnwrap(curve.cyclicSlope(at: 1, reversed: false)), .pi / 2, accuracy: 1e-7)
        var ping = EaseCurve(.cyclePingPong)
        ping.a = 3; ping.b = 0
        XCTAssertEqual(try XCTUnwrap(ping.cyclicSlope(at: 0.3, reversed: false)), -5, accuracy: 1e-7)
    }

    func testPropertyEasingIsEditable() throws {
        let (s, id) = editor()
        XCTAssertEqual(s.textEaseSegments(id, .property(.position)).count, 1)
        let back = try XCTUnwrap(EasePreset.all.first { $0.id == "back" })
        s.setTextEase(id, .property(.position), segment: 0, interpolation: back.interpolation, out: back.out, into: back.into)
        let seg = try XCTUnwrap(s.textEaseSegments(id, .property(.position)).first)
        XCTAssertEqual(seg.interpolation, .bezier)
        XCTAssertEqual(seg.into.y, back.into.y, accuracy: 1e-9, "overshoot handle applied")
        s.undo()
        XCTAssertNotEqual(s.textEaseSegments(id, .property(.position)).first?.into.y ?? 0, back.into.y, "one undo step")
    }

    func testSelectorTimingEasingIsEditable() throws {
        let (s, id) = editor()
        let target = TextEaseTarget.selector(0, .start)
        XCTAssertEqual(s.textEaseSegments(id, target).count, 1)
        s.setTextEase(id, target, segment: nil, interpolation: .hold, out: .linearOut, into: .linearIn)
        XCTAssertEqual(s.textEaseSegments(id, target).first?.interpolation, .hold)
        // The selector's value now holds until the next key.
        let a = try XCTUnwrap(s.selectedLayer?.text?.animators.first)
        XCTAssertEqual(a.selector.start.value(at: 1.5), 0, accuracy: 1e-9)
        XCTAssertTrue(s.textEaseSegments(id, .selector(0, .end)).isEmpty, "End has no keyframes")
    }
}
