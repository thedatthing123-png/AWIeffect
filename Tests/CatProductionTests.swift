import XCTest
@testable import AWIeffect

final class CatProductionTests: XCTestCase {
    func testBundledGuideResolvesNewAndExistingArtChapters() {
        for heading in ["Study 07 Music app and selection", "Production direction and visual judgment",
                        "Source-faithful cutout and redraw", "Moving subject cutout and rotoscope review",
                        "Reconstructing reference artwork and illustration", "Hair flow, bend, wave, puppet, spring and physics"] {
            let page = AssistantEditingKnowledge.chapter(heading, offset: 0)
            XCTAssertTrue(page.hasPrefix(heading + "\n"), "Missing chapter: \(heading)")
            XCTAssertGreaterThan(page.count, heading.count + 40)
        }
    }

    func testAudioWindowsCoverLongRangesAndShortTails() throws {
        for duration in [0.1, 44.99, 45, 45.01, 90.002, 180.5, 3600.01] {
            let span = try XCTUnwrap(AudioReviewSpan(start: 0, end: nil, duration: duration))
            var cursor = 0.0
            while cursor < duration {
                let next = span.next(after: cursor)
                XCTAssertGreaterThan(next, cursor)
                XCTAssertLessThanOrEqual(next - cursor, 45.001)
                cursor = next
            }
            XCTAssertEqual(cursor, duration)
        }
        XCTAssertNil(AudioReviewSpan(start: -1, end: nil, duration: 60))
        XCTAssertNil(AudioReviewSpan(start: 5, end: 5, duration: 60))
        XCTAssertNil(AudioReviewSpan(start: 0, end: .infinity, duration: 60))
        XCTAssertEqual(AudioReviewSpan(start: 10, end: 15, duration: 100)?.next(after: 10), 15)
    }

    func testCutReviewAtBoundaryAndCenter() {
        for fps in [24.0, 29.97, 60] {
            for time in [0.0, 0.5, 2] {
                let times = AssistantCutReview.times(at: time, duration: 2, fps: fps)
                XCTAssertEqual(Array(Set(times)).sorted(), times)
                XCTAssertTrue((1...8).contains(times.count))
                XCTAssertTrue(times.allSatisfy { $0 >= 0 && $0 <= 2 - 1 / fps })
            }
        }
        XCTAssertEqual(AssistantCutReview.times(at: 1, duration: 2, fps: 60).map { Int(($0 * 60).rounded()) },
                       [52, 57, 58, 59, 60, 61, 62, 68])
    }

    func testLevelsAndCancellation() {
        let quiet = AudioBandReview.measure(samples: Array(repeating: 0, count: 720000), rate: 16000)
        XCTAssertEqual(quiet.count, 120)
        XCTAssertTrue(quiet.allSatisfy { $0.peak == 0 && $0.middle == 0 })
        XCTAssertTrue(AudioBandReview.measure(samples: [1], rate: 16000, cancelled: { true }).isEmpty)
        for period in [256, 16, 4] {
            let samples: [Float] = (0..<16000).map { $0 % period < period / 2 ? 1 : -1 }
            let rows = AudioBandReview.measure(samples: samples, rate: 16000)
            guard rows.count > 10 else { return XCTFail("Missing audio buckets") }
            let row = rows[10]
            let strongest = max(row.bass, row.middle, row.high)
            XCTAssertEqual(strongest, period == 256 ? row.bass : period == 16 ? row.middle : row.high)
        }
    }

    func testBudgetDoesNotPenalizeHealthyThirtyFPS() {
        var heavy = 0
        for _ in 0..<6 {
            XCTAssertEqual(PlaybackBudget.adjusted(0.5, cost: 0.025, fps: 30, hot: false, heavy: &heavy), 0.5)
        }
        for _ in 0..<2 {
            XCTAssertEqual(PlaybackBudget.adjusted(0.5, cost: 0.025, fps: 60, hot: false, heavy: &heavy), 0.5)
        }
        XCTAssertLessThan(PlaybackBudget.adjusted(0.5, cost: 0.025, fps: 60, hot: false, heavy: &heavy), 0.5)
        XCTAssertEqual(PlaybackBudget.adjusted(0.5, cost: 0.001, fps: 60, hot: true, heavy: &heavy), 0.35)
    }

    func testPinnedBriefSurvivesCompactionAndRoundTrip() throws {
        var chat = AssistantThread()
        let brief = AssistantMessage(role: "user", text: "Keep the pen line.")
        chat.messages = [brief]
        chat.pinnedBriefID = brief.id
        XCTAssertEqual(chat.contextMessages.count, 1)
        chat.compactedCount = 1
        let copy = try JSONDecoder().decode(AssistantThread.self, from: JSONEncoder().encode(chat))
        XCTAssertEqual(copy.contextMessages.first?.id, brief.id)
        chat.messages.removeAll()
        XCTAssertTrue(chat.contextMessages.isEmpty)
    }

    @MainActor
    func testVisualReviewOnlyForChangedArtwork() {
        let base = Project.new(name: "Review", width: 640, height: 640, fps: 30)
        var edited = base
        var layer = edited.makeLayer(name: "Card", content: .solid, size: Vec2(100, 100))
        layer.inPoint = 0.5
        layer.outPoint = 1
        edited.layers.append(layer)
        XCTAssertEqual(AssistantEditor.changedVisualRange(before: base, after: edited), 0.5...(1 - 1.0 / 30))
        XCTAssertNil(AssistantEditor.changedVisualRange(before: edited, after: edited))
        edited.layers[0].isVisible = false
        XCTAssertNil(AssistantEditor.changedVisualRange(before: base, after: edited))
    }
}
