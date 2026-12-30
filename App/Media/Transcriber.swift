import AVFoundation
import Foundation
import Speech

/// Anything that can turn a media file's audio into timed words (the real one uses Speech; tests inject a fake).
protocol CaptionTranscribing {
    /// Words with times in SOURCE seconds of the file. `range` limits the part of the file heard.
    /// `progress` gets 0...1. Cancel by cancelling the calling Task.
    func transcribe(url: URL, range: ClosedRange<Double>?, localeID: String,
                    progress: @escaping (Double) -> Void) async throws -> [CaptionWord]
}

enum TranscriberError: LocalizedError {
    case notAuthorized, unavailable(String), noAudio, silent, failed(String)
    var errorDescription: String? {
        switch self {
        case .notAuthorized: return "Speech recognition is off for AWIeffect. Turn it on in Settings › Privacy › Speech Recognition."
        case .unavailable(let l): return "Speech recognition for \(l) isn't available right now."
        case .noAudio: return "This clip has no audio to caption."
        case .silent: return "The selected audio is silent or too quiet. Try a louder section or paste the words."
        case .failed(let m): return m
        }
    }
}

/// On-device word-timed transcription with SFSpeechRecognizer. Long files are cut into ~50 s chunks
/// (Speech stops at about a minute per request); each chunk's word times are shifted back to file time.
final class SpeechTranscriber: CaptionTranscribing {
    var chunkLength: Double = 50

    static var supportedLocaleIDs: [String] {
        SFSpeechRecognizer.supportedLocales().map(\.identifier).sorted {
            (Locale.current.localizedString(forIdentifier: $0) ?? $0) < (Locale.current.localizedString(forIdentifier: $1) ?? $1)
        }
    }

    static func requestPermission() async -> Bool {
        if SFSpeechRecognizer.authorizationStatus() == .authorized { return true }
        return await withCheckedContinuation { c in
            SFSpeechRecognizer.requestAuthorization { c.resume(returning: $0 == .authorized) }
        }
    }

    func transcribe(url: URL, range: ClosedRange<Double>?, localeID: String,
                    progress: @escaping (Double) -> Void) async throws -> [CaptionWord] {
        guard await Self.requestPermission() else { throw TranscriberError.notAuthorized }
        guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: localeID)), recognizer.isAvailable else {
            throw TranscriberError.unavailable(Locale.current.localizedString(forIdentifier: localeID) ?? localeID)
        }
        let asset = AVURLAsset(url: url)
        let audioTracks = try await asset.loadTracks(withMediaType: .audio)
        guard !audioTracks.isEmpty else { throw TranscriberError.noAudio }
        let duration = try await asset.load(.duration).seconds
        let lo = max(0, range?.lowerBound ?? 0)
        let hi = min(duration.isFinite ? duration : 0, range?.upperBound ?? duration)
        guard hi > lo else { throw TranscriberError.noAudio }

        var words: [CaptionWord] = []
        var t = lo
        var allSilent = true
        let length = chunkLength.isFinite && chunkLength > 0 ? min(55, chunkLength) : 50
        progress(0)
        while t < hi - 0.05 {
            try Task.checkCancellation()
            let end = min(hi, t + length)
            let file = FileManager.default.temporaryDirectory.appendingPathComponent("caption-\(UUID().uuidString).m4a")
            defer { try? FileManager.default.removeItem(at: file) }
            // A pre-trimmed voice excerpt can go straight to Speech without a second lossy encode.
            let direct = t == 0 && end == duration && url.pathExtension.lowercased() == "m4a"
            if !direct { try await Self.exportAudio(asset, from: t, to: end, into: file) }
            try Task.checkCancellation()
            let chunkStart = t
            let found = try await Self.recognize(direct ? url : file, recognizer: recognizer) { p in
                progress(min(1, ((chunkStart - lo) + p * (end - chunkStart)) / (hi - lo)))
            }
            try Task.checkCancellation()
            if found.isEmpty, words.isEmpty, allSilent {
                // Only decode a second time for an empty result. A decode failure
                // or audible instrumental is different from digital silence.
                let samples = AudioAnalysis.samples(url: direct ? url : file, sampleRate: 12_000, maxSeconds: length)
                allSilent = Self.isSilent(samples)
            }
            for var word in found where word.start.isFinite && word.end.isFinite {
                word.start = max(chunkStart, word.start + chunkStart)
                word.end = min(end, word.end + chunkStart)
                if word.end > word.start { words.append(word) }
            }
            progress(min(1, (end - lo) / (hi - lo)))
            t = end
        }
        try Task.checkCancellation()
        if t > lo, words.isEmpty, allSilent { throw TranscriberError.silent }
        return words
    }

    static func isSilent(_ samples: [Float]) -> Bool {
        !samples.isEmpty && samples.allSatisfy { $0.isFinite && abs($0) < 0.0001 }
    }

    private static func exportAudio(_ asset: AVAsset, from a: Double, to b: Double, into url: URL) async throws {
        guard let ex = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetAppleM4A) else {
            throw TranscriberError.failed("Couldn't read the clip's audio.")
        }
        ex.timeRange = CMTimeRange(start: CMTime(seconds: a, preferredTimescale: 600),
                                   end: CMTime(seconds: b, preferredTimescale: 600))
        try await ex.export(to: url, as: .m4a)
    }

    /// Guards the continuation so it resumes exactly once (Speech can call back several times).
    private final class Once {
        private let lock = NSLock()
        private var done = false
        func run(_ f: () -> Void) {
            lock.lock(); defer { lock.unlock() }
            guard !done else { return }
            done = true
            f()
        }
    }

    private final class TaskBox: @unchecked Sendable {
        private let lock = NSLock()
        private var cancelAction: (() -> Void)?
        private var cancelled = false

        func install(_ cancel: @escaping () -> Void) {
            lock.lock()
            let stopped = cancelled
            if !stopped { cancelAction = cancel }
            lock.unlock()
            if stopped { cancel() }
        }

        func cancel() {
            lock.lock()
            cancelled = true
            let action = cancelAction
            cancelAction = nil
            lock.unlock()
            action?()
        }
    }

    private static func recognize(_ url: URL, recognizer: SFSpeechRecognizer,
                                  progress: @escaping (Double) -> Void) async throws -> [CaptionWord] {
        let req = SFSpeechURLRecognitionRequest(url: url)
        req.shouldReportPartialResults = true
        if recognizer.supportsOnDeviceRecognition { req.requiresOnDeviceRecognition = true }
        req.addsPunctuation = true
        req.taskHint = .dictation
        let box = TaskBox()
        let once = Once()
        let loadedDuration = try await AVURLAsset(url: url).load(.duration).seconds
        let chunkDuration = max(0.1, loadedDuration.isFinite ? loadedDuration : 0.1)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<[CaptionWord], Error>) in
                let task = recognizer.recognitionTask(with: req) { result, error in
                    if let result {
                        let segs = result.bestTranscription.segments
                        if let last = segs.last { progress(min(0.99, (last.timestamp + last.duration) / chunkDuration)) }
                        if result.isFinal {
                            let ws = segs.map { segment -> CaptionWord in
                                var word = CaptionWord(text: segment.substring, start: segment.timestamp,
                                                       end: segment.timestamp + segment.duration)
                                word.confidence = Double(segment.confidence)
                                word.originalText = segment.substring
                                let others = segment.alternativeSubstrings.filter { $0 != segment.substring }
                                word.alternatives = others.isEmpty ? nil : Array(others.prefix(5))
                                return word
                            }
                            once.run { c.resume(returning: ws) }
                            return
                        }
                    }
                    if let error {
                        // "No speech detected" ends a silent chunk: that's an empty chunk, not a failure.
                        let ns = error as NSError
                        if ns.domain == "kAFAssistantErrorDomain" && (ns.code == 1110 || ns.code == 203) {
                            once.run { c.resume(returning: []) }
                        } else {
                            once.run { c.resume(throwing: TranscriberError.failed(error.localizedDescription)) }
                        }
                    }
                }
                box.install {
                    once.run { c.resume(throwing: CancellationError()) }
                    task.cancel()
                }
            }
        } onCancel: {
            box.cancel()
        }
    }
}
