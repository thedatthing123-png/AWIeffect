import AVFoundation
import SwiftUI

/// A cue never references a library URL once it has been placed in a project.
enum SoundCue {
    enum Failure: LocalizedError {
        case unreadable, stale
        var errorDescription: String? {
            switch self {
            case .unreadable: return "Couldn’t read this sound. Try a playable WAV, MP3 or M4A file."
            case .stale: return "The project or target layer changed. Choose the cue again."
            }
        }
    }

    static func duration(_ url: URL) async throws -> Double {
        let asset = AVURLAsset(url: url)
        let (duration, playable) = try await asset.load(.duration, .isPlayable)
        let tracks = try await asset.loadTracks(withMediaType: .audio)
        guard playable, duration.seconds.isFinite, duration.seconds > 0, !tracks.isEmpty else { throw Failure.unreadable }
        return duration.seconds
    }

    @discardableResult
    static func append(to p: inout Project, name: String, file: String, duration: Double, at time: Double) -> UUID {
        var layer = p.makeLayer(name: name, content: .audio(fileName: file, duration: duration), size: Vec2(1, 1))
        layer.inPoint = time
        layer.outPoint = time + duration
        layer.tag = .green
        p.layers.append(layer)
        p.duration = max(p.duration, layer.outPoint)
        p.preRenderProxy = nil
        return layer.id
    }

    /// Build the project mix against a temporary layer without creating media
    /// files, changing the selected layer, moving the playhead or pushing undo.
    static func mix(_ item: UserLibrary.Item, duration: Double, project: Project, at time: Double,
                    folder: URL) throws -> AudioTimeline {
        var draft = project
        let alias = UUID().uuidString + "." + item.url.pathExtension
        append(to: &draft, name: item.name, file: alias, duration: duration, at: time)
        guard let timeline = try AudioPreview.buildComposition(draft, mediaURL: {
            $0 == alias ? item.url : folder.appendingPathComponent($0)
        }, isCancelled: { Task.isCancelled }) else { throw Failure.unreadable }
        return timeline
    }
}

extension EditorState {
    func placeSound(_ item: UserLibrary.Item, replacing: MediaReplacement? = nil) async throws {
        guard item.sound else { throw SoundCue.Failure.unreadable }
        guard !liveGesture, !editGroupOpen else { throw SoundCue.Failure.stale }
        if let replacing {
            guard replacing.audioOnly, MediaReplacement(self, layerID: replacing.layerID) == replacing else {
                throw SoundCue.Failure.stale
            }
        }
        if isPlaying || preparingPreview { pause() }
        let root = rootProject.id, comp = project.id, store = store
        let time = max(0, project.snapToFrame(currentTime))
        let worker = Task.detached(priority: .userInitiated) { () -> RelinkCopy in
            let seconds = try await SoundCue.duration(item.url)
            try Task.checkCancellation()
            let file = try store.importMedia(fileAt: item.url, ext: item.url.pathExtension, into: root)
            return RelinkCopy(content: .audio(fileName: file, duration: seconds), storedURL: store.mediaURL(file, projectID: root))
        }
        let copy = try await withTaskCancellationHandler(operation: { try await worker.value },
                                                         onCancel: { worker.cancel() })
        var accepted = false
        defer { if !accepted { try? FileManager.default.removeItem(at: copy.storedURL) } }
        try Task.checkCancellation()
        guard rootProject.id == root, project.id == comp, !liveGesture, !editGroupOpen,
              case .audio(let file, let duration) = copy.content else { throw SoundCue.Failure.stale }
        if let replacing {
            guard replaceMedia(replacing, with: copy.content) else { throw SoundCue.Failure.stale }
        } else {
            mutate("Place \(item.name)") { p in
                selectedLayerID = SoundCue.append(to: &p, name: item.name, file: file, duration: duration, at: time)
            }
            AudioPreview.shared.invalidate()
        }
        accepted = true
    }
}

@MainActor final class SoundAudition: ObservableObject {
    @Published private(set) var active: String?
    @Published private(set) var loading = false
    @Published var error: String?
    private(set) var playhead: Double?
    private var job: Task<Void, Never>?
    private var player: AVPlayer?
    private var timeline: AudioTimeline?
    private var completion: NSObjectProtocol?
    private var failure: NSObjectProtocol?
    private var status: NSKeyValueObservation?
    private var generation = UUID()

    func stop() {
        generation = UUID()
        job?.cancel()
        job = nil
        status?.invalidate()
        status = nil
        for token in [completion, failure].compactMap({ $0 }) { NotificationCenter.default.removeObserver(token) }
        completion = nil
        failure = nil
        player?.pause()
        player = nil
        timeline = nil
        active = nil
        playhead = nil
        loading = false
    }

    func toggle(_ item: UserLibrary.Item, state: EditorState, inMix: Bool) {
        let same = active == item.id
        stop()
        guard !same else { return }
        if state.isPlaying || state.preparingPreview { state.pause() }
        let token = generation
        let project = state.project
        let folder = state.store.mediaFolder(for: state.rootProject.id)
        let time = max(0, project.snapToFrame(state.currentTime))
        playhead = state.currentTime
        active = item.id
        loading = true
        error = nil
        job = Task { [weak self] in
            do {
                let worker = Task.detached(priority: .userInitiated) { () -> (Double, AudioTimeline?) in
                    let duration = try await SoundCue.duration(item.url)
                    try Task.checkCancellation()
                    let mix = inMix ? try SoundCue.mix(item, duration: duration, project: project, at: time, folder: folder) : nil
                    return (duration, mix)
                }
                let (seconds, mix) = try await withTaskCancellationHandler(operation: { try await worker.value },
                                                                          onCancel: { worker.cancel() })
                guard let self, self.generation == token, !Task.isCancelled else { return }
                self.timeline = mix
                let audio: AVPlayerItem
                if let mix {
                    audio = AVPlayerItem(asset: mix.composition)
                    audio.audioMix = mix.mix
                    audio.forwardPlaybackEndTime = CMTime(seconds: time + seconds, preferredTimescale: 48_000)
                } else { audio = AVPlayerItem(url: item.url) }
                self.start(audio, from: inMix ? time : 0, token: token)
            } catch {
                self?.finish(token: token, error: error.localizedDescription)
            }
        }
    }

    private func start(_ audio: AVPlayerItem, from time: Double, token: UUID) {
        let player = AVPlayer(playerItem: audio)
        self.player = player
        let center = NotificationCenter.default
        completion = center.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: audio, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.finish(token: token) }
        }
        failure = center.addObserver(forName: .AVPlayerItemFailedToPlayToEndTime, object: audio, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.finish(token: token, error: "Sound preview stopped unexpectedly.") }
        }
        status = audio.observe(\.status, options: [.initial, .new]) { [weak self] item, _ in
            guard item.status == .failed else { return }
            Task { @MainActor in self?.finish(token: token, error: "Couldn’t play this sound.") }
        }
        player.seek(to: CMTime(seconds: time, preferredTimescale: 48_000), toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] ready in
            Task { @MainActor in
                guard let self, self.generation == token else { return }
                guard ready else { self.finish(token: token, error: "Couldn’t seek to this cue."); return }
                self.loading = false
                self.player?.play()
            }
        }
    }

    private func finish(token: UUID, error: String? = nil) {
        guard generation == token else { return }
        stop()
        self.error = error
    }
}
