import Foundation
import AVFoundation
import VideoToolbox

/// Twixtor-style smooth slow motion: renders a clip once with in-between frames made by Apple's on-device
/// optical-flow frame interpolation (VideoToolbox, iOS 26), so a 4x slowed clip plays at full smoothness.
/// The result is a new video file; the layer switches to it at normal speed.
enum SlowMotion {
    enum Method: String {
        case optical = "Optical Flow", blend = "Blend", hold = "Hold"
    }

    enum Failure: LocalizedError {
        case unsupported, reader, writer(String), cancelled
        var errorDescription: String? {
            switch self {
            case .unsupported: return "Smooth Slow-Mo isn't available for this clip on this device."
            case .reader: return "Couldn't read the video."
            case .writer(let s): return "Couldn't write the slow-mo video: \(s)"
            case .cancelled: return "Cancelled."
            }
        }
    }

    // Small grid taken directly from decoded luma. Never materialize a second image.
    static func signature(_ pb: CVPixelBuffer) -> [Int] {
        let fmt = CVPixelBufferGetPixelFormatType(pb)
        let bgra = fmt == kCVPixelFormatType_32BGRA
        let ten = fmt == kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange || fmt == kCVPixelFormatType_420YpCbCr10BiPlanarFullRange
        guard bgra || ten || fmt == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange ||
                fmt == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange else { return [] }
        guard CVPixelBufferLockBaseAddress(pb, .readOnly) == kCVReturnSuccess else { return [] }
        defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
        guard let base = bgra ? CVPixelBufferGetBaseAddress(pb) : CVPixelBufferGetBaseAddressOfPlane(pb, 0) else { return [] }
        let stride = bgra ? CVPixelBufferGetBytesPerRow(pb) : CVPixelBufferGetBytesPerRowOfPlane(pb, 0)
        let width = CVPixelBufferGetWidth(pb), height = CVPixelBufferGetHeight(pb)
        var values: [Int] = []
        values.reserveCapacity(576)
        for j in 0..<18 {
            let row = base.advanced(by: stride * ((2 * j + 1) * height / 36)).assumingMemoryBound(to: UInt8.self)
            for i in 0..<32 {
                let x = (2 * i + 1) * width / 64
                if bgra {
                    let k = x * 4
                    let y = 54 * Int(row[k + 2]) + 183 * Int(row[k + 1]) + 19 * Int(row[k])
                    values.append(y >> 8)
                } else {
                    values.append(Int(row[ten ? x * 2 + 1 : x]))
                }
            }
        }
        return values
    }

    static func isCut(_ a: [Int], _ b: [Int], threshold: Double) -> Bool {
        guard !a.isEmpty, a.count == b.count else { return false }
        var delta = 0
        for i in a.indices { delta += abs(a[i] - b[i]) }
        return Double(delta) >= threshold * 255 * Double(a.count)
    }

    /// Detect repeated cels independently of scene cuts. Even one strong sample
    /// (a moving pupil, a particle or a subtitle) vetoes the near-still shortcut.
    static func isStill(_ a: [Int], _ b: [Int], tolerance: Double) -> Bool {
        guard tolerance.isFinite, tolerance > 0, !a.isEmpty, a.count == b.count else { return false }
        let limit = min(0.02, tolerance) * 255
        let peak = max(3, limit * 4)
        var total = 0
        for i in a.indices {
            let difference = abs(a[i] - b[i])
            guard Double(difference) <= peak else { return false }
            total += difference
        }
        return Double(total) <= limit * Double(a.count)
    }

    static func retimed(_ pts: CMTime, factor: Int) -> CMTime {
        CMTimeMultiply(pts, multiplier: Int32(factor))
    }

    /// Stretch the composition clock once. Only a new optical-flow movie changes
    /// the source clock, so existing per-frame edits need the inverse conversion.
    static func stretched(_ original: Layer, factor: Int, method: Method, bakedFile: String? = nil) -> Layer? {
        guard (2...8).contains(factor), !original.isLocked,
              case .video(_, let width, let height, let audio) = original.content else { return nil }
        let scale = Double(factor)
        var layer = original
        var visit = AnimationTraversal(operation: .scaleTime(original.inPoint, scale))
        layer.traverseAnimations(&visit)
        layer.outPoint = original.inPoint + (original.outPoint - original.inPoint) * scale
        if var markers = original.layerMarkers {
            for index in markers.indices { markers[index].time *= scale }
            layer.layerMarkers = markers
        }
        layer.audioFX?.fadeIn *= scale
        layer.audioFX?.fadeOut *= scale
        guard method == .optical else {
            layer.speed /= scale
            layer.usesFrameBlending = method == .blend
            return layer
        }
        guard let bakedFile, !bakedFile.isEmpty else { return nil }
        layer.content = .video(fileName: bakedFile, pixelWidth: width, pixelHeight: height, hasAudio: audio)
        layer.sourceStart *= scale
        if var remap = layer.timeRemap {
            remap.staticValue *= scale
            for index in remap.keyframes.indices { remap.keyframes[index].value *= scale }
            layer.timeRemap = remap
        }
        if var surface = layer.relight {
            for pass in RelightPass.allCases {
                guard var media = surface.maps[pass], media.isVideo else { continue }
                media.sourceTimeScale = (media.sourceTimeScale ?? 1) / scale
                surface.maps[pass] = media
            }
            layer.relight = surface
        }
        if var cutout = layer.cutout {
            if cutout.bakeRate != nil || cutout.bakeID != nil {
                cutout.bakeRate = (cutout.bakeRate ?? 30) / scale
            }
            var strokes = cutout.strokes
            for index in strokes.indices where strokes[index].time != nil {
                strokes[index].time? *= scale
                strokes[index].span *= scale
            }
            cutout.strokes = strokes
            layer.cutout = cutout
        }
        return layer
    }

    /// Renders `url` slowed down `factor` times (2, 4, 8). Returns the new file.
    static func render(url: URL, factor: Int, cutThreshold: Double? = 0.25, stillTolerance: Double = 0,
                       progress: @escaping (Double) -> Void) async throws -> URL {
        #if targetEnvironment(simulator)
        throw Failure.unsupported
        #else
        guard #available(iOS 26.0, *) else { throw Failure.unsupported }
        return try await Interpolator.render(url: url, factor: min(8, max(2, factor)), cutThreshold: cutThreshold,
                                             stillTolerance: stillTolerance, progress: progress)
        #endif
    }
}

#if !targetEnvironment(simulator)
@available(iOS 26.0, *)
private enum Interpolator {
    static func render(url: URL, factor: Int, cutThreshold: Double?, stillTolerance: Double,
                       progress: @escaping (Double) -> Void) async throws -> URL {
        try Task.checkCancellation()
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw SlowMotion.Failure.reader }
        let natural = try await track.load(.naturalSize)
        let transform = try await track.load(.preferredTransform)
        let total = try await asset.load(.duration)
        guard total.isNumeric, total > .zero else { throw SlowMotion.Failure.reader }
        let duration = total.seconds
        guard (1...16384).contains(natural.width), (1...16384).contains(natural.height) else {
            throw SlowMotion.Failure.unsupported
        }
        let w = Int(natural.width), h = Int(natural.height)

        guard VTFrameRateConversionConfiguration.isSupported,
              let config = VTFrameRateConversionConfiguration(frameWidth: w, frameHeight: h, usePrecomputedFlow: false,
                                                              qualityPrioritization: .quality, revision: .revision1)
        else { throw SlowMotion.Failure.unsupported }
        let processor = VTFrameProcessor()
        try processor.startSession(configuration: config)
        defer { processor.endSession() }

        // Read frames in the format the interpolator wants, so no conversion is needed.
        let reader = try AVAssetReader(asset: asset)
        var srcAttrs = (config.sourcePixelBufferAttributes as? [String: Any]) ?? [:]
        if srcAttrs[kCVPixelBufferPixelFormatTypeKey as String] == nil { srcAttrs[kCVPixelBufferPixelFormatTypeKey as String] = kCVPixelFormatType_32BGRA }
        let out = AVAssetReaderTrackOutput(track: track, outputSettings: srcAttrs)
        out.alwaysCopiesSampleData = false
        guard reader.canAdd(out) else { throw SlowMotion.Failure.reader }
        reader.add(out)
        guard reader.startReading() else { throw SlowMotion.Failure.reader }
        defer { if reader.status == .reading { reader.cancelReading() } }

        var pool: CVPixelBufferPool?
        CVPixelBufferPoolCreate(nil, nil, config.destinationPixelBufferAttributes as CFDictionary, &pool)
        guard let pool else { throw SlowMotion.Failure.writer("buffer pool") }

        let dest = FileManager.default.temporaryDirectory.appendingPathComponent("slowmo-\(factor)x-\(UUID().uuidString).mov")
        let writer = try AVAssetWriter(outputURL: dest, fileType: .mov)
        var delivered = false
        defer {
            if writer.status == .writing { writer.cancelWriting() }
            if !delivered { try? FileManager.default.removeItem(at: dest) }
        }
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.hevc, AVVideoWidthKey: w, AVVideoHeightKey: h,
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: max(8_000_000, w * h * 12)],
        ])
        input.transform = transform
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: nil)
        guard writer.canAdd(input) else { throw SlowMotion.Failure.writer("input") }
        writer.add(input)
        guard writer.startWriting() else { throw SlowMotion.Failure.writer(writer.error?.localizedDescription ?? "start") }
        writer.startSession(atSourceTime: .zero)

        func append(_ pb: CVPixelBuffer, at time: CMTime) async throws {
            try Task.checkCancellation()
            let deadline = ProcessInfo.processInfo.systemUptime + 20
            while !input.isReadyForMoreMediaData {
                guard writer.status == .writing, ProcessInfo.processInfo.systemUptime < deadline else {
                    throw SlowMotion.Failure.writer(writer.error?.localizedDescription ?? "encoder stalled")
                }
                try await Task.sleep(nanoseconds: 2_000_000)
            }
            if !adaptor.append(pb, withPresentationTime: time) {
                throw SlowMotion.Failure.writer(writer.error?.localizedDescription ?? "append")
            }
        }

        var lastSignature: [Int] = []
        var discontinuity = true
        let phases = (1..<factor).map { Float($0) / Float(factor) }
        var previous: (pb: CVPixelBuffer, pts: CMTime)?
        while let sample = out.copyNextSampleBuffer() {
            if Task.isCancelled { writer.cancelWriting(); throw SlowMotion.Failure.cancelled }
            guard let pb = CMSampleBufferGetImageBuffer(sample) else { throw SlowMotion.Failure.reader }
            let pts = CMSampleBufferGetPresentationTimeStamp(sample)
            guard pts.isNumeric, pts >= .zero, previous.map({ $0.pts < pts }) ?? true else { throw SlowMotion.Failure.reader }
            let signature = cutThreshold == nil && stillTolerance <= 0 ? [] : SlowMotion.signature(pb)
            if let prev = previous {
                let cut = cutThreshold.map { SlowMotion.isCut(lastSignature, signature, threshold: $0) } ?? false
                let hold = cut || SlowMotion.isStill(lastSignature, signature, tolerance: stillTolerance)
                var dests: [VTFrameProcessorFrame] = []
                let span = CMTimeSubtract(pts, prev.pts)
                let start = SlowMotion.retimed(prev.pts, factor: factor)
                for ph in phases where !hold {
                    try Task.checkCancellation()
                    var b: CVPixelBuffer?
                    CVPixelBufferPoolCreatePixelBuffer(nil, pool, &b)
                    let t = CMTimeAdd(prev.pts, CMTimeMultiplyByFloat64(CMTimeConvertScale(span, timescale: 90_000, method: .roundHalfAwayFromZero), multiplier: Float64(ph)))
                    guard let b, let f = VTFrameProcessorFrame(buffer: b, presentationTimeStamp: t) else {
                        throw SlowMotion.Failure.writer("Cannot allocate an intermediate frame. Try a smaller factor.")
                    }
                    dests.append(f)
                }
                if !hold {
                    guard let a = VTFrameProcessorFrame(buffer: prev.pb, presentationTimeStamp: prev.pts),
                          let n = VTFrameProcessorFrame(buffer: pb, presentationTimeStamp: pts),
                          let params = VTFrameRateConversionParameters(sourceFrame: a, nextFrame: n, opticalFlow: nil, interpolationPhase: phases,
                                                                       submissionMode: discontinuity ? .random : .sequential, destinationFrames: dests)
                    else { throw SlowMotion.Failure.unsupported }
                    try await processor.process(parameters: params)
                    discontinuity = false
                } else {
                    discontinuity = true
                }
                for i in phases.indices {
                    let time = CMTimeAdd(start, CMTimeMultiply(span, multiplier: Int32(i + 1)))
                    try await append(hold ? prev.pb : dests[i].buffer, at: time)
                }
            }
            lastSignature = signature
            try await append(pb, at: SlowMotion.retimed(pts, factor: factor))
            previous = (pb, pts)
            if duration > 0 { progress(min(0.93, 0.93 * pts.seconds / duration)) }
        }
        guard reader.status == .completed, let last = previous, last.pts < total else { throw SlowMotion.Failure.reader }
        let end = SlowMotion.retimed(total, factor: factor)
        input.markAsFinished()
        writer.endSession(atSourceTime: end)
        await writer.finishWriting()
        guard writer.status == .completed else { throw SlowMotion.Failure.writer(writer.error?.localizedDescription ?? "finish") }
        try Task.checkCancellation()
        let sounds = try await asset.loadTracks(withMediaType: .audio)
        if sounds.isEmpty {
            delivered = true
            progress(1)
            return dest
        }
        let mix = AVMutableComposition()
        for sound in sounds {
            let range = CMTimeRangeGetIntersection(try await sound.load(.timeRange), otherRange: CMTimeRange(start: .zero, duration: total))
            guard !range.isEmpty else { continue }
            guard let channel = mix.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
            else { throw SlowMotion.Failure.writer("audio track") }
            try channel.insertTimeRange(range, of: sound, at: range.start)
            channel.scaleTimeRange(CMTimeRange(start: .zero, duration: range.end), toDuration: SlowMotion.retimed(range.end, factor: factor))
        }
        let audioURL = dest.deletingPathExtension().appendingPathExtension("m4a")
        defer { try? FileManager.default.removeItem(at: audioURL) }
        guard let encode = AVAssetExportSession(asset: mix, presetName: AVAssetExportPresetAppleM4A)
        else { throw SlowMotion.Failure.writer("audio encoder") }
        encode.audioTimePitchAlgorithm = .spectral
        try await encode.export(to: audioURL, as: .m4a)
        try Task.checkCancellation()
        progress(0.97)
        let movie = AVURLAsset(url: dest), sound = AVURLAsset(url: audioURL)
        let final = AVMutableComposition()
        guard let v = try await movie.loadTracks(withMediaType: .video).first,
              let a = try await sound.loadTracks(withMediaType: .audio).first,
              let picture = final.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid),
              let soundtrack = final.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
        else { throw SlowMotion.Failure.writer("missing rendered track") }
        try picture.insertTimeRange(try await v.load(.timeRange), of: v, at: .zero)
        picture.preferredTransform = transform
        let audioRange = CMTimeRangeGetIntersection(try await a.load(.timeRange), otherRange: CMTimeRange(start: .zero, duration: end))
        try soundtrack.insertTimeRange(audioRange, of: a, at: audioRange.start)
        let result = dest.deletingPathExtension().appendingPathExtension("mix.mov")
        guard let mux = AVAssetExportSession(asset: final, presetName: AVAssetExportPresetPassthrough)
        else { throw SlowMotion.Failure.writer("audio mixer") }
        do {
            try await mux.export(to: result, as: .mov)
            try Task.checkCancellation()
        } catch {
            try? FileManager.default.removeItem(at: result)
            throw error
        }
        progress(1)
        return result
    }
}
#endif

extension EditorState {
    /// Replaces the selected video layer's clip with a smooth slow-motion render (same in point, `factor` x longer).
    func applySmoothSlowMo(factor: Int, method: SlowMotion.Method = .optical, cutThreshold: Double? = 0.25,
                           stillTolerance: Double = 0, progress: @escaping (Double) -> Void) async throws {
        try Task.checkCancellation()
        guard let l = selectedLayer, !l.isLocked, case .video(let file, _, _, _) = l.content,
              (2...8).contains(factor) else { throw SlowMotion.Failure.cancelled }
        if method != .optical {
            guard let i = selectedIndex, let updated = SlowMotion.stretched(l, factor: factor, method: method) else {
                throw SlowMotion.Failure.cancelled
            }
            mutate("Slow Motion \(factor)× · \(method.rawValue)") { $0.layers[i] = updated }
            progress(1)
            return
        }
        let rootID = rootProject.id, scopeID = project.id
        let src = mediaURL(file)
        let out = try await SlowMotion.render(url: src, factor: factor, cutThreshold: cutThreshold,
                                              stillTolerance: stillTolerance, progress: progress)
        defer { try? FileManager.default.removeItem(at: out) }
        guard rootProject.id == rootID, project.id == scopeID, selectedLayerID == l.id,
              project.layers.first(where: { $0.id == l.id }) == l else { throw SlowMotion.Failure.cancelled }
        try Task.checkCancellation()
        let destination = store.mediaFolder(for: rootID)
        let name = UUID().uuidString + ".mov"
        let fileURL = destination.appendingPathComponent(name)
        try await Task.detached(priority: .utility) {
            try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
            try FileManager.default.moveItem(at: out, to: fileURL)
        }.value
        guard !Task.isCancelled, rootProject.id == rootID, project.id == scopeID, selectedLayerID == l.id,
              let i = project.layers.firstIndex(where: { $0.id == l.id }), project.layers[i] == l,
              let updated = SlowMotion.stretched(l, factor: factor, method: .optical, bakedFile: name) else {
            try? FileManager.default.removeItem(at: fileURL)
            throw SlowMotion.Failure.cancelled
        }
        mutate("Smooth Slow-Mo \(factor)x") { $0.layers[i] = updated }
    }
}
