import AVFoundation

enum ReferenceScan {
    enum Failure: LocalizedError {
        case invalidRange, noFrames
        var errorDescription: String? {
            switch self {
            case .invalidRange: return "The selected range has no playable video."
            case .noFrames: return "No frames could be decoded for this range."
            }
        }
    }

    static func analyze(_ url: URL, window: ClosedRange<Double>?) async throws -> ShotEvidence {
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw Failure.noFrames }
        let range = try await track.load(.timeRange)
        let start = max(range.start.seconds, window?.lowerBound ?? 0)
        let end = min(range.end.seconds, window?.upperBound ?? range.end.seconds)
        guard start.isFinite, end.isFinite, end > start else { throw Failure.invalidRange }
        return try decode(asset, track, start: start, end: end)
    }

    // Called from the nonisolated async worker. No copies of the full-size source survive this loop.
    private static func decode(_ asset: AVAsset, _ track: AVAssetTrack, start: Double, end: Double) throws -> ShotEvidence {
        let reader = try AVAssetReader(asset: asset)
        reader.timeRange = CMTimeRange(start: CMTime(seconds: start, preferredTimescale: 60000),
                                       end: CMTime(seconds: end, preferredTimescale: 60000))
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        ])
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { throw Failure.noFrames }
        reader.add(output)
        guard reader.startReading() else { if let error = reader.error { throw error }; throw Failure.noFrames }
        defer { if reader.status == .reading { reader.cancelReading() } }
        var result = ShotEvidence()
        while reader.status == .reading {
            try Task.checkCancellation()
            let gotFrame: Bool = autoreleasepool {
                guard let sample = output.copyNextSampleBuffer() else { return false }
                let t = CMSampleBufferGetPresentationTimeStamp(sample).seconds
                if t >= start, t < end, let pb = CMSampleBufferGetImageBuffer(sample) {
                    result.append(SlowMotion.signature(pb), at: t)
                }
                return true
            }
            if !gotFrame { break }
        }
        if reader.status == .failed { if let error = reader.error { throw error }; throw Failure.noFrames }
        guard result.scanned > 0 else { throw Failure.noFrames }
        result.finish()
        return result
    }
}
