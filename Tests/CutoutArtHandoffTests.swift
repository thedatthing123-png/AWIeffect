import XCTest
import Combine
import UIKit
@testable import AWIeffect

@MainActor final class CutoutArtHandoffTests: XCTestCase {
    private func engine(_ width: Int = 64, _ height: Int = 64) throws -> DrawEngine {
        guard let engine = DrawEngine(width: width, height: height) else {
            throw XCTSkip("SKIP-GPU: Metal drawing unavailable")
        }
        return engine
    }

    func testCopyPartKeepsSoftAlphaOriginalAndUndoSelection() throws {
        let e = try engine()
        let original = try XCTUnwrap(e.activeLayer)
        original.opacity = 0.75
        let source = [UInt8](repeating: 255, count: 64 * 64 * 4)
        e.setBytes(source, of: original)
        var mask = [UInt8](repeating: 0, count: 64 * 64)
        let i = 11 * 64 + 23
        mask[i] = 128
        mask[i + 1] = 255
        e.restoreSelection(mask)
        e.liftSelectionToLayer()
        let part = try XCTUnwrap(e.activeLayer)
        XCTAssertNotEqual(part.id, original.id)
        XCTAssertEqual(part.opacity, 0.75)
        XCTAssertEqual(e.bytes(of: original), source)
        let pixels = e.bytes(of: part)
        XCTAssertEqual(Array(pixels[(i * 4)..<(i * 4 + 4)]), [128, 128, 128, 128])
        XCTAssertEqual(pixels[(i + 1) * 4 + 3], 255)
        XCTAssertEqual(pixels[(i - 1) * 4 + 3], 0)
        XCTAssertFalse(e.hasSelection)
        XCTAssertEqual(e.partPNG(for: part.id)?.rect, CGRect(x: 23, y: 11, width: 2, height: 1))
        e.undo()
        XCTAssertEqual(e.layers.map(\.id), [original.id])
        XCTAssertEqual(e.activeLayer?.id, original.id)
        XCTAssertEqual(e.selectionBytes(), mask)
        e.redo()
        XCTAssertEqual(e.activeLayer?.id, part.id)
        XCTAssertEqual(e.bytes(of: part), pixels)
        XCTAssertFalse(e.hasSelection)
    }

    func testSourceFrameDraftAndNamedPartPreserveEyeInkAndHighlight() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ProjectStore(root: root)
        var project = Project.new(name: "Portrait prep", width: 64, height: 64, fps: 30, duration: 1)
        let original = try engine()
        var pixels = [UInt8](repeating: 255, count: 64 * 64 * 4)
        for y in 12..<16 {
            for x in 40..<49 where x != 43 || y != 13 {
                let start = (y * 64 + x) * 4
                pixels.replaceSubrange(start..<start + 4, with: [0, 0, 0, 255])
            }
        }
        let image = try XCTUnwrap(original.cgImage(pixels))
        let file = try store.importMedia(data: XCTUnwrap(UIImage(cgImage: image).pngData()), ext: "png", into: project.id)
        let source = project.makeLayer(name: "Portrait", content: .image(fileName: file, pixelWidth: 64, pixelHeight: 64),
                                       size: Vec2(64, 64))
        project.layers = [source]
        let editor = EditorState(project: project, store: store)
        let draft = try XCTUnwrap(editor.makeDrawEngine(editing: source, independentSource: true))
        let sourceCopy = try XCTUnwrap(draft.activeLayer)
        XCTAssertEqual(sourceCopy.name, "Portrait · Source copy")

        let crop = CGRect(x: 40, y: 12, width: 9, height: 4)
        let sourceImage = try XCTUnwrap(draft.partImage(for: sourceCopy.id, region: crop))
        XCTAssertEqual(sourceImage.width, 9)
        XCTAssertEqual(sourceImage.height, 4)
        let sourceBytes = try XCTUnwrap(sourceImage.dataProvider?.data) as Data
        let highlights = sourceBytes.enumerated().filter { $0.offset % 4 == 0 && $0.element > 240 }
        XCTAssertEqual(highlights.count, 1, "The white highlight must survive the source handoff.")
        XCTAssertEqual(highlights.first?.offset, (1 * 9 + 3) * 4)

        var mask = [UInt8](repeating: 0, count: 64 * 64)
        for y in 12..<16 {
            for x in 40..<49 { mask[y * 64 + x] = 255 }
        }
        draft.restoreSelection(mask)
        let part = try XCTUnwrap(draft.liftSelectionToLayer(name: "Eye · viewer right"))
        XCTAssertEqual(part.name, "Eye · viewer right")
        sourceCopy.visible = false
        let preview = try XCTUnwrap(draft.flattenedImage(region: crop))
        let partBytes = try XCTUnwrap(preview.dataProvider?.data) as Data
        XCTAssertEqual(partBytes, sourceBytes, "Every eye pixel should match in the assembled preview.")
        XCTAssertFalse(sourceCopy.visible)
        XCTAssertEqual(editor.project.layers, [source])
        XCTAssertEqual(draft.partPNG(for: part.id)?.rect, crop)
    }

    func testEmptySelectionCannotEraseLayerOrCreatePhantomPart() throws {
        let e = try engine()
        let layer = try XCTUnwrap(e.activeLayer)
        var pixels = [UInt8](repeating: 0, count: 64 * 64 * 4)
        pixels[3] = 255
        e.setBytes(pixels, of: layer)
        e.cutSelection()
        e.deleteSelection()
        e.liftSelectionToLayer()
        XCTAssertEqual(e.bytes(of: layer), pixels)
        var mask = [UInt8](repeating: 0, count: 64 * 64)
        mask[12] = 255
        e.restoreSelection(mask)
        e.liftSelectionToLayer()
        XCTAssertEqual(e.layers.count, 1)
        XCTAssertEqual(e.selectionBytes(), mask)
        XCTAssertFalse(e.canUndo)
    }

    func testSelectedAndBatchPartsAlignWithRecenteredDrawingAfterResize() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let project = Project.new(name: "Resized", width: 100, height: 80, fps: 30, duration: 2)
        let editor = EditorState(project: project, store: ProjectStore(root: root))
        let e = try engine()
        let art = try XCTUnwrap(e.activeLayer)
        var pixels = [UInt8](repeating: 0, count: 64 * 64 * 4)
        pixels[(11 * 64 + 17) * 4 + 3] = 255
        e.setBytes(pixels, of: art)
        for output in [DrawingOutput.selected(art.id), .parts] {
            try editor.finishDrawing(e, editing: nil, output: output)
            let part = try XCTUnwrap(editor.selectedLayer)
            XCTAssertEqual(part.size.staticValue, Vec2(1, 1))
            XCTAssertEqual(part.transform.position.staticValue, Vec2(35.5, 19.5))
            editor.undo()
            XCTAssertTrue(editor.project.layers.isEmpty)
        }
    }

    func testSavedCutoutCopiesOnlyVisiblePartAndKeepsOriginalThroughUndoAndReopen() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ProjectStore(root: root)
        var p = Project.new(name: "Hand", width: 64, height: 64, fps: 30, duration: 1)
        let e = try engine()
        let image = try XCTUnwrap(e.cgImage([UInt8](repeating: 255, count: 64 * 64 * 4)))
        let file = try store.importMedia(data: XCTUnwrap(UIImage(cgImage: image).pngData()), ext: "png", into: p.id)
        var source = p.makeLayer(name: "Sleeve", content: .image(fileName: file, pixelWidth: 64, pixelHeight: 64),
                                 size: Vec2(64, 64))
        var settings = CutoutSettings(mode: .drawn)
        settings.bakeID = "hand-edited"
        settings.bakeRate = 30
        settings.manualOnly = true
        settings.manualFrames = [0]
        settings.feather = 0
        source.cutout = settings
        var child = p.makeLayer(name: "Dependent", content: .solid, size: Vec2(64, 64))
        child.parentID = source.id
        p.layers = [child, source]
        let maskURL = store.mediaURL(CutoutBake.fileName("hand-edited", frame: 0), projectID: p.id)
        var mask = MatteFrame.filled(64, 64, 0)
        for y in 8..<24 { for x in 12..<30 { mask.bytes[y * 64 + x] = 255 } }
        try CutoutBake.save(mask, to: maskURL)
        let editor = EditorState(project: p, store: store)
        editor.select(source.id)
        let studio = CutoutStudioModel(state: editor, layer: source, url: editor.mediaURL(file))
        defer { studio.finish() }
        let ready = expectation(description: "Saved source and matte loaded")
        let subscription = studio.$frameLoading.filter { !$0 }.first().sink { _ in ready.fulfill() }
        await fulfillment(of: [ready], timeout: 15)
        withExtendedLifetime(subscription) {}
        XCTAssertFalse(studio.frameLoading)
        XCTAssertTrue(studio.canCopyArtwork)
        let result = await studio.artworkCopy()
        let session = try XCTUnwrap(result)
        XCTAssertNil(session.layerID)
        XCTAssertEqual(editor.project.layers, p.layers)
        let art = try XCTUnwrap(session.engine.activeLayer)
        let pixels = session.engine.bytes(of: art)
        XCTAssertGreaterThan(pixels[(14 * 64 + 20) * 4 + 3], 245)
        XCTAssertEqual(pixels[(45 * 64 + 20) * 4 + 3], 0)
        XCTAssertEqual(pixels[(14 * 64 + 45) * 4 + 3], 0)
        // Also exercise Send as One on a redraw linked to the source.
        try editor.finishDrawing(session.engine, editing: source.id, output: .flattened)
        let added = try XCTUnwrap(editor.selectedLayer)
        XCTAssertNotEqual(added.id, source.id)
        XCTAssertNil(added.cutout)
        XCTAssertNotNil(added.drawingID)
        XCTAssertEqual(Array(editor.project.layers.dropFirst()), p.layers)
        try store.save(editor.project)
        let reopened = try store.load(p.id)
        XCTAssertEqual(reopened.layers.first?.drawingID, added.drawingID)
        XCTAssertEqual(Array(reopened.layers.dropFirst()), p.layers)
        XCTAssertEqual(CutoutBake.load(maskURL), mask)
        let reloaded = try XCTUnwrap(editor.makeDrawEngine(editing: added))
        XCTAssertEqual(reloaded.partPNGs().map { $0.rect }, session.engine.partPNGs().map { $0.rect })
        editor.undo()
        XCTAssertEqual(editor.project.layers, p.layers)
        editor.redo()
        XCTAssertEqual(editor.project.layers.first?.id, added.id)
        XCTAssertEqual(CutoutBake.load(maskURL), mask)
    }
}
