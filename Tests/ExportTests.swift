import XCTest
import UIKit
import CoreImage
import AVFoundation
import Metal
@testable import AWIeffect

/// Full export pipeline (render → H.264 → audio mix → mux) must finish, with both tracks present.
final class ExportTests: XCTestCase {
    func testExportHalfOpenSamplesAndRecipeRecovery() throws {
        let fps = 30000.0 / 1001
        var p = Project.new(name: "Delivery", width: 1280, height: 720, fps: fps, duration: 15)
        var s = ExportSettings(format: .mp4, start: 2, end: 2 + 90 / fps)
        XCTAssertEqual(s.frameCount(duration: p.duration, fps: fps), 90)
        s.end = 2 + 90.2 / fps
        XCTAssertEqual(s.frameCount(duration: p.duration, fps: fps), 91)
        XCTAssertEqual(s.frameCount(duration: 2, fps: fps), 0)
        XCTAssertEqual(s.frameCount(duration: p.duration, fps: .nan), 0)
        let suite = "delivery-test-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let recipe = ExportRecipe(settings: s, name: "Take 03", pending: true)
        recipe.save(p.id, to: defaults)
        XCTAssertNil(ExportRecipe.load(UUID(), from: defaults))
        XCTAssertEqual(ExportRecipe.load(p.id, from: defaults), recipe)
        p.duration = 4
        XCTAssertEqual(recipe.adjusted(for: p)?.end, 4)
        var audio = p.makeLayer(name: "Sound", content: .audio(fileName: "sound.wav", duration: 5), size: Vec2(1, 1))
        audio.speed = -1; audio.sourceStart = 4
        p.layers = [audio]
        XCTAssertEqual(Exporter.estimatedAudioScratch(p, format: .mp4), 8 * 384_000)
        XCTAssertEqual(Exporter.estimatedAudioScratch(p, format: .gif), 0)
    }

    func testStillOutputMatchesRasterScaleBeforeCropping() throws {
        let project = Project.new(name: "Small", width: 321, height: 181, fps: 30,
                                  duration: 1, background: .black)
        XCTAssertEqual(try XCTUnwrap(Exporter.stillSize(project, scale: 1)).width, 321)
        XCTAssertEqual(try XCTUnwrap(Exporter.stillSize(project, scale: 1.5)).height, 272)
        for s in [Double.nan, .infinity, -1, 0, 25, 1000] {
            XCTAssertNil(Exporter.stillSize(project, scale: s))
        }
    }

    func testStillVariantCropPreservesBoundsAndAlignment() {
        for crop in FrameCrop.allCases {
            for (w,h) in [(1920,1080), (1080,1920), (101,101), (1,23)] {
                let original = CGRect(x: 0, y: 0, width: CGFloat(w), height: CGFloat(h))
                for offset in [-1.0, 0, 0.5, 1, 2, Double.nan] {
                    let rect = crop.rect(width: w, height: h, alignment: offset)
                    XCTAssertTrue(original.contains(rect))
                    XCTAssertEqual(rect.integral, rect)
                    if crop == .original { XCTAssertEqual(rect, original) }
                    if offset == 1 { XCTAssertEqual(rect.maxX, original.maxX); XCTAssertEqual(rect.maxY, original.maxY) }
                }
            }
        }
        XCTAssertEqual(FrameCrop.square.rect(width: 1920, height: 1080, alignment: 0.5),
                       CGRect(x: 420, y: 0, width: 1080, height: 1080))
    }

    func testCutGuardAndVariableRateSlowMotion() {
        XCTAssertTrue(SlowMotion.isCut([0, 10, 20], [255, 245, 235], threshold: 0.25))
        XCTAssertFalse(SlowMotion.isCut([0, 10, 20], [3, 13, 22], threshold: 0.25))
        XCTAssertFalse(SlowMotion.isCut([], [], threshold: 0.25))
        XCTAssertFalse(SlowMotion.isCut([0], [100], threshold: 0.5))
        let ticks: [Int64] = [0, 1001, 2002, 4004, 5005]
        for factor in 2...8 {
            let times = ticks.map { SlowMotion.retimed(CMTime(value: $0, timescale: 30000), factor: factor) }
            XCTAssertEqual(times.map(\.value), ticks.map { $0 * Int64(factor) })
            XCTAssertEqual(times.last?.timescale, 30000)
        }
    }

    private func sineWav(seconds: Double) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).wav")
        let fmt = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2)!
        let file = try AVAudioFile(forWriting: url, settings: fmt.settings)
        let n = AVAudioFrameCount(seconds * 48000)
        let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: n)!
        buf.frameLength = n
        for c in 0..<2 { for i in 0..<Int(n) { buf.floatChannelData![c][i] = sinf(Float(i) * 2 * .pi * 440 / 48000) * 0.3 } }
        try file.write(from: buf)
        return url
    }

    private func project(withAudio: Bool) throws -> (Project, (String) -> URL) {
        var p = Project.new(name: "exp", width: 320, height: 240, fps: 30, duration: 2, background: RGBA(0.1, 0.1, 0.2))
        var box = p.makeLayer(name: "box", content: .shape(.star), size: Vec2(120, 120))
        box.transform.rotation.insertKeyframe(Keyframe(time: 0, value: 0, interpolation: .linear))
        box.transform.rotation.insertKeyframe(Keyframe(time: 2, value: 180, interpolation: .linear))
        box.effects = [EffectRegistry.glow.makeInstance(), EffectRegistry.shake.makeInstance()]
        p.layers = [box]
        var media: [String: URL] = [:]
        if withAudio {
            let wav = try sineWav(seconds: 3)
            media["tone.wav"] = wav
            var a = p.makeLayer(name: "music", content: .audio(fileName: "tone.wav", duration: 3), size: Vec2(1, 1))
            a.outPoint = 2
            p.layers.append(a)
        }
        return (p, { media[$0] ?? URL(fileURLWithPath: $0) })
    }

    private func export(_ p: Project, _ media: @escaping (String) -> URL, _ settings: ExportSettings) async throws -> URL {
        guard Renderer.shared != nil else { throw XCTSkip("SKIP-GPU") }
        var last = 0.0
        let url = try await Exporter().export(project: p, settings: settings, mediaURL: media) { last = $0 }
        XCTAssertEqual(last, 1, accuracy: 0.02, "progress never reached 100%")
        return url
    }

    func testTemporalEnhanceRejectsMovingEdgesAndBlendsSmallDifferences() throws {
        let bounds = CGRect(x: 0, y: 0, width: 32, height: 16)
        let context = CIContext(options: [.workingColorSpace: NSNull()])
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.linearSRGB))
        func flat(_ value: CGFloat) -> CIImage {
            CIImage(color: CIColor(red: value, green: value, blue: value)).cropped(to: bounds)
        }
        var settings = EnhanceSettings()
        settings.temporal = 1
        let bright = flat(1).cropped(to: CGRect(x: 12, y: 0, width: 4, height: 16))
        let previous = bright.composited(over: flat(0.42))
        let image = settings.stabilize(flat(0.4), previous: previous)
        var pixels = [Float](repeating: 0, count: 32 * 16 * 4)
        context.render(image, toBitmap: &pixels, rowBytes: 32 * 16, bounds: bounds, format: .RGBAf, colorSpace: space)
        XCTAssertEqual(pixels[4 * 5], 0.41, accuracy: 0.003)
        XCTAssertEqual(pixels[4 * 13], 0.40, accuracy: 0.003)
    }

    func testEnhanceRestrainsEdgeHalosAndKeepsFlatFields() throws {
        let w = 128, h = 32
        var bytes = [UInt8](repeating: 255, count: w * h * 4)
        for i in 0..<(w * h) {
            let x = i % w
            let level: UInt8 = x < 60 ? 62 : (x < 68 ? 198 : 92)
            for channel in 0..<3 { bytes[i * 4 + channel] = level }
        }
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let source = CIImage(bitmapData: Data(bytes), bytesPerRow: w * 4, size: CGSize(width: w, height: h),
                             format: .RGBA8, colorSpace: space)
        var settings = EnhanceSettings()
        settings.noise = 0
        settings.detail = 1
        settings.texture = 1
        settings.protection = 1
        let image = settings.restore(source)
        XCTAssertEqual(image.extent, source.extent)
        var pixels = bytes
        CIContext().render(image, toBitmap: &pixels, rowBytes: w * 4, bounds: image.extent, format: .RGBA8, colorSpace: space)
        for x in 0..<w {
            let i = (16 * w + x) * 4
            let value = Int(pixels[i])
            XCTAssertTrue((60...200).contains(value))
            if x < 58 || x > 69 { XCTAssertLessThanOrEqual(abs(value - Int(bytes[i])), 2) }
        }
    }

    func testEnhancePreviewAndDeliveryPreserveAudioDurationAndDimensions() async throws {
        try await checkEnhancement(factor: 1, comparison: false)
    }

    func testEnhanceOriginalMotionComparison() async throws {
        try await checkEnhancement(factor: 1, comparison: true)
    }

    func testEnhanceDoubleTemporalPreviewAndDelivery() async throws {
        try await checkEnhancement(factor: 2, comparison: false)
    }

    func testEnhanceDoubleTemporalMotionComparison() async throws {
        try await checkEnhancement(factor: 2, comparison: true)
    }

    // Run each encoder path independently so a slow comparison can be diagnosed
    // separately from an audio mux timeout. Each still processes the entire clip.
    private func checkEnhancement(factor: Int, comparison: Bool) async throws {
        let (p, media) = try project(withAudio: true)
        let source = try await export(p, media, ExportSettings())
        defer { try? FileManager.default.removeItem(at: source) }
        let clip = try await VideoEnhancer.Clip.read(source)
        var settings = EnhanceSettings()
        settings.doubleSize = factor == 2
        settings.temporal = factor == 2 ? 0.75 : 0
        if comparison {
            let motion = try await VideoEnhancer.run(clip, settings: settings, motionAt: clip.duration) { _ in }
            defer { try? FileManager.default.removeItem(at: motion) }
            let comparisonClip = try await VideoEnhancer.Clip.read(motion)
            XCTAssertEqual(comparisonClip.duration, min(2, clip.duration), accuracy: 1.0 / 30)
            XCTAssertEqual(comparisonClip.width, clip.width * factor)
            XCTAssertEqual(comparisonClip.height, clip.height * factor)
            return
        }
        let preview = try await VideoEnhancer.run(clip, settings: settings, previewAt: 0.5) { _ in }
        defer { try? FileManager.default.removeItem(at: preview) }
        let pair = try XCTUnwrap(UIImage(contentsOfFile: preview.path)?.cgImage)
        XCTAssertEqual(pair.width, clip.width * factor * 2)
        XCTAssertEqual(pair.height, clip.height * factor)
        let movie = try await VideoEnhancer.run(clip, settings: settings) { _ in }
        defer { try? FileManager.default.removeItem(at: movie) }
        let output = try await VideoEnhancer.Clip.read(movie)
        XCTAssertEqual(output.width, clip.width * factor)
        XCTAssertEqual(output.height, clip.height * factor)
        XCTAssertEqual(output.duration, clip.duration, accuracy: 1.0 / 30)
        let audio = try await AVURLAsset(url: movie).loadTracks(withMediaType: .audio)
        XCTAssertEqual(audio.count, 1)
    }

    func testClippedExportRangesAndResultIsolation() {
        XCTAssertEqual(ExportSettings.clippedRange(1.5, -1, duration: 2), 0.0..<1.5)
        XCTAssertEqual(ExportSettings.clippedRange(1, 3, duration: 2), 1.0..<2.0)
        XCTAssertNil(ExportSettings.clippedRange(2, 3, duration: 2))
        XCTAssertNil(ExportSettings.clippedRange(0.5, 0.5, duration: 2))
        XCTAssertNil(ExportSettings.clippedRange(.nan, 1, duration: 2))
        var settings = ExportSettings()
        settings.start = 1
        settings.end = 0.5
        XCTAssertFalse(settings.hasOutput(in: 2))
        let name = "../Demo:" + String(repeating: "\u{1F3B5}", count: 100)
        for ext in ["gif", "zip", "m4a", "wav", "mp4", "png"] {
            let result = Exporter.resultURL(name, extension: ext)
            XCTAssertNotEqual(result, Exporter.resultURL(name, extension: ext))
            XCTAssertEqual(result.pathExtension, ext)
            XCTAssertLessThan(result.lastPathComponent.utf8.count, 256)
            XCTAssertFalse(result.lastPathComponent.contains(":"))
            XCTAssertEqual(result.deletingLastPathComponent().standardizedFileURL.path, FileManager.default.temporaryDirectory.standardizedFileURL.path)
        }
    }

    // Decode the last 12 ms of a continuous test tone. Checking duration
    // alone would accept a track padded with silence after the last beat.
    private func assertAudibleTail(_ asset: AVAsset, track: AVAssetTrack, duration: Double, checkCues: Bool = false) throws {
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false, AVSampleRateKey: 48000, AVNumberOfChannelsKey: 2
        ])
        guard reader.canAdd(output) else { return XCTFail("Cannot decode the exported soundtrack") }
        reader.add(output)
        XCTAssertTrue(reader.startReading())
        var peak = 0, before = 0, first = 0, overlap = 0
        while let sample = output.copyNextSampleBuffer() {
            let pts = CMSampleBufferGetPresentationTimeStamp(sample).seconds
            guard let block = CMSampleBufferGetDataBuffer(sample), pts.isFinite else { continue }
            let length = CMBlockBufferGetDataLength(block)
            var pcm = [Int16](repeating: 0, count: length / 2)
            guard length > 0, length % 4 == 0 else { continue }
            let result = pcm.withUnsafeMutableBytes { bytes in
                CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: length, destination: bytes.baseAddress!)
            }
            XCTAssertEqual(result, kCMBlockBufferNoErr)
            for i in 0..<(length / 4) {
                let t = pts + Double(i) / 48000
                let amplitude = abs(Int(pcm[2 * i]))
                if t >= duration - 0.012 && t < duration { peak = max(peak, amplitude) }
                if checkCues {
                    if t >= 0 && t < 0.09 { before = max(before, amplitude) }
                    if t >= 0.16 && t < 0.22 { first = max(first, amplitude) }
                    if t >= 0.28 && t < 0.34 { overlap = max(overlap, amplitude) }
                }
            }
        }
        XCTAssertEqual(reader.status, .completed)
        XCTAssertGreaterThan(peak, 1000, "Trimmed soundtrack went silent before the video ended")
        if checkCues {
            XCTAssertLessThan(before, 300, "The first cue moved into the silent lead-in")
            XCTAssertGreaterThan(first, 1000)
            // The 440 Hz sources are exactly 55 cycles apart.
            XCTAssertGreaterThan(overlap, first * 3 / 2, "The overlapping cue was dropped")
        }
    }

    func testStaggeredCuesSurviveATrimWithLeadingSilence() async throws {
        var (p, media) = try project(withAudio: true)
        // Two separately placed cues inside a clipped selection. A shift to the
        // first non-silent sample would erase the gap after the in point.
        p.layers[1].inPoint = 0.375
        p.layers[1].outPoint = 0.625
        var second = p.layers[1]
        second.id = UUID()
        second.inPoint = 0.50
        second.outPoint = 0.75
        p.layers.append(second)
        var settings = ExportSettings()
        settings.start = 0.25
        settings.end = 0.75
        settings.fps = 30
        let url = try await export(p, media, settings)
        defer { try? FileManager.default.removeItem(at: url) }
        let asset = AVURLAsset(url: url)
        let tracks = try await asset.loadTracks(withMediaType: .audio)
        let track = try XCTUnwrap(tracks.first)
        XCTAssertEqual(tracks.count, 1)
        try assertAudibleTail(asset, track: track, duration: 0.5, checkCues: true)
    }

    func testRepeatedSilentMoviesAreCompleteAndHaveIndependentLifetimes() async throws {
        var (p, media) = try project(withAudio: false)
        p.name = "Orbit"
        let settings = ExportSettings(format: .mp4, start: 0.1, end: 0.4)
        let first = try await export(p, media, settings)
        defer { try? FileManager.default.removeItem(at: first) }
        let original = try Data(contentsOf: first)
        XCTAssertFalse(original.isEmpty)
        for _ in 0..<3 {
            let next = try await export(p, media, settings)
            defer { try? FileManager.default.removeItem(at: next) }
            XCTAssertNotEqual(first, next)
            XCTAssertEqual(next.deletingLastPathComponent().standardizedFileURL.path,
                           FileManager.default.temporaryDirectory.standardizedFileURL.path)
            let asset = AVURLAsset(url: next)
            let tracks = try await asset.loadTracks(withMediaType: .video)
            XCTAssertEqual(tracks.count, 1)
            XCTAssertEqual(try Data(contentsOf: first), original)
        }
    }

    func testMixedMovieCanRetryAfterCancellation() async throws {
        var (p, media) = try project(withAudio: true)
        p.name = "retry-" + UUID().uuidString
        var settings = ExportSettings()
        settings.fps = 30
        settings.start = 0.25
        settings.end = 0.75
        let partial = Exporter()
        var stoppedAt: Double?
        do {
            let url = try await partial.export(project: p, settings: settings, mediaURL: media) {
                XCTAssertNil(stoppedAt, "No progress should be sent after Stop")
                if $0 > 0.3 {
                    stoppedAt = $0
                    print("SKIP-INFO stopping mixed movie mid-stream")
                    partial.cancel()
                }
            }
            try? FileManager.default.removeItem(at: url)
            XCTFail("A cancelled movie was published")
        } catch ExportError.cancelled {}
        XCTAssertLessThan(try XCTUnwrap(stoppedAt), 1)
        let files = try FileManager.default.contentsOfDirectory(atPath: FileManager.default.temporaryDirectory.path)
        XCTAssertFalse(files.contains { $0.hasPrefix(p.name + "-") }, "Cancelled output still on disk")
        print("SKIP-INFO partial movie cleaned up, starting retry")
        let url = try await export(p, media, settings)
        defer { try? FileManager.default.removeItem(at: url) }
        let asset = AVURLAsset(url: url)
        let tracks = try await asset.loadTracks(withMediaType: .audio)
        try assertAudibleTail(asset, track: XCTUnwrap(tracks.first), duration: 0.5)
    }

    func testSingleFrameAndTrimmedMusicUseTheRequestedFrameBoundary() async throws {
        for length in [1, 17] {
            let (p, media) = try project(withAudio: length > 1)
            var settings = ExportSettings()
            settings.format = .mp4
            settings.fps = 60
            settings.start = 0.75
            settings.end = settings.start + Double(length) / 60
            let url = try await export(p, media, settings)
            defer { try? FileManager.default.removeItem(at: url) }
            let asset = AVURLAsset(url: url)
            let duration = try await asset.load(.duration)
            XCTAssertEqual(duration.seconds, Double(length) / 60, accuracy: 0.002)
            let video = try await asset.loadTracks(withMediaType: .video)
            let reader = try AVAssetReader(asset: asset)
            // A pass-through reader exposes stored codec packets and edit-list
            // markers. Count decoded pictures in playback order at the cut.
            let output = AVAssetReaderTrackOutput(track: try XCTUnwrap(video.first), outputSettings: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
            ])
            output.alwaysCopiesSampleData = false
            XCTAssertTrue(reader.canAdd(output))
            reader.add(output)
            XCTAssertTrue(reader.startReading())
            var timestamps: [Double] = []
            while let sample = output.copyNextSampleBuffer() {
                guard CMSampleBufferGetImageBuffer(sample) != nil else { continue }
                let time = CMSampleBufferGetPresentationTimeStamp(sample).seconds
                XCTAssertTrue(time.isFinite)
                timestamps.append(time)
            }
            XCTAssertEqual(reader.status, .completed)
            XCTAssertEqual(timestamps.count, length)
            for (index, time) in timestamps.enumerated() {
                XCTAssertEqual(time, Double(index) / 60, accuracy: 0.002)
            }
            if length > 1 {
                let audio = try await asset.loadTracks(withMediaType: .audio)
                let track = try XCTUnwrap(audio.first)
                let range = try await track.load(.timeRange)
                XCTAssertEqual(range.start.seconds, 0, accuracy: 0.002)
                XCTAssertEqual(range.duration.seconds, duration.seconds, accuracy: 0.023)
                try assertAudibleTail(asset, track: track, duration: duration.seconds)
            }
        }
    }

    func testCancellingFinalGIFFrameLeavesPreviousExportIntact() async throws {
        let (p, media) = try project(withAudio: false)
        var settings = ExportSettings()
        settings.format = .gif
        settings.end = 0.2
        let saved = try await export(p, media, settings)
        defer { try? FileManager.default.removeItem(at: saved) }
        let original = try Data(contentsOf: saved)
        let retry = Exporter()
        do {
            let unexpected = try await retry.export(project: p, settings: settings, mediaURL: media) {
                if $0 >= 0.89 { retry.cancel() }
            }
            try? FileManager.default.removeItem(at: unexpected)
            XCTFail("Cancelled retry finished")
        } catch ExportError.cancelled {}
        XCTAssertEqual(try Data(contentsOf: saved), original)
    }

    func testRelinkCopyStoresTheRealMovieAndRejectsCorruptInput() async throws {
        let (p, media) = try project(withAudio: true)
        var settings = ExportSettings()
        settings.format = .mp4
        settings.end = 0.3
        let movie = try await export(p, media, settings)
        let store = ProjectStore(root: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        defer {
            try? FileManager.default.removeItem(at: store.root)
            try? FileManager.default.removeItem(at: movie)
        }
        let copy = try await RelinkCopy.prepare(movie, store: store, projectID: p.id)
        XCTAssertTrue(FileManager.default.fileExists(atPath: copy.storedURL.path))
        XCTAssertEqual(copy.content, .video(fileName: copy.storedURL.lastPathComponent, pixelWidth: 320, pixelHeight: 240, hasAudio: true))
        let bad = store.root.appendingPathComponent("broken.png")
        try Data([1, 2, 3]).write(to: bad)
        do {
            _ = try await RelinkCopy.prepare(bad, store: store, projectID: p.id)
            XCTFail("An invalid file must not replace the edit")
        } catch {}
        let files = try FileManager.default.contentsOfDirectory(atPath: store.mediaFolder(for: p.id).path)
        XCTAssertEqual(files, [copy.storedURL.lastPathComponent])
    }

    func testExportWithMusicFinishesWithBothTracks() async throws {
        let (p, media) = try project(withAudio: true)
        let url = try await export(p, media, ExportSettings())
        let asset = AVURLAsset(url: url)
        let v = try await asset.loadTracks(withMediaType: .video), a = try await asset.loadTracks(withMediaType: .audio)
        XCTAssertEqual(v.count, 1); XCTAssertEqual(a.count, 1, "music missing from export")
        let d = try await asset.load(.duration)
        XCTAssertEqual(CMTimeGetSeconds(d), 2, accuracy: 0.15)
    }

    func testSilentExportAndCustomFPS() async throws {
        let (p, media) = try project(withAudio: false)
        var s = ExportSettings(); s.fps = 24; s.scale = 0.5
        let url = try await export(p, media, s)
        let asset = AVURLAsset(url: url)
        let tracks = try await asset.loadTracks(withMediaType: .video)
        XCTAssertEqual(tracks.count, 1)
    }

    func testExportGroupWithMattedPrecompFinishes() async throws {
        guard let renderer = Renderer.shared else { throw XCTSkip("SKIP-GPU") }
        let size = Vec2(128, 128)
        var nested = Project.new(name: "Matte", width: 128, height: 128, fps: 24, duration: 0.25, background: RGBA(0, 0, 0, 0))
        let matte = nested.makeLayer(name: "Matte", content: .shape(.ellipse), size: Vec2(64, 64))
        var artwork = nested.makeLayer(name: "Artwork", content: .solid, size: size)
        artwork.trackMatte = .alpha
        artwork.effects = [EffectRegistry.glow.makeInstance()]
        nested.layers = [matte, artwork]

        var project = Project.new(name: "Nested export", width: 128, height: 128, fps: 24, duration: 0.25, background: .black)
        var group = project.makeLayer(name: "Group", content: .solid, size: size)
        group.isGroup = true
        group.fill = Animated(RGBA(0, 0, 0, 0))
        var precomp = project.makeLayer(name: "Precomp", content: .precomp(id: nested.id), size: size)
        precomp.groupID = group.id
        project.layers = [group, precomp]
        project.precomps = [nested]

        let target = try XCTUnwrap(renderer.makeCompTexture(width: 128, height: 128))
        let buffer = try XCTUnwrap(renderer.queue.makeCommandBuffer())
        let pool = renderer.makePool()
        await MainActor.run {
            renderer.encodePreview(project: project, time: 0.1, renderScale: 1, into: target,
                                   commandBuffer: buffer, pool: pool, mediaURL: { URL(fileURLWithPath: $0) })
        }
        buffer.commit()
        buffer.waitUntilCompleted()
        XCTAssertEqual(buffer.status, .completed)

        let url = try await export(project, { URL(fileURLWithPath: $0) }, ExportSettings())
        defer { try? FileManager.default.removeItem(at: url) }
        let asset = AVURLAsset(url: url)
        let tracks = try await asset.loadTracks(withMediaType: .video)
        let duration = try await asset.load(.duration)
        XCTAssertEqual(tracks.count, 1)
        XCTAssertEqual(CMTimeGetSeconds(duration), 0.25, accuracy: 0.05)
    }

    func testGIFExport() async throws {
        let (p, media) = try project(withAudio: false)
        var s = ExportSettings(); s.format = .gif
        let url = try await export(p, media, s)
        XCTAssertEqual(url.pathExtension, "gif")
        XCTAssertGreaterThan((try? Data(contentsOf: url).count) ?? 0, 1000)
    }

    /// A project with an imported video (that has its own sound) must export to the end, not stall.
    func testExportWithVideoLayer() async throws {
        let (src, media) = try project(withAudio: true)
        let clip = try await export(src, media, ExportSettings())
        var p = Project.new(name: "withvideo", width: 320, height: 240, fps: 30, duration: 2, background: .black)
        var v = p.makeLayer(name: "clip", content: .video(fileName: "clip.mp4", pixelWidth: 320, pixelHeight: 240, hasAudio: true), size: Vec2(320, 240))
        v.outPoint = 2
        var title = p.makeLayer(name: "title", content: .shape(.rectangle), size: Vec2(80, 40))
        title.effects = [EffectRegistry.glow.makeInstance()]
        p.layers = [title, v]
        var last = 0.0
        let t0 = CFAbsoluteTimeGetCurrent()
        let url = try await Exporter().export(project: p, settings: ExportSettings(), mediaURL: { $0 == "clip.mp4" ? clip : URL(fileURLWithPath: $0) }) { last = $0 }
        print("SKIP-INFO video export took \(String(format: "%.1f", CFAbsoluteTimeGetCurrent() - t0))s")
        XCTAssertEqual(last, 1, accuracy: 1e-9)
        let asset = AVURLAsset(url: url)
        let vt = try await asset.loadTracks(withMediaType: .video)
        let at = try await asset.loadTracks(withMediaType: .audio)
        XCTAssertEqual(vt.count, 1); XCTAssertEqual(at.count, 1, "the clip's own sound is kept")
    }
}
