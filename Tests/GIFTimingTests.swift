import XCTest
@testable import AWIeffect

@MainActor final class GIFTimingTests: XCTestCase {
    private func editor() -> EditorState {
        var project = Project.new(name: "Loop", width: 128, height: 128, fps: 30, duration: 7)
        var gif = project.makeLayer(name: "Pin", content: .image(fileName: "loop.GIF", pixelWidth: 16, pixelHeight: 16),
                                    size: Vec2(16, 16))
        gif.inPoint = 1
        gif.outPoint = 3
        gif.transform.rotation.insertKeyframe(Keyframe(time: 2.25, value: 15))
        var backdrop = project.makeLayer(name: "Paper", content: .solid, size: Vec2(128, 128))
        backdrop.outPoint = 7
        project.layers = [gif, backdrop]
        let store = ProjectStore(root: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        let state = EditorState(project: project, store: store)
        state.select(gif.id)
        return state
    }

    func testLoopSpeedAndDurationStayIndependentDuringLiveScrubAndUndo() throws {
        let s = editor()
        let initial = s.project.layers[0]
        XCTAssertTrue(initial.supportsSourceTiming)
        XCTAssertFalse(initial.isMedia)
        s.setGIFDuration(s.project.duration - initial.inPoint)
        XCTAssertEqual(s.project.layers[0].outPoint, 7)
        s.beginEdit("Speed")
        s.beginLiveGesture()
        for value in [4.0, 0.1, 0.5] { s.setLayerSpeed(value) }
        XCTAssertEqual(s.project.layers[0].speed, 1)
        XCTAssertEqual(s.live.project?.layers[0].speed, 0.5)
        s.endLiveGesture()
        s.endEdit()
        let l = s.project.layers[0]
        XCTAssertEqual(l.transform, initial.transform)
        XCTAssertEqual(l.outPoint, 7)
        XCTAssertEqual(l.sourceTime(at: 5), 2)
        let reopened = try JSONDecoder().decode(Project.self, from: JSONEncoder().encode(s.project))
        XCTAssertEqual(reopened.layers[0], l)
        s.undo()
        XCTAssertEqual(s.project.layers[0].speed, 1)
        XCTAssertEqual(s.project.layers[0].outPoint, 7)
        s.undo()
        XCTAssertEqual(s.project.layers[0], initial)
    }

    func testReverseStartsOnLastDisplayedFrameAndExtendsWithoutSourceClamp() {
        let s = editor()
        let clock = GIFPlaybackClock(delays: [0.08, 0.12, 0.30])
        let original = s.project.layers[0]
        s.reversePlayback()
        let reversed = s.project.layers[0]
        for i in 0..<60 {
            let forward = original.sourceTime(at: 1 + Double(59 - i) / 30)
            let backward = reversed.sourceTime(at: 1 + Double(i) / 30)
            XCTAssertEqual(clock.index(at: forward), clock.index(at: backward))
        }
        s.reversePlayback()
        XCTAssertEqual(s.project.layers[0], original)
        s.reversePlayback()
        s.trimClip(s.project.layers[0], start: false, by: 57)
        let extended = s.project.layers[0]
        XCTAssertEqual(extended.outPoint, 60)
        XCTAssertEqual(s.project.duration, 60)
        XCTAssertLessThan(extended.sourceTime(at: 51.1), 0)
        XCTAssertEqual(clock.index(at: extended.sourceTime(at: 51.1)), clock.index(at: reversed.sourceTime(at: 1.1)))
        s.trimClip(extended, start: true, by: 5)
        XCTAssertEqual(s.project.layers[0].sourceTime(at: 51.1), extended.sourceTime(at: 51.1), accuracy: 1e-8)
    }

    func testGIFSpeedChangesKeepDirectionAndRespectExplicitTimeRemap() {
        let s = editor()
        s.reversePlayback()
        s.setLayerSpeed(0.25)
        XCTAssertEqual(s.project.layers[0].speed, -0.25)
        s.enableTimeRemap()
        XCTAssertNotNil(s.project.layers[0].timeRemap)
        s.seek(2)
        s.setRemapValue(-0.125)
        s.endEdit()
        XCTAssertEqual(s.project.layers[0].sourceTime(at: 2), -0.125, accuracy: 1e-8)
        let keyed = s.project.layers[0]
        s.setGIFDuration(8)
        s.setLayerSpeed(2)
        XCTAssertEqual(s.project.layers[0], keyed)
    }

    func testFreezeUsesTheGIFPhaseUnderThePlayheadAndResumesFromIt() throws {
        let s = editor()
        s.setLayerSpeed(0.5)
        s.seek(1.8)
        let expected = s.project.layers[0].sourceTime(at: s.currentTime)
        s.freezeFrame(hold: 0.5)
        let frozen = try XCTUnwrap(s.selectedLayer)
        let fixedTime = try XCTUnwrap(frozen.timeFX?.localTime(2.1))
        XCTAssertEqual(frozen.sourceTime(at: fixedTime), expected, accuracy: 1e-8)
        let resumed = try XCTUnwrap(s.project.layers.first { abs($0.inPoint - 2.3) < 1e-8 })
        XCTAssertEqual(resumed.sourceTime(at: resumed.inPoint), expected, accuracy: 1e-8)
    }
}
