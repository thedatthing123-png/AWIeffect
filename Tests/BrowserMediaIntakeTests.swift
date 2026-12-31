import AVFoundation
import WebKit
import ImageIO
import UniformTypeIdentifiers
import UIKit
import XCTest
@testable import AWIeffect

final class BrowserMediaIntakeTests: XCTestCase {
    @MainActor private func editor(in folder: URL) throws -> EditorState {
        let store = ProjectStore(root: folder)
        var project = Project.new(name: "Web", width: 100, height: 100, fps: 24, duration: 5)
        project.autoLength = false
        try store.save(project)
        return EditorState(project: project, store: store)
    }

    @MainActor private func still() -> Data {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: CGSize(width: 200, height: 80), format: format).pngData { ctx in
            UIColor.cyan.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 200, height: 80))
        }
    }

    @MainActor private func movingGIF() throws -> Data {
        let bytes = try XCTUnwrap(CFDataCreateMutable(nil, 0))
        let writer = try XCTUnwrap(CGImageDestinationCreateWithData(bytes, UTType.gif.identifier as CFString, 2, nil))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let canvas = UIGraphicsImageRenderer(size: CGSize(width: 64, height: 64), format: format)
        for color in [UIColor.red, UIColor.blue] {
            let image = canvas.image { context in
                color.setFill()
                context.fill(CGRect(x: 0, y: 0, width: 64, height: 64))
            }
            let metadata = [kCGImagePropertyGIFDictionary as String: [kCGImagePropertyGIFDelayTime as String: 0.2]]
            CGImageDestinationAddImage(writer, try XCTUnwrap(image.cgImage), metadata as CFDictionary)
        }
        XCTAssertTrue(CGImageDestinationFinalize(writer))
        return bytes as Data
    }

    @MainActor func testPinPreviewSavesAndAddsAtCapturedTimeWithoutSecondFetch() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let state = try editor(in: dir)
        let before = state.project
        let root = state.project.id
        let library = dir.appendingPathComponent("Library")
        let bytes = try movingGIF()
        let source = dir.appendingPathComponent("awi-pin-temp.jpg")
        let asset = "https://i.pinimg.com/originals/example.gif"
        var requests = 0
        let session = PinSession(library: library) { url in
            XCTAssertEqual(url.absoluteString, asset)
            requests += 1
            try bytes.write(to: source)
            return source
        }
        defer { session.close() }
        XCTAssertTrue(session.page.configuration.websiteDataStore.isPersistent)
        let link = "https://www.pinterest.com/pin/431/"
        let html = """
        <meta property="og:url" content="\(link)"><meta property="og:image" content="\(asset)">
        <main><button id="pin" onclick="history.pushState({},'', '/pin/431/')">Open Pin</button></main>
        """
        session.page.loadHTMLString(html, baseURL: PinDestination.search("ink"))
        for _ in 0..<150 {
            if !session.page.isLoading && session.page.url != nil { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTAssertNil(session.openPin)
        _ = try await session.page.evaluateJavaScript("document.getElementById('pin').click(); true")
        for _ in 0..<100 {
            if session.openPin == "431" { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertEqual(session.openPin, "431")
        session.addCurrentPin(saveOnly: true) { _ in XCTFail("Save must not insert") }
        session.addCurrentPin { _ in XCTFail("Ignore double tap while loading") }
        for _ in 0..<150 {
            if !session.waiting { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        let item = try XCTUnwrap(session.currentSaved, session.message)
        XCTAssertEqual(state.project, before)
        XCTAssertEqual(item.url.pathExtension, "gif")
        XCTAssertEqual(try Data(contentsOf: item.url), bytes)
        XCTAssertFalse(FileManager.default.fileExists(atPath: source.path))
        var file: URL?
        session.addCurrentPin { file = $0 }
        XCTAssertEqual(requests, 1)
        XCTAssertEqual(try UserLibrary.snapshot(in: library).items.count, 1)
        state.currentTime = 4
        try await state.insertBrowserMedia(file: XCTUnwrap(file), at: 1.25, projectID: root, rootID: root, libraryTitle: item.name)
        XCTAssertEqual(state.selectedLayer?.inPoint, 1.25)
        XCTAssertEqual(state.selectedLayer?.name, item.name)
        state.undo()
        XCTAssertEqual(state.project, before)
        XCTAssertEqual(try Data(contentsOf: item.url), bytes)
    }

    @MainActor func testSavePinRejectsHTMLBeforeWritingLibraryItem() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent("fake.jpg")
        try Data("<html>Login</html>".utf8).write(to: file)
        let library = dir.appendingPathComponent("Library")
        do {
            _ = try await EditorState.savePinOverlay(file: file, pin: "22", library: library)
            XCTFail("HTML cannot be stored as an overlay")
        } catch { XCTAssertFalse(FileManager.default.fileExists(atPath: library.path)) }
    }

    @MainActor func testGIFBytesSurviveBrowserPhotosFilesAndLibraryWithProxyNames() async throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: dir) }
        let state = try editor(in: dir)
        let root = state.project.id
        let bytes = try movingGIF()
        let source = dir.appendingPathComponent("awi-pin-proxy.mov")
        try bytes.write(to: source)
        let before = state.project
        state.currentTime = 4
        try await state.insertBrowserMedia(file: source, at: 1.26, projectID: root, rootID: root)
        XCTAssertEqual(state.selectedLayer?.name, "Pinterest GIF")
        XCTAssertEqual(state.selectedLayer?.inPoint, 1.25)
        XCTAssertEqual(state.panel, .clip)
        state.undo()
        XCTAssertEqual(state.project, before)
        state.redo()
        XCTAssertTrue(state.addImage(data: bytes, ext: "jpg", startingAt: 0.5))
        XCTAssertEqual(state.selectedLayer?.inPoint, 0.5)
        try await state.addPickedFile(source, startingAt: 2)
        XCTAssertEqual(state.selectedLayer?.inPoint, 2)
        let library = dir.appendingPathComponent("Library")
        let item = try UserLibrary.save(file: source, to: nil, in: library)
        XCTAssertEqual(item.url.pathExtension, "gif")
        try await state.addLibraryMedia(item, asOverlay: false)
        XCTAssertEqual(state.panel, .clip)
        try fm.removeItem(at: source)
        try state.store.save(state.project)
        let reopened = try state.store.load(root)
        XCTAssertEqual(reopened.layers.count, 4)
        for layer in reopened.layers {
            guard case .image(let name, 64, 64) = layer.content else { return XCTFail("Expected GIF canvas") }
            XCTAssertTrue(layer.isGIFImage)
            XCTAssertEqual(layer.outPoint, 5)
            let stored = state.mediaURL(name)
            XCTAssertEqual(try Data(contentsOf: stored), bytes)
            let image = try XCTUnwrap(CGImageSourceCreateWithURL(stored as CFURL, nil))
            XCTAssertEqual(CGImageSourceGetCount(image), 2)
        }
    }

    @MainActor func testGIFArtHandoffUsesCurrentFrameAndSendsSeparateDrawing() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let state = try editor(in: dir)
        let bytes = try movingGIF()
        XCTAssertTrue(state.addImage(data: bytes, ext: "gif"))
        let source = try XCTUnwrap(state.selectedLayer)
        state.currentTime = 0.25
        let engine = try XCTUnwrap(state.makeDrawEngine(editing: source))
        XCTAssertEqual(engine.sourceInfo?.frameTime, 0.25)
        XCTAssertNotEqual(DrawingFiles.Source(source, frameTime: 0), DrawingFiles.Source(source, frameTime: 0.25))
        let reference = try XCTUnwrap(engine.layers.first { $0.id == engine.referenceLayerID })
        let frame = engine.bytes(of: reference)
        let middle = (32 * 64 + 32) * 4
        XCTAssertLessThan(frame[middle], 25)
        XCTAssertGreaterThan(frame[middle + 2], 230)
        let paint = try XCTUnwrap(engine.activeLayer)
        XCTAssertNotEqual(paint.id, reference.id)
        engine.setBytes([UInt8](repeating: 255, count: 64 * 64 * 4), of: paint)
        try state.finishDrawing(engine, editing: source.id, output: .flattened)
        XCTAssertEqual(state.project.layers.count, 2)
        XCTAssertEqual(state.project.layers.last, source)
        XCTAssertNotNil(state.selectedLayer?.drawingID)
        state.undo()
        XCTAssertEqual(state.project.layers, [source])
        XCTAssertEqual(try Data(contentsOf: state.mediaURL(try XCTUnwrap(source.mediaFile))), bytes)
    }

    @MainActor func testPastePreservesOriginalAtCapturedFrameAndSupportsUndo() async throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: dir) }
        let state = try editor(in: dir)
        let root = state.project.id
        let url = dir.appendingPathComponent("Ocean.mov")
        let bytes = still()
        try bytes.write(to: url)
        state.currentTime = 4
        state.mutate("Title") { $0.name = "Keep my edit" }
        let before = state.project
        let id = try await state.insertBrowserMedia(file: url, at: 1.26, projectID: root, rootID: root)
        let layer = try XCTUnwrap(state.selectedLayer)
        XCTAssertEqual(layer.id, id)
        XCTAssertEqual(layer.name, "Ocean")
        XCTAssertEqual(layer.inPoint, 1.25, accuracy: 1e-8)
        XCTAssertEqual(layer.transform.scale.staticValue, Vec2(50, 50))
        XCTAssertEqual(state.currentTime, 4)
        XCTAssertEqual(state.undoStack.count, 2)
        guard case .image(let name, 200, 80) = layer.content else { return XCTFail("Expected a PNG") }
        XCTAssertTrue(name.hasSuffix(".png"))
        XCTAssertEqual(try Data(contentsOf: url), bytes)
        try fm.removeItem(at: url)
        let stored = state.store.mediaURL(name, projectID: root)
        XCTAssertEqual(try Data(contentsOf: stored), bytes)
        state.undo()
        XCTAssertEqual(state.project, before)
        state.redo()
        XCTAssertEqual(state.project.layers.first?.id, id)
        XCTAssertEqual(try Data(contentsOf: stored), bytes)
    }

    @MainActor func testChildInsertionWritesOnlyToRootAndRejectsStaleComposition() async throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: dir) }
        let state = try editor(in: dir)
        let root = state.project.id
        let source = dir.appendingPathComponent("awi-pin-" + UUID().uuidString)
        try still().write(to: source)
        state.mutate("Create") { p in
            let layer = p.makeLayer(name: "Title", content: .solid, size: Vec2(10, 10))
            p.layers.append(layer)
        }
        state.selectedLayerID = state.project.layers.first?.id
        state.precomposeSelected()
        state.openPrecomp()
        let child = state.project.id
        XCTAssertNotEqual(child, root)
        let snapshot = state.project
        for target in [(root, root), (child, child)] {
            do {
                try await state.insertBrowserMedia(file: source, at: 1, projectID: target.0, rootID: target.1)
                XCTFail("A stale download was inserted in the wrong composition")
            } catch { XCTAssertFalse(error is CancellationError) }
        }
        XCTAssertEqual(state.project, snapshot)
        let id = try await state.insertBrowserMedia(file: source, at: 5, projectID: child, rootID: root)
        let layer = try XCTUnwrap(state.selectedLayer)
        XCTAssertEqual(layer.id, id)
        XCTAssertEqual(layer.name, "Pinterest image")
        XCTAssertEqual(layer.inPoint, snapshot.insertionTime(5))
        guard case .image(let name, _, _) = layer.content else { return XCTFail("Expected an image") }
        XCTAssertTrue(fm.fileExists(atPath: state.store.mediaURL(name, projectID: root).path))
        XCTAssertFalse(fm.fileExists(atPath: state.store.mediaURL(name, projectID: child).path))
        state.undo()
        XCTAssertEqual(state.project, snapshot)
    }

    @MainActor func testPagePlaylistAndCancelledOrBusyImportsLeaveNoAssets() async throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: dir) }
        let state = try editor(in: dir)
        let root = state.project.id
        let original = state.project
        let source = dir.appendingPathComponent("Pin.png")
        for bytes in [Data(), Data("<html>Sign in</html>".utf8), Data("#EXTM3U\n#EXTINF:2,\nmovie.ts".utf8),
                      Data([0, 0, 0, 12]) + Data("ftypisom".utf8)] {
            try bytes.write(to: source)
            do {
                try await state.insertBrowserMedia(file: source, at: 0, projectID: root, rootID: root)
                XCTFail("Page, playlist or incomplete movie was accepted")
            } catch {}
        }
        try still().write(to: source)
        let cancel = Task { @MainActor in
            try await state.insertBrowserMedia(file: source, at: 0, projectID: root, rootID: root)
        }
        cancel.cancel()
        do { _ = try await cancel.value; XCTFail("Cancelled import made a layer") } catch is CancellationError {}
        XCTAssertTrue(state.undoStack.isEmpty)
        state.beginEdit("User gesture")
        do {
            try await state.insertBrowserMedia(file: source, at: 0, projectID: root, rootID: root)
            XCTFail("Import joined a gesture")
        } catch {}
        XCTAssertTrue(state.editGroupOpen)
        state.endEdit()
        XCTAssertEqual(state.project, original)
        XCTAssertTrue(fm.fileExists(atPath: source.path))
        XCTAssertTrue(try fm.contentsOfDirectory(atPath: state.store.mediaFolder(for: root).path).isEmpty)
    }

    @MainActor func testMovieWithImageSuffixGetsRealContainerDurationAndRotation() async throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: dir) }
        let state = try editor(in: dir)
        let root = state.project.id
        let movie = dir.appendingPathComponent("Clip.mov")
        let writer = try AVAssetWriter(outputURL: movie, fileType: .mov)
        let settings: [String: Any] = [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 128, AVVideoHeightKey: 64]
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        input.transform = CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: 64, ty: 0)
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: 128, kCVPixelBufferHeightKey as String: 64])
        writer.add(input)
        XCTAssertTrue(writer.startWriting())
        writer.startSession(atSourceTime: .zero)
        for i in 0..<3 {
            var buffer: CVPixelBuffer?
            CVPixelBufferCreate(nil, 128, 64, kCVPixelFormatType_32BGRA, nil, &buffer)
            let frame = try XCTUnwrap(buffer)
            CVPixelBufferLockBaseAddress(frame, [])
            let address = try XCTUnwrap(CVPixelBufferGetBaseAddress(frame))
            memset(address, 255, CVPixelBufferGetDataSize(frame))
            CVPixelBufferUnlockBaseAddress(frame, [])
            let timeout = Date().addingTimeInterval(5)
            while !input.isReadyForMoreMediaData && Date() < timeout { try await Task.sleep(nanoseconds: 5_000_000) }
            XCTAssertTrue(adaptor.append(frame, withPresentationTime: CMTime(value: Int64(i), timescale: 10)))
        }
        writer.endSession(atSourceTime: CMTime(value: 3, timescale: 10))
        input.markAsFinished()
        await writer.finishWriting()
        XCTAssertEqual(writer.status, .completed)
        let source = dir.appendingPathComponent("awi-pin-clip.jpg")
        try fm.moveItem(at: movie, to: source)
        let id = try await state.insertBrowserMedia(file: source, at: 2, projectID: root, rootID: root)
        let layer = try XCTUnwrap(state.selectedLayer)
        XCTAssertEqual(id, layer.id)
        XCTAssertEqual(layer.name, "Pinterest video")
        guard case .video(let name, 64, 128, false) = layer.content else { return XCTFail("Expected a portrait video") }
        XCTAssertTrue(name.hasSuffix(".mov"))
        XCTAssertEqual(layer.outPoint, 2.3, accuracy: 0.001)
        XCTAssertTrue(fm.fileExists(atPath: source.path))
        XCTAssertTrue(fm.fileExists(atPath: state.mediaURL(name).path))
        XCTAssertEqual(state.undoStack.count, 1)
    }
}
