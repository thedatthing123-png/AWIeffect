import Foundation
import Darwin
import AVFoundation
import ImageIO
import UniformTypeIdentifiers
import VideoToolbox
import CoreVideo
import Metal
import UIKit

enum VideoCodec: String, CaseIterable, Identifiable, Codable {
    case h264 = "H.264", hevc = "HEVC"
    var id: String { rawValue }
    var avCodec: AVVideoCodecType { self == .h264 ? .h264 : .hevc }
}

enum ExportFormat: String, CaseIterable, Identifiable, Codable {
    case mp4 = "MP4", transparent = "MOV (alpha)", prores422 = "ProRes 422", prores4444 = "ProRes 4444"
    case gif = "GIF", pngSequence = "PNG Sequence", audioM4A = "Audio M4A", audioWAV = "Audio WAV"
    var id: String { rawValue }
    var isProRes: Bool { self == .prores422 || self == .prores4444 }
    var isAudioOnly: Bool { self == .audioM4A || self == .audioWAV }
    /// Keeps empty background transparent.
    var keepsAlpha: Bool { self == .transparent || self == .prores4444 || self == .pngSequence }
    /// Has a user-chosen bitrate (the others are fixed-quality codecs).
    var usesBitrate: Bool { self == .mp4 || self == .transparent }
    var fileExtension: String {
        switch self {
        case .mp4: return "mp4"
        case .transparent, .prores422, .prores4444: return "mov"
        case .gif: return "gif"
        case .pngSequence: return "zip"
        case .audioM4A: return "m4a"
        case .audioWAV: return "wav"
        }
    }
    /// What actually encodes the file (shown for every format).
    func codecName(_ codec: VideoCodec) -> String {
        switch self {
        case .mp4: return codec.rawValue + " video + AAC audio"
        case .transparent: return "HEVC with alpha + AAC audio"
        case .prores422: return "Apple ProRes 422 HQ + AAC audio (editing master, large files)"
        case .prores4444: return "Apple ProRes 4444 with alpha + AAC audio (editing master, very large files)"
        case .gif: return "GIF, 256 colours, no sound"
        case .pngSequence: return "PNG frames with alpha in one ZIP, no sound"
        case .audioM4A: return "AAC 256 kbps, 48 kHz stereo"
        case .audioWAV: return "PCM 16-bit, 48 kHz stereo (uncompressed)"
        }
    }
}

/// One-tap platform settings. Platforms re-encode uploads, so these aim for clean input at the right rate.
struct ExportPreset: Identifiable, Hashable {
    let name: String
    let shortSide: Double
    let codec: VideoCodec
    let bitrateMbps: Double
    let maxFPS: Double
    /// Vertical 9:16 platforms.
    let vertical: Bool
    var id: String { name }

    static let all: [ExportPreset] = [
        ExportPreset(name: "TikTok", shortSide: 1080, codec: .h264, bitrateMbps: 20, maxFPS: 60, vertical: true),
        ExportPreset(name: "Reels", shortSide: 1080, codec: .h264, bitrateMbps: 20, maxFPS: 30, vertical: true),
        ExportPreset(name: "Shorts", shortSide: 1080, codec: .h264, bitrateMbps: 24, maxFPS: 60, vertical: true),
        ExportPreset(name: "YouTube", shortSide: 2160, codec: .hevc, bitrateMbps: 40, maxFPS: 60, vertical: false),
    ]

    /// Settings for `project` (keeps the chosen range; YouTube never upscales past the project).
    func apply(to settings: ExportSettings, project: Project) -> ExportSettings {
        var s = settings
        s.format = .mp4
        s.codec = codec
        s.bitrateMbps = bitrateMbps
        let short = Double(max(1, min(project.width, project.height)))
        s.scale = (vertical ? shortSide : min(shortSide, max(1080, short))) / short
        s.fps = project.fps > maxFPS ? maxFPS : nil
        return s
    }

    /// The project's shape doesn't match the platform (the preset keeps the project's frame).
    func aspectMismatch(_ project: Project) -> Bool {
        let r = Double(project.width) / Double(max(1, project.height))
        return vertical ? abs(r - 9.0 / 16.0) > 0.02 : r < 1
    }
}

/// Still frame formats.
enum FrameCrop: String, CaseIterable {
    case original = "Original", landscape = "16:9", square = "1:1", portrait = "4:5", vertical = "9:16"

    func rect(width: Int, height: Int, alignment: Double) -> CGRect {
        let w = CGFloat(width), h = CGFloat(height)
        let ratio: CGFloat
        switch self {
        case .original: return CGRect(x: 0, y: 0, width: w, height: h)
        case .landscape: ratio = 16 / 9
        case .square: ratio = 1
        case .portrait: ratio = 4 / 5
        case .vertical: ratio = 9 / 16
        }
        let cw = max(1, min(w, (h * ratio).rounded()))
        let ch = max(1, min(h, (w / ratio).rounded()))
        let t = CGFloat(alignment.isFinite ? min(1, max(0, alignment)) : 0.5)
        return CGRect(x: ((w - cw) * t).rounded(), y: ((h - ch) * t).rounded(), width: cw, height: ch)
    }
}

enum FrameFormat: String, CaseIterable, Identifiable {
    case pngAlpha = "PNG Transparent", png = "PNG", jpg = "JPG"
    var id: String { rawValue }
}

struct ExportSettings: Equatable, Codable {
    var scale: Double = 1
    var codec: VideoCodec = .h264
    var format: ExportFormat = .transparent
    /// Output frame rate (nil = the project's).
    var fps: Double? = nil
    /// Megabits per second.
    var bitrateMbps: Double = 40
    var start: Double = 0
    var end: Double? = nil

    /// Selected layers can be time-reversed or entirely outside a trimmed parent.
    static func clippedRange(_ a: Double, _ b: Double, duration: Double) -> Range<Double>? {
        guard a.isFinite, b.isFinite, duration.isFinite else { return nil }
        let lower = max(0, min(a, b)), upper = min(duration, max(a, b))
        guard upper > lower else { return nil }
        return lower..<upper
    }

    func hasOutput(in duration: Double) -> Bool {
        let stop = end ?? duration
        return stop > start && Self.clippedRange(start, stop, duration: duration) != nil
    }

    /// Every presentation instant inside [start, end) belongs to the result.
    /// Suppress only numerical noise from subtracting frame-aligned doubles.
    func frameCount(duration: Double, fps: Double) -> Int {
        guard hasOutput(in: duration), fps.isFinite, fps > 0 else { return 0 }
        let span = min(end ?? duration, duration) - max(start, 0)
        let count = span * fps
        guard count.isFinite, count < Double(Int.max), span < Double(Int64.max) / 120_000 else { return 0 }
        return max(1, Int(ceil(count - max(1e-8, count.ulp * 4))))
    }
}

enum ExportError: LocalizedError {
    case noRenderer, writer(String), cancelled
    var errorDescription: String? {
        switch self {
        case .noRenderer: return "Metal renderer unavailable."
        case .writer(let s): return "Export failed: \(s)"
        case .cancelled: return "Export cancelled."
        }
    }
}

/// Renders every frame through the same Metal compositor as the preview and encodes it to video.
final class Exporter {
    private let cancellationLock = NSLock()
    private var cancellationRequested = false
    private var cancelled: Bool {
        cancellationLock.lock(); defer { cancellationLock.unlock() }
        return cancellationRequested
    }
    func cancel() {
        cancellationLock.lock()
        cancellationRequested = true
        cancellationLock.unlock()
    }

    // Share sheets can read a previous result long after a second render starts.
    // Never reuse a sibling file or let a multibyte project name exhaust NAME_MAX.
    static func fileStem(_ name: String) -> String {
        var stem = ""
        for character in name {
            let part = character == "/" || character == ":" || character == "\0" ? "-" : String(character)
            if stem.utf8.count + part.utf8.count > 144 { break }
            stem += part
        }
        let clean = stem.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ".")))
        return clean.isEmpty ? "AWIeffect" : clean
    }

    static func resultURL(_ name: String, extension ext: String) -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("\(fileStem(name))-\(UUID().uuidString).\(ext)")
    }

    static func outputSize(_ project: Project, scale: Double) -> (Int, Int) {
        // Encoders want even dimensions.
        let w = max(2, Int((Double(project.width) * scale / 2).rounded()) * 2)
        let h = max(2, Int((Double(project.height) * scale / 2).rounded()) * 2)
        return (w, h)
    }

    /// PNG and JPEG have no even-size requirement. Match renderPixels rounding.
    /// Bound the complete working frame, including pixels outside a later crop.
    static func stillSize(_ project: Project, scale: Double) -> (width: Int, height: Int)? {
        guard project.width > 0, project.height > 0, scale.isFinite, scale > 0 else { return nil }
        let w = max(1, (Double(project.width) * scale).rounded())
        let h = max(1, (Double(project.height) * scale).rounded())
        guard max(w, h) <= Double(TexturePool.maxSide), w * h <= 4096 * 4096 else { return nil }
        return (Int(w), Int(h))
    }

    static let stillSizeError = "Lower the resolution. The full frame must fit within 8192 px per side and 16.8 megapixels."

    /// GIF output limits (applied in `exportGIF`, shown in the export sheet).
    static let gifMaxDimension = 480.0
    static let gifMaxFPS = 25.0
    static let audioBitrate = 256_000

    /// Average video bits per second actually given to the encoder: the setting is for 1080p30 and scales with
    /// resolution and frame rate, capped so Photos and other players always accept the file.
    static func videoBitrate(_ settings: ExportSettings, width w: Int, height h: Int, fps: Double) -> Int {
        let alpha = settings.format.keepsAlpha
        let mbps = min(settings.codec == .h264 && !alpha ? 60 : 120, max(8, settings.bitrateMbps * (Double(w * h) / 2_073_600) * (fps / 30)))
        return Int(mbps * 1_000_000)
    }

    /// GIF frame size and rate after the caps.
    static func gifOutput(_ project: Project, settings: ExportSettings) -> (width: Int, height: Int, fps: Double) {
        let fps = min(gifMaxFPS, settings.fps ?? project.fps)
        let longSide = Double(max(project.width, project.height))
        let maxDim = min(gifMaxDimension, longSide * settings.scale)
        let k = maxDim / max(longSide, 1)
        return (max(1, Int((Double(project.width) * k).rounded())), max(1, Int((Double(project.height) * k).rounded())), fps)
    }

    /// Expected file size in bytes, from the same numbers the encoder uses (video + AAC audio when anything is
    /// audible; HEVC alpha carries an extra alpha plane, roughly +60 %).
    static func estimatedBytes(_ project: Project, settings: ExportSettings) -> Double {
        let start = max(0, settings.start), end = min(project.duration, settings.end ?? project.duration)
        let dur = max(0, end - start)
        if settings.format == .gif {
            let g = gifOutput(project, settings: settings)
            // Palette-indexed LZW frames: about 0.4 byte per pixel for typical motion-graphics content.
            return Double(g.width * g.height) * 0.4 * Double(settings.frameCount(duration: project.duration, fps: g.fps))
        }
        let fps = settings.fps ?? project.fps
        let (w, h) = outputSize(project, scale: settings.scale)
        let hasAudio = NestedAudio.hasAudio(project)
        // Pixels per second relative to 1080p30, for the fixed-quality codecs.
        let load = Double(w * h) / 2_073_600 * fps / 30
        let audio = hasAudio ? Double(audioBitrate) : 0
        switch settings.format {
        case .audioM4A: return Double(audioBitrate) * dur / 8 * 1.01
        case .audioWAV: return 48_000 * 4 * dur + 44
        case .pngSequence:
            guard let size = stillSize(project, scale: settings.scale) else { return 0 }
            return Double(size.width * size.height) * 1.6 * Double(settings.frameCount(duration: project.duration, fps: fps))
        case .prores422: return (220_000_000 * load + audio) * dur / 8 * 1.01
        case .prores4444: return (330_000_000 * load + audio) * dur / 8 * 1.01
        case .mp4, .transparent, .gif: break
        }
        var bps = Double(videoBitrate(settings, width: w, height: h, fps: fps))
        if settings.format == .transparent { bps *= 1.6 }
        bps += audio
        return bps * dur / 8 * 1.01   // container overhead
    }

    func export(project: Project, settings: ExportSettings, mediaURL: @escaping (String) -> URL,
                progress: @escaping (Double) -> Void) async throws -> URL {
        guard settings.hasOutput(in: project.duration) else {
            throw ExportError.writer("Choose a range inside the project with the out point after the in point.")
        }
        if !settings.format.isAudioOnly {
            let fps = settings.fps ?? project.fps
            guard (1...240).contains(fps), settings.frameCount(duration: project.duration, fps: fps) > 0,
                  settings.scale.isFinite, settings.scale > 0, settings.bitrateMbps.isFinite else {
                throw ExportError.writer("Choose a valid frame rate, scale and bit rate.")
            }
            if settings.format == .pngSequence, Self.stillSize(project, scale: settings.scale) == nil {
                throw ExportError.writer(Self.stillSizeError)
            }
            if settings.format != .gif,
               Double(max(project.width, project.height)) * settings.scale > Double(TexturePool.maxSide) {
                throw ExportError.writer("The longest side exceeds \(TexturePool.maxSide) pixels. Lower the output size.")
            }
        }
        // A single frame can synchronously recurse through groups, precomps and mattes.
        // Keep that call stack on a dedicated worker, even after the encoder suspends.
        let executor = RenderStackExecutor(name: "AWIeffect Export Renderer")
        return try await withTaskExecutorPreference(executor) {
            try await exportOnWorker(project: project, settings: settings, mediaURL: mediaURL, progress: progress)
        }
    }

    private func exportOnWorker(project: Project, settings: ExportSettings, mediaURL: @escaping (String) -> URL,
                                progress: @escaping (Double) -> Void) async throws -> URL {
        if cancelled { throw ExportError.cancelled }
        if settings.format.isAudioOnly {
            return try await exportAudioOnly(project: project, settings: settings, mediaURL: mediaURL, progress: progress)
        }
        guard let r = Renderer.shared else { throw ExportError.noRenderer }
        // Full-resolution footage for the final render (editing uses lighter proxies); restored when done.
        VideoSources.shared.setFullQuality(true)
        let savedProxy = Renderer.allowPrecompProxy
        Renderer.allowPrecompProxy = false
        defer { Renderer.allowPrecompProxy = savedProxy }
        let savedCap = Renderer.blurSampleCap
        Renderer.blurSampleCap = nil
        defer { VideoSources.shared.setFullQuality(false); Renderer.blurSampleCap = savedCap }
        switch settings.format {
        case .gif: return try await exportGIF(project: project, settings: settings, mediaURL: mediaURL, progress: progress)
        case .pngSequence: return try await exportSequence(project: project, settings: settings, mediaURL: mediaURL, progress: progress)
        case .audioM4A, .audioWAV: return try await exportAudioOnly(project: project, settings: settings, mediaURL: mediaURL, progress: progress)
        case .mp4, .transparent, .prores422, .prores4444: break
        }
        let alpha = settings.format.keepsAlpha
        let mov = settings.format != .mp4
        var project = project
        if alpha { project.background.a = 0 }
        // Preview may cap samples adaptively; export respects the chosen maximum.
        let fps = settings.fps ?? project.fps
        let (w, h) = Self.outputSize(project, scale: settings.scale)
        let renderScale = Double(w) / Double(project.width)

        let url = Self.resultURL(project.name, extension: settings.format.fileExtension)

        let start = max(0, settings.start)
        let end = min(project.duration, settings.end ?? project.duration)
        let frames = settings.frameCount(duration: project.duration, fps: fps)
        let length = Double(frames) / fps
        let music = try Self.audioFeed(project: project, start: start, end: min(end, start + length),
                                       mediaURL: mediaURL, isCancelled: { self.cancelled })
        defer { music?.close() }
        // An encoder owns only its private working file. Finish, check and
        // publish on the same volume before exposing the movie to other tasks.
        let files = FileManager.default
        let staging = url.deletingLastPathComponent()
            .appendingPathComponent(".awi-movie-" + UUID().uuidString, isDirectory: true)
        try files.createDirectory(at: staging, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: staging) }
        let movie = staging.appendingPathComponent(mov ? "render.mov" : "render.mp4")
        let writer: AVAssetWriter
        do { writer = try AVAssetWriter(outputURL: movie, fileType: mov ? .mov : .mp4) }
        catch { throw ExportError.writer("Could not open the movie encoder. \(error.localizedDescription)") }
        defer { if writer.status == .writing { writer.cancelWriting() } }
        var compression: [String: Any] = [
            // Bitrate scales with resolution and frame rate (the setting is for 1080p30), so fast edits never
            // turn blocky: 4K or 60 fps get proportionally more data.
            // Capped so Photos and other players always accept the file (very high H.264 rates get refused).
            AVVideoAverageBitRateKey: Self.videoBitrate(settings, width: w, height: h, fps: fps),
            AVVideoExpectedSourceFrameRateKey: Int(fps.rounded()),
            AVVideoMaxKeyFrameIntervalKey: Int(fps.rounded()),
        ]
        if settings.codec == .h264 && !alpha { compression[AVVideoProfileLevelKey] = AVVideoProfileLevelH264HighAutoLevel }
        if settings.format == .transparent {
            compression[kVTCompressionPropertyKey_TargetQualityForAlpha as String] = 0.9
            compression[kVTCompressionPropertyKey_AlphaChannelMode as String] = kVTAlphaChannelMode_StraightAlpha
        }
        let codec: AVVideoCodecType
        switch settings.format {
        case .transparent: codec = .hevcWithAlpha
        case .prores422: codec = .proRes422HQ
        case .prores4444: codec = .proRes4444
        default: codec = settings.codec.avCodec
        }
        var outputSettings: [String: Any] = [
            AVVideoCodecKey: codec,
            AVVideoWidthKey: w,
            AVVideoHeightKey: h,
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
            ],
        ]
        // ProRes is fixed-quality: its encoder rejects bitrate / keyframe keys.
        if !settings.format.isProRes { outputSettings[AVVideoCompressionPropertiesKey] = compression }
        guard writer.canApply(outputSettings: outputSettings, forMediaType: .video) else {
            throw ExportError.writer("This device cannot encode \(settings.format.rawValue) at \(w)×\(h). Try a smaller size or a different format.")
        }
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: outputSettings)
        input.expectsMediaDataInRealTime = false
        // 120000 is divisible by the usual integer and NTSC time bases.
        let timescale: CMTimeScale = 120_000
        writer.movieTimeScale = timescale
        input.mediaTimeScale = timescale
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: w,
            kCVPixelBufferHeightKey as String: h,
            kCVPixelBufferMetalCompatibilityKey as String: true,
        ])
        guard writer.canAdd(input) else { throw ExportError.writer("cannot add video input") }
        writer.add(input)
        if let music { try music.attach(to: writer) }
        guard writer.startWriting() else { throw ExportError.writer(writer.error?.localizedDescription ?? "start") }
        writer.startSession(atSourceTime: .zero)

        var cache: CVMetalTextureCache?
        CVMetalTextureCacheCreate(nil, nil, r.device, nil, &cache)
        guard let cache, let comp = r.makeCompTexture(width: w, height: h) else { throw ExportError.writer("texture") }
        let texPool = r.makePool()
        // Private, hazard-tracked scratch and composition textures are ordered by
        // the same Metal queue. Only the BGRA destinations must stay distinct.
        // Bound the pipeline to one extra frame; avoid extra pressure at 4K.
        let depth = w * h <= 2_100_000 && ProcessInfo.processInfo.thermalState.rawValue < ProcessInfo.ThermalState.serious.rawValue ? 2 : 1
        let measurement = UserDefaults.standard.bool(forKey: PlaybackMeasurement.key) ? MovieMeasurement.shared.start() : nil
        var encoderWait = 0.0
        typealias PendingFrame = (pixel: CVPixelBuffer, buffer: MTLCommandBuffer, done: DispatchSemaphore, cpu: Double)
        var pending: [PendingFrame] = []
        defer {
            for frame in pending { _ = frame.done.wait(timeout: .now() + 20) }
        }

        // Interleave the original PCM mix with video in the final container.
        // Remuxing a separate AAC asset could apply its encoder priming twice.
        // Always service the other input under backpressure, including the tail
        // after one producer has finished. Never enqueue a backlog of frames.
        var i = 0
        var stalledSince = CFAbsoluteTimeGetCurrent()
        while i < frames || music?.finished == false {
            if cancelled || Task.isCancelled { break }
            guard writer.status == .writing else {
                throw ExportError.writer(writer.error?.localizedDescription ?? "Movie encoder stopped.")
            }
            let videoReady = i < frames && input.isReadyForMoreMediaData
            if let music, !music.finished, music.input.isReadyForMoreMediaData,
               !videoReady || music.nextTime <= Double(i) / fps {
                try autoreleasepool { try music.appendNext(to: writer) }
                stalledSince = CFAbsoluteTimeGetCurrent()
                continue
            }
            guard videoReady else {
                if CFAbsoluteTimeGetCurrent() - stalledSince > 30 {
                    throw ExportError.writer("Movie encoder stopped responding at frame \(i).")
                }
                // Count only writer backpressure. Audio interleaving has its own cost.
                let waiting = measurement == nil ? 0 : ProcessInfo.processInfo.systemUptime
                try? await Task.sleep(nanoseconds: 2_000_000)
                if measurement != nil { encoderWait += ProcessInfo.processInfo.systemUptime - waiting }
                continue
            }
            while pending.count < depth && i + pending.count < frames && !cancelled && !Task.isCancelled {
                let frameNumber = i + pending.count
                let started = measurement == nil ? 0 : ProcessInfo.processInfo.systemUptime
                let submitted: PendingFrame = try autoreleasepool {
                    guard let pool = adaptor.pixelBufferPool else { throw ExportError.writer("no pixel buffer pool") }
                    var pbOut: CVPixelBuffer?
                    CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pbOut)
                    guard let pb = pbOut else { throw ExportError.writer("pixel buffer") }
                    if alpha {
                        CVBufferSetAttachment(pb, kCVImageBufferAlphaChannelModeKey, kCVImageBufferAlphaChannelMode_StraightAlpha, .shouldPropagate)
                    }
                    var cvTex: CVMetalTexture?
                    CVMetalTextureCacheCreateTextureFromImage(nil, cache, pb, nil, .bgra8Unorm, w, h, 0, &cvTex)
                    guard let cvTex, let outTex = CVMetalTextureGetTexture(cvTex), let cb = r.queue.makeCommandBuffer() else {
                        throw ExportError.writer("metal texture")
                    }
                    let t = start + Double(frameNumber) / fps
                    texPool.recycle()
                    r.encode(project: project, time: t, renderScale: renderScale, into: comp, commandBuffer: cb, pool: texPool, mediaURL: mediaURL)
                    r.encodeToBGRA(comp: comp, out: outTex, commandBuffer: cb, dither: true, preserveAlpha: alpha)
                    if texPool.allocationFailed {
                        throw ExportError.writer("Insufficient GPU memory for this frame. Lower the output resolution.")
                    }
                    if let problem = r.fx.failure(for: cb) {
                        throw ExportError.writer("Effect unavailable on frame \(frameNumber) · \(problem)")
                    }
                    let gpuDone = DispatchSemaphore(value: 0)
                    cb.addCompletedHandler { [cvTex, pb] _ in
                        withExtendedLifetime((cvTex, pb)) { _ = gpuDone.signal() }
                    }
                    cb.commit()
                    return (pb, cb, gpuDone, measurement == nil ? 0 : ProcessInfo.processInfo.systemUptime - started)
                }
                pending.append(submitted)
            }
            if cancelled || Task.isCancelled { break }
            try autoreleasepool {
                let (pb, cb, gpuDone, cpu) = pending.removeFirst()
                if gpuDone.wait(timeout: .now() + 20) == .timedOut {
                    writer.cancelWriting()
                    throw ExportError.writer("frame \(i) took too long to render (try a lower resolution)")
                }
                if let e = cb.error { throw ExportError.writer("GPU frame \(i): \(e.localizedDescription)") }
                if cancelled || Task.isCancelled { return }
                let pts = CMTime(value: CMTimeValue((Double(i) / fps * Double(timescale)).rounded()), timescale: timescale)
                if !adaptor.append(pb, withPresentationTime: pts) {
                    throw ExportError.writer(writer.error?.localizedDescription ?? "append failed")
                }
                if let measurement {
                    MovieMeasurement.shared.record(measurement, frame: i, preparation: cpu,
                        gpuTime: cb.gpuEndTime - cb.gpuStartTime, waiting: encoderWait)
                    encoderWait = 0
                }
            }
            if cancelled || Task.isCancelled { break }
            if i % 16 == 15 {
                CVMetalTextureCacheFlush(cache, 0)
                await Task.yield()
            }
            i += 1
            if i == frames { input.markAsFinished() }
            stalledSince = CFAbsoluteTimeGetCurrent()
            progress(0.96 * Double(i) / Double(frames))
        }
        if cancelled || Task.isCancelled {
            // Stop producing samples, then drain only work already handed to the
            // encoder. Synchronous cancelWriting can block this render worker
            // while the interleaver is waiting for the other track. Finish closes
            // all remaining inputs. The unpublished file is removed by defer.
            music?.close()
            if writer.status == .writing { await writer.finishWriting() }
            throw ExportError.cancelled
        }
        writer.endSession(atSourceTime: CMTime(seconds: length, preferredTimescale: timescale))
        await writer.finishWriting()
        if cancelled || Task.isCancelled { throw ExportError.cancelled }
        guard writer.status == .completed else { throw ExportError.writer(writer.error?.localizedDescription ?? "finish") }
        guard (try movie.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0) > 0 else {
            throw ExportError.writer("The encoder finished without producing a movie.")
        }
        do { try files.moveItem(at: movie, to: url) }
        catch { throw ExportError.writer("Could not publish the movie. \(error.localizedDescription)") }
        if cancelled || Task.isCancelled {
            try? files.removeItem(at: url)
            throw ExportError.cancelled
        }
        progress(1)
        return url
    }

    private final class AudioFeed {
        let timeline: AudioTimeline
        let reader: AVAssetReader
        let output: AVAssetReaderAudioMixOutput
        let input: AVAssetWriterInput
        private(set) var nextTime = 0.0
        private(set) var finished = false

        init(_ timeline: AudioTimeline, _ reader: AVAssetReader, _ output: AVAssetReaderAudioMixOutput,
             _ input: AVAssetWriterInput) {
            self.timeline = timeline
            self.reader = reader
            self.output = output
            self.input = input
        }

        func attach(to writer: AVAssetWriter) throws {
            guard writer.canAdd(input) else { throw ExportError.writer("Cannot encode the audio mix.") }
            writer.add(input)
            guard reader.startReading() else { throw ExportError.writer(reader.error?.localizedDescription ?? "Cannot start audio reading.") }
        }

        func appendNext(to writer: AVAssetWriter) throws {
            guard let sample = output.copyNextSampleBuffer() else {
                guard reader.status == .completed else {
                    throw ExportError.writer(reader.error?.localizedDescription ?? "Audio decoding did not finish.")
                }
                input.markAsFinished()
                finished = true
                return
            }
            // The reader uses project time. Map the PCM samples to the movie's
            // zero origin, retaining intentional silence before the first cue.
            var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 48000),
                presentationTimeStamp: CMTimeSubtract(CMSampleBufferGetPresentationTimeStamp(sample), reader.timeRange.start),
                decodeTimeStamp: .invalid)
            var relative: CMSampleBuffer?
            let status = CMSampleBufferCreateCopyWithNewTiming(allocator: kCFAllocatorDefault,
                sampleBuffer: sample, sampleTimingEntryCount: 1, sampleTimingArray: &timing,
                sampleBufferOut: &relative)
            guard status == noErr, let relative, input.append(relative) else {
                throw ExportError.writer(writer.error?.localizedDescription ?? "Cannot write the mixed audio block.")
            }
            nextTime = timing.presentationTimeStamp.seconds + Double(CMSampleBufferGetNumSamples(sample)) / 48000
        }

        func close() {
            if reader.status == .reading { reader.cancelReading() }
            withExtendedLifetime(timeline) {}
        }
    }

    private static func audioFeed(project: Project, start: Double, end: Double, mediaURL: @escaping (String) -> URL,
                                  isCancelled: () -> Bool, wav: Bool = false) throws -> AudioFeed? {
        guard let timeline = try AudioPreview.buildComposition(project, mediaURL: mediaURL, isCancelled: isCancelled) else { return nil }
        let comp = timeline.composition, mix = timeline.mix
        let tracks = comp.tracks(withMediaType: .audio)
        guard !tracks.isEmpty else { return nil }
        let range = CMTimeRange(start: CMTime(seconds: start, preferredTimescale: 48000),
                                end: CMTime(seconds: min(end, comp.duration.seconds), preferredTimescale: 48000))
        // Selecting a silent part of a project is valid, and differs from failing to decode a source.
        guard range.duration.seconds > 0, tracks.contains(where: { track in
            track.segments.contains { !$0.isEmpty && CMTimeRangeGetIntersection($0.timeMapping.target, otherRange: range).duration.seconds > 0 }
        }) else { return nil }
        let reader = try AVAssetReader(asset: comp)
        reader.timeRange = range
        let out = AVAssetReaderAudioMixOutput(audioTracks: tracks, audioSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsNonInterleaved: false, AVLinearPCMIsBigEndianKey: false, AVSampleRateKey: 48000, AVNumberOfChannelsKey: 2,
        ])
        out.audioMix = mix
        guard reader.canAdd(out) else { throw ExportError.writer("Cannot read the audio mix.") }
        reader.add(out)
        let ain = AVAssetWriterInput(mediaType: .audio, outputSettings: wav ? [
            AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsNonInterleaved: false, AVLinearPCMIsBigEndianKey: false, AVSampleRateKey: 48000, AVNumberOfChannelsKey: 2,
        ] : [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48000, AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: Self.audioBitrate,
        ])
        ain.expectsMediaDataInRealTime = false
        return AudioFeed(timeline, reader, out, ain)
    }

    /// Sound only uses the same clipped mix and timestamps as a movie.
    static func renderAudio(project: Project, start: Double, end: Double, mediaURL: @escaping (String) -> URL,
                            isCancelled: () -> Bool = { false }, wav: Bool = false) async throws -> URL? {
        guard let feed = try audioFeed(project: project, start: start, end: end, mediaURL: mediaURL,
                                       isCancelled: isCancelled, wav: wav) else { return nil }
        defer { feed.close() }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString)-audio.\(wav ? "wav" : "m4a")")
        var completed = false
        defer { if !completed { try? FileManager.default.removeItem(at: url) } }
        let writer = try AVAssetWriter(outputURL: url, fileType: wav ? .wav : .m4a)
        defer {
            if writer.status == .writing { writer.cancelWriting() }
        }
        try feed.attach(to: writer)
        guard writer.startWriting() else { throw ExportError.writer(writer.error?.localizedDescription ?? "Cannot start audio encoding.") }
        writer.startSession(atSourceTime: .zero)
        var lastProgress = CFAbsoluteTimeGetCurrent()
        while !feed.finished {
            if isCancelled() || Task.isCancelled {
                feed.close()
                if writer.status == .writing { await writer.finishWriting() }
                throw ExportError.cancelled
            }
            guard writer.status == .writing else { throw ExportError.writer(writer.error?.localizedDescription ?? "Audio encoder stopped.") }
            if feed.input.isReadyForMoreMediaData {
                try autoreleasepool { try feed.appendNext(to: writer) }
                lastProgress = CFAbsoluteTimeGetCurrent()
            } else {
                if CFAbsoluteTimeGetCurrent() - lastProgress > 30 { throw ExportError.writer("Audio encoder stopped responding.") }
                try? await Task.sleep(nanoseconds: 2_000_000)
            }
        }
        writer.endSession(atSourceTime: feed.reader.timeRange.duration)
        await writer.finishWriting()
        guard writer.status == .completed else { throw ExportError.writer(writer.error?.localizedDescription ?? "Audio encoding did not finish.") }
        if isCancelled() || Task.isCancelled { throw ExportError.cancelled }
        completed = true
        return url
    }

    /// Sound only (M4A or WAV) for the chosen range.
    private func exportAudioOnly(project: Project, settings: ExportSettings, mediaURL: @escaping (String) -> URL,
                                 progress: @escaping (Double) -> Void) async throws -> URL {
        let start = max(0, settings.start), end = min(project.duration, settings.end ?? project.duration)
        progress(0.05)
        guard let mixed = try await Self.renderAudio(project: project, start: start, end: end, mediaURL: mediaURL,
                                                     isCancelled: { self.cancelled }, wav: settings.format == .audioWAV) else {
            throw ExportError.writer("There is no sound in the chosen range.")
        }
        defer { if FileManager.default.fileExists(atPath: mixed.path) { try? FileManager.default.removeItem(at: mixed) } }
        if cancelled { throw ExportError.cancelled }
        let url = Self.resultURL(project.name, extension: settings.format.fileExtension)
        try FileManager.default.moveItem(at: mixed, to: url)
        progress(1)
        return url
    }

    /// Numbered PNG frames (with alpha) streamed into one ZIP, ready for Files or a desktop editor.
    private func exportSequence(project: Project, settings: ExportSettings, mediaURL: @escaping (String) -> URL,
                                progress: @escaping (Double) -> Void) async throws -> URL {
        guard let r = Renderer.shared else { throw ExportError.noRenderer }
        var project = project
        project.background.a = 0
        let fps = settings.fps ?? project.fps
        let start = max(0, settings.start)
        let frames = settings.frameCount(duration: project.duration, fps: fps)
        guard frames <= Int(UInt16.max) else { throw ZipArchive.Failure.tooLarge }
        let base = Self.fileStem(project.name)
        let url = Self.resultURL(base + "-PNG", extension: "zip")
        let zip = try ZipArchive.Writer(url: url)
        var finished = false
        defer { if !finished { try? FileManager.default.removeItem(at: url) } }
        guard Self.stillSize(project, scale: settings.scale) != nil else { throw ExportError.writer(Self.stillSizeError) }
        let digits = max(4, String(frames).count)
        for i in 0..<frames {
            if cancelled { throw ExportError.cancelled }
            let png: Data? = autoreleasepool {
                r.renderImage(project: project, time: start + Double(i) / fps, renderScale: settings.scale, mediaURL: mediaURL)?.pngData()
            }
            guard let png else { throw ExportError.writer("frame \(i)") }
            let number = String(repeating: "0", count: max(0, digits - String(i).count)) + String(i)
            try zip.add("\(base)_\(number).png", data: png)
            progress(0.98 * Double(i + 1) / Double(frames))
            await Task.yield()
        }
        if cancelled { throw ExportError.cancelled }
        try zip.finish()
        if cancelled { throw ExportError.cancelled }
        finished = true
        progress(1)
        return url
    }

    /// One still frame of the root comp: PNG with transparency, or opaque PNG / JPG on the project background.
    static func renderFrame(project: Project, time: Double, scale: Double, format: FrameFormat, crop: FrameCrop = .original, alignment: Double = 0.5, mediaURL: @escaping (String) -> URL) throws -> URL {
        guard let r = Renderer.shared else { throw ExportError.noRenderer }
        var p = project
        p.background.a = format == .pngAlpha ? 0 : 1
        guard stillSize(p, scale: scale) != nil else { throw ExportError.writer(stillSizeError) }
        guard let frame = r.renderInspectorImage(project: p, time: time, renderScale: scale, mediaURL: mediaURL) else {
            throw ExportError.writer("Couldn't render the frame.")
        }
        let img: UIImage
        if crop == .original { img = frame }
        else {
            guard let source = frame.cgImage, let cropped = source.cropping(to:
                crop.rect(width: source.width, height: source.height, alignment: alignment)) else {
                throw ExportError.writer("Couldn't crop the frame.")
            }
            img = UIImage(cgImage: cropped)
        }
        let data: Data?
        switch format {
        case .pngAlpha, .png: data = img.pngData()
        case .jpg: data = img.jpegData(compressionQuality: 0.95)
        }
        guard let data else { throw ExportError.writer("Couldn't encode the frame.") }
        let url = Self.resultURL(p.name, extension: format == .jpg ? "jpg" : "png")
        try data.write(to: url, options: .atomic)
        return url
    }

    /// Animated GIF (looping), capped at 480 px and 25 fps so files stay shareable.
    private func exportGIF(project: Project, settings: ExportSettings, mediaURL: @escaping (String) -> URL,
                           progress: @escaping (Double) -> Void) async throws -> URL {
        guard let r = Renderer.shared else { throw ExportError.noRenderer }
        let fps = min(Self.gifMaxFPS, settings.fps ?? project.fps)
        let start = max(0, settings.start)
        let frames = settings.frameCount(duration: project.duration, fps: fps)
        let url = Self.resultURL(project.name, extension: "gif")
        var finished = false
        defer { if !finished { try? FileManager.default.removeItem(at: url) } }
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.gif.identifier as CFString, frames, nil) else {
            throw ExportError.writer("gif")
        }
        CGImageDestinationSetProperties(dest, [kCGImagePropertyGIFDictionary as String: [kCGImagePropertyGIFLoopCount as String: 0]] as CFDictionary)
        let maxDim = min(Self.gifMaxDimension, Double(max(project.width, project.height)) * settings.scale)
        let props = [kCGImagePropertyGIFDictionary as String: [kCGImagePropertyGIFDelayTime as String: 1 / fps]] as CFDictionary
        for i in 0..<frames {
            if cancelled { throw ExportError.cancelled }
            try autoreleasepool {
                guard let img = r.renderImage(project: project, time: start + Double(i) / fps, maxDimension: maxDim, mediaURL: mediaURL)?.cgImage else {
                    throw ExportError.writer("frame \(i)")
                }
                CGImageDestinationAddImage(dest, img, props)
            }
            progress(0.9 * Double(i + 1) / Double(frames))
            await Task.yield()
        }
        if cancelled { throw ExportError.cancelled }
        guard CGImageDestinationFinalize(dest) else { throw ExportError.writer("gif finalize") }
        if cancelled { throw ExportError.cancelled }
        finished = true
        progress(1)
        return url
    }
}

final class RenderStackExecutor: TaskExecutor, @unchecked Sendable {
    // The thread retains only its queue so the executor can shut it down on release.
    private final class WorkQueue: @unchecked Sendable {
        private let ready = NSCondition()
        private var pending: [() -> Void] = []
        private var closed = false

        func submit(_ work: @escaping () -> Void) {
            ready.lock()
            pending.append(work)
            ready.signal()
            ready.unlock()
        }

        func next() -> (() -> Void)? {
            ready.lock()
            defer { ready.unlock() }
            while pending.isEmpty && !closed { ready.wait() }
            return pending.isEmpty ? nil : pending.removeFirst()
        }

        func close() {
            ready.lock()
            closed = true
            ready.signal()
            ready.unlock()
        }
    }

    private let work = WorkQueue()

    init(name: String) {
        let thread = Thread { [work] in
            while let job = work.next() {
                autoreleasepool { job() }
            }
        }
        thread.name = name
        thread.qualityOfService = .userInitiated
        thread.stackSize = 8 * 1024 * 1024
        thread.start()
    }

    deinit { work.close() }

    func submit(_ operation: @escaping () -> Void) {
        work.submit(operation)
    }

    func run(_ operation: @escaping () -> Void) {
        let done = DispatchSemaphore(value: 0)
        work.submit {
            operation()
            done.signal()
        }
        done.wait()
    }

    func enqueue(_ job: consuming ExecutorJob) {
        let pending = UnownedJob(job)
        let executor = asUnownedTaskExecutor()
        work.submit { [self] in
            withExtendedLifetime(self) { pending.runSynchronously(on: executor) }
        }
    }
}
