import AVFoundation

/// Disk-backed PCM resampling for reverse and arbitrary source-time curves. Preview and export use
/// the same result. Only a few source pages are resident, even for long clips.
enum RetimedAudio {
    private static let lock = NSLock()
    final class Source {
        let asset: AVURLAsset
        init(url: URL) { asset = AVURLAsset(url: url) }
        deinit { try? FileManager.default.removeItem(at: asset.url) }
    }
    private static let cache: NSCache<NSData, Source> = {
        let cache = NSCache<NSData, Source>()
        cache.countLimit = 4
        cache.totalCostLimit = 256 * 1024 * 1024
        return cache
    }()
    private static let rate = 48_000.0

    /// Round shared endpoints once, including the root-time offset. Adjacent
    /// curved legs then cover disjoint sample ranges with no extra frame.
    struct Warp: Encodable {
        let clock: NestedAudio.Clock
        let first, end: Double

        init?(_ placement: NestedAudio.Placement) {
            clock = placement.clock
            first = (placement.range.lowerBound * RetimedAudio.rate).rounded()
            end = (placement.range.upperBound * RetimedAudio.rate).rounded()
            guard clock.curved, first.isFinite, end.isFinite, end > first else { return nil }
        }

        func local(_ sample: Int64, in layer: Layer) -> Double {
            let t = clock.local((first + Double(sample)) / RetimedAudio.rate, forPCM: true)
            // A decreasing leg can start exactly at the excluded out point.
            return max(layer.inPoint, min(layer.outPoint - 1 / RetimedAudio.rate, t))
        }
    }

    static func source(for layer: Layer, source: URL, backwards: Bool = false, warp: Warp? = nil,
                       isCancelled: () -> Bool = { false }) throws -> Source {
        lock.lock(); defer { lock.unlock() }
        if isCancelled() || Task.isCancelled { throw ExportError.cancelled }
        let attributes = try FileManager.default.attributesOfItem(atPath: source.path)
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        var key = try encoder.encode(layer)
        key.append(backwards ? UInt8(1) : UInt8(0))
        if let warp { key.append(try encoder.encode(warp)) }
        key.append(Data("\(source.path)|\(attributes[.size] ?? 0)|\(attributes[.modificationDate] ?? "")".utf8))
        if let source = cache.object(forKey: key as NSData), FileManager.default.fileExists(atPath: source.asset.url.path) { return source }
        let decoded = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".caf")
        defer { try? FileManager.default.removeItem(at: decoded) }
        let origin = try decode(source, layer: layer, warp: warp, to: decoded, isCancelled: isCancelled)
        let input = try AVAudioFile(forReading: decoded, commonFormat: .pcmFormatFloat32, interleaved: false)
        let format = input.processingFormat
        let outputURL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + "-retimed.caf")
        var success = false
        defer { if !success { try? FileManager.default.removeItem(at: outputURL) } }
        let frames = warp.map { $0.end - $0.first } ?? ((layer.outPoint - layer.inPoint) * rate).rounded()
        guard frames.isFinite, frames > 0, frames < Double(Int64.max) else {
            throw ExportError.writer("Invalid audio layer duration.")
        }
        do {
            let output = try AVAudioFile(forWriting: outputURL, settings: format.settings)
            let count = Int64(frames)
            let pageSize: Int64 = 4096
            var pages: [Int64: AVAudioPCMBuffer] = [:]
            func sample(_ frame: Int64, _ channel: Int) throws -> Float {
                guard frame >= 0, frame < input.length else { return 0 }
                let page = frame / pageSize
                if pages[page] == nil {
                    guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(pageSize)) else {
                        throw ExportError.writer("Cannot allocate audio samples.")
                    }
                    input.framePosition = page * pageSize
                    try input.read(into: buffer)
                    if pages.count >= 4 { pages.removeAll() }
                    pages[page] = buffer
                }
                guard let buffer = pages[page], let data = buffer.floatChannelData else { return 0 }
                let offset = Int(frame % pageSize)
                return offset < Int(buffer.frameLength) ? data[channel][offset] : 0
            }
            var offset: Int64 = 0
            while offset < count {
                if isCancelled() || Task.isCancelled { throw ExportError.cancelled }
                let n = AVAudioFrameCount(min(4096, count - offset))
                guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: n), let channels = buffer.floatChannelData else {
                    throw ExportError.writer("Cannot allocate retimed audio.")
                }
                buffer.frameLength = n
                for i in 0..<Int(n) {
                    let sampleIndex = offset + Int64(i)
                    // Reverse the same half-open sample interval as forward playback.
                    // Reading the out point itself would add one silent sample.
                    let t = warp?.local(sampleIndex, in: layer)
                        ?? (layer.inPoint + Double(backwards ? count - 1 - sampleIndex : sampleIndex) / rate)
                    let seconds = layer.sourceTime(at: t)
                    let next = layer.sourceTime(at: t + 1 / rate)
                    let position = (seconds - origin) * rate
                    // A frozen picture has no advancing audio; out-of-source ranges are silence.
                    let valid = layer.timeFX?.freezeAt == nil && position.isFinite && position >= 0 && position < Double(input.length) && abs(next - seconds) > 1e-12
                    for c in 0..<Int(format.channelCount) {
                        if valid {
                            let a = Int64(position.rounded(.down))
                            let fraction = Float(position - Double(a))
                            let first = try sample(a, c), second = try sample(a + 1, c)
                            channels[c][i] = first + (second - first) * fraction
                        } else { channels[c][i] = 0 }
                    }
                }
                try output.write(from: buffer)
                offset += Int64(n)
            }
        }
        if isCancelled() || Task.isCancelled { throw ExportError.cancelled }
        success = true
        let source = Source(url: outputURL)
        let bytes = (try FileManager.default.attributesOfItem(atPath: outputURL.path)[.size] as? NSNumber)?.intValue ?? 0
        cache.setObject(source, forKey: key as NSData, cost: bytes)
        return source
    }

    private static func decode(_ url: URL, layer: Layer, warp: Warp?, to output: URL, isCancelled: () -> Bool) throws -> Double {
        let asset = AVURLAsset(url: url)
        guard let track = asset.tracks(withMediaType: .audio).first else { throw ExportError.writer("Audio source has no sound track.") }
        let reader = try AVAssetReader(asset: asset)
        let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 2, interleaved: true)!
        let settings = format.settings
        let source = AVAssetReaderTrackOutput(track: track, outputSettings: settings)
        guard reader.canAdd(source) else { throw ExportError.writer("Cannot decode audio source.") }
        reader.add(source)
        let file = try AVAudioFile(forWriting: output, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: true)
        // A constant-speed trim/reverse only needs its source window, not a disk copy of a long original.
        // Arbitrary remaps retain the full source because easing may overshoot their keyed values.
        if layer.timeFX?.freezeAt != nil { return 0 }
        if layer.timeRemap == nil {
            let a = layer.sourceTime(at: warp?.local(0, in: layer) ?? layer.inPoint)
            let b, incoming: Double
            if let warp {
                guard let count = Int64(exactly: warp.end - warp.first), count > 0 else {
                    throw ExportError.writer("Invalid audio layer duration.")
                }
                // A reversed Repeat may start on the opposite side of the
                // reset. The remaining samples are monotonic. Include both
                // the first actual sample and the span from second to last.
                incoming = layer.sourceTime(at: warp.local(min(1, count - 1), in: layer))
                b = layer.sourceTime(at: warp.local(count - 1, in: layer))
            } else {
                incoming = a
                b = layer.sourceTime(at: layer.outPoint)
            }
            let start = max(0, min(a, b, incoming) - 2 / rate)
            let end = min(asset.duration.seconds, max(a, b, incoming) + 2 / rate)
            guard start.isFinite, end.isFinite, end > start else { return 0 }
            reader.timeRange = CMTimeRange(start: CMTime(seconds: start, preferredTimescale: 48000), duration: CMTime(seconds: end - start, preferredTimescale: 48000))
        }
        guard reader.startReading() else { throw ExportError.writer(reader.error?.localizedDescription ?? "Cannot read audio.") }
        defer { if reader.status == .reading { reader.cancelReading() } }
        var origin: Double?
        while let sample = source.copyNextSampleBuffer() {
            let timestamp = CMSampleBufferGetPresentationTimeStamp(sample).seconds
            if origin == nil { origin = timestamp.isFinite ? timestamp : 0 }
            if isCancelled() || Task.isCancelled { throw ExportError.cancelled }
            let frames = CMSampleBufferGetNumSamples(sample)
            guard frames > 0, let block = CMSampleBufferGetDataBuffer(sample),
                  let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)),
                  let bytes = buffer.mutableAudioBufferList.pointee.mBuffers.mData else {
                throw ExportError.writer("Invalid decoded audio samples.")
            }
            buffer.frameLength = AVAudioFrameCount(frames)
            let size = frames * Int(format.streamDescription.pointee.mBytesPerFrame)
            guard CMBlockBufferGetDataLength(block) >= size,
                  CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: size, destination: bytes) == kCMBlockBufferNoErr else {
                throw ExportError.writer("Cannot copy decoded audio samples.")
            }
            try file.write(from: buffer)
        }
        guard reader.status == .completed else { throw ExportError.writer(reader.error?.localizedDescription ?? "Audio source decoding failed.") }
        return origin ?? 0
    }
}
