import XCTest
import simd
@testable import AWIeffect

final class DrawStudioTests: XCTestCase {
    @MainActor
    func testAssistantStrokeAndPreviewUseOpenDraftWithoutCreatingTimelineLayer() throws {
        let canvas = try engine(64, 64)
        let project = Project.new(name: "Assistant Draft", width: 64, height: 64, fps: 30)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let editor = EditorState(project: project, store: ProjectStore(root: folder))
        let workspace = AssistantArtWorkspace()
        workspace.canvas = { (canvas, nil, project.id) }
        editor.assistantArtWorkspace = workspace
        let link = AILink.shared
        let previous = link.editor
        link.editor = editor
        defer {
            link.editor = previous
            workspace.detach()
            try? FileManager.default.removeItem(at: folder)
        }
        let startingRevision = canvas.revision
        let valid = ["points": [[16, 16], [36, 36]]]
        let invalid = ["points": [[16]]]
        func stroke(_ strokes: [[String: [[Int]]]]) throws -> HTTPResponse {
            let body = try JSONSerialization.data(withJSONObject: ["size": 8, "strokes": strokes])
            return link.handleEditingRequest(.init(method: "POST", path: "/draw/strokes", query: [:], headers: [:], body: body))
        }

        XCTAssertEqual(try stroke([valid, invalid]).status, 400)
        XCTAssertEqual(canvas.revision, startingRevision)
        XCTAssertEqual(try stroke([valid]).status, 200)
        XCTAssertGreaterThan(canvas.revision, startingRevision)
        XCTAssertEqual(editor.project.layers.count, project.layers.count)
        let preview = link.handleEditingRequest(.init(method: "POST", path: "/draw/preview", query: [:], headers: [:], body: Data("{}".utf8)))
        XCTAssertEqual(preview.status, 200)
        XCTAssertEqual(preview.type, "image/png")
    }

    func testSelectBrushShowsTheActualBehaviorWhenRemovingFromAWholeSubject() {
        XCTAssertEqual(SelectBrushSnap.subject.resolved(subtract: true), .none)
        XCTAssertEqual(SelectBrushSnap.subject.resolved(subtract: false), .subject)
        XCTAssertEqual(SelectBrushSnap.edges.resolved(subtract: true), .edges)
        XCTAssertEqual(SelectBrushSnap.none.resolved(subtract: false), .none)
    }

    func testPiecesKeepDiagonalInkAndRejectOversizedSplits() throws {
        var src = [UInt8](repeating: 0, count: 64)
        var mask = [UInt8](repeating: 0, count: 16)
        for i in [0,5,12,15] {
            src[i*4] = 17
            src[i*4+3] = i == 5 ? 17 : 255
            mask[i] = i == 12 ? 0 : src[i*4+3]
        }
        XCTAssertThrowsError(try SelectionPieces.plan(src, mask: mask, width: 4, height: 4, maxPieces: 2))
        let plan = try SelectionPieces.plan(src, mask: mask, width: 4, height: 4, maxPieces: 3)
        XCTAssertEqual(plan.count, 3)
        XCTAssertEqual(plan.labels[0], plan.labels[5])
        XCTAssertEqual(plan.labels[12], 0)
        XCTAssertEqual(plan.pixels(for: 1, source: src)[23], 17)
        XCTAssertEqual(plan.pixels(for: 0, source: src)[51], 255)
    }

    func testIslandNoiseFallbackKeepsFringesAndDisconnectedDust() throws {
        let w = 48, h = 30
        var source = [UInt8](repeating: 0, count: w*h*4)
        var mask = [UInt8](repeating: 0, count: w*h)
        func paint(_ x: Int, _ y: Int, _ alpha: UInt8) {
            let i = y*w+x
            source[i*4+3] = alpha
            source[i*4+1] = alpha/2
            mask[i] = alpha
        }
        for y in 7...12 {
            for x in 2...8 { paint(x,y,255); paint(x+22,y,212) }
        }
        for x in 9...23 { paint(x,9,7) }
        for x in stride(from: 0, to: w, by: 3) { paint(x,20,3) }
        let result = try SelectionPieces.plan(source, mask: mask, width: w, height: h, maxPieces: 3)
        XCTAssertEqual(result.count, 2)
        XCTAssertEqual(result.labels[9*w+9], 0)
        XCTAssertEqual(result.labels[9*w+23], 1)
        let left = result.pixels(for: 0, source: source)
        let right = result.pixels(for: 1, source: source)
        XCTAssertTrue(source.indices.allSatisfy { Int(left[$0]) + Int(right[$0]) == Int(source[$0]) })
    }

    @MainActor func testSeparatePiecesUndoRedoAndCancel() async throws {
        let e = try engine(64,64)
        let l = try XCTUnwrap(e.activeLayer)
        var bytes = [UInt8](repeating: 0, count: 64*64*4)
        for i in [65,130,3000] {
            bytes[i*4+1] = 19
            bytes[i*4+3] = i == 130 ? 19 : 255
        }
        e.setBytes(bytes, of: l)
        e.selectOpaque()
        let mask = e.selectionBytes()
        e.separateSelectedPieces()
        e.cancelSubjectSelection()
        await Task.yield()
        XCTAssertEqual(e.layers.count, 1)
        XCTAssertEqual(e.bytes(of: l), bytes)
        e.separateSelectedPieces()
        for _ in 0..<200 where e.isSelectingSubject { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertFalse(e.isSelectingSubject)
        XCTAssertEqual(e.layers.count, 2)
        XCTAssertFalse(e.hasSelection)
        XCTAssertEqual(e.bytes(of: l)[130*4+3], 19)
        XCTAssertEqual(e.bytes(of: l)[3000*4+3], 0)
        XCTAssertEqual(e.partPNGs().count, 2)
        e.undo()
        XCTAssertEqual(e.layers.count, 1)
        XCTAssertEqual(e.bytes(of: l), bytes)
        XCTAssertEqual(e.selectionBytes(), mask)
        e.redo()
        XCTAssertEqual(e.layers.count, 2)
        XCTAssertEqual(e.bytes(of: try XCTUnwrap(e.activeLayer))[3000*4+3], 255)
    }

    func testEdgeRepairContinuesAColorBoundaryAcrossIrregularFeatheredGaps() throws {
        let w = 23
        for slope in [-0.8, 0, 0.6] {
            var rgba = [UInt8](repeating: 255, count: w*w*4)
            var mask = [UInt8](repeating: 0, count: w*w)
            for i in mask.indices {
                let x = i%w - 11, y = i/w - 11
                let above = Double(y) < slope * Double(x) + 1.5
                rgba[4*i] = above ? 225 : 20
                rgba[4*i+1] = above ? 30 : 233
                let radius = x*x + y*y
                if radius < 100 { mask[i] = radius > 80 ? 93 : 255 }
            }
            let smooth = try XCTUnwrap(SmoothRepair.patch(rgba, mask: mask, width: w, height: w))
            let edge = try XCTUnwrap(SmoothRepair.patch(rgba, mask: mask, width: w, height: w, followEdge: true))
            var smoothError = 0, edgeError = 0
            for i in mask.indices {
                XCTAssertEqual(edge[4*i+3], mask[i])
                for c in 0..<3 {
                    let reference = (Int(rgba[4*i+c]) * Int(mask[i]) + 127) / 255
                    smoothError += abs(Int(smooth[4*i+c]) - reference)
                    edgeError += abs(Int(edge[4*i+c]) - reference)
                    XCTAssertLessThanOrEqual(edge[4*i+c], mask[i])
                }
                if mask[i] != 0 { for c in 0..<4 { rgba[4*i+c] = 0 } }
            }
            XCTAssertLessThan(edgeError, smoothError)
            XCTAssertEqual(SmoothRepair.patch(rgba, mask: mask, width: w, height: w, followEdge: true), edge)
        }
    }

    func testEdgeRepairRejectsOversizedOpenAndTransparentBoundaries() {
        let n = 28
        var mask = [UInt8](repeating: 0, count: n*n)
        mask[n+1] = 255
        mask[24*n+24] = 1
        XCTAssertEqual(RepairRegion.enclosing(mask, width: n, height: n, mode: .edge),
                       RepairRegion(x: 0, y: 0, width: 26, height: 26))
        mask[n+25] = 255
        XCTAssertNil(RepairRegion.enclosing(mask, width: n, height: n, mode: .edge))
        XCTAssertNotNil(RepairRegion.enclosing(mask, width: n, height: n, mode: .smooth))
        mask[n+25] = 0
        mask[1] = 255
        XCTAssertNil(RepairRegion.enclosing(mask, width: n, height: n, mode: .edge))
        var rgba = [UInt8](repeating: 255, count: 36)
        rgba[4+3] = 254
        XCTAssertNil(SmoothRepair.patch(rgba, mask: [0,0,0,0,255,0,0,0,0], width: 3, height: 3, followEdge: true))
    }

    @MainActor func testEdgeRepairIsAnIndependentEditableLayerWithUndo() async throws {
        let w = 72, h = 64
        let e = try engine(w, h)
        let original = try XCTUnwrap(e.activeLayer)
        var rgba = [UInt8](repeating: 255, count: w*h*4)
        var mask = [UInt8](repeating: 0, count: w*h)
        for i in mask.indices {
            let x = i%w, y = i/w
            rgba[4*i] = x < 40 ? 24 : 235
            if (34...45).contains(x), (13...24).contains(y) {
                mask[i] = y == 13 ? 80 : 255
                for c in 0..<4 { rgba[4*i+c] = 0 }
            }
        }
        e.setBytes(rgba, of: original)
        e.restoreSelection(mask)
        e.repairEdgeSelection()
        for _ in 0..<250 {
            if !e.isSelectingSubject { break }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertFalse(e.isSelectingSubject)
        XCTAssertEqual(e.activeLayer?.name, "Edge repair")
        XCTAssertEqual(e.layers.count, 2)
        let patch = e.bytes(of: try XCTUnwrap(e.activeLayer))
        XCTAssertLessThan(patch[4*(18*w+37)], 60)
        XCTAssertGreaterThan(patch[4*(18*w+42)], 195)
        XCTAssertEqual(alpha(e, 40, 13), 80)
        XCTAssertEqual(alpha(e, 39, 12), 0)
        XCTAssertEqual(e.bytes(of: original), rgba)
        e.undo()
        XCTAssertEqual(e.activeLayer?.id, original.id)
        XCTAssertEqual(e.selectionBytes(), mask)
        e.redo()
        XCTAssertEqual(e.activeLayer?.name, "Edge repair")
    }

    func testSmoothRepairUsesOnlyOpaqueRimAndRespectsFeatherAndSeparateHoles() throws {
        let w = 40, h = 19
        var pixels = [UInt8](repeating: 255, count: w*h*4)
        var mask = [UInt8](repeating: 0, count: w*h)
        for i in mask.indices {
            let x = i%w, y = i/w
            pixels[4*i] = x < 20 ? UInt8(3*x + 4*y) : 219
            if (3...15).contains(y), (4...16).contains(x) || (29...35).contains(x) {
                mask[i] = y == 3 ? 80 : 255
            }
        }
        let original = try XCTUnwrap(SmoothRepair.patch(pixels, mask: mask, width: w, height: h))
        for i in mask.indices {
            XCTAssertEqual(original[4*i+3], mask[i])
            let expected = (Int(pixels[4*i])*Int(mask[i])+127)/255
            XCTAssertLessThanOrEqual(abs(Int(original[4*i])-expected), 1)
            if mask[i] > 0 { for c in 0..<4 { pixels[4*i+c] = 0 } }
        }
        XCTAssertEqual(SmoothRepair.patch(pixels, mask: mask, width: w, height: h), original)
        pixels[4*(4*w+3)+3] = 254
        XCTAssertNil(SmoothRepair.patch(pixels, mask: mask, width: w, height: h))
    }

    func testSmoothRepairRejectsLargeAndOpenSelectionsBeforeReadingPaint() {
        let n = 140
        var mask = [UInt8](repeating: 0, count: n*n)
        mask[n+1] = 255
        mask[n*128+128] = 255
        XCTAssertEqual(RepairRegion.enclosing(mask, width: n, height: n, mode: .smooth),
                       RepairRegion(x: 0, y: 0, width: 130, height: 130))
        mask[n+129] = 1
        XCTAssertNil(RepairRegion.enclosing(mask, width: n, height: n, mode: .smooth))
        mask[n+129] = 0; mask[1] = 255
        XCTAssertNil(RepairRegion.enclosing(mask, width: n, height: n, mode: .smooth))
        XCTAssertNil(SmoothRepair.patch([], mask: mask, width: n, height: n))
        XCTAssertNil(SmoothRepair.patch(Array(repeating: 255, count: 36),
                                        mask: [1,0,0,0,0,0,0,0,0], width: 3, height: 3))
    }

    @MainActor func testSmoothRepairCreatesEditableLayerAndUndoRestoresOriginalAndMask() async throws {
        let w = 96, h = 80
        let e = try engine(w, h)
        let original = try XCTUnwrap(e.activeLayer)
        var rgba = [UInt8](repeating: 255, count: w*h*4)
        var mask = [UInt8](repeating: 0, count: w*h)
        for y in 37...50 { for x in 18...33 {
            mask[y*w+x] = x == 18 ? 97 : 255
            rgba[4*(y*w+x)] = 0
        } }
        e.setBytes(rgba, of: original)
        e.restoreSelection(mask)
        e.repairSmoothSelection()
        for _ in 0..<250 {
            if !e.isSelectingSubject { break }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertFalse(e.isSelectingSubject)
        XCTAssertEqual(e.activeLayer?.name, "Smooth repair")
        XCTAssertEqual(e.layers.count, 2)
        XCTAssertEqual(alpha(e, 18, 37), 97)
        XCTAssertEqual(alpha(e, 19, 37), 255)
        XCTAssertEqual(alpha(e, 17, 37), 0)
        XCTAssertEqual(e.bytes(of: try XCTUnwrap(e.activeLayer))[4*(37*w+19)], 255)
        XCTAssertEqual(e.bytes(of: original), rgba)
        e.undo()
        XCTAssertEqual(e.activeLayer?.id, original.id)
        XCTAssertEqual(e.selectionBytes(), mask)
        e.redo()
        XCTAssertEqual(e.layers.count, 2)
        XCTAssertEqual(alpha(e, 18, 37), 97)
    }

    func testTextureRepairCopiesUnselectedMaterialAndPreservesFeather() throws {
        let w = 71
        var original = [UInt8](repeating: 255, count: w*w*4)
        var mask = [UInt8](repeating: 0, count: w*w)
        for i in mask.indices {
            let x = i%w, y = i/w
            original[i*4] = UInt8((x%5)*35)
            original[i*4+1] = UInt8((y%7)*29)
            if (26...44).contains(x), (27...43).contains(y) { mask[i] = x == 26 ? 100 : 255 }
        }
        var damaged = original
        for i in mask.indices where mask[i] != 0 {
            for c in 0..<4 { damaged[i*4+c] = 0 }
        }
        let patch = try XCTUnwrap(TextureRepair.patch(damaged, mask: mask, width: w, height: w))
        for i in mask.indices {
            for c in 0..<4 {
                let expected = UInt8((Int(original[i*4+c]) * Int(mask[i]) + 127) / 255)
                XCTAssertEqual(patch[i*4+c], expected)
            }
        }
        let hidden = [UInt8](repeating: 255, count: w*w)
        XCTAssertNil(TextureRepair.patch(original, mask: hidden, width: w, height: w))
        XCTAssertNil(TextureRepair.patch([], mask: mask, width: w, height: w))
    }

    @MainActor func testCroppedRepairPreservesOffsetFeatherAndUndo() async throws {
        let w = 841, h = 625
        let e = try engine(w, h)
        let original = try XCTUnwrap(e.activeLayer)
        let rgba = [UInt8](repeating: 255, count: 4*w*h)
        e.setBytes(rgba, of: original)
        var mask = [UInt8](repeating: 0, count: w*h)
        for y in 415..<430 { for x in 51..<60 { mask[y*w+x] = x == 51 ? 96 : 255 } }
        let region = try XCTUnwrap(RepairRegion.enclosing(mask, width: w, height: h, mode: .ink))
        XCTAssertEqual(region, RepairRegion(x: 11, y: 375, width: 89, height: 95))
        e.restoreSelection(mask)
        e.repairInkSelection()
        for _ in 0..<250 {
            if !e.isSelectingSubject { break }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertFalse(e.isSelectingSubject)
        XCTAssertFalse(e.hasSelection)
        XCTAssertEqual(e.layers.count, 2)
        XCTAssertEqual(alpha(e, 51, 415), 96)
        XCTAssertEqual(alpha(e, 52, 415), 255)
        XCTAssertEqual(alpha(e, 53, 430), 0)
        XCTAssertEqual(alpha(e, w-1, h-1), 0)
        e.undo()
        XCTAssertEqual(e.activeLayer?.id, original.id)
        XCTAssertEqual(e.bytes(of: original), rgba)
        XCTAssertEqual(e.selectionBytes(), mask)
    }

    func testInkRepairOnlyBridgesSupportedSelectedPixels() throws {
        let w = 17, h = 11
        var image = [UInt8](repeating: 255, count: w * h * 4)
        let mid = 5 * w + 8
        for x in 0..<w where x != 8 {
            for c in 0..<3 { image[4 * (5 * w + x) + c] = 0 }
        }
        var mask = [UInt8](repeating: 0, count: w * h)
        mask[mid] = 200
        let patch = try XCTUnwrap(InkRepair.patch(image, mask: mask, width: w, height: h))
        XCTAssertEqual(patch.filter { $0 > 0 }, [200])
        XCTAssertEqual(patch[mid * 4 + 3], 200)
        XCTAssertNil(InkRepair.patch(image, mask: Array(repeating: 255, count: mask.count), width: w, height: h))
        XCTAssertNil(InkRepair.patch([], mask: mask, width: w, height: h))
    }


    func testSlantedInkRepairPreservesSpaceBetweenStrokesAndStaysInsideBrush() throws {
        let w = 81, center = w / 2
        for round in [false, true] {
            for vertical in [false, true] {
                var image = [UInt8](repeating: 255, count: w * w * 4)
                var mask = [UInt8](repeating: 0, count: w * w)
                var actual = [UInt8](repeating: 255, count: w * w)
                for y in 0..<w {
                    for x in 0..<w {
                        let u = (vertical ? y : x) - center
                        let v = (vertical ? x : y) - center
                        let i = y*w+x
                        let d = abs(abs(Double(v)-0.5*Double(u))-4)
                        let grey = UInt8((min(1, max(0, d-0.5))*255).rounded())
                        actual[i] = grey
                        let brush = round ? (u*u+v*v <= 16*16) : (abs(u) <= 7 && abs(v) <= 17)
                        if brush { mask[i] = 255 }
                        else { for c in 0..<3 { image[4*i+c] = grey } }
                    }
                }
                let patch = try XCTUnwrap(InkRepair.patch(image, mask: mask, width: w, height: w))
                var hit = 0, missed = 0, extra = 0, outside = 0
                for i in mask.indices {
                    if mask[i] == 0 {
                        if patch[i*4+3] != 0 { outside += 1 }
                        continue
                    }
                    let ink = patch[i*4] < 128 && patch[i*4+3] != 0
                    if actual[i] < 128 {
                        if ink { hit += 1 } else { missed += 1 }
                    } else if ink { extra += 1 }
                }
                XCTAssertEqual(outside, 0)
                XCTAssertGreaterThan(hit, 0)
                XCTAssertGreaterThan(2*hit, 3*(missed+extra))
            }
        }
    }

    private func engine(_ w: Int = 64, _ h: Int = 64) throws -> DrawEngine {
        guard let e = DrawEngine(width: w, height: h) else { throw XCTSkip("SKIP-GPU: no Metal device") }
        return e
    }
    private func alpha(_ e: DrawEngine, _ x: Int, _ y: Int) -> UInt8 { e.bytes(of: e.activeLayer!)[(y * e.width + x) * 4 + 3] }
    private func wait(_ e: DrawEngine) { let cb = e.queue.makeCommandBuffer()!; cb.commit(); cb.waitUntilCompleted() }

    @MainActor func testSelectedDrawingLayerExportsInIsolationAndDraftReopens() throws {
        let e = try engine()
        e.brush.size = 8
        e.beginStroke(at: SIMD2(14, 16), pressure: 1); e.endStroke()
        let selected = try XCTUnwrap(e.addLayer(name: "Selected"))
        e.beginStroke(at: SIMD2(36, 30), pressure: 1); e.endStroke()
        let reference = try XCTUnwrap(e.addLayer(name: "Tracing reference"))
        e.beginStroke(at: SIMD2(54, 51), pressure: 1); e.endStroke()
        e.referenceLayerID = reference.id
        e.activeIndex = 1
        e.animating = true
        e.fps = 18
        wait(e)
        let part = try XCTUnwrap(e.partPNG(for: selected.id))
        XCTAssertEqual(part.name, "Selected")
        XCTAssertTrue(part.rect.contains(CGPoint(x: 36, y: 30)))
        XCTAssertFalse(part.rect.contains(CGPoint(x: 14, y: 16)))
        XCTAssertNil(e.partPNG(for: reference.id))
        XCTAssertEqual(e.partPNGs().count, 2)

        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let files = DrawingFiles(folder: directory)
        let composition = UUID()
        let draft = try files.checkpoint(.init(name: "Rough", composition: composition, layer: nil), engine: e)
        XCTAssertEqual(files.list(in: composition).map(\.id), [draft.id])
        let reopened = try XCTUnwrap(files.open(draft))
        XCTAssertEqual(reopened.layers.map(\.name), e.layers.map(\.name))
        XCTAssertEqual(reopened.activeLayer?.name, "Selected")
        XCTAssertEqual(reopened.referenceLayerID, reopened.layers.last?.id)
        XCTAssertEqual(reopened.fps, 18)
        XCTAssertTrue(reopened.animating)
        XCTAssertEqual(reopened.activeLayer.flatMap { reopened.partPNG(for: $0.id)?.rect }, part.rect)
    }

    func testDrawingDraftDuplicateAndSelectionMetadataKeepEditableLayers() throws {
        let drawing = try engine()
        let middle = try XCTUnwrap(drawing.addLayer(name: "Ink"))
        drawing.beginStroke(at: SIMD2(20, 20), pressure: 1)
        drawing.endStroke()
        _ = drawing.addLayer(name: "Notes")
        drawing.referenceLayerID = middle.id
        drawing.animating = true
        drawing.fps = 18
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let files = DrawingFiles(folder: folder)
        let original = try files.checkpoint(.init(name: "Linked", composition: UUID(), layer: UUID()), engine: drawing)
        let selected = try files.updateActiveLayer(1, in: original)
        let copy = try files.duplicate(selected)
        XCTAssertNotEqual(copy.id, original.id)
        XCTAssertNil(copy.layer)
        try files.delete(selected)
        let reopened = try XCTUnwrap(files.open(copy))
        XCTAssertEqual(reopened.activeLayer?.name, "Ink")
        XCTAssertEqual(reopened.layers.map(\.name), drawing.layers.map(\.name))
        XCTAssertEqual(reopened.referenceLayerID, reopened.activeLayer?.id)
        XCTAssertTrue(reopened.animating)
        XCTAssertEqual(reopened.fps, 18)
        XCTAssertGreaterThan(alpha(reopened, 20, 20), 128)
    }

    func testShortStrokeReachesLastTouchWithoutWideningAtLift() throws {
        let drawing = try engine()
        drawing.brush.size = 20
        drawing.brush.stabilizer = 1
        drawing.beginStroke(at: SIMD2(10, 32), pressure: 0.1)
        drawing.endStroke(at: SIMD2(45, 32), pressure: 0.1)
        XCTAssertGreaterThan(alpha(drawing, 44, 32), 128)
        XCTAssertEqual(alpha(drawing, 44, 38), 0)
    }

    func testLayerThumbnailKeepsAspectAndAlpha() async throws {
        let drawing = try engine(120, 60)
        let layer = try XCTUnwrap(drawing.activeLayer)
        drawing.brush.size = 24
        drawing.beginStroke(at: SIMD2(30, 14), pressure: 1)
        drawing.endStroke()
        let preview = await drawing.thumbnail(of: layer)
        let image = try XCTUnwrap(preview?.cgImage)
        XCTAssertEqual(image.width, 64)
        XCTAssertEqual(image.height, 32)
        XCTAssertEqual(image.alphaInfo, .premultipliedLast)
        let data = try XCTUnwrap(image.dataProvider?.data) as Data
        XCTAssertGreaterThan(data[(7 * 64 + 16) * 4 + 3], 128)
        XCTAssertEqual(data[(30 * 64 + 60) * 4 + 3], 0)
    }

    func testBrushStrokePaints() throws {
        let e = try engine()
        e.brush.size = 6; e.brush.color = RGBA(1, 0, 0)
        e.beginStroke(at: SIMD2(10, 32), pressure: 1)
        for x in stride(from: 10.0, through: 54, by: 2) { e.continueStroke(to: SIMD2(x, 32), pressure: 1) }
        e.endStroke(); wait(e)
        XCTAssertGreaterThan(alpha(e, 30, 32), 200)
        XCTAssertEqual(alpha(e, 30, 5), 0)
    }

    func testEraserAndUndo() throws {
        let e = try engine()
        e.brush.size = 20
        e.beginStroke(at: SIMD2(32, 32), pressure: 1); e.endStroke(); wait(e)
        XCTAssertGreaterThan(alpha(e, 32, 32), 200)
        e.brush.kind = .eraser
        e.beginStroke(at: SIMD2(32, 32), pressure: 1); e.endStroke(); wait(e)
        XCTAssertLessThan(alpha(e, 32, 32), 20)
        e.undo()
        XCTAssertGreaterThan(alpha(e, 32, 32), 200)
    }

    func testSelectionLimitsPaintingAndCutPaste() throws {
        let e = try engine()
        e.selectLasso([SIMD2(0, 0), SIMD2(32, 0), SIMD2(32, 64), SIMD2(0, 64)])
        e.brush.size = 80
        e.beginStroke(at: SIMD2(32, 32), pressure: 1); e.endStroke(); wait(e)
        XCTAssertGreaterThan(alpha(e, 10, 32), 200)
        XCTAssertEqual(alpha(e, 50, 32), 0, "painted outside the selection")
        e.cutSelection()
        XCTAssertEqual(alpha(e, 10, 32), 0)
        e.paste()
        XCTAssertEqual(e.layers.count, 2)
        XCTAssertGreaterThan(alpha(e, 10, 32), 200)
    }

    func testBucketFillStopsAtLines() throws {
        let e = try engine()
        e.brush.size = 3; e.brush.hardness = 0.99
        // Vertical wall at x = 32.
        e.beginStroke(at: SIMD2(32, 0), pressure: 1)
        for y in stride(from: 0.0, through: 64, by: 1) { e.continueStroke(to: SIMD2(32, y), pressure: 1) }
        e.endStroke(); wait(e)
        e.brush.color = RGBA(0, 0, 1)
        e.fill(at: SIMD2(10, 10), tolerance: 0.1)
        XCTAssertGreaterThan(alpha(e, 10, 50), 200)
        XCTAssertEqual(alpha(e, 55, 10), 0, "fill leaked past the line")
    }

    func testClippingLayerOnlyShowsOverBase() throws {
        let e = try engine()
        e.brush.size = 20
        e.beginStroke(at: SIMD2(16, 16), pressure: 1); e.endStroke()
        let top = e.addLayer(name: "clip")!
        top.clipping = true
        e.brush.color = RGBA(0, 1, 0); e.brush.size = 200
        e.beginStroke(at: SIMD2(32, 32), pressure: 1); e.endStroke(); wait(e)
        let cb = e.queue.makeCommandBuffer()!; e.encodeComposite(cb); cb.commit(); cb.waitUntilCompleted()
        var px = [UInt8](repeating: 0, count: 64 * 64 * 4)
        e.canvas.getBytes(&px, bytesPerRow: 64 * 4, from: MTLRegionMake2D(0, 0, 64, 64), mipmapLevel: 0)
        XCTAssertGreaterThan(px[(16 * 64 + 16) * 4 + 1], 200, "clip layer missing over base")
        XCTAssertEqual(px[(50 * 64 + 50) * 4 + 3], 0, "clip layer leaked outside base")
    }

    func testSaveLoadRoundTripAndFlatten() throws {
        let e = try engine()
        e.brush.size = 10
        e.beginStroke(at: SIMD2(20, 20), pressure: 1); e.endStroke(); wait(e)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let id = UUID()
        _ = try e.save(doc: id, folder: dir)
        let back = try XCTUnwrap(DrawEngine.load(doc: id, folder: dir))
        XCTAssertGreaterThan(back.bytes(of: back.activeLayer!)[(20 * 64 + 20) * 4 + 3], 200)
        XCTAssertNotNil(e.flattenedPNG())
    }

    func testFloodMaskGapClose() {
        // 10x10 white ring with a 1px gap; gap closing keeps the inside separate.
        let w = 10, h = 10
        var px = [UInt8](repeating: 0, count: w * h * 4)
        for i in 0..<10 {
            for (x, y) in [(i, 0), (i, 9), (0, i), (9, i)] where !(x == 9 && y == 5) {
                let o = (y * w + x) * 4; px[o] = 255; px[o + 1] = 255; px[o + 2] = 255; px[o + 3] = 255
            }
        }
        let leaky = DrawEngine.floodMask(px, w, h, 4, 4, 0.1)
        let closed = DrawEngine.floodMask(px, w, h, 4, 4, 0.1, gapClose: 1)
        XCTAssertEqual(leaky[0], 0) // corner is a wall pixel
        XCTAssertGreaterThan(leaky.filter { $0 > 0 }.count, closed.filter { $0 > 0 }.count - 1)
    }
}
