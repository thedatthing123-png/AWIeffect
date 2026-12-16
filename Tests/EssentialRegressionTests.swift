import XCTest
import AVFoundation
import Metal
import Photos
import UIKit
@testable import AWIeffect

final class EssentialRegressionTests: XCTestCase {
    func testPhotosRoutesImagesAndMoviesSeparately() {
        for ext in ["png", "PNG", "gif", "jpg"] {
            XCTAssertEqual(PhotoLibrarySaver.resourceType(for: URL(fileURLWithPath: "/frame.\(ext)")), .photo)
        }
        for ext in ["mp4", "mov", "MOV"] {
            XCTAssertEqual(PhotoLibrarySaver.resourceType(for: URL(fileURLWithPath: "/video.\(ext)")), .video)
        }
        XCTAssertNil(PhotoLibrarySaver.resourceType(for: URL(fileURLWithPath: "/project.json")))
    }

    func testPhotosMissingFileFailsBeforeRequestingPermission() async {
        do {
            try await PhotoLibrarySaver.save(URL(fileURLWithPath: "/missing-\(UUID()).png"))
            XCTFail("Missing export must not report success")
        } catch { XCTAssertTrue(error is PhotoLibrarySaver.SaveError) }
    }

    func testGlyphRasterOwnsStorageAndRejectsInvalidAnimationValues() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("Metal unavailable") }
        let layout = TextEngine.shared.layout(TextData(string: "AW 漢🙂", fontSize: 50), time: 0)
        let glyph = try XCTUnwrap(layout.glyphs.first)
        XCTAssertNil(TextEngine.shared.glyphTexture(glyph, scale: .infinity, device: device))
        XCTAssertNil(TextEngine.shared.glyphTexture(glyph, scale: 1, blur: .nan, device: device))
        XCTAssertNil(TextEngine.shared.glyphTexture(glyph, scale: 1e100, device: device))
        for blur in [0.0, 2, 12, 40] {
            for g in layout.glyphs where !g.isSpace {
                let entry = try XCTUnwrap(TextEngine.shared.glyphTexture(g, scale: 1, blur: blur, device: device))
                var bytes = [UInt8](repeating: 0, count: entry.tex.width * entry.tex.height)
                entry.tex.getBytes(&bytes, bytesPerRow: entry.tex.width, from: MTLRegionMake2D(0, 0, entry.tex.width, entry.tex.height), mipmapLevel: 0)
                XCTAssertTrue(bytes.contains { $0 > 0 }, "Empty raster at blur \(blur)")
            }
        }
    }

    func testConversionPreservesStraightAlphaAndOpaquePathStillFlattens() throws {
        guard let r = Renderer.shared else { throw XCTSkip("Metal unavailable") }
        let p = Project.new(name: "alpha", width: 32, height: 32, fps: 24, duration: 0.25, background: RGBA(0.8, 0.4, 0.2, 0.5))
        let alpha = try XCTUnwrap(r.renderPixels(project: p, time: 0, preserveAlpha: true, mediaURL: { URL(fileURLWithPath: $0) }))
        let opaque = try XCTUnwrap(r.renderPixels(project: p, time: 0, mediaURL: { URL(fileURLWithPath: $0) }))
        XCTAssertEqual(Double(alpha.rgba[3]), 128, accuracy: 2)
        XCTAssertEqual(Int(opaque.rgba[3]), 255)
        XCTAssertEqual(Double(alpha.rgba[0]), 204, accuracy: 3)
        XCTAssertEqual(Double(opaque.rgba[0]), 102, accuracy: 3)
        let image = try XCTUnwrap(r.renderImage(project: p, time: 0, maxDimension: 32, mediaURL: { URL(fileURLWithPath: $0) }))
        XCTAssertEqual(image.cgImage?.alphaInfo, .last)
        let roundTrip = try XCTUnwrap(UIImage(data: try XCTUnwrap(image.pngData())))
        XCTAssertNotEqual(roundTrip.cgImage?.alphaInfo, .noneSkipLast)
    }

    private func ramp() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".wav")
        let format = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 48000)!
        buffer.frameLength = 48000
        for c in 0..<2 { for i in 0..<48000 { buffer.floatChannelData![c][i] = 0.1 + Float(i) / 60000 } }
        do { let file = try AVAudioFile(forWriting: url, settings: format.settings); try file.write(from: buffer) }
        return url
    }

    func testImportedRoomInSharedAudioTimeline() throws {
        let url = try ramp()
        defer { try? FileManager.default.removeItem(at: url) }
        var p = Project.new(name: "Reflections", width: 320, height: 240, fps: 60, duration: 1)
        var l = p.makeLayer(name: "Input", content: .audio(fileName: "ramp.wav", duration: 1), size: Vec2(1,1))
        var room = ImportedEffectRenderers.sourceRoom.makeInstance()
        for (key, value) in ["dry": 0.0, "wet": 100, "diffusion": 0, "brightness": 100, "decay": 0] {
            room.params[key] = .number(Animated(value))
        }
        l.effects = [room]
        l.sourceStart = 0.1
        p.layers = [l]
        let key = AudioPreviewKey(p) { _ in url }
        let timeline = try XCTUnwrap(AudioPreview.buildComposition(p, mediaURL: { _ in url }))
        let source = try XCTUnwrap(timeline.sources.last)
        let file = try AVAudioFile(forReading: source.asset.url)
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 14000))
        try file.read(into: buffer)
        XCTAssertGreaterThan(buffer.frameLength, 11000)
        guard buffer.frameLength > 11000 else { return }
        let samples = try XCTUnwrap(buffer.floatChannelData)[0]
        XCTAssertEqual(samples[7500], 0, accuracy: 0.001)
        XCTAssertEqual(samples[10800], 0.2, accuracy: 0.002)
        p.layers[0].effects[0].params["wet"] = .number(Animated(20.0))
        XCTAssertNotEqual(key, AudioPreviewKey(p) { _ in url })
        let changed = try XCTUnwrap(AudioPreview.buildComposition(p, mediaURL: { _ in url }))
        XCTAssertNotEqual(changed.sources.last?.asset.url, source.asset.url)
        p.layers[0].effects[0].params["fxMix"] = .number(Animated(0.0))
        let muted = try XCTUnwrap(AudioPreview.buildComposition(p, mediaURL: { _ in url }))
        let dry = try AVAudioFile(forReading: XCTUnwrap(muted.sources.last).asset.url)
        try dry.read(into: buffer)
        XCTAssertGreaterThan(buffer.frameLength, 7500)
        if buffer.frameLength > 7500 {
            XCTAssertEqual(try XCTUnwrap(buffer.floatChannelData)[0][7500], 0.225, accuracy: 0.002)
        }
        p.layers[0].effects[0].isEnabled = false
        let bypass = try XCTUnwrap(AudioPreview.buildComposition(p, mediaURL: { _ in url }))
        XCTAssertTrue(bypass.sources.isEmpty)
    }

    func testReverseAndFreezeAudioUseTheVisualSourceTimeMap() throws {
        let source = try ramp()
        defer { try? FileManager.default.removeItem(at: source) }
        var p = Project.new(name: "audio", width: 32, height: 32, fps: 30, duration: 1, background: .black)
        var layer = p.makeLayer(name: "tone", content: .audio(fileName: "tone.wav", duration: 1), size: Vec2(1, 1))
        layer.outPoint = 1
        var map = Animated(0.99)
        map.insertKeyframe(Keyframe(time: 0, value: 0.99, interpolation: .linear))
        map.insertKeyframe(Keyframe(time: 1, value: 0, interpolation: .linear))
        layer.timeRemap = map
        let reversed = try RetimedAudio.source(for: layer, source: source)
        let file = try AVAudioFile(forReading: reversed.asset.url)
        let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 48000)!
        try file.read(into: buffer)
        XCTAssertEqual(buffer.frameLength, 48000)
        XCTAssertGreaterThan(buffer.floatChannelData![0][100], 0.8)
        XCTAssertLessThan(buffer.floatChannelData![0][47000], 0.2)
        layer.timeRemap = Animated(0.5)
        let frozen = try RetimedAudio.source(for: layer, source: source)
        let still = try AVAudioFile(forReading: frozen.asset.url)
        let silence = AVAudioPCMBuffer(pcmFormat: still.processingFormat, frameCapacity: 1024)!
        try still.read(into: silence)
        XCTAssertEqual(silence.floatChannelData![0][500], 0)
    }

    func testBrokenAudioFailsExportInsteadOfReturningSilentSuccess() async throws {
        var p = Project.new(name: "bad-audio", width: 32, height: 32, fps: 24, duration: 1, background: .black)
        p.layers = [p.makeLayer(name: "missing", content: .audio(fileName: "missing.wav", duration: 1), size: Vec2(1, 1))]
        do {
            _ = try await Exporter.renderAudio(project: p, start: 0, end: 1, mediaURL: { _ in URL(fileURLWithPath: "/missing.wav") })
            XCTFail("Broken audio must be reported")
        } catch { XCTAssertFalse(error is CancellationError) }
    }

    func testSelectedRangeAudioHasOutputRelativeDuration() async throws {
        let source = try ramp()
        defer { try? FileManager.default.removeItem(at: source) }
        var p = Project.new(name: "trim", width: 32, height: 32, fps: 24, duration: 1, background: .black)
        var layer = p.makeLayer(name: "tone", content: .audio(fileName: "tone.wav", duration: 1), size: Vec2(1, 1))
        layer.outPoint = 1
        p.layers = [layer]
        let mixed = try await Exporter.renderAudio(project: p, start: 0.4, end: 0.8, mediaURL: { _ in source })
        let url = try XCTUnwrap(mixed)
        defer { try? FileManager.default.removeItem(at: url) }
        let asset = AVURLAsset(url: url)
        let duration = try await asset.load(.duration)
        XCTAssertEqual(duration.seconds, 0.4, accuracy: 0.06)
        let tracks = try await asset.loadTracks(withMediaType: .audio)
        XCTAssertEqual(tracks.count, 1)
    }

    func testTransparentMovieDecodedPixelsRetainAlpha() async throws {
        guard Renderer.shared != nil else { throw XCTSkip("Metal unavailable") }
        // HEVC alpha requires an available encoder; a missing simulator codec is reported as a skip.
        let probe = try AVAssetWriter(outputURL: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mov"), fileType: .mov)
        let settings: [String: Any] = [AVVideoCodecKey: AVVideoCodecType.hevcWithAlpha, AVVideoWidthKey: 64, AVVideoHeightKey: 64]
        guard probe.canApply(outputSettings: settings, forMediaType: .video) else { throw XCTSkip("HEVC alpha encoder unavailable") }
        var p = Project.new(name: "alpha-video", width: 64, height: 64, fps: 24, duration: 0.25, background: .black)
        var layer = p.makeLayer(name: "red", content: .shape(.rectangle), size: Vec2(32, 32))
        layer.fill = Animated(RGBA(1, 0, 0, 0.5))
        p.layers = [layer]
        var options = ExportSettings(); options.format = .transparent
        let url = try await Exporter().export(project: p, settings: options, mediaURL: { URL(fileURLWithPath: $0) }, progress: { _ in })
        defer { try? FileManager.default.removeItem(at: url) }
        let asset = AVURLAsset(url: url)
        let tracks = try await asset.loadTracks(withMediaType: .video)
        let track = try XCTUnwrap(tracks.first)
        let reader = try AVAssetReader(asset: asset)
        let out = AVAssetReaderTrackOutput(track: track, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
        reader.add(out)
        XCTAssertTrue(reader.startReading())
        let sample = try XCTUnwrap(out.copyNextSampleBuffer())
        let buffer = try XCTUnwrap(CMSampleBufferGetImageBuffer(sample))
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly); reader.cancelReading() }
        let bytes = try XCTUnwrap(CVPixelBufferGetBaseAddress(buffer)).assumingMemoryBound(to: UInt8.self)
        let stride = CVPixelBufferGetBytesPerRow(buffer)
        XCTAssertLessThan(bytes[3], 10, "Transparent corner became opaque")
        XCTAssertEqual(Double(bytes[32 * stride + 32 * 4 + 3]), 128, accuracy: 12)
    }

    func testSelectingSilentTailDoesNotReportAnAudioFailure() async throws {
        let source = try ramp()
        defer { try? FileManager.default.removeItem(at: source) }
        var p = Project.new(name: "silent-tail", width: 32, height: 32, fps: 24, duration: 2, background: .black)
        var layer = p.makeLayer(name: "tone", content: .audio(fileName: "tone.wav", duration: 1), size: Vec2(1, 1))
        layer.outPoint = 1
        p.layers = [layer]
        let result = try await Exporter.renderAudio(project: p, start: 1.5, end: 2, mediaURL: { _ in source })
        XCTAssertNil(result)
    }
    func testConstantSpeedTrimReverseAndTimeFXFreezeAudio() throws {
        let source = try ramp()
        defer { try? FileManager.default.removeItem(at: source) }
        var p = Project.new(name: "window", width: 32, height: 32, fps: 30, duration: 1, background: .black)
        var layer = p.makeLayer(name: "clip", content: .audio(fileName: "tone.wav", duration: 1), size: Vec2(1, 1))
        layer.outPoint = 0.2; layer.sourceStart = 0.6
        func samples(_ l: Layer) throws -> [Float] {
            let rendered = try RetimedAudio.source(for: l, source: source)
            let file = try AVAudioFile(forReading: rendered.asset.url)
            let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 9600))
            try file.read(into: buffer)
            return Array(UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength)))
        }
        let forward = try samples(layer)
        XCTAssertEqual(forward[100], 0.1 + Float(28900) / 60000, accuracy: 0.002)
        layer.speed = -1
        let reversed = try samples(layer)
        XCTAssertGreaterThan(reversed[100], reversed[9000])
        XCTAssertEqual(reversed[100], 0.1 + Float(28700) / 60000, accuracy: 0.002)
        layer.timeFX = LayerTimeFX(); layer.timeFX!.freezeAt = 0.4
        XCTAssertTrue(try samples(layer).allSatisfy { $0 == 0 })
    }

}
