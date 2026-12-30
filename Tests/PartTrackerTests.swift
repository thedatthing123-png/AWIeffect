import CoreGraphics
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

    func testSimilarSilhouetteVetoUsesOnlyInteriorAndPermitsExposureOrRecovery() throws {
        func sample(_ r: UInt8, _ g: UInt8, _ b: UInt8) throws -> PartAppearance {
            let pixels = Array(repeating: [r,g,b,UInt8(255)], count: 768).flatMap { $0 }
            return try XCTUnwrap(PartAppearance(rgba: pixels) { _,_ in true })
        }
        let base = try sample(135, 12, 18), bright = try sample(217, 95, 89)
        let other = try sample(20, 80, 183)
        XCTAssertFalse(bright.conflicts(last: base, anchor: base))
        XCTAssertTrue(other.conflicts(last: bright, anchor: base))
        XCTAssertFalse(bright.conflicts(last: other, anchor: base))
        XCTAssertFalse(other.conflicts(last: nil, anchor: base))
        let dark = try sample(10, 10, 10), white = try sample(235, 235, 235)
        XCTAssertTrue(white.conflicts(last: dark, anchor: dark))
        let pixels = [UInt8](repeating: 255, count: 768*4)
        XCTAssertNil(PartAppearance(rgba: pixels) { x,y in x < 3 && y < 4 })
        let img = try image(0.5)
        let box = CGRect(x: 0.3, y: 0.2, width: 0.3, height: 0.5)
        XCTAssertNotNil(PartTracker.appearance(img, box: box, shape: IndexSet(integersIn: 0..<(48*48))))
        XCTAssertNil(PartTracker.appearance(img, box: box, shape: []))
    }

    private func image(_ level: CGFloat) throws -> CGImage {
        let context = try XCTUnwrap(CGContext(data: nil, width: 160, height: 90, bitsPerComponent: 8,
                                               bytesPerRow: 640, space: CGColorSpaceCreateDeviceRGB(),
                                               bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(red: level, green: level, blue: level, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 160, height: 90))
        return try XCTUnwrap(context.makeImage())
    }

    func testCutStopsBeforeRunningPredictorEvenForMatchingSilhouettes() throws {
        let job = try request(14)
        let dark = try image(0.12), light = try image(0.88)
        var predicted = [Int]()
        let result = try job.trackScenes(progress: { _ in }, image: { $0 >= 8 ? light : dark }) { f, _ in
            predicted.append(f)
            return job.anchor
        }
        XCTAssertEqual(predicted, [6, 7])
        XCTAssertEqual(result.written, [7])
        XCTAssertEqual(result.skipped, [8, 9])
    }

    func testFlashCanRecoverButCannotCrossOrReplaceForwardLockedFrame() throws {
        let job = try request(14, locked: [6, 10])
        let dark = try image(0.12), light = try image(0.88)
        var read = [Int]()
        let result = try job.trackScenes(progress: { _ in }, image: { f in
            read.append(f)
            return f == 8 ? light : dark
        }) { _, _ in job.anchor }
        XCTAssertEqual(read, [6, 7, 8, 9])
        XCTAssertEqual(result.written, [7, 9])
        XCTAssertEqual(result.skipped, [8])
        for f in [6, 8, 10] {
            let file = job.destination.appendingPathComponent(CutoutBake.fileName(result.id, frame: f))
            XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        }
    }

    func testSimilarPaletteOrLowContrastDoNotTriggerSceneChange() {
        func shot(_ values: [UInt8]) -> PartTracker.Shot {
            PartTracker.Shot(rgba: values.flatMap { [$0, $0, $0, 255] })
        }
        // Moving a bright subject onto the opposite half changes every pixel.
        XCTAssertFalse(shot([240, 240, 8, 8]).isCut(from: shot([8, 8, 240, 240])))
        // A small exposure step can push every pixel into another palette bin.
        XCTAssertFalse(shot([124, 124]).isCut(from: shot([130, 130])))
    }

    func testAdjacentLocksStopBothDirectionsBeforePrediction() throws {
        for end in [0, 14] {
            let job = try request(end, locked: [5, 6, 7])
            var visits = [Int]()
            let result = try job.trackFrames(progress: { _ in }) { frame in
                visits.append(frame)
                return job.anchor
            }
            XCTAssertEqual(visits, [6])
            XCTAssertTrue(result.written.isEmpty)
            XCTAssertTrue(result.skipped.isEmpty)
        }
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
