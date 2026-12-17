import AVFoundation
import CoreImage
import XCTest
@testable import AWIeffect

final class VideoEnhanceRetimingTests: XCTestCase {
    func testRepeatedCelGuardRejectsSmallMovingFeaturesAndCuts() {
        let a = [Int](repeating: 85, count: 576)
        var b = a
        for index in stride(from: 0, to: b.count, by: 2) { b[index] += 1 }
        XCTAssertTrue(SlowMotion.isStill(a, b, tolerance: 0.0035))
        XCTAssertFalse(SlowMotion.isStill(a, b, tolerance: 0.001))
        XCTAssertFalse(SlowMotion.isStill(a, a, tolerance: 0))
        XCTAssertFalse(SlowMotion.isStill([], [], tolerance: 0.01))
        b[55] = 150
        XCTAssertFalse(SlowMotion.isStill(a, b, tolerance: 0.02))
        XCTAssertFalse(SlowMotion.isCut(a, b, threshold: 0.25))
        XCTAssertTrue(SlowMotion.isCut(a, a.map { $0 + 100 }, threshold: 0.25))
    }

    private func source() -> Project {
        var project = Project.new(name: "Timing", width: 200, height: 200, fps: 30, duration: 30)
        var layer = project.makeLayer(name: "Plate", content: .video(fileName: "source.mov", pixelWidth: 200,
            pixelHeight: 200, hasAudio: true), size: Vec2(200, 200))
        layer.inPoint = 1
        layer.outPoint = 3
        layer.sourceStart = 4
        layer.speed = -1
        layer.layerMarkers = [TimelineMarker(time: 0.5)]
        var fade = LayerAudioFX()
        fade.fadeIn = 0.1
        fade.fadeOut = 0.2
        layer.audioFX = fade
        var remap = Animated(4.0)
        remap.keyframes = [Keyframe(time: 1, value: 4), Keyframe(time: 2, value: 3, interpolation: .hold),
                           Keyframe(time: 2.5, value: 3), Keyframe(time: 3, value: 2)]
        layer.timeRemap = remap
        var surface = RelightSurface()
        surface.maps[.normal] = RelightMedia(file: "normals.mov", name: "Normals", isVideo: true)
        surface.maps[.depth] = RelightMedia(file: "depth.mov", name: "Estimated Depth", isVideo: true)
        surface.maps[.alpha] = RelightMedia(file: "alpha.png", name: "Alpha", isVideo: false)
        layer.relight = surface
        var cutout = CutoutSettings()
        cutout.bakeID = "matte"
        cutout.bakeRate = 24
        cutout.strokes = [CutoutStroke(points: [.zero], radius: 0.1, subtract: false, time: 3, span: 0.2)]
        layer.cutout = cutout
        project.layers = [layer]
        return project
    }

    func testBakedReverseAndHeldFramesKeepRelightAndCorrectionsOnReopen() throws {
        var project = source()
        let original = project.layers[0]
        project.layers[0] = try XCTUnwrap(SlowMotion.stretched(original, factor: 4, method: .optical, bakedFile: "baked.mov"))
        let reopened = try JSONDecoder().decode(Project.self, from: JSONEncoder().encode(project))
        let layer = reopened.layers[0]
        XCTAssertEqual(layer.mediaFile, "baked.mov")
        XCTAssertEqual(layer.outPoint, 9)
        XCTAssertEqual(layer.sourceStart, 16)
        XCTAssertEqual(layer.layerMarkers?.first?.time, 2)
        XCTAssertEqual(layer.audioFX?.fadeOut, 0.8)
        XCTAssertEqual(layer.cutout?.strokes.first?.time, 12)
        XCTAssertEqual(layer.cutout?.strokes.first?.span, 0.8)
        XCTAssertNil(layer.relight?.maps[.alpha]?.sourceTimeScale)
        for time in [1.0, 1.5, 2.0, 2.25, 2.6, 2.95] {
            let source = original.sourceTime(at: time)
            let baked = layer.sourceTime(at: 1 + (time - 1) * 4)
            XCTAssertEqual(baked, source * 4, accuracy: 0.00001)
            for pass in [RelightPass.normal, .depth] {
                let map = try XCTUnwrap(layer.relight?.maps[pass])
                XCTAssertEqual(map.time(for: baked), source, accuracy: 0.00001)
            }
            XCTAssertEqual(MatteTiming.index(baked, fps: try XCTUnwrap(layer.cutout?.bakeRate)),
                           MatteTiming.index(source, fps: 24))
        }
    }

    @MainActor func testExplicitBlendAndHoldKeepOriginalMediaAndUndoInOneStep() async throws {
        let project = source()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let editor = EditorState(project: project, store: ProjectStore(root: root))
        editor.selectedLayerID = project.layers[0].id
        for mode in [SlowMotion.Method.blend, .hold] {
            try await editor.applySmoothSlowMo(factor: 3, method: mode) { _ in }
            let layer = try XCTUnwrap(editor.selectedLayer)
            XCTAssertEqual(layer.usesFrameBlending, mode == .blend)
            XCTAssertEqual(layer.mediaFile, "source.mov")
            XCTAssertEqual(layer.timeRemap?.keyframeTimes, [1, 4, 5.5, 7])
            XCTAssertEqual(layer.sourceTime(at: 4.5), 3)
            XCTAssertEqual(layer.relight, project.layers[0].relight)
            XCTAssertEqual(layer.cutout, project.layers[0].cutout)
            editor.undo()
            XCTAssertEqual(editor.selectedLayer, project.layers[0])
        }
    }

    private func variableRateMovie(ticks: [Int] = [0, 12, 30], end: Int = 40,
                                   scale: CMTimeScale = 100, corner: Bool = false) async throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mov")
        var ready = false
        defer { if !ready { try? FileManager.default.removeItem(at: url) } }
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 64, AVVideoHeightKey: 64,
            AVVideoCompressionPropertiesKey: [AVVideoAllowFrameReorderingKey: false]])
        if scale != 100 {
            writer.movieTimeScale = scale
            input.mediaTimeScale = scale
        }
        let adapter = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: 64, kCVPixelBufferHeightKey as String: 64])
        writer.add(input)
        guard writer.startWriting() else { throw VideoEnhancer.Failure.encode }
        defer { if writer.status == .writing { writer.cancelWriting() } }
        writer.startSession(atSourceTime: .zero)
        let pool = try XCTUnwrap(adapter.pixelBufferPool)
        let context = CIContext()
        let rect = CGRect(x: 0, y: 0, width: 64, height: 64)
        for (index, tick) in ticks.enumerated() {
            let deadline = ProcessInfo.processInfo.systemUptime + 8
            while !input.isReadyForMoreMediaData {
                guard writer.status == .writing, ProcessInfo.processInfo.systemUptime < deadline else { throw VideoEnhancer.Failure.stalled }
                try await Task.sleep(nanoseconds: 1_000_000)
            }
            var pixel: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pixel)
            let buffer = try XCTUnwrap(pixel)
            let value: CGFloat = index == 1 ? 0.95 : 0.05
            var image = CIImage(color: CIColor(red: value, green: value, blue: value)).cropped(to: rect)
            if corner {
                image = CIImage(color: CIColor(red: 1, green: 1, blue: 1))
                    .cropped(to: CGRect(x: 0, y: 32, width: 32, height: 32))
                    .composited(over: image)
            }
            context.render(image, to: buffer)
            XCTAssertTrue(adapter.append(buffer, withPresentationTime: CMTime(value: Int64(tick), timescale: scale)))
        }
        input.markAsFinished()
        writer.endSession(atSourceTime: CMTime(value: Int64(end), timescale: scale))
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? VideoEnhancer.Failure.encode }
        ready = true
        return url
    }

    func testSourceClockAndRateBudgetAreIndependent() {
        let grids: [CMTimeScale] = [24_000, 30_000, 60_000, 90_000, 48_000, 44_100, 1_000_000, .max]
        for grid in grids {
            let scale = VideoEnhancer.presentationScale(grid)
            XCTAssertEqual(scale % grid, 0)
            XCTAssertGreaterThanOrEqual(scale, 120_000)
        }
        XCTAssertEqual(VideoEnhancer.presentationScale(0), 120_000)
        let hd = VideoEnhancer.videoBitrate(width: 1920, height: 1080, nominalFPS: 30)
        XCTAssertEqual(VideoEnhancer.videoBitrate(width: 1080, height: 1920, nominalFPS: 60), hd * 2)
        XCTAssertEqual(VideoEnhancer.videoBitrate(width: 1920, height: 1080, nominalFPS: .nan), hd)
        XCTAssertEqual(VideoEnhancer.videoBitrate(width: 3840, height: 2160, nominalFPS: 120), 80_000_000)
        var settings = EnhanceSettings(doubleSize: true, reconstruct: true)
        XCTAssertTrue(settings.needsSuperResolution)
        settings.useHardwareUpscale = false
        XCTAssertFalse(settings.needsSuperResolution, "A Keep Resolution preference cannot override Lanczos")
        settings.doubleSize = false
        XCTAssertTrue(settings.needsSuperResolution)
    }

    func testInspectionFollowsDisplayedOrientationAndStaysInsideImage() {
        let bounds = CGRect(x: 0, y: 0, width: 64, height: 48)
        var inspection = EnhanceInspection(zoom: 2, horizontal: 0, vertical: 0)
        XCTAssertEqual(inspection.region(in: bounds, orientation: .identity),
                       CGRect(x: 0, y: 24, width: 32, height: 24))
        let mirrored = CGAffineTransform(a: -1, b: 0, c: 0, d: 1, tx: 64, ty: 0)
        XCTAssertEqual(inspection.region(in: bounds, orientation: mirrored),
                       CGRect(x: 32, y: 24, width: 32, height: 24))
        let portrait = CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: 48, ty: 0)
        XCTAssertEqual(inspection.region(in: bounds, orientation: portrait),
                       CGRect(x: 0, y: 0, width: 32, height: 24))
        inspection.zoom = 4
        inspection.horizontal = 1
        inspection.vertical = 1
        XCTAssertEqual(inspection.region(in: bounds, orientation: portrait),
                       CGRect(x: 48, y: 36, width: 16, height: 12))
        inspection.zoom = 1
        XCTAssertEqual(inspection.region(in: bounds, orientation: portrait), bounds)
    }

    func testZoomedWipeMatchesStillAndNeverCropsDelivery() async throws {
        let source = try await variableRateMovie(corner: true)
        defer { try? FileManager.default.removeItem(at: source) }
        let clip = try await VideoEnhancer.Clip.read(source)
        let inspection = EnhanceInspection(zoom: 2, horizontal: 0, vertical: 0)
        let context = CIContext()
        func level(_ image: CIImage, _ x: Int, _ y: Int) -> UInt8 {
            var pixel = [UInt8](repeating: 0, count: 4)
            context.render(image, toBitmap: &pixel, rowBytes: 4, bounds: CGRect(x: x, y: y, width: 1, height: 1),
                           format: .RGBA8, colorSpace: CGColorSpaceCreateDeviceRGB())
            return pixel[0]
        }
        let still = try await VideoEnhancer.run(clip, settings: EnhanceSettings(), previewAt: 0,
                                                inspection: inspection) { _ in }
        defer { try? FileManager.default.removeItem(at: still) }
        let image = try XCTUnwrap(CIImage(contentsOf: still))
        for x in [16, 48, 80, 112] { XCTAssertGreaterThan(level(image, x, 16), 200) }
        for preview in [true, false] {
            let movie = try await VideoEnhancer.run(clip, settings: EnhanceSettings(),
                                                    motionAt: preview ? 0 : nil, inspection: inspection) { _ in }
            defer { try? FileManager.default.removeItem(at: movie) }
            let asset = AVURLAsset(url: movie)
            let tracks = try await asset.loadTracks(withMediaType: .video)
            let reader = try AVAssetReader(asset: asset)
            let output = AVAssetReaderTrackOutput(track: try XCTUnwrap(tracks.first), outputSettings: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
            guard reader.canAdd(output) else { throw VideoEnhancer.Failure.source }
            reader.add(output)
            guard reader.startReading() else { throw reader.error ?? VideoEnhancer.Failure.source }
            defer { reader.cancelReading() }
            let sample = try XCTUnwrap(output.copyNextSampleBuffer())
            let frame = CIImage(cvPixelBuffer: try XCTUnwrap(CMSampleBufferGetImageBuffer(sample)))
            XCTAssertGreaterThan(level(frame, 16, 48), 200)
            if preview {
                XCTAssertGreaterThan(level(frame, 16, 16), 200)
                XCTAssertGreaterThan(level(frame, 48, 16), 200)
            } else {
                XCTAssertLessThan(level(frame, 48, 16), 125, "Delivery must retain the dark lower right")
            }
        }
    }

    private func sampleTimes(_ url: URL) async throws -> [CMTime] {
        let asset = AVURLAsset(url: url)
        let tracks = try await asset.loadTracks(withMediaType: .video)
        let reader = try AVAssetReader(asset: asset)
        // Count displayed pictures, not compressed sample packets or timing markers.
        let output = AVAssetReaderTrackOutput(track: try XCTUnwrap(tracks.first), outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
        ])
        guard reader.canAdd(output) else { throw VideoEnhancer.Failure.source }
        reader.add(output)
        guard reader.startReading() else { throw reader.error ?? VideoEnhancer.Failure.source }
        defer { reader.cancelReading() }
        var times: [CMTime] = []
        while let sample = output.copyNextSampleBuffer() {
            _ = try XCTUnwrap(CMSampleBufferGetImageBuffer(sample))
            times.append(CMSampleBufferGetPresentationTimeStamp(sample))
        }
        guard reader.status == .completed else { throw reader.error ?? VideoEnhancer.Failure.source }
        return times
    }

    func testNinetyKHzCutBoundaryAndIrregularHoldsSurviveSoftwareUpscale() async throws {
        // 3002/90000 rounds backward on the old fixed 60 kHz preview clock.
        let source = try await variableRateMovie(ticks: [0, 3002, 6005, 12_009, 15_012], end: 18_015, scale: 90_000)
        defer { try? FileManager.default.removeItem(at: source) }
        let clip = try await VideoEnhancer.Clip.read(source)
        let boundary = CMTime(value: 3002, timescale: 90_000)
        XCTAssertEqual(CMTimeCompare(clip.pictureTime(boundary.seconds), boundary), 0)
        let settings = EnhanceSettings(doubleSize: true, useHardwareUpscale: false)
        let preview = try await VideoEnhancer.run(clip, settings: settings, previewAt: boundary.seconds) { _ in }
        defer { try? FileManager.default.removeItem(at: preview) }
        let pair = try XCTUnwrap(CIImage(contentsOf: preview))
        XCTAssertEqual(pair.extent.size, CGSize(width: 256, height: 128))
        let context = CIContext()
        for x in [64, 192] {
            var pixel = [UInt8](repeating: 0, count: 4)
            context.render(pair, toBitmap: &pixel, rowBytes: 4, bounds: CGRect(x: x, y: 64, width: 1, height: 1),
                           format: .RGBA8, colorSpace: CGColorSpaceCreateDeviceRGB())
            XCTAssertGreaterThan(pixel[0], 200, "Preview selected the frame before the cut")
        }
        let result = try await VideoEnhancer.run(clip, settings: settings) { _ in }
        defer { try? FileManager.default.removeItem(at: result) }
        let before = try await sampleTimes(source)
        let after = try await sampleTimes(result)
        let expected = [0, 3002, 6005, 12_009, 15_012].map { CMTime(value: Int64($0), timescale: 90_000) }
        for (label, times) in [("source", before), ("enhanced", after)] {
            XCTAssertEqual(times.count, expected.count, "\(label) pictures: \(times)")
            for (a, b) in zip(expected, times) {
                XCTAssertEqual(CMTimeCompare(a, b), 0, "\(label) expected \(a), got \(b)")
            }
        }
        let delivered = try await VideoEnhancer.Clip.read(result)
        XCTAssertEqual(delivered.duration, clip.duration, accuracy: 1.0 / 90_000)
        XCTAssertEqual(delivered.width, 128)
        XCTAssertEqual(delivered.height, 128)
    }

    func testEnhancePreviewUsesVisibleVariableRateFrameThroughFinalHold() async throws {
        let url = try await variableRateMovie()
        defer { try? FileManager.default.removeItem(at: url) }
        let context = CIContext()
        let clip = try await VideoEnhancer.Clip.read(url)
        for (time, bright) in [(0.08, false), (0.19, true), (0.38, false)] {
            var settings = EnhanceSettings()
            settings.temporal = time == 0.08 ? 0 : 0.75
            let preview = try await VideoEnhancer.run(clip, settings: settings, previewAt: time) { _ in }
            defer { try? FileManager.default.removeItem(at: preview) }
            let image = try XCTUnwrap(CIImage(contentsOf: preview))
            for x in [32, 96] {
                var pixel = [UInt8](repeating: 0, count: 4)
                context.render(image, toBitmap: &pixel, rowBytes: 4, bounds: CGRect(x: x, y: 32, width: 1, height: 1),
                               format: .RGBA8, colorSpace: CGColorSpaceCreateDeviceRGB())
                XCTAssertEqual(pixel[0] > 128, bright, "Wrong source frame at \(time) s")
            }
        }
    }

    func testLongVFRHoldDoesNotPreviewAFutureFrame() async throws {
        let url = try await variableRateMovie(ticks: [0, 12, 115, 150], end: 175)
        defer { try? FileManager.default.removeItem(at: url) }
        let clip = try await VideoEnhancer.Clip.read(url)
        var settings = EnhanceSettings()
        settings.originalMix = 1
        let preview = try await VideoEnhancer.run(clip, settings: settings, previewAt: 0.94) { _ in }
        defer { try? FileManager.default.removeItem(at: preview) }
        let image = try XCTUnwrap(CIImage(contentsOf: preview))
        var pixel = [UInt8](repeating: 0, count: 4)
        CIContext().render(image, toBitmap: &pixel, rowBytes: 4,
                           bounds: CGRect(x: 32, y: 32, width: 1, height: 1),
                           format: .RGBA8, colorSpace: CGColorSpaceCreateDeviceRGB())
        XCTAssertGreaterThan(pixel[0], 200, "The bright frame at 0.12 s remains visible through 1.15 s")
    }

    func testComparisonUsesPictureBoundsAndDeliveryKeepsAudioTailAndPictureOffset() async throws {
        let videoURL = try await variableRateMovie()
        defer { try? FileManager.default.removeItem(at: videoURL) }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let wav = folder.appendingPathComponent("tone.wav")
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1))
        let samples = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 144_000))
        samples.frameLength = samples.frameCapacity
        let channel = try XCTUnwrap(samples.floatChannelData)[0]
        for i in 0..<Int(samples.frameLength) {
            channel[i] = 0.2 * sinf(Float(i) * 2 * .pi * 440 / 48_000)
        }
        try AVAudioFile(forWriting: wav, settings: format.settings).write(from: samples)

        let videoAsset = AVURLAsset(url: videoURL), audioAsset = AVURLAsset(url: wav)
        let videos = try await videoAsset.loadTracks(withMediaType: .video)
        let audios = try await audioAsset.loadTracks(withMediaType: .audio)
        let video = try XCTUnwrap(videos.first), audio = try XCTUnwrap(audios.first)
        let source = AVMutableComposition()
        let picture = try XCTUnwrap(source.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid))
        let sound = try XCTUnwrap(source.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid))
        let lead = CMTime(value: 2, timescale: 5)
        try picture.insertTimeRange(try await video.load(.timeRange), of: video, at: lead)
        try sound.insertTimeRange(try await audio.load(.timeRange), of: audio, at: .zero)
        let session = try XCTUnwrap(AVAssetExportSession(asset: source, presetName: AVAssetExportPresetPassthrough))
        let sourceURL = folder.appendingPathComponent("offset.mov")
        try await session.export(to: sourceURL, as: .mov)
        let clip = try await VideoEnhancer.Clip.read(sourceURL)
        XCTAssertEqual(clip.duration, 3, accuracy: 0.02)
        XCTAssertEqual(clip.previewLimits.lowerBound, lead.seconds, accuracy: 0.02)
        XCTAssertLessThan(clip.previewLimits.upperBound, 1)
        XCTAssertEqual(clip.pictureTime(-1), clip.pictureRange.start)
        XCTAssertEqual(clip.pictureTime(clip.duration), clip.pictureRange.end)
        XCTAssertEqual(clip.comparisonRange(at: clip.duration).start, clip.pictureRange.start)
        var settings = EnhanceSettings()
        settings.originalMix = 1
        let still = try await VideoEnhancer.run(clip, settings: settings, previewAt: clip.duration,
                                                temporaryDirectory: folder) { _ in }
        XCTAssertNotNil(CIImage(contentsOf: still))
        let motion = try await VideoEnhancer.run(clip, settings: settings, motionAt: clip.duration,
                                                 temporaryDirectory: folder) { _ in }
        let comparison = try await VideoEnhancer.Clip.read(motion)
        XCTAssertEqual(comparison.duration, clip.pictureRange.duration.seconds, accuracy: 0.025)
        let previewTracks = try await AVURLAsset(url: motion).loadTracks(withMediaType: .audio)
        XCTAssertTrue(previewTracks.isEmpty)
        let result = try await VideoEnhancer.run(clip, settings: settings, temporaryDirectory: folder) { _ in }
        let delivered = try await VideoEnhancer.Clip.read(result)
        XCTAssertEqual(delivered.duration, clip.duration, accuracy: 0.025)
        XCTAssertEqual(delivered.pictureRange.start.seconds, clip.pictureRange.start.seconds, accuracy: 0.025)
        XCTAssertEqual(delivered.pictureRange.end.seconds, clip.pictureRange.end.seconds, accuracy: 0.025)
        let outputTracks = try await AVURLAsset(url: result).loadTracks(withMediaType: .audio)
        let outputAudio = try XCTUnwrap(outputTracks.first)
        let audioRange = try await outputAudio.load(.timeRange)
        XCTAssertEqual(audioRange.start.seconds, 0, accuracy: 0.025)
        XCTAssertEqual(audioRange.end.seconds, 3, accuracy: 0.025)
    }

    func testCancellationDuringEncodingAndFinalizationLeavesNoScratchMovies() async throws {
        let source = try await variableRateMovie()
        defer { try? FileManager.default.removeItem(at: source) }
        let clip = try await VideoEnhancer.Clip.read(source)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        for cutoff in [0.0, 0.97] {
            let job = Task {
                try await VideoEnhancer.run(clip, settings: EnhanceSettings(), temporaryDirectory: folder) { fraction in
                    if fraction >= cutoff { withUnsafeCurrentTask { $0?.cancel() } }
                }
            }
            do {
                _ = try await job.value
                XCTFail("A cancelled render was delivered at \(cutoff)")
            } catch is CancellationError {
                XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty)
                XCTAssertTrue(FileManager.default.fileExists(atPath: source.path))
            }
        }
    }

    func testCompressionCleanupReducesSmallStepsButKeepsInkAndSourceMix() throws {
        let rect = CGRect(x: 0, y: 0, width: 64, height: 24)
        func field(_ value: CGFloat, start: CGFloat) -> CIImage {
            CIImage(color: CIColor(red: value, green: value, blue: value))
                .cropped(to: CGRect(x: start, y: 0, width: 64 - start, height: 24))
        }
        let base = field(0.42, start: 16).composited(over: field(0.4, start: 0))
        let image = field(0.02, start: 40).composited(over: base)
        let context = CIContext(options: [.workingColorSpace: NSNull()])
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.linearSRGB))
        func row(_ input: CIImage) -> [Float] {
            var pixels = [Float](repeating: 0, count: 64 * 24 * 4)
            context.render(input, toBitmap: &pixels, rowBytes: 64 * 16, bounds: rect, format: .RGBAf, colorSpace: space)
            return (0..<64).map { pixels[(64 * 12 + $0) * 4] }
        }
        var settings = EnhanceSettings()
        settings.noise = 0
        settings.detail = 0
        settings.texture = 0
        settings.compression = 1
        let cleaned = row(settings.restore(image))
        let input = row(image)
        XCTAssertLessThan(cleaned[16] - cleaned[15], input[16] - input[15])
        XCTAssertEqual(cleaned[39], input[39], accuracy: 0.002)
        XCTAssertEqual(cleaned[40], input[40], accuracy: 0.002)
        settings.originalMix = 1
        settings.reconstruct = true
        XCTAssertFalse(settings.needsSuperResolution)
        settings.doubleSize = true
        XCTAssertFalse(settings.needsSuperResolution)
        let mixed = row(settings.restore(field(0.8, start: 0), source: image))
        for x in 0..<64 { XCTAssertEqual(mixed[x], input[x], accuracy: 0.002) }
        settings.originalMix = 0.75
        XCTAssertTrue(settings.needsSuperResolution)
    }

    func testManagedSDRProtectsMovingShadowLinesAndBrightChangesAtBothSizes() throws {
        // Use the same managed context as a video job. A linear test image
        // with color management disabled would miss this shadow failure.
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let context = CIContext(options: [.cacheIntermediates: false])
        let width = 96, height = 24
        func plate(previous: Bool) -> CIImage {
            var pixels = [UInt8]()
            for _ in 0..<height {
                for x in 0..<width {
                    let gray: UInt8 = x >= 64 ? (previous ? 246 : 232) : (previous ? 16 : 10)
                    // A narrow blue line changes only one channel strongly.
                    let line = previous ? x == 20 : x == 32
                    pixels.append(contentsOf: [gray, gray, line ? 46 : gray, 255])
                }
            }
            return CIImage(bitmapData: Data(pixels), bytesPerRow: width * 4,
                           size: CGSize(width: width, height: height), format: .RGBA8, colorSpace: space)
        }
        func row(_ image: CIImage) -> [UInt8] {
            var pixels = [UInt8](repeating: 0, count: width * height * 4)
            context.render(image, toBitmap: &pixels, rowBytes: width * 4, bounds: image.extent,
                           format: .RGBA8, colorSpace: space)
            return (0..<width).map { pixels[(width * (height / 2) + $0) * 4 + 2] }
        }
        let now = plate(previous: false), previous = plate(previous: true)
        let source = row(now)
        var settings = EnhanceSettings()
        settings.temporal = 1
        settings.detail = 0
        settings.texture = 0
        settings.noise = 0
        settings.compression = 1
        for doubling in [false, true] {
            settings.doubleSize = doubling
            let output = row(settings.stabilize(now, previous: previous))
            XCTAssertTrue((12...14).contains(Int(output[5])), "A small fluctuation should still be averaged.")
            for x in [20, 32, 78] {
                XCTAssertLessThanOrEqual(abs(Int(output[x]) - Int(source[x])), 1, "Changed channel at \(x)")
            }
            let guardPixel = doubling ? 22 : 21
            XCTAssertLessThanOrEqual(abs(Int(output[guardPixel]) - Int(source[guardPixel])), 1)
            XCTAssertTrue((12...14).contains(Int(output[guardPixel + 1])))
            let cleaned = row(settings.restore(now))
            for x in 31...33 {
                XCTAssertLessThanOrEqual(abs(Int(cleaned[x]) - Int(source[x])), 1, "Dark line smeared at \(x)")
            }
        }
    }
}
