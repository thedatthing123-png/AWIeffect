import Foundation

/// Use the same composition clock for the requested frames, the returned
/// sheet and the review record. A repeated final frame is only one sample.
enum CatPreview {
    static func times(_ name: String, _ args: [String: Any], project p: Project, playhead: Double) -> [Double] {
        guard p.duration.isFinite, p.duration > 0, p.fps.isFinite, p.fps > 0 else { return [] }
        let end = max(0,p.duration - 1 / max(1,p.fps))
        let now = min(end,max(0,playhead))
        if name == "review_cut" {
            return AssistantCutReview.times(at: args["time"] as? Double ?? now, duration: p.duration, fps: p.fps)
        }
        if name == "preview" {
            let t = args["time"] as? Double ?? now
            return t.isFinite && t >= 0 ? [min(t,end)] : []
        }
        guard name == "preview_motion" else { return [] }
        if let raw = args["times"] {
            guard let times = raw as? [Double], (1...8).contains(times.count),
                  times.allSatisfy({ $0.isFinite && $0 >= 0 && $0 <= p.duration }) else { return [] }
            return Set(times.map { min($0,end) }).sorted()
        }
        let start = args["start"] as? Double ?? max(0,now - 0.6)
        let finish = args["end"] as? Double ?? now + 0.6
        guard start.isFinite, finish.isFinite, start >= 0, start <= finish else { return [] }
        let count = min(8,max(2,args["samples"] as? Int ?? 4))
        let a = min(start,end), b = min(finish,end)
        return Set((0..<count).map { min(b,a + (b-a) * Double($0) / Double(count-1)) }).sorted()
    }
}

extension CatReview {
    /// A preview of an unrelated interval cannot clear a pending correction.
    func covers(_ times: [Double], fps: Double) -> Bool {
        guard fps.isFinite, fps > 0, !times.isEmpty else { return false }
        let frames = Set(times.filter { t in
            t.isFinite && t >= 0 && (pending?.contains(t) ?? true)
        }.map { ($0 * fps).rounded() })
        return frames.count >= (needsSequence ? 2 : 1)
    }
}

/// Local only. Retain enough to match a correction to a future brief,
/// without copying file names, dialogue, project contents or provider output.
struct CatObservation: Codable, Equatable {
    enum Format: String, Codable { case square, portrait, landscape, artwork }
    enum Media: String, Codable, CaseIterable {
        case image, video, audio, document, project, typography, geometry, illustration
    }
    let format: Format
    let media: [Media]
    let frames: [Double]
    let build: String
    let actions: [String]
    let failed: [String]

    static func format(_ p: Project?) -> Format {
        guard let p else { return .artwork }
        return p.width == p.height ? .square : (p.width > p.height ? .landscape : .portrait)
    }

    static func kind(_ layer: Layer?) -> Media? {
        guard let layer else { return nil }
        switch layer.content {
        case .video: return .video
        case .image: return .image
        case .audio: return .audio
        case .text: return .typography
        case .model, .camera, .light: return .geometry
        case .shape: return .illustration
        default: return nil
        }
    }

    init(project: Project?, media: Set<Media>, times: [Double], attempts: [CatPractice.Attempt]) {
        format = Self.format(project)
        self.media = Media.allCases.filter { media.contains($0) }
        frames = Array(Set(times.filter { $0.isFinite && $0 >= 0 }).sorted().prefix(8))
        build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "local"
        // Do not promote arbitrary model-supplied identifiers into a future system prompt.
        let native: Set<String> = ["build_scene","patch_layer","add_layer","set_keyframes","add_effect",
            "art_studio","cutout_studio","ai_brush","repair","partition","relight","add_timed_captions",
            "transcribe_audio","library_import","import_attachment","motion_path","draw_strokes",
            "draw_operation","edit_batch","preview_motion","review_cut","audition_stack","editor_action"]
        func names(_ result: String) -> [String] {
            var seen = Set<String>()
            let items: [String] = attempts.reversed().compactMap { item in
                guard item.result == result, native.contains(item.tool), seen.insert(item.tool).inserted else { return nil }
                return item.tool
            }
            return Array(items.prefix(6).reversed())
        }
        failed = names("failed")
        actions = names("returned")
    }
}
