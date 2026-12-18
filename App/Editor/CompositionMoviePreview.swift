import AVFoundation
import SwiftUI
import UIKit

/// A rendered work area with its mixed audio. Transport times in the editor
/// remain composition-relative while the movie starts at zero.
@MainActor
final class CompositionMoviePreview {
    private var url: URL?
    private var exporter: Exporter?
    private var work: Task<Void, Never>?
    private var generation = UUID()
    private var seeking = false
    private(set) var player: AVPlayer?

    deinit {
        exporter?.cancel()
        if let url { try? FileManager.default.removeItem(at: url) }
    }

    func pause() {
        generation = UUID()
        exporter?.cancel()
        exporter = nil
        player?.pause()
        player?.currentItem?.cancelPendingSeeks()
        seeking = false
    }

    func clear() {
        pause()
        player = nil
        if let url { try? FileManager.default.removeItem(at: url) }
        url = nil
    }

    func prepare(_ project: Project, area: Range<Int>, frame: Int, media: URL,
                 progress: @escaping (Double) -> Void, ready: @escaping () -> Void,
                 failed: @escaping (String) -> Void) {
        let offset = Double(frame - area.lowerBound) / project.fps
        let token = generation
        if player != nil {
            seek(offset, ready: ready, failed: { failed("Couldn’t seek the rendered preview.") })
            return
        }
        var settings = ExportSettings()
        settings.format = .mp4
        settings.codec = .hevc
        settings.start = Double(area.lowerBound) / project.fps
        settings.end = Double(area.upperBound) / project.fps
        let builder = Exporter()
        exporter = builder
        let previous = work
        work = Task { [weak self] in
            await previous?.value
            guard self?.generation == token else { return }
            do {
                let file = try await builder.export(project: project, settings: settings,
                    mediaURL: { media.appendingPathComponent($0) }) { [weak self] fraction in
                        Task { @MainActor in
                            guard self?.generation == token, self?.exporter === builder else { return }
                            progress(fraction)
                        }
                    }
                guard let self, self.generation == token else {
                    try? FileManager.default.removeItem(at: file)
                    return
                }
                self.exporter = nil
                self.url = file
                self.player = AVPlayer(url: file)
                self.player?.actionAtItemEnd = .pause
                try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .default)
                self.seek(offset, ready: ready, failed: { failed("Couldn’t open the rendered preview.") })
            } catch {
                guard self?.generation == token else { return }
                self?.exporter = nil
                failed(error.localizedDescription)
            }
        }
    }

    private func seek(_ seconds: Double, ready: @escaping () -> Void, failed: @escaping () -> Void) {
        guard let player else { failed(); return }
        let token = generation
        seeking = true
        player.seek(to: CMTime(seconds: seconds, preferredTimescale: 60000),
                    toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] finished in
            Task { @MainActor in
                guard let self, self.generation == token else { return }
                self.seeking = false
                guard finished, player.currentItem?.status != .failed else {
                    self.clear()
                    failed()
                    return
                }
                player.play()
                ready()
            }
        }
    }

    func time(start: Double, end: Double) throws -> Double {
        guard let player, player.currentItem?.status != .failed else { throw RenderPreviewFailure.read }
        guard !seeking else { return start }
        let t = player.currentTime().seconds
        guard t.isFinite else { return start }
        if let duration = player.currentItem?.duration.seconds, duration.isFinite, duration > 0,
           t >= duration - 1.0 / 60000 { return end }
        return min(end, start + max(0, t))
    }

    func rewind(failed: @escaping () -> Void) {
        seek(0, ready: {}, failed: failed)
    }
}

struct CompositionMovieSurface: UIViewRepresentable {
    final class Surface: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }
        var playback: AVPlayerLayer { layer as! AVPlayerLayer }
    }
    let player: AVPlayer
    func makeUIView(context: Context) -> Surface {
        let view = Surface()
        view.playback.videoGravity = .resizeAspect
        view.playback.player = player
        return view
    }
    func updateUIView(_ view: Surface, context: Context) {
        if view.playback.player !== player { view.playback.player = player }
    }
}
