import XCTest
@testable import AWIeffect

final class ProWorkspaceTests: XCTestCase {
    func testGripMovesOneToOneAndKeepsTheRulerVisible() {
        for h: CGFloat in [550, 660, 812, 960] {
            for inspecting in [false, true] {
                let s = WorkspaceSizing(available: h, inspecting: inspecting, focused: false,
                                        text: false, defaultShare: 0.3)
                let rest = s.height(saved: nil)
                XCTAssertEqual(s.height(saved: nil, translation: 23), max(s.minimum, rest-23))
                XCTAssertEqual(s.height(saved: 100), s.maximum)
                XCTAssertEqual(s.height(saved: -1), s.minimum)
                XCTAssertEqual(s.end(saved: nil, delta: 0, projected: 0), rest)
                for delta in stride(from: CGFloat(-500), through: 500, by: 5) {
                    let total = s.height(saved: nil, translation: delta)
                    XCTAssertGreaterThanOrEqual(s.lanes(total), 88)
                    if inspecting { XCTAssertGreaterThanOrEqual(total - s.lanes(total), 112) }
                }
            }
        }
    }

    func testShortFlashAndLandingSurviveOverview() {
        var e = ShotEvidence()
        for i in 0..<900 {
            e.append([Int](repeating: i == 30 || i == 31 ? 255 : 0, count: 16), at: Double(i) / 30)
        }
        e.finish()
        XCTAssertEqual(e.scanned, 900)
        XCTAssertEqual(e.cues.map(\.kind), [.accent])
        let targets = e.targets(in: 0...30, count: 9)
        XCTAssertEqual(targets.count, 9)
        XCTAssertEqual(targets, targets.sorted())
        for i in [29, 30, 32] { XCTAssertTrue(targets.contains(Double(i) / 30)) }
    }

    func testSamePaletteReverseAndRetime() {
        var e = ShotEvidence()
        for i in 0...50 { e.append(i < 25 ? [0,255] : [255,0], at: Double(i) / 25) }
        e.finish()
        XCTAssertEqual(e.cues.map(\.kind), [.cut])
        var p = Project.new(name: "Cue", width: 320, height: 240, fps: 30)
        var clip = p.makeLayer(name: "Sample", content: .video(fileName: "a.mov", pixelWidth: 320, pixelHeight: 240, hasAudio: false), size: Vec2(320,240))
        clip.inPoint = 4
        clip.outPoint = 5
        clip.speed = 2
        XCTAssertEqual(e.markers(for: clip, fps: p.fps).map(\.time), [0.5])
        clip.sourceStart = 2
        clip.speed = -2
        XCTAssertEqual(e.markers(for: clip, fps: p.fps).map(\.time), [16.0/30.0])
    }

    func testCanceledIntervalsAndRepeatedSamples() {
        var e = ShotEvidence()
        e.append([], at: 0)
        e.append([1], at: 0)
        e.append([255], at: 0)
        e.append([255], at: .nan)
        e.append([2], at: 1.01)
        e.finish()
        XCTAssertEqual(e.scanned, 2)
        XCTAssertTrue(e.cues.isEmpty)
        XCTAssertEqual(e.targets(in: 0...2, count: 3), [0,1,2])
    }
}

extension ProWorkspaceTests {
    func testSmallGlyphMotionIsSampledWithoutTurningItIntoACut() {
        var e = ShotEvidence()
        for i in 0..<120 {
            var v = [Int](repeating: 32,count:576)
            if i >= 22 {
                for y in 0..<3 { for x in 0..<4 { v[y*32+x] = 255 } }
            }
            e.append(v,at:Double(i)/30)
        }
        e.finish()
        XCTAssertTrue(e.cues.isEmpty)
        let times = e.targets(in:0...3.97,count:6)
        XCTAssertEqual(times.last,3.97)
        XCTAssertTrue(times.contains(22.0/30))
        XCTAssertEqual(times.count,6)
    }
}
