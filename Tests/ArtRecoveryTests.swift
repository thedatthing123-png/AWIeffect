import XCTest
@testable import AWIeffect

@MainActor final class ArtRecoveryTests: XCTestCase {
    private func canvas() throws -> DrawEngine {
        guard let engine = DrawEngine(width: 32, height: 32) else { throw XCTSkip("SKIP-GPU: Metal unavailable") }
        return engine
    }

    func testSoftSelectionArchiveAndDamagedRuns() throws {
        let samples: [[UInt8]] = [[UInt8](repeating: 127, count: 1024),
                                  (0..<1024).map { UInt8($0 % 256) }, [0, 127, 255]]
        for pixels in samples {
            let archived = DrawSelectionArchive(pixels)
            let data = try JSONEncoder().encode(archived)
            let copy = try JSONDecoder().decode(DrawSelectionArchive.self, from: data)
            XCTAssertEqual(copy.decode(width: pixels.count, height: 1), pixels)
            XCTAssertNil(copy.decode(width: pixels.count + 1, height: 1))
            XCTAssertNil(copy.decode(width: .max, height: .max))
        }
        // Zero, odd, truncated, and overlong runs are rejected.
        for bytes: [UInt8] in [[0, 1], [1], [3, 255], [5, 255]] {
            let data = try JSONSerialization.data(withJSONObject: ["packed": true, "data": Data(bytes).base64EncodedString()])
            XCTAssertNil(try JSONDecoder().decode(DrawSelectionArchive.self, from: data).decode(width: 4, height: 1))
        }
    }

    func testDraftKeepsLayerIDsSelectionAndEditableAnimationState() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let e = try canvas()
        e.referenceLayerID = e.activeLayer?.id
        let ink = try XCTUnwrap(e.addLayer(name: "Ink"))
        ink.clipping = true
        ink.alphaLock = true
        _ = e.addLayer(name: "Highlights")
        e.activeIndex = 1
        e.animating = true
        e.fps = 18
        var mask = [UInt8](repeating: 0, count: 1024)
        mask[7] = 64
        mask[8] = 255
        e.restoreSelection(mask)
        let files = DrawingFiles(folder: folder)
        let draft = try files.checkpoint(.init(name: "Repair", composition: UUID(), layer: nil), engine: e)
        let copy = try files.duplicate(draft)
        try files.delete(draft)
        let restored = try XCTUnwrap(files.open(copy))
        XCTAssertEqual(restored.layers.map(\.id), e.layers.map(\.id))
        XCTAssertEqual(restored.activeLayer?.id, ink.id)
        XCTAssertEqual(restored.activeLayer?.clipping, true)
        XCTAssertEqual(restored.activeLayer?.alphaLock, true)
        XCTAssertEqual(restored.referenceLayerID, e.referenceLayerID)
        XCTAssertEqual(restored.selectionBytes(), mask)
        XCTAssertTrue(restored.hasSelection)
        XCTAssertTrue(restored.animating)
        XCTAssertEqual(restored.fps, 18)
        restored.restoreSelection([1])
        XCTAssertEqual(restored.selectionBytes(), mask)
    }

    func testUndoRedoReferenceAndDuplicateDoesNotFlattenLayers() throws {
        let e = try canvas()
        let guide = try XCTUnwrap(e.activeLayer)
        e.referenceLayerID = guide.id
        let ink = try XCTUnwrap(e.addLayer(name: "Ink", recordHistory: true))
        ink.alphaLock = true
        ink.clipping = true
        ink.visible = false
        e.duplicateActiveLayer()
        let duplicate = try XCTUnwrap(e.activeLayer)
        XCTAssertTrue(duplicate.alphaLock)
        XCTAssertTrue(duplicate.clipping)
        XCTAssertFalse(duplicate.visible)
        e.moveActiveLayer(up: false)
        e.undo()
        XCTAssertEqual(e.layers.map(\.id), [guide.id, ink.id, duplicate.id])
        e.undo()
        XCTAssertEqual(e.activeLayer?.id, ink.id)
        e.undo()
        XCTAssertEqual(e.layers.map(\.id), [guide.id])
        e.redo()
        e.deleteLayers([guide.id])
        XCTAssertNil(e.referenceLayerID)
        e.undo()
        XCTAssertEqual(e.referenceLayerID, guide.id)
        XCTAssertEqual(e.frameLayers.map(\.id), [ink.id])
        e.redo()
        XCTAssertNil(e.referenceLayerID)
    }

    func testLiveAdjustmentCannotDestroyRedoOrReplaceCheckpoint() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let e = try canvas()
        let files = DrawingFiles(folder: folder)
        let d = try files.checkpoint(.init(name: "Before", composition: UUID(), layer: nil), engine: e)
        e.addFrame(copyCurrent: false)
        e.undo()
        XCTAssertTrue(e.canRedo)
        e.beginFilter()
        XCTAssertFalse(e.canCheckpoint)
        XCTAssertThrowsError(try files.checkpoint(d, engine: e))
        e.cancelFilter()
        XCTAssertTrue(e.canRedo)
        e.redo()
        XCTAssertEqual(e.layers.count, 2)
        XCTAssertEqual(files.open(d)?.layers.count, 1)
        e.beginSelectStroke(at: SIMD2(16, 16), radius: 4, subtract: false)
        XCTAssertFalse(e.canCheckpoint)
        e.endSelectStroke(snapToSubject: false)
        XCTAssertTrue(e.canCheckpoint)
    }

    func testTimelineUndoRestoresOriginalDocumentAndNewDraftCannotHijackIt() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let project = Project.new(name: "Undo", width: 64, height: 64, fps: 30, duration: 1)
        let store = ProjectStore(root: root)
        let editor = EditorState(project: project, store: store)
        let e = try canvas()
        let ink = try XCTUnwrap(e.activeLayer)
        let white = [UInt8](repeating: 255, count: 32 * 32 * 4)
        e.setBytes(white, of: ink)
        var matte = [UInt8](repeating: 0, count: 32 * 32)
        matte[20] = 119
        e.restoreSelection(matte)
        try editor.finishDrawing(e, editing: nil, output: .flattened)
        let first = try XCTUnwrap(editor.selectedLayer)
        let files = DrawingFiles(folder: root.appendingPathComponent("Drafts"))
        let old = try files.checkpoint(.init(name: "Ink", composition: project.id, layer: first.id,
                                              source: DrawingFiles.Source(first, frameTime: nil)), engine: e)
        XCTAssertTrue(old.matches(first, frameTime: nil))
        let black = (0..<32*32*4).map { UInt8($0 % 4 == 3 ? 255 : 0) }
        e.setBytes(black, of: ink)
        e.clearSelection()
        try editor.finishDrawing(e, editing: first.id, output: .flattened)
        let second = try XCTUnwrap(editor.selectedLayer)
        XCTAssertNotEqual(first.drawingID, second.drawingID)
        XCTAssertFalse(old.matches(second, frameTime: nil))
        let new = try files.relink(try files.checkpoint(old, engine: e), to: second)
        editor.undo()
        let undone = try XCTUnwrap(editor.project.layers.first { $0.id == first.id })
        XCTAssertFalse(new.matches(undone, frameTime: nil))
        let restored = try XCTUnwrap(editor.makeDrawEngine(editing: undone))
        let layer = try XCTUnwrap(restored.activeLayer)
        XCTAssertEqual(layer.id, ink.id)
        XCTAssertEqual(restored.bytes(of: layer), white)
        XCTAssertEqual(restored.selectionBytes(), matte)
        editor.redo()
        let latest = try XCTUnwrap(editor.makeDrawEngine(editing: editor.project.layers.first))
        XCTAssertEqual(latest.bytes(of: try XCTUnwrap(latest.activeLayer)), black)
        XCTAssertFalse(latest.hasSelection)
    }

    func testIncompleteDocumentNeverSubstitutesABlankLayer() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let e = try canvas()
        _ = e.addLayer(name: "Fine lines")
        let doc = try e.save(doc: UUID(), folder: folder)
        try FileManager.default.removeItem(at: folder.appendingPathComponent(doc.layers[1].file))
        XCTAssertNil(DrawEngine.load(doc: doc.id, folder: folder, requireComplete: true))
    }
}
