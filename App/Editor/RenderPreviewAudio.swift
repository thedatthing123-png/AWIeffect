import AVFoundation

/// Use the same mixed/retimed tracks as export. The video follows the actual
/// player clock (including startup stalls) and seeks on every work-area loop.
@MainActor
final class RenderPreviewAudio {
    private var building: Task<Void, Never>?
    private var timeline: AudioTimeline?
    private var player: AVPlayer?
    private var seeking = false
    private var start: CMTime = .zero
    private var end: CMTime = .zero
    private var generation = UUID()

    func prepare(_ project: Project, area: Range<Int>, media: URL, firstFrame: Int? = nil,
                 ready: @escaping @MainActor () -> Void, failed: @escaping @MainActor () -> Void) {
        // A replacement can be silent or begin beyond the end of the old mix.
        // Retire pending seeks and the old player before either early exit.
        stop()
        guard NestedAudio.hasAudio(project) else { ready(); return }
        start = CMTime(seconds: Double(area.lowerBound) / project.fps, preferredTimescale: 48000)
        end = CMTime(seconds: Double(area.upperBound) / project.fps, preferredTimescale: 48000)
        building = Task.detached(priority: .userInitiated) { [weak self] in
            do {
                let tracks = try AudioPreview.buildComposition(project, mediaURL: { media.appendingPathComponent($0) },
                                                               isCancelled: { Task.isCancelled })
                await MainActor.run { [weak self] in
                    guard let self, !Task.isCancelled else { return }
                    guard let tracks, tracks.composition.duration > self.start else { ready(); return }
                    // A sound shorter than the edit must not stop the video clock early.
                    let duration = tracks.composition.duration
                    if duration < self.end {
                        tracks.composition.insertEmptyTimeRange(CMTimeRange(start: duration, end: self.end))
                    }
                    self.timeline = tracks
                    let item = AVPlayerItem(asset: tracks.composition)
                    item.audioMix = tracks.mix
                    item.forwardPlaybackEndTime = self.end
                    self.player = AVPlayer(playerItem: item)
                    try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .default)
                    let entry = CMTime(seconds: Double(firstFrame ?? area.lowerBound) / project.fps, preferredTimescale: 48000)
                    self.restart(at: entry, ready: ready, failed: failed)
                }
            } catch {
                if !Task.isCancelled { await failed() }
            }
        }
    }

    func restart(at entry: CMTime? = nil, ready: @escaping @MainActor () -> Void, failed: @escaping @MainActor () -> Void) {
        guard let player else { ready(); return }
        seeking = true
        player.pause()
        let token = UUID()
        generation = token
        player.seek(to: entry ?? start, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] finished in
            DispatchQueue.main.async {
                guard let self, self.generation == token else { return }
                self.seeking = false
                guard finished, self.player?.status != .failed else { failed(); return }
                self.player?.play()
                ready()
            }
        }
    }

    /// No audio track means the ordinary display-link clock drives playback.
    func time() throws -> Double? {
        guard let player else { return nil }
        if player.status == .failed || player.currentItem?.status == .failed { throw RenderPreviewFailure.audio }
        if seeking { return start.seconds }
        let t = player.currentTime().seconds
        guard t.isFinite else { return start.seconds }
        if t >= end.seconds - 1.0 / 48000 { return end.seconds + 1.0 / 48000 }
        return max(start.seconds, t)
    }

    func stop() {
        generation = UUID()
        building?.cancel()
        building = nil
        player?.pause()
        player = nil
        timeline = nil
        seeking = false
    }
}
