import XCTest
import simd
import CoreVideo
@testable import AWIeffect

final class ArtStudioRenewTests: XCTestCase {
    private func engine() throws -> DrawEngine { try XCTUnwrap(DrawEngine(width: 96, height: 96)) }
    private func px(_ e: DrawEngine, _ x: Int, _ y: Int) -> [UInt8] {
        let b = e.bytes(of: e.activeLayer!), i = (y * 96 + x) * 4
        return Array(b[i..<(i + 4)])
    }
    private func paint(_ e: DrawEngine, y: Double = 48) {
        e.beginStroke(at: SIMD2(10, y), pressure: 1)
        for x in stride(from: 12.0, through: 86, by: 2) { e.continueStroke(to: SIMD2(x, y), pressure: 1) }
        e.endStroke()
    }

    func testOneStrokeNeverBuildsPastItsOpacity() throws {
        let e = try engine()
        e.brush.size = 20; e.brush.opacity = 0.5; e.brush.hardness = 0.9; e.brush.color = RGBA(1, 0, 0)
        e.beginStroke(at: SIMD2(10, 48), pressure: 1)
        // Scrubbing back and forth over the same spot.
        for i in 0..<60 { e.continueStroke(to: SIMD2(i % 2 == 0 ? 30 : 60, 48), pressure: 1) }
        e.endStroke()
        let a = Int(px(e, 45, 48)[3])
        XCTAssertTrue((120...135).contains(a), "alpha \(a)")
        // A second stroke builds on the first.
        paint(e)
        XCTAssertGreaterThan(Int(px(e, 45, 48)[3]), 170)
    }

    func testStabilizedStrokeReachesWhereItWasLifted() throws {
        let e = try engine()
        e.brush.size = 6; e.brush.stabilizer = 1
        e.beginStroke(at: SIMD2(10, 48), pressure: 1)
        e.continueStroke(to: SIMD2(80, 48), pressure: 1)
        e.endStroke()
        XCTAssertGreaterThan(px(e, 79, 48)[3], 150)
    }

    func testEndTaperExtendsAndThins() throws {
        let e = try engine()
        e.brush.size = 16; e.brush.stabilizer = 0; e.brush.taperEnd = 20
        e.beginStroke(at: SIMD2(10, 48), pressure: 1)
        for x in stride(from: 12.0, through: 60, by: 2) { e.continueStroke(to: SIMD2(x, 48), pressure: 1) }
        e.endStroke()
        XCTAssertGreaterThan(px(e, 66, 48)[3], 100, "the tail continues past the lift point")
        XCTAssertEqual(px(e, 74, 54)[3], 0, "and it is narrower than the line")
    }

    func testEraserStrokeRespectsSelectionAndAlphaLockKeepsCoverage() throws {
        let e = try engine()
        e.brush.size = 30; e.brush.color = RGBA(0, 1, 0)
        paint(e)
        XCTAssertGreaterThan(px(e, 70, 48)[3], 200, "painted before selecting")
        e.selectShape(SIMD2(0, 0), SIMD2(48, 96), ellipse: false)
        let mask = e.selectionBytes()
        XCTAssertEqual(mask[48 * 96 + 70], 0, "outside the selection"); XCTAssertEqual(mask[48 * 96 + 20], 255)
        e.erasing = true
        paint(e)
        e.erasing = false
        XCTAssertLessThan(px(e, 20, 48)[3], 10)
        XCTAssertGreaterThan(px(e, 70, 48)[3], 200)
        e.clearSelection()
        e.activeLayer?.alphaLock = true
        e.brush.color = RGBA(0, 0, 1)
        paint(e)
        XCTAssertLessThan(px(e, 20, 48)[3], 10, "alpha lock adds no coverage")
        let kept = px(e, 70, 48)
        XCTAssertGreaterThan(kept[2], 200); XCTAssertLessThan(kept[1], 40)
    }

    func testSelectingRightAfterAStrokeKeepsTheStroke() throws {
        let e = try engine()
        e.brush.size = 12; e.brush.hardness = 0.95; e.brush.pressureSize = false
        e.beginStroke(at: SIMD2(70, 70), pressure: 1); e.endStroke()
        // No read-back in between: the selection changes while the stroke may still be on the GPU.
        e.selectShape(SIMD2(5, 5), SIMD2(40, 40), ellipse: false)
        XCTAssertGreaterThan(px(e, 70, 70)[3], 200)
    }

    func testSmudgeClearsClippedPickupAndCarriesLargePressureTips() throws {
        let e = try engine()
        let layer = try XCTUnwrap(e.activeLayer)
        let blank = [UInt8](repeating: 0, count: 96 * 96 * 4)
        e.strokeMode = .smudge
        e.brush.size = 32; e.brush.opacity = 1; e.brush.hardness = 0.99
        e.brush.pressureSize = false; e.brush.stabilizer = 0
        // Prime the tip, then start at the left edge on a completely empty canvas.
        e.setBytes([UInt8](repeating: 255, count: blank.count), of: layer)
        e.beginStroke(at: SIMD2(40, 48), pressure: 1); e.endStroke()
        e.setBytes(blank, of: layer)
        e.beginStroke(at: SIMD2(1, 48), pressure: 1)
        e.endStroke(at: SIMD2(70, 48), pressure: 1)
        XCTAssertEqual(e.bytes(of: layer), blank, "a clipped tip must not resurrect an earlier stroke")

        var paint = blank
        for y in 39...56 {
            for x in 10...27 {
                let i = 4 * (96 * y + x)
                paint[i] = 255; paint[i+3] = 255
            }
        }
        e.setBytes(paint, of: layer)
        e.brush.size = 360; e.brush.spacing = 0.025; e.brush.pressureSize = true
        e.beginStroke(at: SIMD2(19, 48), pressure: 1)
        e.endStroke(at: SIMD2(77, 48), pressure: 0.75)
        XCTAssertGreaterThan(px(e, 75, 48)[0], 200)
        XCTAssertEqual(px(e, 75, 48)[1], 0)
    }

    func testSmudgePullsColorAndBlurSoftens() throws {
        let e = try engine()
        e.brush.size = 20; e.brush.hardness = 0.95; e.brush.pressureSize = false; e.brush.stabilizer = 0
        e.brush.color = RGBA(1, 1, 1)
        e.beginStroke(at: SIMD2(30, 48), pressure: 1); e.endStroke()
        XCTAssertEqual(px(e, 60, 48)[3], 0)
        e.strokeMode = .smudge
        e.brush.size = 30; e.brush.opacity = 1
        e.beginStroke(at: SIMD2(30, 48), pressure: 1)
        for x in stride(from: 32.0, through: 70, by: 2) { e.continueStroke(to: SIMD2(x, 48), pressure: 1) }
        e.endStroke()
        XCTAssertGreaterThan(px(e, 68, 48)[3], 60, "at full strength the paint travels to the end of the stroke")

        let f = try engine()
        f.brush.size = 40; f.brush.hardness = 0.99; f.brush.pressureSize = false
        f.beginStroke(at: SIMD2(48, 48), pressure: 1); f.endStroke()
        let edgeBefore = px(f, 48, 70)[3]
        f.strokeMode = .blur
        f.brush.size = 50; f.brush.opacity = 1
        for _ in 0..<4 { f.beginStroke(at: SIMD2(48, 68), pressure: 1); f.endStroke() }
        XCTAssertGreaterThan(px(f, 48, 70)[3], edgeBefore, "the hard edge spreads out")
    }

    func testTransformIsLiveCancelsAndCommitsWithOneUndo() throws {
        let e = try engine()
        e.brush.size = 12; e.brush.hardness = 0.95; e.brush.pressureSize = false
        e.beginStroke(at: SIMD2(30, 30), pressure: 1); e.endStroke()
        XCTAssertGreaterThan(px(e, 30, 30)[3], 200)
        XCTAssertTrue(e.beginFloating())
        e.floating?.translate = SIMD2(30, 30)
        e.updateFloating()
        XCTAssertLessThan(px(e, 30, 30)[3], 10); XCTAssertGreaterThan(px(e, 60, 60)[3], 200)
        e.cancelFloating()
        XCTAssertGreaterThan(px(e, 30, 30)[3], 200); XCTAssertEqual(px(e, 60, 60)[3], 0)

        e.beginFloating()
        e.floating?.translate = SIMD2(30, 30); e.floating?.scale = SIMD2(2, 2)
        e.commitFloating()
        XCTAssertFalse(e.isFloating)
        XCTAssertGreaterThan(px(e, 68, 60)[3], 200, "scaled to twice the width")
        e.undo()
        XCTAssertGreaterThan(px(e, 30, 30)[3], 200); XCTAssertEqual(px(e, 60, 60)[3], 0)
    }

    func testTransformMovesTheSelectionMaskAlong() throws {
        let e = try engine()
        e.brush.size = 12; e.brush.hardness = 0.95; e.brush.pressureSize = false
        e.beginStroke(at: SIMD2(20, 20), pressure: 1); e.endStroke()
        e.beginStroke(at: SIMD2(70, 70), pressure: 1); e.endStroke()
        XCTAssertGreaterThan(px(e, 70, 70)[3], 200, "second tap painted")
        XCTAssertGreaterThan(px(e, 20, 20)[3], 200, "first tap kept")
        e.selectShape(SIMD2(5, 5), SIMD2(40, 40), ellipse: false)
        XCTAssertEqual(e.selectionBytes()[70 * 96 + 70], 0, "outside the selection")
        e.beginFloating()
        e.floating?.translate = SIMD2(0, 40)
        e.commitFloating()
        XCTAssertGreaterThan(px(e, 20, 60)[3], 200)
        XCTAssertGreaterThan(px(e, 70, 70)[3], 200, "unselected pixels stay")
        XCTAssertLessThan(px(e, 20, 20)[3], 10)
        // Painting is now limited to the moved selection.
        e.brush.size = 96; e.brush.color = RGBA(1, 0, 0)
        e.beginStroke(at: SIMD2(48, 48), pressure: 1); e.endStroke()
        XCTAssertGreaterThan(px(e, 10, 60)[3], 200)
        XCTAssertEqual(px(e, 90, 10)[3], 0)
    }

    func testShapeToolDrawsOutlineOrFill() throws {
        let e = try engine()
        e.brush.size = 4; e.brush.hardness = 0.95; e.brush.pressureSize = false
        let square: [SIMD2<Double>] = [SIMD2(20, 20), SIMD2(70, 20), SIMD2(70, 70), SIMD2(20, 70), SIMD2(20, 20)]
        e.drawShape(square, filled: false)
        XCTAssertGreaterThan(px(e, 45, 20)[3], 150); XCTAssertEqual(px(e, 45, 45)[3], 0)
        e.undo()
        e.drawShape(square, filled: true)
        XCTAssertGreaterThan(px(e, 45, 45)[3], 200)
    }

    func testAIAssistanceRetainsExplicitPaintAndExistingSelection() {
        let mask = DrawEngine.assistedSelection([0, 255, 12, 0], previous: [255, 0, 0, 0], painted: [0, 0, 255, 180])
        XCTAssertEqual(mask, [255, 255, 255, 180], "AI must retain ink and fingertips painted outside its subject estimate")
    }

    func testQuickSelectStaysInsideItsPartAndReach() throws {
        let e = try engine()
        let l = try XCTUnwrap(e.activeLayer)
        var b = [UInt8](repeating: 0, count: 96 * 96 * 4)
        // A white field split by a black line at x = 40.
        for y in 0..<96 { for x in 0..<96 {
            let v: UInt8 = x == 40 ? 0 : 255
            b[(y * 96 + x) * 4] = v; b[(y * 96 + x) * 4 + 1] = v; b[(y * 96 + x) * 4 + 2] = v; b[(y * 96 + x) * 4 + 3] = 255
        } }
        e.setBytes(b, of: l)
        e.beginQuickSelect(at: SIMD2(60, 48), subtract: false, reach: 24)
        e.endQuickSelect()
        let m = e.selectionBytes()
        XCTAssertGreaterThan(m[48 * 96 + 70], 200); XCTAssertLessThan(m[48 * 96 + 30], 30, "stops at the line")
        XCTAssertLessThan(m[5 * 96 + 60], 30, "stops at its reach")
    }

    func testSmallEraseNeverClearsFlatArtOrChangesDistantSoftEdges() throws {
        for quick in [true, false] {
            let e = try engine()
            let l = try XCTUnwrap(e.activeLayer)
            e.setBytes([UInt8](repeating: 255, count: 96 * 96 * 4), of: l)
            var original = [UInt8](repeating: 255, count: 96 * 96)
            original[22 * 96 + 15] = 30
            original[20 * 96 + 15] = 0
            e.restoreSelection(original)
            if quick {
                e.beginQuickSelect(at: SIMD2(48, 48), subtract: true, reach: 120, radius: 4)
                e.endQuickSelect()
            } else {
                e.beginSelectStroke(at: SIMD2(48, 48), radius: 4, subtract: true)
                e.endSelectStroke(snapToSubject: false, snapToEdges: true)
            }
            let updated = e.selectionBytes()
            XCTAssertEqual(updated[48 * 96 + 48], 0)
            XCTAssertTrue(updated.indices.allSatisfy { i in
                if abs(i % 96 - 48) <= 4 && abs(i / 96 - 48) <= 4 { return updated[i] <= original[i] }
                return updated[i] == original[i]
            })
            e.undo()
            XCTAssertEqual(e.selectionBytes(), original)
        }
    }

    func testDiagonalSnapDoesNotFillCornersOrFeatherPreviousSelection() throws {
        let e = try engine()
        let l = try XCTUnwrap(e.activeLayer)
        e.setBytes([UInt8](repeating: 255, count: 96 * 96 * 4), of: l)
        var original = [UInt8](repeating: 0, count: 96 * 96)
        original[2 * 96 + 80] = 215
        e.restoreSelection(original)
        e.beginSelectStroke(at: SIMD2(16, 16), radius: 4, subtract: false)
        e.continueSelectStroke(to: SIMD2(80, 80))
        e.endSelectStroke(snapToSubject: false, snapToEdges: true)
        let result = e.selectionBytes()
        XCTAssertEqual(result[16 * 96 + 80], 0)
        XCTAssertEqual(result[80 * 96 + 16], 0)
        XCTAssertEqual(result[2 * 96 + 79], 0)
        XCTAssertEqual(result[2 * 96 + 80], 215)
        XCTAssertEqual(result[48 * 96 + 48], 255)
    }

    func testAIBrushGrowsToPartWithoutDiscardingExplicitPaint() throws {
        let e = try engine()
        let l = try XCTUnwrap(e.activeLayer)
        var b = [UInt8](repeating: 255, count: 96 * 96 * 4)
        // A red square on white.
        for y in 30..<60 { for x in 30..<60 { b[(y * 96 + x) * 4 + 1] = 0; b[(y * 96 + x) * 4 + 2] = 0 } }
        e.setBytes(b, of: l)
        e.beginSelectStroke(at: SIMD2(45, 45), radius: 20, subtract: false)
        e.endSelectStroke(snapToSubject: false, snapToEdges: true)
        let m = e.selectionBytes()
        XCTAssertGreaterThan(m[35 * 96 + 35], 200, "fills to the edge of the part")
        XCTAssertGreaterThan(m[45 * 96 + 62], 200, "explicitly brushed ink/edges must remain selected")
        XCTAssertEqual(m[10 * 96 + 10], 0, "unpainted background stays unselected")
        e.undo()
        XCTAssertFalse(e.hasSelection)
    }

    func testVisionSelectionRasterKeepsTopAndBottomInPlace() throws {
        var optional: CVPixelBuffer?
        XCTAssertEqual(CVPixelBufferCreate(kCFAllocatorDefault, 32, 32, kCVPixelFormatType_OneComponent8, nil, &optional), kCVReturnSuccess)
        let buffer = try XCTUnwrap(optional)
        CVPixelBufferLockBaseAddress(buffer, [])
        let bytes = try XCTUnwrap(CVPixelBufferGetBaseAddress(buffer)?.assumingMemoryBound(to: UInt8.self))
        let row = CVPixelBufferGetBytesPerRow(buffer)
        for y in 0..<32 { for x in 0..<32 { bytes[y * row + x] = y < 8 && x < 12 ? 255 : 0 } }
        CVPixelBufferUnlockBaseAddress(buffer, [])
        let mask = DrawEngine.rasterSelectionMask(buffer, width: 32, height: 32)
        XCTAssertGreaterThan(mask[3 * 32 + 3], 240, "top-left subject stays at the top")
        XCTAssertLessThan(mask[28 * 32 + 3], 15, "no vertically mirrored selection")
    }

    func testQuickBrushSweepsAcrossThinInkWithoutLeavingFragments() throws {
        let e = try engine()
        var b = [UInt8](repeating: 255, count: 96 * 96 * 4)
        for y in 20..<80 { for x in 44..<47 {
            let i = (y * 96 + x) * 4
            b[i] = 0; b[i + 1] = 0; b[i + 2] = 0
        } }
        e.setBytes(b, of: try XCTUnwrap(e.activeLayer))
        e.beginQuickSelect(at: SIMD2(35, 48), subtract: false, reach: 24, radius: 5)
        for x in stride(from: 35.5, through: 55, by: 0.5) { e.continueQuickSelect(to: SIMD2(x, 48)) }
        e.endQuickSelect()
        XCTAssertGreaterThan(e.selectionBytes()[48 * 96 + 45], 240, "slow strokes cover the black outline")
        e.beginQuickSelect(at: SIMD2(35, 48), subtract: true, reach: 24, radius: 5)
        e.continueQuickSelect(to: SIMD2(55, 48)); e.endQuickSelect()
        XCTAssertLessThan(e.selectionBytes()[48 * 96 + 45], 15, "Cut must clear the same outline")
    }

    func testPenPathCurvesAndClosesAndApplies() throws {
        var path = PenPath()
        path.anchors = [PenAnchor(point: SIMD2(20, 60)), PenAnchor(point: SIMD2(70, 60), handle: SIMD2(0, -30))]
        let curve = path.flattened()
        XCTAssertGreaterThan(curve.map(\.y).max()!, 65, "the handle bends the line")
        XCTAssertEqual(curve.last!, SIMD2(70, 60))
        path.anchors.append(PenAnchor(point: SIMD2(45, 20)))
        path.closed = true
        XCTAssertEqual(path.flattened().last!, SIMD2(20, 60))
        let e = try engine()
        e.brush.hardness = 0.95
        e.applyPath(path, filled: true)
        XCTAssertGreaterThan(px(e, 45, 50)[3], 200)
        e.undo()
        e.selectPath(path)
        XCTAssertGreaterThan(e.selectionBytes()[50 * 96 + 45], 200)
        XCTAssertEqual(e.selectionBytes()[5 * 96 + 5], 0)
    }

    @MainActor func testLiveFilterPreviewsCancelsAndCommitsWithOneUndo() async throws {
        let e = try engine()
        e.brush.size = 40; e.brush.hardness = 0.95; e.brush.color = RGBA(1, 0, 0)
        e.beginStroke(at: SIMD2(48, 48), pressure: 1); e.endStroke()
        let before = px(e, 48, 48)
        var f = DrawFilter(); f.saturation = 0
        e.beginFilter()
        e.updateFilter(f)
        // Yield the main actor while Core Image cold-starts on Intel software
        // rendering. A blocked waiter can starve the preview publication.
        func waitForPreview() async throws {
            let deadline = Date().addingTimeInterval(45)
            while e.isFilterUpdating && Date() < deadline {
                try await Task.sleep(nanoseconds: 25_000_000)
            }
            XCTAssertFalse(e.isFilterUpdating, "The live filter never published a preview")
        }
        try await waitForPreview()
        XCTAssertGreaterThan(px(e, 48, 48)[1], 40, "gray now, while the slider is live")
        e.cancelFilter()
        XCTAssertEqual(px(e, 48, 48), before)
        e.beginFilter()
        e.updateFilter(DrawFilter())
        e.updateFilter(f)
        try await waitForPreview()
        let displayed = px(e, 48, 48)
        e.commitFilter(f)
        XCTAssertEqual(px(e, 48, 48), displayed)
        XCTAssertFalse(e.isFiltering)
        XCTAssertGreaterThan(px(e, 48, 48)[1], 40)
        e.undo()
        XCTAssertEqual(px(e, 48, 48), before)
        e.beginFilter(); e.commitFilter(f)
        XCTAssertGreaterThan(px(e, 48, 48)[1], 40)
        e.undo()
        XCTAssertEqual(px(e, 48, 48), before)
    }

    func testLayerDeleteMergeAndReorderUndo() throws {
        let e = try engine()
        e.brush.size = 20; e.brush.hardness = 0.95
        e.beginStroke(at: SIMD2(20, 20), pressure: 1); e.endStroke()
        let bottom = try XCTUnwrap(e.activeLayer)
        let top = try XCTUnwrap(e.addLayer())
        e.beginStroke(at: SIMD2(70, 70), pressure: 1); e.endStroke()
        e.deleteActiveLayer()
        XCTAssertEqual(e.layers.count, 1)
        e.undo()
        XCTAssertEqual(e.layers.map(\.id), [bottom.id, top.id])
        XCTAssertGreaterThan(px(e, 70, 70)[3], 200, "the deleted layer came back with its paint")
        e.moveLayer(from: 0, to: 1)
        XCTAssertEqual(e.layers.map(\.id), [top.id, bottom.id])
        e.undo()
        XCTAssertEqual(e.layers.map(\.id), [bottom.id, top.id])
        e.mergeLayers([bottom.id, top.id])
        XCTAssertEqual(e.layers.count, 1)
        XCTAssertGreaterThan(px(e, 70, 70)[3], 200); XCTAssertGreaterThan(px(e, 20, 20)[3], 200)
        e.undo()
        XCTAssertEqual(e.layers.count, 2)
        e.activeIndex = 0
        XCTAssertEqual(px(e, 70, 70)[3], 0, "the merged paint left the bottom layer")
    }

    @MainActor func testEveryBrushPresetPaintsItsPreview() throws {
        XCTAssertEqual(Set(BrushPreset.all.map(\.id)).count, BrushPreset.all.count)
        for preset in BrushPreset.all {
            XCTAssertTrue(BrushPreset.groups.contains(preset.group))
            let e = try engine()
            e.brush = preset.brush
            e.brush.size = min(preset.brush.size, 40)
            paint(e)
            let pixels = e.bytes(of: e.activeLayer!)
            let touched = stride(from: 3, to: pixels.count, by: 4).contains { pixels[$0] > 0 }
            XCTAssertTrue(touched, preset.name)
            XCTAssertNotNil(BrushPreset.preview(preset), preset.name)
        }
    }
}

extension ArtStudioRenewTests {
    func testPickingOwnsContactUntilLift() {
        for offset in [0.0, 0.5, 1.5, 4.0, 7.5] {
            var hold = DrawContact(at: .zero, picker: false, hold: true, pencil: false)
            XCTAssertFalse(hold.move(to: CGPoint(x: offset, y: 0)))
            XCTAssertTrue(hold.hold())
            XCTAssertFalse(hold.move(to: CGPoint(x: 100, y: 0)))
            XCTAssertEqual(hold.phase, .sampling)
        }
        var tap = DrawContact(at: .zero, picker: true, hold: false, pencil: false)
        XCTAssertFalse(tap.move(to: CGPoint(x: 180, y: 80)))
        XCTAssertEqual(tap.phase, .sampling)
        var real = DrawContact(at: .zero, picker: false, hold: true, pencil: false)
        XCTAssertTrue(real.move(to: CGPoint(x: 10, y: 0)))
        XCTAssertFalse(real.hold())
        XCTAssertEqual(real.phase, .drawing)
        let pen = DrawContact(at: .zero, picker: false, hold: true, pencil: true)
        XCTAssertEqual(pen.phase, .drawing)
        var reader = DrawSampleTicket()
        let stale = reader.generation
        reader.invalidate()
        XCTAssertFalse(reader.accepts(stale))
        XCTAssertTrue(reader.accepts(reader.generation))
        XCTAssertNil(DrawSampleTicket.straightRGB(0, 0, 0, 0))
        XCTAssertEqual(DrawSampleTicket.straightRGB(64, 32, 128, 128), SIMD3(0.5, 0.25, 1))
    }

    func testNavigationNeverBecomesUndoAfterReversal() {
        let a = CGPoint(x: 30, y: 82), b = CGPoint(x: 145, y: 34)
        for gap in [0, 8, 16, 32, 60, 100, 160] {
            for count in [2,3] {
                for order in [[1,2,3],[3,2,1]] {
                    var seq = DrawFingerSequence<Int>()
                    seq.add(1, at: a, time: 0)
                    seq.add(2, at: b, time: Double(gap)/1000)
                    if count == 3 { seq.add(3, at: b, time: 0.16) }
                    seq.update(2, at: CGPoint(x: b.x + 2, y: b.y))
                    seq.update(2, at: b)
                    for id in order where id <= count {
                        XCTAssertNil(seq.lift(id, at: id == 1 ? a : b, time: 0.19))
                    }
                }
            }
        }
        var taps = DrawFingerSequence<Int>()
        taps.add(1, at: a, time: 0)
        taps.add(2, at: b, time: 0.02)
        XCTAssertNil(taps.lift(1, at: a, time: 0.06))
        XCTAssertEqual(taps.lift(2, at: b, time: 0.08), .undo)
        for id in 1...3 { taps.add(id, at: .zero, time: 1) }
        XCTAssertNil(taps.lift(1, at: .zero, time: 1.13))
        XCTAssertNil(taps.lift(3, at: .zero, time: 1.15))
        XCTAssertEqual(taps.lift(2, at: .zero, time: 1.19), .redo)
    }

    func testNavigationKeepsAnchorAtCombinedPinchPanRotation() {
        let start = DrawViewport(size: CGSize(width: 4032, height: 3024), zoom: 0.19, rotation: .pi/7,
                                 offset: CGPoint(x: -200, y: -115))
        let a = CGPoint(x: 100, y: 120), b = CGPoint(x: 220, y: 120)
        let gesture = DrawNavigation(start: start, a: a, b: b)
        let anchor = start.canvas(CGPoint(x: 160, y: 120))
        let result = gesture.view(a: CGPoint(x: 75, y: 35), b: CGPoint(x: 75, y: 275))
        XCTAssertEqual(result.zoom, 0.38, accuracy: 1e-6)
        XCTAssertEqual(result.rotation, start.rotation + .pi/2, accuracy: 1e-6)
        XCTAssertEqual(result.view(anchor).x, 75, accuracy: 1e-6)
        XCTAssertEqual(result.view(anchor).y, 155, accuracy: 1e-6)
        XCTAssertEqual(gesture.view(a: a, b: b).offset.x, start.offset.x, accuracy: 1e-6)
    }

    func testDocumentSizeRetainsPhonePixelsAndBoundsPanorama() throws {
        for (w,h) in [(4032,3024), (4000,3000), (3024,4032)] {
            let size = try XCTUnwrap(DrawSourceInfo(width: w, height: h, frameTime: nil).workingSize)
            XCTAssertEqual(size.0,w)
            XCTAssertEqual(size.1,h)
        }
        let pano = try XCTUnwrap(DrawSourceInfo(width: 32768, height: 2048, frameTime: nil).workingSize)
        XCTAssertEqual(pano.0,8192)
        XCTAssertEqual(pano.1,512)
        XCTAssertNil(DrawSourceInfo(width: 0, height: 12, frameTime: nil).workingSize)
    }

    func testPickerCropPreservesUndoAndTransparency() throws {
        let e = try engine()
        e.brush.color = RGBA(1,0,0)
        paint(e, y: 20)
        paint(e, y: 60)
        e.undo()
        let layer = try XCTUnwrap(e.activeLayer)
        let before = e.bytes(of: layer)
        XCTAssertTrue(e.canRedo)
        let done = expectation(description: "sample source texels")
        done.expectedFulfillmentCount = 3
        for (i,p) in [SIMD2<Double>(36,20), SIMD2(0,0), SIMD2(-1,20)].enumerated() {
            DrawPixelCrop.read(engine: e, layerOnly: i != 0, point: p) { result in
                if i == 0 {
                    XCTAssertEqual(result?.color, RGBA(1,0,0))
                } else { XCTAssertNil(result?.color) }
                if i == 2 { XCTAssertNil(result) }
                done.fulfill()
            }
        }
        wait(for: [done], timeout: 10)
        XCTAssertEqual(before, e.bytes(of: layer))
        XCTAssertTrue(e.canRedo)
    }

    func testAbandonedLiftCannotEraseRedo() throws {
        let e = try engine()
        paint(e, y: 24)
        paint(e, y: 68)
        e.undo()
        XCTAssertTrue(e.canRedo)
        XCTAssertTrue(e.beginFloating())
        let object = try XCTUnwrap(e.floating)
        XCTAssertTrue(object.setSize(width: object.box.width * 1.5, height: object.box.height * 2, degrees: 30))
        XCTAssertEqual(object.scale, SIMD2(1.5, 2))
        XCTAssertFalse(object.setSize(width: 0, height: 10, degrees: 0))
        e.updateFloating()
        e.cancelFloating()
        XCTAssertTrue(e.canRedo)
        e.redo()
        XCTAssertGreaterThan(px(e, 40, 68)[3], 0)
    }
}
