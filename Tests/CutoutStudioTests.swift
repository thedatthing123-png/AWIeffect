import XCTest
import UIKit
import Metal
@testable import AWIeffect

final class CutoutStudioTests: XCTestCase {
    private func tempFile() -> URL { FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString) }

    func testInspectEdgesFindsTheSameUncertainRegionWhenInverted() throws {
        var mask = MatteFrame.filled(64, 64, 0)
        let source = try XCTUnwrap(mask.image()?.cgImage)
        let clean = try XCTUnwrap(CutoutProof(image: source, matte: mask, inverted: false, frame: 3))
        XCTAssertTrue(clean.patches.isEmpty)
        for y in 40..<48 { for x in 24..<31 { mask.bytes[y*64+x] = 107 } }
        let proof = try XCTUnwrap(CutoutProof(image: source, matte: mask, inverted: false, frame: 3))
        let inv = try XCTUnwrap(CutoutProof(image: source, matte: mask, inverted: true, frame: 3))
        XCTAssertEqual(proof.patches, inv.patches)
        XCTAssertEqual(proof.patches.count, 1)
        let patch = try XCTUnwrap(proof.patches.first)
        XCTAssertEqual(patch.x, 27.0/64, accuracy: 0.01)
        XCTAssertEqual(patch.y, 43.5/64, accuracy: 0.01)
        XCTAssertEqual(mask.bytes[41*64+29], 107)
        mask.bytes.removeLast()
        XCTAssertNil(CutoutProof(image: source, matte: mask, inverted: false, frame: 3))
    }

    func testGuidedBoxHonorsTapsAndRejectsMissesConflictsAndPaddedRows() {
        let labels: [UInt8] = [1,1,1,1,0,2,9,9, 1,1,1,1,0,2,9,9]
        typealias Mark = BoxedSubject.Mark
        let tap = Mark(x: 0.93, y: 0.7, exclude: false)
        let omit = Mark(x: 0.4, y: 0.1, exclude: true)
        func pick(_ marks: [Mark], _ right: Int = 6) -> Int? {
            labels.withUnsafeBufferPointer {
                BoxedSubject.select($0, width: 6, height: 2, stride: 8, left: 0, top: 0,
                                    right: right, bottom: 2, marks: marks)
            }
        }
        XCTAssertEqual(pick([]), 1)
        XCTAssertEqual(pick([tap]), 2)
        XCTAssertEqual(pick([omit]), 2)
        XCTAssertEqual(pick([tap, omit]), 2)
        XCTAssertNil(pick([tap, Mark(x: 0.98, y: 0.1, exclude: true)]))
        XCTAssertNil(pick([tap, Mark(x: 0.2, y: 0.1, exclude: false)]))
        XCTAssertNil(pick([Mark(x: 0.7, y: 0.5, exclude: false)]))
        XCTAssertNil(pick([Mark(x: .infinity, y: 0.5, exclude: false)]))
        XCTAssertNil(pick([tap], 5))
        XCTAssertNil(pick(Array(repeating: tap, count: 9)))
    }

    func testGuideWholeMarginAndBoxOnlyKeepTheSameInstanceAtDifferentExtents() throws {
        let box = CGRect(x: 0.25, y: 0.25, width: 0.5, height: 0.5)
        var source = MatteFrame.filled(16, 8, 191)
        source.bytes[2*16+4] = 73
        source.bytes[4*16+7] = 0
        let legacy = try JSONDecoder().decode(CutoutGuide.self, from: JSONEncoder().encode(CutoutGuide(box: box)))
        XCTAssertNil(legacy.target)
        var padded = source
        XCTAssertTrue(legacy.applyBounds(to: &padded))
        XCTAssertEqual(padded.bytes[3*16+3], 191)
        XCTAssertEqual(padded.bytes[3*16+1], 0)
        var whole = source
        XCTAssertTrue(CutoutGuide(box: box, target: .whole).applyBounds(to: &whole))
        XCTAssertEqual(whole, source)
        var cropped = source
        let guide = CutoutGuide(box: box, target: .inside)
        XCTAssertEqual(try JSONDecoder().decode(CutoutGuide.self, from: JSONEncoder().encode(guide)), guide)
        XCTAssertTrue(guide.applyBounds(to: &cropped))
        for i in cropped.bytes.indices {
            let inside = (4..<12).contains(i%16) && (2..<6).contains(i/16)
            XCTAssertEqual(cropped.bytes[i], inside ? source.bytes[i] : 0)
        }
        var miss = MatteFrame.filled(16, 8, 0)
        miss.bytes[0] = 255
        XCTAssertFalse(CutoutGuide(box: box, target: .whole).applyBounds(to: &miss))
    }

    @MainActor func testRetargetRevealsOriginalKeepsOnlyInteriorMarksAndCanCancel() throws {
        let root = tempFile()
        defer { try? FileManager.default.removeItem(at: root) }
        let guide = CutoutGuide(box: CGRect(x: 0, y: 0, width: 1, height: 1), marks: [
            .init(x: 0.2, y: 0.3, exclude: false), .init(x: 0.7, y: 0.7, exclude: true)
        ], target: .whole)
        var saved = CutoutSettings(mode: .object)
        saved.manualOnly = true
        saved.manualFrames = [0]
        saved.guides = ["0": guide]
        saved.bakeOverrides = ["0": "edited"]
        var project = Project.new(name: "Retarget", width: 64, height: 64, fps: 30, duration: 1)
        var layer = project.makeLayer(name: "Image", content: .image(fileName: "missing.png", pixelWidth: 64,
                                                                     pixelHeight: 64), size: Vec2(64,64))
        layer.cutout = saved
        project.layers = [layer]
        let state = EditorState(project: project, store: ProjectStore(root: root))
        state.select(layer.id)
        let model = CutoutStudioModel(state: state, layer: layer, url: state.mediaURL("missing.png"))
        defer { model.finish() }
        model.tool = .guide
        model.excluding = true
        model.beginRetarget()
        XCTAssertTrue(model.retargeting)
        XCTAssertFalse(model.reviewAvailable)
        XCTAssertNil(state.cutoutDisplayProject(state.project).layers.first?.cutout)
        XCTAssertEqual(state.selectedLayer?.cutout, saved)
        model.drawGuide(CGRect(x: 0.1, y: 0.1, width: 0.4, height: 0.4))
        XCTAssertEqual(model.guide?.marks, [guide.marks[0]])
        XCTAssertEqual(model.guide?.target, .whole)
        model.setGuideTarget(.inside)
        XCTAssertEqual(model.guide?.target, .inside)
        model.endRetarget(cancel: true)
        XCTAssertTrue(model.excluding)
        XCTAssertEqual(model.guide, guide)
        XCTAssertNil(state.cutoutPeekOriginal)
        XCTAssertEqual(state.cutoutDisplayProject(state.project).layers.first?.cutout, saved)
        model.beginRetarget()
        model.tool = .brush
        XCTAssertFalse(model.retargeting)
        XCTAssertNil(state.cutoutPeekOriginal)
        XCTAssertNil(state.cutoutPreview)
        XCTAssertEqual(state.selectedLayer?.cutout, saved)
    }

    @MainActor func testGuidedPromptsReopenPerFrameAndUnappliedChangesStayLocal() throws {
        let root = tempFile()
        defer { try? FileManager.default.removeItem(at: root) }
        let box = CGRect(x: 0.1, y: 0.1, width: 0.75, height: 0.7)
        let guide = CutoutGuide(box: box, marks: [.init(x: 0.45, y: 0.5, exclude: false)])
        var saved = CutoutSettings(mode: .object)
        saved.guides = ["0":guide]
        saved.manualOnly = true
        let reopened = try JSONDecoder().decode(CutoutSettings.self, from: JSONEncoder().encode(saved))
        XCTAssertEqual(reopened.guides?["0"], guide)
        XCTAssertNil(reopened.guides?["1"])
        var project = Project.new(name: "Guide", width: 64, height: 64, fps: 30, duration: 1)
        var layer = project.makeLayer(name: "Image", content: .image(fileName: "missing.png", pixelWidth: 64,
                                                                     pixelHeight: 64), size: Vec2(64,64))
        layer.cutout = reopened
        project.layers = [layer]
        let state = EditorState(project: project, store: ProjectStore(root: root))
        state.select(layer.id)
        let model = CutoutStudioModel(state: state, layer: layer, url: state.mediaURL("missing.png"))
        defer { model.finish() }
        model.tool = .guide
        XCTAssertEqual(model.guide, guide)
        model.excluding = true
        model.markGuide(CGPoint(x: 0.65, y: 0.4))
        XCTAssertEqual(model.guide?.marks.last?.exclude, true)
        model.undoGuideMark()
        XCTAssertEqual(model.guide, guide)
        model.drawGuide(CGRect(x: 0, y: 0, width: 0.5, height: 0.5))
        XCTAssertEqual(model.guide?.marks.count, 0)
        model.tool = .brush
        XCTAssertNil(model.guide)
        XCTAssertEqual(state.selectedLayer?.cutout, reopened)
        XCTAssertNil(state.cutoutPreview)
    }

    func testSmartCutProtectsLastVisiblePartButAllowsDeliberateManualErase() throws {
        let n = 32
        var part = MatteFrame.filled(n, n, 0)
        for y in 14...17 { for x in 14...17 { part.bytes[y*n+x] = 255 } }
        let paper = [UInt8](repeating: 255, count: n*n*4)
        let cut = CutoutStroke(points: [Vec2(0.5,0.5)], radius: 0.2, subtract: true, smart: true, localReach: true)
        for inverted in [false,true] {
            var source = part
            if inverted { source.bytes = source.bytes.map { 255 - $0 } }
            XCTAssertNil(source.corrected(cut, source: paper, inverted: inverted, protectSubject: true))
            XCTAssertNil(source.corrected(cut, source: nil, inverted: inverted, protectSubject: true))
            let erased = try XCTUnwrap(source.corrected(cut, source: nil, inverted: inverted, protectSubject: false))
            XCTAssertFalse(erased.containsSubject(inverted: inverted))
            XCTAssertTrue(source.containsSubject(inverted: inverted))
        }
    }

    func testInvertedKeepAndCutMatchDisplayedBrushFootprint() throws {
        let n = 64
        let color = [UInt8](repeating: 80, count: n*n*4)
        for subtract in [false,true] {
            let stroke = CutoutStroke(points: [Vec2(0.45,0.3)], radius: 0.09, subtract: subtract, smart: true, localReach: true)
            let normal = MatteFrame.filled(n, n, subtract ? 255 : 0)
            let negative = MatteFrame.filled(n, n, subtract ? 0 : 255)
            let a = try XCTUnwrap(normal.corrected(stroke, source: color, inverted: false, protectSubject: true))
            let b = try XCTUnwrap(negative.corrected(stroke, source: color, inverted: true, protectSubject: true))
            XCTAssertNotEqual(a.bytes, normal.bytes)
            XCTAssertEqual(a.bytes, b.bytes.map { 255 - $0 })
        }
    }

    func testManualClipResetsOnlyExplicitFramesAfterReopen() throws {
        var s = CutoutSettings(mode: .drawn)
        s.manualOnly = true
        s.bakeOverrides = ["6":"fixed", "7":""]
        let reopened = try JSONDecoder().decode(CutoutSettings.self, from: JSONEncoder().encode(s))
        XCTAssertFalse(reopened.usesLiveMask(at: 6))
        XCTAssertTrue(reopened.usesLiveMask(at: 7))
        XCTAssertFalse(reopened.usesLiveMask(at: 8))
        XCTAssertTrue(CutoutSettings().usesLiveMask(at: 8))
    }

    @MainActor func testResetDoesNotEnableAutomaticForEntireManualClipAndUndoRetainsEdits() throws {
        let root = tempFile()
        defer { try? FileManager.default.removeItem(at: root) }
        var p = Project.new(name: "Frame fix", width: 64, height: 64, fps: 30, duration: 1)
        var layer = p.makeLayer(name: "Video", content: .video(fileName: "missing.mov", pixelWidth: 64,
                                                               pixelHeight: 64, hasAudio: false), size: Vec2(64, 64))
        var saved = CutoutSettings(mode: .object)
        saved.bakeID = "base"; saved.bakeRate = 30; saved.manualOnly = true
        saved.manualFrames = [0, 1]; saved.bakeOverrides = ["0":"first", "1":"second"]
        layer.cutout = saved
        p.layers = [layer]
        let state = EditorState(project: p, store: ProjectStore(root: root))
        state.select(layer.id)
        let model = CutoutStudioModel(state: state, layer: layer, url: state.mediaURL("missing.mov"))
        defer { model.finish() }
        model.autoProgress = 0.5
        model.resetFrame()
        XCTAssertEqual(state.selectedLayer?.cutout, saved)
        model.autoProgress = nil
        model.resetFrame()
        let current = try XCTUnwrap(state.selectedLayer?.cutout)
        XCTAssertEqual(current.manualFrames, [1])
        XCTAssertEqual(current.bakeOverrides, ["0":"", "1":"second"])
        XCTAssertTrue(current.usesLiveMask(at: 0))
        XCTAssertFalse(current.usesLiveMask(at: 2))
        model.undoLast()
        XCTAssertEqual(state.selectedLayer?.cutout, saved)
    }

    func testSmartRemoveFollowsCurvedStrokeAndRespectsEditOrder() {
        let w = 100, h = 80
        let paper = [UInt8](repeating: 255, count: w*h*4)
        let keep = CutoutStroke(points: [Vec2(0.2,0.2)], radius: 0.05, subtract: false)
        let cut = CutoutStroke(points: [Vec2(0.2,0.2),Vec2(0.8,0.2),Vec2(0.8,0.8)],
                               radius: 0.04, subtract: true, smart: true, localReach: true)
        var alpha = [UInt8](repeating: 255, count: w*h)
        CutoutEngine.applyCorrections([keep,cut], source: paper, into: &alpha, w: w, h: h)
        XCTAssertEqual(alpha[16*w+20], 0)
        XCTAssertEqual(alpha[16*w+44], 0)
        XCTAssertEqual(alpha[40*w+80], 0)
        XCTAssertEqual(alpha[40*w+50], 255, "the unpainted middle of the L stays intact")
        XCTAssertEqual(alpha[22*w+50], 255, "uniform colors cannot pull a small removal across a face")
        CutoutEngine.applyCorrections([cut,keep], source: paper, into: &alpha, w: w, h: h)
        XCTAssertEqual(alpha[16*w+20], 255)
        CutoutEngine.applyCorrections([cut], source: nil, into: &alpha, w: w, h: h)
        XCTAssertEqual(alpha[16*w+20], 0, "keep the manual correction if source decoding fails")
    }

    func testTemporalCleanupProtectsMovingThinStrokesAndLocalChanges() {
        func line(_ column: Int) -> MatteFrame {
            var result = MatteFrame.filled(24, 12, 0)
            for y in 1...10 { result.bytes[y*24+column] = 255 }
            return result
        }
        var moving = line(10)
        moving.bytes[7*24+19] = 255
        let result = CutoutBake.median(line(7), moving, line(13))
        XCTAssertEqual(result.bytes[5*24+10], 255)
        XCTAssertEqual(result.bytes[7*24+19], 0)
        XCTAssertEqual(result.bytes[5*24+7], 0)
        XCTAssertEqual(result.bytes[5*24+13], 0)
        let before = [UInt8](repeating: 80, count: 4096)
        var after = before
        for y in 8...11 { for x in 20...23 { after[64*y+x] = 100 } }
        XCTAssertFalse(CutoutBake.isHeldFrame(before, after))
    }

    func testSmartBrushKeepsTerminalDabOnRightBoundary() {
        let w = 80, h = 48
        let stroke = CutoutStroke(points: [Vec2(0.1, 0.5), Vec2(1, 0.5)], radius: 0.04, subtract: false)
        var alpha = [UInt8](repeating: 0, count: w * h)
        CutoutEngine.smartPaint([stroke], source: [UInt8](repeating: 0, count: w * h * 4),
                               into: &alpha, w: w, h: h)
        XCTAssertEqual(alpha[(h / 2) * w + w - 1], 255)
        XCTAssertEqual(alpha[w - 1], 0)
    }

    func testSoftDetailProtectsTranslucencyAndReopensSeparatelyFromInk() throws {
        var s = CutoutSettings()
        XCTAssertEqual(s.edgeMode, .original)
        s.refineIllustrationEdges = true
        XCTAssertEqual(s.edgeMode, .ink)
        s.edgeMode = .soft
        let copy = try JSONDecoder().decode(CutoutSettings.self, from: JSONEncoder().encode(s))
        XCTAssertEqual(copy.edgeMode, .soft)
        s.edgeMode = .original
        XCTAssertEqual(s, CutoutSettings())

        let ramp = (0..<256).map { UInt8($0) }
        let rgba = [UInt8](repeating: 170, count: 256 * 4)
        XCTAssertEqual(IllustrationEdgeModel.predict(ramp, rgba: rgba, width: 256,
                                                      height: 1, preserveSoft: true), ramp)
    }

    func testIllustrationEdgesRespectClassificationAndSharpMasks() {
        let w = 256, h = 5
        let rgba = [UInt8](repeating: 170, count: w*h*4)
        let ramp = (0..<(w*h)).map { UInt8($0 % w) }
        let result = IllustrationEdgeModel.predict(ramp, rgba: rgba, width: w, height: h)
        XCTAssertNotEqual(result, ramp)
        for i in ramp.indices {
            XCTAssertEqual(result[i] >= 128, ramp[i] >= 128)
            XCTAssertLessThanOrEqual(abs(Int(result[i]) - Int(ramp[i])), 59)
        }
        let sharp = ramp.map { $0 < 128 ? UInt8(0) : UInt8(255) }
        XCTAssertEqual(IllustrationEdgeModel.predict(sharp, rgba: rgba, width: w, height: h), sharp)
    }

    func testReviewFlagsOnlyMissesAndTentativeWritesAndSurvivesReopen() throws {
        var settings = CutoutSettings(mode: .object)
        settings.review = CutoutReview.completed(last: 5, locked: [0,3], written: [1,2,4], tentative: [2,3,5])
        XCTAssertEqual(settings.review?.frames, [2: .tentative, 5: .skipped])
        var decoded = try JSONDecoder().decode(CutoutSettings.self, from: JSONEncoder().encode(settings))
        XCTAssertEqual(decoded, settings)
        decoded.setReview(nil, at: 2)
        XCTAssertEqual(decoded.review?.frames, [5: .skipped])
        decoded.setReview(nil, at: 5)
        XCTAssertNil(decoded.review)
        XCTAssertNil(CutoutReview.completed(last: 2, locked: [1], written: [0,2], tentative: []))
        XCTAssertNil(try JSONDecoder().decode(CutoutSettings.self, from: JSONEncoder().encode(decoded)).review)
    }

    func testReviewArrowsRespectTrimSpeedHoldsRemapAndWrapInPlaybackOrder() {
        let review = CutoutReview(frames: [0: .skipped, 2: .tentative, 3: .skipped, 6: .skipped, 8: .skipped])
        func jump(_ time: Double, _ forward: Bool, _ sample: (Double) -> Double) -> Double? {
            review.destination(from: time, forward: forward, fps: 4, start: 0.25, end: 1,
                               rate: 4, last: 8, sourceTime: sample)
        }
        // Project frames at 0.25, 0.50 and 0.75 sample source 2, 4 and 6.
        XCTAssertEqual(jump(0.25, true) { 2 * $0 }, 0.75)
        XCTAssertEqual(jump(0.75, true) { 2 * $0 }, 0.25)
        XCTAssertEqual(jump(0.25, false) { 2 * $0 }, 0.75)
        XCTAssertEqual(jump(0, true) { 2 * $0 }, 0.25)
        XCTAssertEqual(jump(0.25, true) { 2 - 2 * $0 }, 0.75)
        XCTAssertEqual(jump(0.25, true) { $0 < 0.75 ? 0.5 : 0.75 }, 0.75)
        XCTAssertNil(jump(0.25, true) { _ in 0.5 })
        XCTAssertNil(jump(0.25, true) { _ in .nan })
        XCTAssertEqual(review.destination(from: 0, forward: true, fps: 100, start: 0.07, end: 1,
                                          rate: 24, last: 8, sourceTime: { 2 * $0 }), 0.07)
    }

    func testTentativeTrackCannotReplaceExistingMatteAndManualFramesStayLocked() {
        let url = tempFile()
        let job = CutoutBake.AutoJob(url: url, bakeID: "review", folder: { _ in url },
                                     box: CGRect(x: 0, y: 0, width: 1, height: 1), startFrame: 0,
                                     lastFrame: 3, rate: 30, mode: .object, locked: [1], existing: [1,2])
        XCTAssertFalse(job.canWrite(1, tentative: false))
        XCTAssertFalse(job.canWrite(1, tentative: true))
        XCTAssertFalse(job.canWrite(2, tentative: true))
        XCTAssertTrue(job.canWrite(2, tentative: false))
        XCTAssertTrue(job.canWrite(3, tentative: true))
    }

    @MainActor func testReviewLocksExistingFileWithoutChangingPixelsAndUndoRestoresFlag() throws {
        let root = tempFile()
        defer { try? FileManager.default.removeItem(at: root) }
        var project = Project.new(name: "Review", width: 64, height: 64, fps: 30, duration: 1)
        var layer = project.makeLayer(name: "Clip", content: .video(fileName: "missing.mov", pixelWidth: 64,
                                                                     pixelHeight: 64, hasAudio: false), size: Vec2(64,64))
        var saved = CutoutSettings(mode: .object)
        saved.bakeID = "base"; saved.bakeRate = 30; saved.manualOnly = true
        saved.bakeOverrides = ["0":"prior","1":"fixed"]
        saved.manualFrames = [1]
        saved.setReview(.tentative, at: 0)
        saved.setReview(.skipped, at: 2)
        layer.cutout = saved
        project.layers = [layer]
        let state = EditorState(project: project, store: ProjectStore(root: root))
        state.select(layer.id)
        let file = state.mediaURL(CutoutBake.fileName("prior", frame: 0))
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try CutoutBake.save(.filled(8,8,213), to: file)
        let data = try Data(contentsOf: file)
        let model = CutoutStudioModel(state: state, layer: layer, url: state.mediaURL("missing.mov"))
        defer { model.finish() }
        model.autoProgress = 0.5
        model.acceptReview()
        XCTAssertEqual(state.selectedLayer?.cutout, saved)
        model.autoProgress = nil
        model.acceptReview()
        let updated = try XCTUnwrap(state.selectedLayer?.cutout)
        XCTAssertEqual(updated.manualFrames, [1,0])
        XCTAssertEqual(updated.review?.frames, [2: .skipped])
        XCTAssertEqual(updated.bakeOverrides, saved.bakeOverrides)
        XCTAssertEqual(updated.bakeRevision, saved.bakeRevision)
        XCTAssertEqual(try Data(contentsOf: file), data)
        model.undoLast()
        XCTAssertEqual(state.selectedLayer?.cutout, saved)
        model.resetFrame()
        XCTAssertEqual(state.selectedLayer?.cutout?.review?.frames, [2: .skipped])
        model.undoLast()
        XCTAssertEqual(state.selectedLayer?.cutout, saved)
    }

    func testMissingOrInvalidStartFrameStopsBeforeScanningOrWriting() {
        let url = tempFile().appendingPathExtension("mov")
        var job = CutoutBake.AutoJob(url: url, bakeID: "missing", folder: { _ in
            XCTFail("Invalid seeds cannot create mattes")
            return url
        }, box: .zero, startFrame: 2, lastFrame: 5, rate: 30, mode: .object, locked: [2])
        for box in [CGRect.zero, CGRect(x: -0.1, y: 0, width: 0.2, height: 0.2),
                    CGRect(x: 0, y: 0, width: 1, height: 1)] {
            job.box = box
            XCTAssertNil(CutoutBake.runAuto(job) { _ in XCTFail("No frame should advance") })
        }
    }

    func testAutoBoxNeedsForegroundInsideTheSeedInsteadOfOnlyInItsMargin() {
        let box = CGRect(x: 0.25, y: 0.25, width: 0.5, height: 0.5)
        var mask = MatteFrame.filled(20, 12, 0)
        mask.bytes[3*20+4] = 255
        XCTAssertTrue(mask.containsSubject())
        XCTAssertFalse(mask.containsSubject(in: box))
        mask.bytes[3*20+5] = 127
        XCTAssertFalse(mask.containsSubject(in: box))
        mask.bytes[3*20+5] = 128
        XCTAssertTrue(mask.containsSubject(in: box))
        XCTAssertFalse(mask.containsSubject(in: .zero))
    }

    func testLostTrackMatchesRenumberedPartialSubjectAndRejectsDistantDistractor() {
        let prior = BoxedSubject.Prior(width: 4, height: 1, alpha: [255,255,0,0])
        func pick(_ id: UInt8, _ reference: BoxedSubject.Prior?) -> Int? {
            let row: [UInt8] = [id,id,0,0,3,3,3,3,9,9]
            return (row + row).withUnsafeBufferPointer {
                BoxedSubject.select($0, width: 8, height: 2, stride: 10, left: 0, top: 0,
                                    right: 8, bottom: 2, prior: reference)
            }
        }
        XCTAssertEqual(pick(4, nil), 3)
        XCTAssertEqual(pick(4, prior), 4)
        XCTAssertEqual(pick(12, prior), 12)
        XCTAssertNil(pick(0, prior))
        XCTAssertNil(pick(4, .init(width: 2, height: 2, alpha: [255])))
        XCTAssertNil(pick(4, .init(width: 2, height: 1, alpha: [0,0])))
    }

    func testTrackingReferenceExpiresInBothDirectionsFromConfirmedFrame() {
        let matte = MatteFrame(width: 2, height: 1, bytes: [255,0])
        let last = CutoutBake.TrackReference(frame: 10, matte: matte)
        XCTAssertEqual(last.prior(at: 3)?.alpha, matte.bytes)
        XCTAssertEqual(last.prior(at: 17)?.alpha, matte.bytes)
        XCTAssertNil(last.prior(at: 2))
        XCTAssertNil(last.prior(at: 18))
        XCTAssertNil(last.prior(at: -1))
    }

    func testBackwardTrackSeedsFromChosenFrameAndWritesEachFrameOnce() {
        for last in [0, 1, 2, 8, 65] {
            for start in 0...last {
                let passes = CutoutBake.trackingPasses(start: start, last: last)
                XCTAssertEqual(passes.count, start == 0 ? 1 : 2)
                var written = [Int]()
                for pass in passes {
                    let frames = Array(pass.frames)
                    XCTAssertEqual(frames.first, start)
                    written += frames.filter { $0 != pass.seedOnly }
                }
                XCTAssertEqual(written.sorted(), Array(0...last))
                XCTAssertEqual(written.first, start)
            }
        }
        XCTAssertTrue(CutoutBake.trackingPasses(start: -1, last: 1).isEmpty)
        XCTAssertTrue(CutoutBake.trackingPasses(start: 2, last: 1).isEmpty)
        XCTAssertTrue(CutoutBake.trackingPasses(start: 0, last: Int.max).isEmpty)
    }

    func testTrackingIncludesEndpointsAndDoesNotSmoothAcrossHoles() {
        for frames in [[0], [0, 1], [0, 1, 2], [6, 5, 4, 3], [0, 1, 7, 8]] {
            var window = CutoutBake.MatteWindow()
            var indices = [Int]()
            var values = [UInt8]()
            func emit(_ index: Int, _ matte: MatteFrame) {
                indices.append(index)
                values.append(matte.bytes[0])
            }
            for (i, frame) in frames.enumerated() {
                window.push(frame, .filled(1, 1, i == 1 ? 255 : 0), emit: emit)
            }
            window.finish(emit: emit)
            XCTAssertEqual(indices, frames)
            if frames.count >= 3 { XCTAssertEqual(values[1], frames[2] == 7 ? 255 : 0) }
        }
    }

    func testMixedResolutionCacheProtectsHotFramesAndBoundsBytes() {
        var cache = MatteCache<Int>(bytes: 10, entries: 3)
        cache.store(1, key: "a", cost: 4)
        cache.store(2, key: "b", cost: 4)
        XCTAssertEqual(cache.lookup("a"), 1)
        cache.store(3, key: "c", cost: 6)
        XCTAssertNil(cache.lookup("b"))
        XCTAssertEqual(cache.used, 10)
        cache.store(4, key: "large", cost: 11)
        XCTAssertEqual(cache.lookup("a"), 1)
        cache.store(5, key: "a", cost: 1)
        XCTAssertEqual(cache.used, 7)
        cache.store(6, key: "d", cost: 1)
        cache.store(7, key: "e", cost: 1)
        XCTAssertNil(cache.lookup("c"))
        XCTAssertEqual(cache.lookup("a"), 5)
        cache.removeAll()
        XCTAssertEqual(cache.used, 0)
        XCTAssertNil(cache.lookup("a"))
    }

    func testMatteFileRoundTrips() throws {
        var m = MatteFrame.filled(40, 30, 0)
        m.bytes[5] = 200
        let url = tempFile()
        try CutoutBake.save(m, to: url)
        XCTAssertEqual(CutoutBake.load(url), m)
        XCTAssertNil(CutoutBake.load(tempFile()))
    }

    func testKeepAndCutOnlyChangeTheSelection() {
        var m = MatteFrame(width: 2, height: 2, bytes: [255, 255, 0, 0])
        m.apply(selection: [255, 0, 255, 0], keep: false)
        XCTAssertEqual(m.bytes, [0, 255, 0, 0])
        m.apply(selection: [0, 0, 255, 0], keep: true)
        XCTAssertEqual(m.bytes, [0, 255, 255, 0])
    }

    func testThinWholeSubjectStrokeIgnoresPriorPaintAndPaddedLabels() {
        let labels: [UInt8] = [2, 0, 255, 3, 4, 255]
        var previous = [UInt8](repeating: 0, count: 64)
        previous[0] = 255
        var brush = previous
        func picks() -> [Int] {
            labels.withUnsafeBufferPointer {
                BoxedSubject.brushed($0, width: 2, height: 2, stride: 3, touched: brush,
                                     previous: previous, canvasWidth: 8, canvasHeight: 8)
            }
        }
        brush[7] = 255
        XCTAssertEqual(picks(), [])
        brush[63] = 1
        XCTAssertEqual(picks(), [4])
        brush[58] = 234
        XCTAssertEqual(picks(), [3, 4])
        brush.removeLast()
        XCTAssertEqual(picks(), [])
    }

    func testBoxUsesWholeShapeAndIgnoresPaddedRows() {
        // Subject 7 surrounds a gap with a small, unrelated subject 2 in its center.
        var labels = [UInt8](repeating: 0, count: 11 * 9)
        for y in 0..<9 {
            labels[y*11+9] = 1
            labels[y*11+10] = 1
            if y > 0 && y < 8 {
                labels[y*11+1] = 7
                labels[y*11+7] = 7
            }
        }
        labels[4*11+4] = 2
        func select(_ left: Int, _ right: Int) -> Int? {
            labels.withUnsafeBufferPointer {
                BoxedSubject.select($0, width: 9, height: 9, stride: 11, left: left, top: 1, right: right, bottom: 8)
            }
        }
        XCTAssertEqual(select(1,8), 7)
        XCTAssertEqual(select(3,6), 2)
        XCTAssertNil(select(8,9))
        XCTAssertNil(select(-1,10))
        labels[4*11+4] = 0
        XCTAssertEqual(select(0,9), 7)
        XCTAssertNil(select(3,6))
    }

    func testIsolatedInstanceKeepsDetachedFeaturesAndSoftEdges() {
        var mask = MatteFrame.filled(20,20,0)
        mask.bytes[210] = 255
        mask.bytes[215] = 255
        mask.bytes[216] = 17
        mask.bytes[19] = 255
        CutoutBake.isolate(&mask, box: CGRect(x: 0.1, y: 0.1, width: 0.8, height: 0.8), singleInstance: true)
        XCTAssertEqual(mask.bytes[210], 255)
        XCTAssertEqual(mask.bytes[215], 255)
        XCTAssertEqual(mask.bytes[216], 17)
        XCTAssertEqual(mask.bytes[19], 0)
    }

    func testIsolateRemovesLeftoverBackground() {
        var m = MatteFrame.filled(40, 40, 0)
        // The subject in the middle, a loose island inside the box, another outside it.
        for y in 14..<26 { for x in 14..<26 { m.bytes[y * 40 + x] = 255 } }
        for y in 5..<8 { for x in 5..<8 { m.bytes[y * 40 + x] = 255 } }
        for y in 34..<38 { for x in 34..<38 { m.bytes[y * 40 + x] = 255 } }
        CutoutBake.isolate(&m, box: CGRect(x: 0.1, y: 0.1, width: 0.6, height: 0.6))
        XCTAssertEqual(m.bytes[20 * 40 + 20], 255, "the subject stays")
        XCTAssertEqual(m.bytes[6 * 40 + 6], 0, "the island goes")
        XCTAssertEqual(m.bytes[36 * 40 + 36], 0, "outside the box goes")
    }

    func testTemporalMedianKeepsNarrowMovingPartsAndGapsInBothDirections() {
        // The center column has just one other pixel that changes twice.
        // Its two sides each support a different transition.
        for (background, detail) in [(0,255), (255,0), (0,96), (255,159)] {
            func bar(_ x: Int) -> MatteFrame {
                var mask = MatteFrame.filled(7, 4, UInt8(background))
                for y in 1...2 {
                    for u in x..<(x+3) { mask.bytes[y*7+u] = UInt8(detail) }
                }
                return mask
            }
            let a = bar(0), b = bar(2), c = bar(4)
            XCTAssertEqual(CutoutBake.median(a, b, c), b)
            XCTAssertEqual(CutoutBake.median(c, b, a), b)
        }
    }

    func testTemporalMedianRequiresEvidenceOnBothSidesOfTheCurrentFrame() {
        var incoming = MatteFrame.filled(5,5,0)
        for i in [11,12,13] { incoming.bytes[i] = 255 }
        var outgoing = incoming
        outgoing.bytes[12] = 0
        let empty = MatteFrame.filled(5,5,0)
        XCTAssertEqual(CutoutBake.median(empty, incoming, outgoing), outgoing)
        XCTAssertEqual(CutoutBake.median(outgoing, incoming, empty), outgoing)
    }

    func testMedianDropsOneFrameFlickerButKeepsSteadyPixels() {
        let a = MatteFrame(width: 2, height: 1, bytes: [0, 255])
        let b = MatteFrame(width: 2, height: 1, bytes: [255, 255])
        let c = MatteFrame(width: 2, height: 1, bytes: [0, 255])
        XCTAssertEqual(CutoutBake.median(a, b, c).bytes, [0, 255])
    }

    func testHeldAnimeFrameIsRecognized() {
        let a = [UInt8](repeating: 100, count: 64 * 64)
        var near = a; near[3] = 104
        XCTAssertTrue(CutoutBake.isHeldFrame(a, near))
        XCTAssertFalse(CutoutBake.isHeldFrame(a, [UInt8](repeating: 130, count: 64 * 64)))
    }

    func testInvalidMatteDimensionsCannotReplaceASavedFrame() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        try CutoutBake.save(.filled(8, 8, 201), to: url)
        XCTAssertThrowsError(try CutoutBake.save(MatteFrame(width: -1, height: 8, bytes: []), to: url))
        XCTAssertEqual(CutoutBake.load(url)?.bytes.first, 201)
        var data = try Data(contentsOf: url)
        data.replaceSubrange(0..<8, with: [UInt8](repeating: 255, count: 8))
        try data.write(to: url)
        XCTAssertNil(CutoutBake.load(url))
    }

    func testBrushSnapshotsSurviveQueuedDrawsButNeverEnterProjectData() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no Metal") }
        var p = Project.new(name: "draft", width: 64, height: 64, fps: 30, duration: 1, background: .black)
        var l = p.makeLayer(name: "v", content: .video(fileName: "none.mov", pixelWidth: 64, pixelHeight: 64, hasAudio: false), size: Vec2(64, 64))
        var s = CutoutSettings(mode: .drawn)
        s.manualOnly = true; s.bakeRate = 30; s.manualFrames = [1, 3]; s.bakeOverrides = ["1": "prior"]
        let saved = s
        s.draft = CutoutDraft(frame: 3, matte: .filled(8, 8, 37))
        l.cutout = s
        let first = l
        l.cutout?.draft = CutoutDraft(frame: 3, matte: .filled(8, 8, 201))
        let encoded = try JSONEncoder().encode(try XCTUnwrap(l.cutout))
        XCTAssertFalse(String(decoding: encoded, as: UTF8.self).contains("draft"))
        XCTAssertEqual(try JSONDecoder().decode(CutoutSettings.self, from: encoded), saved)
        func resolve(_ file: String) -> URL {
            XCTFail("Draft resolution requested disk access")
            return FileManager.default.temporaryDirectory.appendingPathComponent(file)
        }
        for (layer, value) in [(l, UInt8(201)), (first, UInt8(37))] {
            let tex = try XCTUnwrap(CutoutEngine.shared.matte(for: layer, sourceTime: 3.5 / 30, mediaURL: resolve, device: device))
            var pixels = [UInt8](repeating: 0, count: 64)
            tex.getBytes(&pixels, bytesPerRow: 8, from: MTLRegionMake2D(0, 0, 8, 8), mipmapLevel: 0)
            XCTAssertTrue(pixels.allSatisfy { $0 == value })
            XCTAssertNil(CutoutEngine.shared.matte(for: layer, sourceTime: 4.5 / 30, mediaURL: resolve, device: device))
        }
    }

    func testBakedFrameReplacesTheAIAndOtherFramesStayIndependent() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no Metal") }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var p = Project.new(name: "c", width: 64, height: 64, fps: 30, duration: 1, background: .black)
        var l = p.makeLayer(name: "v", content: .video(fileName: "none.mov", pixelWidth: 64, pixelHeight: 64, hasAudio: false), size: Vec2(64, 64))
        defer { try? FileManager.default.removeItem(at: folder) }
        var s = CutoutSettings(mode: .drawn)
        s.bakeID = "test"; s.bakeRate = 30; s.bakeRevision = 1
        l.cutout = s
        p.layers = [l]
        let url: (String) -> URL = { folder.appendingPathComponent($0) }
        try CutoutBake.save(MatteFrame.filled(8, 8, 200), to: url(CutoutBake.fileName("test", frame: 3)))
        let tex = try XCTUnwrap(CutoutEngine.shared.matte(for: l, sourceTime: 3.5 / 30, mediaURL: url, device: device))
        var px = [UInt8](repeating: 0, count: 64)
        tex.getBytes(&px, bytesPerRow: 8, from: MTLRegionMake2D(0, 0, 8, 8), mipmapLevel: 0)
        XCTAssertEqual(px[10], 200)
        // A frame with nothing stored falls back to the live path, here with no file to read.
        XCTAssertNil(CutoutEngine.shared.matte(for: l, sourceTime: 9.5 / 30, mediaURL: url, device: device))
        // Editing that frame shows up: the revision changes the cache key.
        try CutoutBake.save(MatteFrame.filled(8, 8, 50), to: url(CutoutBake.fileName("test", frame: 3)))
        l.cutout?.bakeRevision = 2
        let edited = try XCTUnwrap(CutoutEngine.shared.matte(for: l, sourceTime: 3.5 / 30, mediaURL: url, device: device))
        edited.getBytes(&px, bytesPerRow: 8, from: MTLRegionMake2D(0, 0, 8, 8), mipmapLevel: 0)
        XCTAssertEqual(px[10], 50)
    }

    func testOldProjectSettingsStillDecode() throws {
        let old = #"{"mode":"object","choke":0,"feather":1,"invert":false}"#.data(using: .utf8)!
        let s = try JSONDecoder().decode(CutoutSettings.self, from: old)
        XCTAssertNil(s.bakeID); XCTAssertEqual(s.manualFrames, [])
    }
}
