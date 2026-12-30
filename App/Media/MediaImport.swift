import SwiftUI
import AVFoundation
import UniformTypeIdentifiers
import CoreTransferable

/// A movie picked from Photos, copied to a temporary file.
struct PickedMovie: Transferable {
    let url: URL
    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(contentType: .movie) { m in SentTransferredFile(m.url) } importing: { received in
            let dst = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + "." + received.file.pathExtension)
            try FileManager.default.copyItem(at: received.file, to: dst)
            return PickedMovie(url: dst)
        }
    }
}

extension EditorState {
    /// Copies a video into the project (file copy, never the whole movie in memory) and adds it as a layer that
    /// fits the comp. Failures are shown to the user instead of silently doing nothing.
    @discardableResult
    func addVideo(from url: URL, startingAt: Double? = nil) -> Bool {
        let ext = url.pathExtension.isEmpty ? "mov" : url.pathExtension
        let name: String
        do { name = try store.importMedia(fileAt: url, ext: ext, into: rootProject.id) }
        catch {
            recoveryNotice = "Couldn't import the video: " + error.localizedDescription
            return false
        }
        let stored = store.mediaURL(name, projectID: rootProject.id)
        let asset = AVURLAsset(url: stored)
        guard let track = asset.tracks(withMediaType: .video).first else {
            try? FileManager.default.removeItem(at: stored)
            recoveryNotice = "Couldn't import the video: the file has no readable video track."
            return false
        }
        let size = track.naturalSize.applying(track.preferredTransform)
        let duration = CMTimeGetSeconds(asset.duration)
        guard duration.isFinite, duration > 0, (1...65536).contains(abs(size.width)), (1...65536).contains(abs(size.height)) else {
            try? FileManager.default.removeItem(at: stored)
            recoveryNotice = "Couldn't import the video. Check its duration and dimensions."
            return false
        }
        let w = Int(abs(size.width)), h = Int(abs(size.height))
        let audio = !asset.tracks(withMediaType: .audio).isEmpty
        return insertImportedMedia(.video(fileName: name, pixelWidth: w, pixelHeight: h, hasAudio: audio),
                                   title: url.deletingPathExtension().lastPathComponent,
                                   duration: duration, startingAt: startingAt)
    }

    /// Photos movies and Files selections use the same off-thread file copy
    /// and decode checks as relinking. Cancelled copies never become layers.
    func addPickedFile(_ url: URL, title: String? = nil, startingAt: Double?) async throws {
        let root = rootProject.id
        let composition = project.id
        let store = self.store
        let worker = Task.detached(priority: .userInitiated) {
            try await RelinkCopy.prepare(url, store: store, projectID: root)
        }
        let copy = try await withTaskCancellationHandler(operation: { try await worker.value },
                                                         onCancel: { worker.cancel() })
        var inserted = false
        defer { if !inserted { try? FileManager.default.removeItem(at: copy.storedURL) } }
        var seconds: Double?
        if case .video = copy.content {
            seconds = try await AVURLAsset(url: copy.storedURL).load(.duration).seconds
        }
        try Task.checkCancellation()
        guard rootProject.id == root, project.id == composition else { throw CancellationError() }
        inserted = insertImportedMedia(copy.content, title: title ?? url.deletingPathExtension().lastPathComponent,
                                       duration: seconds, startingAt: startingAt)
        if !inserted { throw CocoaError(.fileReadCorruptFile) }
    }

    func insertImportedMedia(_ content: LayerContent, title: String? = nil, duration: Double? = nil,
                             startingAt: Double?) -> Bool {
        let w: Int, h: Int
        let isGIF: Bool
        switch content {
        case let .image(file, width, height):
            isGIF = (file as NSString).pathExtension.lowercased() == "gif"
            guard duration == nil else { return false }
            (w, h) = (width, height)
        case let .video(_, width, height, _):
            isGIF = false
            guard let duration, duration.isFinite, duration > 0 else { return false }
            (w, h) = (width, height)
        default: return false
        }
        guard w > 0, h > 0 else { return false }
        // Preserve the direct Media shortcut's defaults when Add supplied no offset.
        let start = startingAt.map { project.insertionTime($0) }
            ?? (isGIF ? project.insertionTime(currentTime) : (duration == nil ? 0 : currentTime))
        let fit = min(Double(project.width) / Double(w), Double(project.height) / Double(h),
                      duration == nil ? 1 : .infinity)
        mutate(isGIF ? "Add GIF" : (duration == nil ? "Add Image" : "Add Video")) { p in
            let imageName = isGIF ? "GIF" : "Image"
            var l = p.makeLayer(name: title ?? "\(imageName) \(p.layers.count + 1)", content: content,
                                size: Vec2(Double(w), Double(h)))
            l.transform.scale = Animated(Vec2(fit * 100, fit * 100))
            l.inPoint = start
            l.fill = Animated(.white)
            if let duration {
                l.outPoint = start + duration
                p.duration = max(p.duration, l.outPoint)
            }
            p.layers.insert(l, at: 0)
            selectedLayerID = l.id
        }
        panel = duration != nil || isGIF ? .clip : .transform
        if duration != nil { AudioPreview.shared.invalidate() }
        return true
    }

    /// Pulls the sound out of a video file into an .m4a (AAC). Calls back on the main thread with the file, or nil.
    static func extractAudio(from url: URL, completion: @escaping (URL?) -> Void) {
        let asset = AVURLAsset(url: url)
        guard let ex = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetAppleM4A) else { completion(nil); return }
        let out = FileManager.default.temporaryDirectory.appendingPathComponent("sound-\(UUID().uuidString).m4a")
        ex.outputURL = out
        ex.outputFileType = .m4a
        ex.exportAsynchronously {
            DispatchQueue.main.async { completion(ex.status == .completed ? out : nil) }
        }
    }

    /// Music from a video (Photos or Files): only its sound becomes an audio layer.
    func addAudioFromVideo(_ url: URL) {
        let access = url.startAccessingSecurityScopedResource()
        let name = url.deletingPathExtension().lastPathComponent
        Self.extractAudio(from: url) { out in
            if access { url.stopAccessingSecurityScopedResource() }
            guard let out else { return }
            let named = out.deletingLastPathComponent().appendingPathComponent("\(name) (sound).m4a")
            try? FileManager.default.removeItem(at: named)
            let use = (try? FileManager.default.moveItem(at: out, to: named)) != nil ? named : out
            self.addAudio(from: use)
        }
    }

    /// Extract Audio: the selected video's sound becomes its own audio layer, lined up with the clip; the video is muted.
    func extractAudioFromSelected() {
        guard let l = selectedLayer, case .video(let file, _, _, _) = l.content else { return }
        let id = l.id, inP = l.inPoint, outP = l.outPoint, src = l.sourceStart, speed = l.speed, layerName = l.name
        Self.extractAudio(from: mediaURL(file)) { out in
            guard let out, let data = try? Data(contentsOf: out),
                  let name = try? self.store.importMedia(data: data, ext: "m4a", into: self.rootProject.id) else { return }
            let duration = CMTimeGetSeconds(AVURLAsset(url: self.store.mediaURL(name, projectID: self.rootProject.id)).duration)
            self.mutate("Extract Audio") { p in
                var a = p.makeLayer(name: "\(layerName) Audio", content: .audio(fileName: name, duration: duration), size: Vec2(1, 1))
                a.inPoint = inP; a.outPoint = outP; a.sourceStart = src; a.speed = speed
                a.tag = .green
                if let i = p.layers.firstIndex(where: { $0.id == id }) {
                    p.layers[i].volume = Animated(0)
                    p.layers.insert(a, at: i + 1)
                } else { p.layers.append(a) }
                self.selectedLayerID = a.id
            }
            AudioPreview.shared.invalidate()
        }
    }

    func addAudio(from url: URL) {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: url),
              let name = try? store.importMedia(data: data, ext: url.pathExtension.isEmpty ? "m4a" : url.pathExtension, into: rootProject.id) else { return }
        let duration = CMTimeGetSeconds(AVURLAsset(url: store.mediaURL(name, projectID: rootProject.id)).duration)
        mutate("Add Audio") { p in
            var l = p.makeLayer(name: url.deletingPathExtension().lastPathComponent, content: .audio(fileName: name, duration: duration),
                                size: Vec2(1, 1))
            l.inPoint = currentTime
            if currentTime + duration > p.duration { p.duration = currentTime + duration }
            l.outPoint = min(p.duration, currentTime + duration)
            l.tag = .green
            p.layers.append(l)
            selectedLayerID = l.id
        }
        panel = .clip
        AudioPreview.shared.invalidate()
    }

    /// Enables AE-style Time Remap with keyframes matching the current speed.
    func enableTimeRemap() {
        let snapshot = live.project ?? project
        guard let i = selectedIndex, snapshot.layers.indices.contains(i), snapshot.layers[i].supportsSourceTiming, snapshot.layers[i].timeRemap == nil else { return }
        mutate("Enable Time Remap") { p in
            let l = p.layers[i]
            var a = Animated(l.sourceStart)
            a.insertKeyframe(Keyframe(time: l.inPoint, value: l.sourceTime(at: l.inPoint), interpolation: .linear))
            a.insertKeyframe(Keyframe(time: l.outPoint, value: l.sourceTime(at: l.outPoint), interpolation: .linear))
            p.layers[i].timeRemap = a
        }
    }

    /// Velocity edit preset: fast → slow-mo at the playhead → fast (the classic edit ramp).
    func applySpeedRamp(slow: Double = 0.25, fast: Double = 1.6, window: Double = 0.4) {
        guard let i = selectedIndex else { return }
        guard project.layers[i].supportsSourceTiming, slow.isFinite, fast.isFinite, window.isFinite else { return }
        let t = currentTime
        mutate("Speed Ramp") { p in
            let l = p.layers[i]
            let start = l.inPoint, end = l.outPoint
            guard end - start >= p.frameDuration * 3 else { return }
            let center = min(end - p.frameDuration, max(start + p.frameDuration, t))
            let half = min(max(p.frameDuration / 2, window), (end - start) / 2 - p.frameDuration / 2)
            let times: [Double] = [start, max(start + p.frameDuration / 2, center - half),
                         min(end - p.frameDuration / 2, center + half), end]
            let speeds: [Double] = [max(0.01, fast), max(0.01, slow), max(0.01, slow), max(0.01, fast)]
            let sourceStart = l.sourceTime(at: start), sourceEnd = l.sourceTime(at: end)
            var areas: [Double] = []
            for index in 0..<3 {
                let averageSpeed: Double = (speeds[index] + speeds[index + 1]) * 0.5
                let elapsed: Double = times[index + 1] - times[index]
                areas.append(averageSpeed * elapsed)
            }
            let scale = (sourceEnd - sourceStart) / max(areas.reduce(0, +), 1e-9)
            var a = Animated(sourceStart), value = sourceStart
            for k in 0..<4 {
                if k > 0 { value += areas[k - 1] * scale }
                a.insertKeyframe(Keyframe(time: times[k], value: value, interpolation: .bezier))
            }
            for k in 0..<3 {
                let dt = times[k + 1] - times[k], dv = a.keyframes[k + 1].value - a.keyframes[k].value
                if abs(dv) < 1e-9 { a.keyframes[k].interpolation = .hold; continue }
                a.keyframes[k].easeOut = EaseHandle(x: 1.0 / 3, y: speeds[k] * scale * dt / (3 * dv))
                a.keyframes[k + 1].easeIn = EaseHandle(x: 2.0 / 3, y: 1 - speeds[k + 1] * scale * dt / (3 * dv))
            }
            p.layers[i].timeRemap = a
        }
        AudioPreview.shared.invalidate()
    }
}

// MARK: - Audio preview (keeps an AVPlayer in sync with the editor)

struct AudioTimeline {
    let composition: AVMutableComposition
    let mix: AVAudioMix
    // Scratch-file owners stay alive for the full playback/export lifetime, even after cache eviction.
    let sources: [RetimedAudio.Source]
}

/// Compare only inputs consumed by buildComposition. Arrays share their
/// storage until edited, including remap curves with thousands of keys.
struct AudioPreviewKey: Equatable {
    private struct Track: Equatable {
        let id: UUID
        let url: URL
        let content: LayerContent
        let start, end, speed, sourceStart: Double
        let volume: Animated<Double>
        let remap: Animated<Double>?
        let timeFX: LayerTimeFX?
        let fx: LayerAudioFX?
        let sourceSound: [EffectInstance]
        let range: Range<Double>
        let envelopes: [NestedAudio.Gain]
    }
    private let id: UUID
    private let duration: Double
    private let tracks: [Track]?

    init(_ project: Project, mediaURL: (String) -> URL) {
        id = project.id
        duration = project.duration
        let placements = try? NestedAudio.placements(project)
        tracks = placements?.compactMap { placement in
            let layer = placement.layer
            guard let file = layer.mediaFile else { return nil }
            return Track(id: layer.id, url: mediaURL(file), content: layer.content,
                         start: layer.inPoint, end: layer.outPoint, speed: layer.speed,
                         sourceStart: layer.sourceStart, volume: layer.volume,
                         remap: layer.timeRemap, timeFX: layer.timeFX, fx: layer.audioFX,
                         sourceSound: SourceSoundPlan.active(layer), range: placement.range,
                         envelopes: placement.gains)
        }
    }
}

final class AudioPreview {
    static let shared = AudioPreview()
    private var player: AVPlayer?
    private var builtFor: AudioPreviewKey?
    private var buildTask: Task<Void, Never>?
    private var preparedAudio: AudioTimeline?

    func invalidate() { buildTask?.cancel(); builtFor = nil }

    /// One audio timeline for playback and export; failed decoding cannot masquerade as intentional silence.
    static func buildComposition(_ project: Project, mediaURL: (String) -> URL, isCancelled: () -> Bool = { false }) throws -> AudioTimeline? {
        let comp = AVMutableComposition()
        var retainedSources: [RetimedAudio.Source] = []
        var params: [AVMutableAudioMixInputParameters] = []
        struct Sidechain: Hashable { let scope: Int; let layerID: UUID }
        var tracks: [(track: AVMutableCompositionTrack, placement: NestedAudio.Placement)] = []
        var sidechains: [Sidechain: AVMutableCompositionTrack] = [:]
        for placement in try NestedAudio.placements(project, isCancelled: isCancelled) {
            let l = placement.layer
            guard let file = l.mediaFile else { continue }
            if isCancelled() || Task.isCancelled { throw ExportError.cancelled }
            // Tape-style speed (Keep Pitch off) resamples like a remap, so the pitch follows the speed.
            let tapeSpeed = l.audioFX?.keepPitch == false && abs(l.speed - 1) > 1e-3
            let warp = RetimedAudio.Warp(placement)
            if placement.clock.curved && warp == nil { continue }
            let backwards = warp == nil && placement.clock.rate < 0
            let retimed = backwards || l.timeRemap != nil || l.speed < 0 || l.timeFX?.freezeAt != nil || tapeSpeed
            let sourceEffects = SourceSoundPlan.active(l)
            let fx = l.audioFX ?? LayerAudioFX()
            let processing = fx.needsProcessing || !sourceEffects.isEmpty
            // With no source processors a curved parent and its leaf can be
            // sampled in one pass. Otherwise effects keep their own layer clock.
            let bakeLeaf = retimed && (warp == nil || processing)
            var asset: AVURLAsset
            if bakeLeaf {
                let source = try RetimedAudio.source(for: l, source: mediaURL(file), backwards: backwards, isCancelled: isCancelled)
                retainedSources.append(source)
                asset = source.asset
            } else { asset = AVURLAsset(url: mediaURL(file)) }
            // EQ / compressor / pitch: same timing, processed sound.
            if processing {
                let begin = backwards ? l.outPoint - 1.0 / 48000 : max(0, l.inPoint)
                let first = backwards ? 0 : (retimed ? begin - l.inPoint : l.sourceTime(at: begin))
                let rate = backwards ? -1 : (retimed ? 1 : l.speed)
                guard first.isFinite, rate.isFinite, rate != 0 else { continue }
                let plan = sourceEffects.isEmpty ? nil : SourceSoundPlan(effects: sourceEffects, clipStart: begin,
                                                                        sourceStart: first, speed: rate)
                let processed = try AudioFXRender.process(asset, fx: fx, sourceSound: plan, isCancelled: isCancelled)
                retainedSources.append(processed)
                asset = processed.asset
            }
            if let warp {
                var input = l
                if bakeLeaf {
                    // The source file already contains the leaf's own time map.
                    input.timeRemap = nil
                    input.speed = 1
                    input.sourceStart = 0
                    input.timeFX = nil
                }
                let rendered = try RetimedAudio.source(for: input, source: asset.url, warp: warp, isCancelled: isCancelled)
                retainedSources.append(rendered)
                asset = rendered.asset
            }
            guard let src = asset.tracks(withMediaType: .audio).first else {
                throw ExportError.writer("Cannot load audio for \(l.name).")
            }
            let first = src.timeRange.start.seconds, end = src.timeRange.end.seconds
            guard first.isFinite, end.isFinite, end > first,
                  let slice = placement.slice(retimed: retimed || warp != nil, available: first..<end) else { continue }
            let srcStart = CMTime(seconds: slice.source, preferredTimescale: 48000)
            let srcDur: CMTime, at: CMTime, duration: CMTime
            if let warp {
                // Use the very same rounded endpoints as the scratch PCM. A
                // root found by bisection can be just below an integer sample.
                // Converting those seconds again shifts a cut one sample early.
                guard let firstSample = Int64(exactly: warp.first),
                      let frameCount = Int64(exactly: warp.end - warp.first) else {
                    throw ExportError.writer("Audio placement exceeds the supported timeline.")
                }
                at = CMTime(value: firstSample, timescale: 48000)
                srcDur = CMTime(value: frameCount, timescale: 48000)
                duration = srcDur
            } else {
                srcDur = CMTime(seconds: slice.length, preferredTimescale: 48000)
                at = CMTime(seconds: slice.start, preferredTimescale: 48000)
                duration = CMTime(seconds: slice.length / slice.speed, preferredTimescale: 48000)
            }
            guard srcDur > .zero, duration > .zero else { continue }
            guard let dst = comp.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else {
                throw ExportError.writer("Cannot create an audio track for \(l.name).")
            }
            try dst.insertTimeRange(CMTimeRange(start: srcStart, duration: srcDur), of: src, at: at)
            if srcDur != duration {
                dst.scaleTimeRange(CMTimeRange(start: at, duration: srcDur), toDuration: duration)
            }
            let p = AVMutableAudioMixInputParameters(track: dst)
            if !placement.automated {
                p.setVolume(placement.gain(at: slice.start), at: .zero)
            }
            let key = Sidechain(scope: placement.scope, layerID: l.id)
            if sidechains[key] == nil { sidechains[key] = dst }
            tracks.append((dst, placement))
            params.append(p)
        }
        guard !params.isEmpty else { return nil }
        // Fades and ducking: the volume becomes a sampled envelope (keys × fade curve × duck gain).
        for (index, entry) in tracks.enumerated() where entry.placement.automated {
            let layer = entry.placement.layer
            let fx = layer.audioFX ?? LayerAudioFX()
            let end = min(project.duration, comp.duration.seconds)
            guard end > 0 else { continue }
            var gains: [Float] = []
            if let keyID = fx.duckUnder, keyID != layer.id,
               let key = sidechains[Sidechain(scope: entry.placement.scope, layerID: keyID)] {
                let levels = try AudioDucking.levels(of: key, in: comp, until: end, isCancelled: isCancelled)
                gains = AudioDucking.gains(levelsDB: levels, amountDB: fx.duckAmount, release: fx.duckRelease)
            }
            if entry.placement.scope == 0 {
                AudioDucking.apply(gains: gains, layer: layer, to: params[index], end: end)
            } else {
                try entry.placement.apply(to: params[index], duck: gains, end: end, isCancelled: isCancelled)
            }
        }
        let mix = AVMutableAudioMix()
        mix.inputParameters = params
        return AudioTimeline(composition: comp, mix: mix, sources: retainedSources)
    }

    func play(_ project: Project, from time: Double, mediaURL: @escaping (String) -> URL) {
        buildTask?.cancel()
        let key = AudioPreviewKey(project, mediaURL: mediaURL)
        if builtFor == key {
            startPlayer(at: time)
            return
        }
        player?.pause()
        let started = ProcessInfo.processInfo.systemUptime
        // Reverse/remap preprocessing can be substantial. Never block the editor's display link.
        buildTask = Task.detached(priority: .userInitiated) { [weak self] in
            do {
                let result = try Self.buildComposition(project, mediaURL: mediaURL, isCancelled: { Task.isCancelled })
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    guard !Task.isCancelled, let self else { return }
                    if let result {
                        let item = AVPlayerItem(asset: result.composition)
                        item.audioMix = result.mix
                        self.player = AVPlayer(playerItem: item)
                    } else { self.player = nil }
                    self.preparedAudio = result
                    self.builtFor = key
                    let now = time + ProcessInfo.processInfo.systemUptime - started
                    if now < project.duration { self.startPlayer(at: now) }
                }
            } catch {
                if !Task.isCancelled { NSLog("AWIeffect audio preview: %@", error.localizedDescription) }
            }
        }
    }

    private func startPlayer(at time: Double) {
        guard let player else { return }
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .default)
        player.seek(to: CMTime(seconds: time, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        player.play()
    }

    func pause() { buildTask?.cancel(); player?.pause() }
}
