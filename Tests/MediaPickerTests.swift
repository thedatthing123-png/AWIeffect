import UIKit
import XCTest
@testable import AWIeffect

final class MediaPickerTests: XCTestCase {
    func testQueueIgnoresCancelledAndDuplicatePhotosCallbacks() throws {
        var batch = MediaImportQueue<String>()
        batch.begin(["still", "clip"])
        let cancelled = try XCTUnwrap(batch.current)
        batch.stop()
        XCTAssertFalse(batch.busy)
        batch.begin(["still", "clip"])
        let first = try XCTUnwrap(batch.current)
        XCTAssertEqual(first.item, cancelled.item)
        batch.finish(cancelled.id, success: true)
        XCTAssertEqual(batch.current?.id, first.id)
        batch.finish(first.id, success: false)
        let last = try XCTUnwrap(batch.current)
        XCTAssertEqual(batch.position, 2)
        XCTAssertEqual(last.item, "clip")
        batch.finish(first.id, success: true)
        XCTAssertEqual(batch.current?.id, last.id)
        batch.finish(last.id, success: true)
        XCTAssertFalse(batch.busy)
        XCTAssertEqual(batch.failed, 1)
        batch.begin(["still"])
        XCTAssertEqual(batch.failed, 0)
        XCTAssertEqual(batch.total, 1)
    }

    func testStopWaitsForOneLibraryWriteAndDropsRemainingWork() throws {
        var batch = MediaImportQueue<Int>()
        batch.begin([1, 2, 3])
        let writing = try XCTUnwrap(batch.current)
        batch.stop(finishingWrite: true)
        XCTAssertTrue(batch.busy)
        batch.begin([4])
        XCTAssertEqual(batch.current?.id, writing.id)
        batch.finish(writing.id, success: true)
        XCTAssertFalse(batch.busy)
        XCTAssertTrue(batch.stopped)
    }

    @MainActor
    func testExplicitStartForMixedBatchAndOriginalShortcutDefaults() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ProjectStore(root: root)
        var project = Project.new(name: "Media", width: 80, height: 80, fps: 24, duration: 4)
        project.autoLength = false
        try store.save(project)
        let editor = EditorState(project: project, store: store)
        editor.currentTime = 1.25
        let image = UIGraphicsImageRenderer(size: CGSize(width: 8, height: 8)).pngData { context in
            UIColor.orange.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
        }
        let video = LayerContent.video(fileName: "clip.mov", pixelWidth: 160, pixelHeight: 80, hasAudio: false)
        XCTAssertFalse(editor.addImage(data: Data(), ext: "png"))
        XCTAssertFalse(editor.insertImportedMedia(video, duration: .nan, startingAt: 0))
        XCTAssertTrue(editor.project.layers.isEmpty)
        XCTAssertTrue(editor.addImage(data: image, ext: "png"))
        XCTAssertEqual(editor.selectedLayer?.inPoint, 0)
        XCTAssertTrue(editor.insertImportedMedia(video, title: "Clip", duration: 2, startingAt: nil))
        XCTAssertEqual(editor.selectedLayer?.inPoint, 1.25)
        XCTAssertTrue(editor.addImage(data: image, ext: "png", startingAt: 2.01))
        XCTAssertTrue(editor.insertImportedMedia(video, title: "Top", duration: 3, startingAt: 2.01))
        XCTAssertEqual(editor.project.layers.map(\.inPoint), [2, 2, 1.25, 0])
        XCTAssertEqual(editor.project.duration, 5)
        XCTAssertEqual(editor.selectedLayer?.name, "Top")
        XCTAssertTrue(editor.insertImportedMedia(video, duration: 1, startingAt: 0))
        XCTAssertEqual(editor.selectedLayer?.inPoint, 0)
    }

    @MainActor
    func testFilesImportPersistsSourceAfterOriginalIsRemoved() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ProjectStore(root: root)
        let project = Project.new(name: "Files", width: 80, height: 80, fps: 24, duration: 4)
        try store.save(project)
        let editor = EditorState(project: project, store: store)
        let original = root.appendingPathComponent("Layer.png")
        let bytes = UIGraphicsImageRenderer(size: CGSize(width: 8, height: 4)).pngData { context in
            UIColor.cyan.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 8, height: 4))
        }
        try bytes.write(to: original)
        try await editor.addPickedFile(original, startingAt: 4)
        try FileManager.default.removeItem(at: original)
        let layer = try XCTUnwrap(editor.selectedLayer)
        XCTAssertEqual(layer.name, "Layer")
        XCTAssertEqual(layer.inPoint, 4 - 1.0 / 24, accuracy: 1e-8)
        guard case .image(let file, _, _) = layer.content else { return XCTFail("Expected a still layer") }
        XCTAssertEqual(try Data(contentsOf: editor.mediaURL(file)), bytes)
    }
}
