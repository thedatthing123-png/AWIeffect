import XCTest
@testable import AWIeffect

final class PartTrackerTests: XCTestCase {
    private func request(_ end: Int, locked: Set<Int> = [6]) throws -> PartTracker {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        let seed = CutoutGuide(box: CGRect(x: 0.2, y: 0.3, width: 0.4, height: 0.5),
                               marks: [.init(x: 0.3, y: 0.55, exclude: false),
                                       .init(x: 0.5, y: 0.4, exclude: true)], partSelection: true)
        return PartTracker(source: directory.appendingPathComponent("unused.mov"), destination: directory,
                           seed: seed, anchor: .filled(72, 48, 255), rate: 30, start: 6, end: end,
                           edges: .original, locked: locked)
    }

    func testPromptTransportRelativeToTheTrackedRegion() throws {
        let seed = try request(8).seed
        let box = CGRect(x: 0.5, y: 0.1, width: 0.32, height: 0.6)
        let moved = try XCTUnwrap(PartTracker.transported(seed, to: box))
        XCTAssertEqual(moved.marks[0].x, 0.58, accuracy: 1e-7)
        XCTAssertEqual(moved.marks[0].y, 0.4, accuracy: 1e-7)
        XCTAssertEqual(moved.marks[1].x, 0.74, accuracy: 1e-7)
        XCTAssertTrue(moved.marks[1].exclude)
        XCTAssertNil(PartTracker.transported(seed, to: CGRect(x: 0, y: 0, width: 0.1, height: 0.6)))
        XCTAssertNil(PartTracker.transported(seed, to: .null))
    }

    func testMovingSilhouetteTracksItsOwnPartAndRejectsDrift() {
        var matte = MatteFrame.filled(96, 48, 0)
        for y in 0..<48 { for x in 0..<24 { matte.bytes[y*96+x] = 255; matte.bytes[y*96+x+48] = 255 } }
        let left = PartTracker.silhouette(matte, in: CGRect(x: 0, y: 0, width: 0.5, height: 1))
        let right = PartTracker.silhouette(matte, in: CGRect(x: 0.5, y: 0, width: 0.5, height: 1))
        let other = PartTracker.silhouette(matte, in: CGRect(x: 0.25, y: 0, width: 0.5, height: 1))
        XCTAssertTrue(PartTracker.agrees(right, with: left, seed: left))
        XCTAssertFalse(PartTracker.agrees(other, with: other, seed: left))
        XCTAssertFalse(PartTracker.agrees([], with: left, seed: left))
    }

    func testBackwardsPassCannotOverwriteAnchorOrCrossHandEdits() throws {
        let job = try request(0, locked: [6, 2])
        var visits = [Int]()
        let result = try job.trackFrames(progress: { _ in }) { frame in
            visits.append(frame)
            return frame == 4 ? nil : job.anchor
        }
        XCTAssertEqual(visits, [6, 5, 4, 3])
        XCTAssertEqual(result.skipped, [4])
        XCTAssertEqual(result.written, [3, 5])
        result.adopt()
        for f in 0...6 {
            let url = job.destination.appendingPathComponent(CutoutBake.fileName(result.id, frame: f))
            XCTAssertEqual(CutoutBake.load(url), f == 3 || f == 5 ? job.anchor : nil)
        }
    }

    func testAbortRollsBackOnlyThisPassAndTwoMissesEndIt() async throws {
        let job = try request(14)
        let earlier = job.destination.appendingPathComponent(CutoutBake.fileName("prior", frame: 7))
        try CutoutBake.save(job.anchor, to: earlier)
        var visits = [Int]()
        var pending: PartTrackResult? = try job.trackFrames(progress: { _ in }) { f in
            visits.append(f)
            return f > 7 ? nil : job.anchor
        }
        XCTAssertEqual(visits, [6, 7, 8, 9])
        XCTAssertEqual(pending?.skipped, Set([8, 9]))
        let id = try XCTUnwrap(pending?.id)
        let draft = job.destination.appendingPathComponent(CutoutBake.fileName(id, frame: 7))
        XCTAssertEqual(CutoutBake.load(draft), job.anchor)
        pending = nil
        for _ in 0..<100 where FileManager.default.fileExists(atPath: draft.path) {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: draft.path))
        XCTAssertEqual(CutoutBake.load(earlier), job.anchor)
    }
}
