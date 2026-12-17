import XCTest
import CoreML
@testable import AWIeffect

final class MobileSubjectTests: XCTestCase {
    private func inputs() throws -> MLMultiArray {
        let logits = try MLMultiArray(shape: [1,3,256,256], dataType: .float32)
        let raw = logits.dataPointer.assumingMemoryBound(to: Float.self)
        for y in 0..<256 {
            for x in 0..<256 {
                let i = y*256+x
                raw[i] = 4
                raw[i+65536] = x < 64 ? 4 : -4
                raw[i+131072] = y < 64 ? 4 : -4
            }
        }
        return logits
    }

    func testExclusionOutranksModelScoreAndPortraitPaddingIsRemoved() throws {
        let guide = CutoutGuide(box: CGRect(x: 0, y: 0, width: 1, height: 1),
                                marks: [.init(x: 0.4, y: 0.6, exclude: false), .init(x: 0.7, y: 0.6, exclude: true)])
        let a = try MobileSubjectPredictor.select(logits: inputs(), scores: [1, 0.3, 0.9],
                                                  guide: guide, width: 100, height: 200)
        XCTAssertEqual(a.bytes[199*100+49], 255)
        XCTAssertEqual(a.bytes[50], 0)
        XCTAssertEqual(a.bytes.filter { $0 > 127 }.count, 10000)
        let fit = MobileSubjectPredictor.Fit(width: 301, height: 743)
        XCTAssertEqual(fit.w, 415)
        XCTAssertEqual(fit.h, 1024)
    }

    func testArtStudioCropRoundTripPreservesTopAndBottomAndBoundsEdits() throws {
        XCTAssertNil(PartSelectionWindow(SIMD2(-20, 4), SIMD2(-1, 16), width: 300, height: 160))
        let window = try XCTUnwrap(PartSelectionWindow(SIMD2(90, 45), SIMD2(40, 5), width: 300, height: 160))
        XCTAssertEqual(window.rect.minY, 0)
        XCTAssertTrue(window.guide.box.contains(CGPoint(x: window.guide.box.midX, y: window.guide.box.midY)))
        let w = Int(window.rect.width), h = Int(window.rect.height)
        var matte = MatteFrame.filled(w, h, 255)
        for y in 20..<h { for x in 0..<w { matte.bytes[y*w+x] = 0 } }
        let placed = try window.placed(matte)
        XCTAssertEqual(placed[10*300+55], 255)
        XCTAssertEqual(placed[30*300+55], 0)
        XCTAssertEqual(placed[10*300+39], 0)
        XCTAssertEqual(placed[10*300+90], 0)
        XCTAssertEqual(placed.filter { $0 > 127 }.count, 50*15)
    }

    func testChoicesHonorEveryTapAndRemoveDuplicatesAfterClipping() throws {
        var guide = CutoutGuide(box: CGRect(x: 0, y: 0, width: 1, height: 1),
                                marks: [.init(x: 0.1, y: 0.1, exclude: false)], target: .whole)
        let logits = try inputs()
        func choices() throws -> MobileSubjectPredictor.Choices {
            try MobileSubjectPredictor.Choices(logits: logits, scores: [1, 0.3, 0.9], guide: guide,
                                               width: 256, height: 256).distinct()
        }
        let all = try choices()
        XCTAssertEqual(all.order, [0, 2, 1])
        XCTAssertEqual(try all.matte(at: 1).bytes[10*256+200], 255)
        XCTAssertEqual(try all.matte(at: 2).bytes[10*256+200], 0)
        XCTAssertThrowsError(try all.matte(at: 3))
        guide.marks.append(.init(x: 0.8, y: 0.8, exclude: true))
        XCTAssertEqual(try choices().order, [2, 1])
        guide.marks.removeLast()
        guide.box = CGRect(x: 0, y: 0, width: 0.2, height: 0.2)
        guide.target = .inside
        XCTAssertEqual(try choices().order, [0])
        XCTAssertEqual(try all.matte(at: 0).bytes.last, 255)
    }

    func testPartPropagationFollowsChosenShapeAcrossReorderedPredictions() throws {
        let guide = CutoutGuide(box: CGRect(x: 0, y: 0, width: 1, height: 1),
                                marks: [.init(x: 0.1, y: 0.1, exclude: false)], partSelection: true)
        for size in [(256,256), (443,301), (115,287)] {
            let first = try MobileSubjectPredictor.Choices(logits: inputs(), scores: [1, 0.5, 0.8], guide: guide,
                                                           width: size.0, height: size.1)
            let chosen = PartTracker.silhouette(try first.matte(at: 2), in: guide.box)
            XCTAssertEqual(try first.silhouette(at: 2), chosen)
            let next = try MobileSubjectPredictor.Choices(logits: inputs(), scores: [1, 0.7, 0.5], guide: guide,
                                                          width: size.0, height: size.1)
            let index = try PartTracker.matchingChoice(next, last: chosen, seed: chosen)
            XCTAssertEqual(index, 1)
            XCTAssertEqual(try next.silhouette(at: index), chosen)
        }
    }

    func testWidePlateAndContradictoryPrompts() throws {
        var guide = CutoutGuide(box: CGRect(x: 0, y: 0, width: 1, height: 1),
                                marks: [.init(x: 0.8, y: 0.4, exclude: false), .init(x: 0.8, y: 0.7, exclude: true)])
        let values = try inputs()
        let a = try MobileSubjectPredictor.select(logits: values, scores: [1,1,0.2],
                                                  guide: guide, width: 200, height: 100)
        XCTAssertEqual(a.bytes[49*200+199], 255)
        XCTAssertEqual(a.bytes[50*200], 0)
        guide.marks.append(.init(x: 0.8, y: 0.4, exclude: true))
        XCTAssertThrowsError(try MobileSubjectPredictor.select(logits: values, scores: [1,1,1],
                                                               guide: guide, width: 200, height: 100))
    }

    func testOldGuideStaysOnSubjectAndPartChoiceSurvivesRetargetAndSave() throws {
        var guide = CutoutGuide(box: CGRect(x: 0, y: 0, width: 1, height: 1))
        let old = try JSONEncoder().encode(guide)
        XCTAssertFalse(String(decoding: old, as: UTF8.self).contains("partSelection"))
        XCTAssertNil(try JSONDecoder().decode(CutoutGuide.self, from: old).partSelection)
        guide.partSelection = true
        let saved = try JSONEncoder().encode(guide.reframed(to: CGRect(x: 0, y: 0, width: 0.8, height: 0.5)))
        XCTAssertEqual(try JSONDecoder().decode(CutoutGuide.self, from: saved).partSelection, true)
    }
}
