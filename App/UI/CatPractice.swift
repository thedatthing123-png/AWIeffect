import Foundation

/// Local evidence, scoped to one conversation. No prompts, arguments, keys,
/// artwork or raw tool responses are duplicated in the history.
struct CatPractice: Codable {
    struct Attempt: Codable {
        var request: UUID
        var tool: String
        var result: String
        var count = 1
    }
    var recent = [Attempt]()
    var ratings = [UUID: Bool]()
    mutating func record(_ request: UUID, _ tool: String, _ result: String) {
        guard !tool.isEmpty, tool.count <= 64,
              tool.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" }) else { return }
        if let i = recent.indices.last, recent[i].request == request,
           recent[i].tool == tool, recent[i].result == result {
            recent[i].count += 1
        } else {
            recent.append(Attempt(request: request, tool: tool, result: result))
        }
        if recent.count > 160 { recent.removeFirst(recent.count - 160) }
        let retained = Set(recent.map(\.request))
        ratings = ratings.filter { retained.contains($0.key) }
    }
    func advice(for brief: String) -> String {
        let terms = Set(brief.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init))
        let families: [(Set<String>, Set<String>)] = [
            (["cutout","cut","redraw","art","draw","separate","hair","manga","eyes","mmv"],["art_studio","ai_brush","cutout_studio","partition","repair","path","refine"]),
            (["relight","lights","lighting","depth","glow"],["relight","add_effect","find_effects","tune"]),
            (["3d","camera","type","typography","animate","shake","motion","animation"],["motion_path","patch_layer","add_layer","preview_motion","review_cut","set_keyframes"]),
            (["transcribe","song","audio","lyrics","music"],["transcribe_audio","listen_audio","audio_cues","waveform"])]
        let relevant = families.filter { !$0.0.isDisjoint(with: terms) }.reduce(into: Set<String>()) { $0.formUnion($1.1) }
        let items = recent.filter { relevant.contains($0.tool) }.suffix(12)
        var seen = Set<String>()
        return items.reversed().compactMap { item -> String? in
            guard seen.insert(item.tool).inserted else { return nil }
            if item.result == "failed" { return item.tool + " failed previously. Inspect inputs and state before another attempt." }
            guard let rating = ratings[item.request] else { return nil }
            return item.tool + (rating ? " was part of an owner-approved pass. Recheck suitability." :
                " was in a rejected pass. Reassess the approach and compare the result before delivery.")
        }.joined(separator: " ")
    }
}

struct CatTemporaryFailure: LocalizedError {
    let code: Int
    let wait: Double?
    init(_ response: HTTPURLResponse) {
        code = response.statusCode
        wait = response.value(forHTTPHeaderField: "Retry-After").flatMap(Double.init)
    }
    var errorDescription: String? {
        let delay = wait.flatMap { $0.isFinite && $0 > 0 ? " Retry after \(ceil($0)) seconds." : nil } ?? ""
        return (code == 429 ? "The provider limited requests (429). This may be a rate or plan limit." :
                "The provider is temporarily unavailable (HTTP \(code)).") + delay
    }
    static func delay(_ error: Error, attempt: Int) -> Double? {
        guard attempt < 2 else { return nil }
        if let http = error as? CatTemporaryFailure {
            if let pause = http.wait { return (0...30).contains(pause) ? max(1,pause) : nil }
            if http.code == 429 { return nil }
        } else {
            guard let url = error as? URLError,
                  [.timedOut,.networkConnectionLost,.cannotConnectToHost,.notConnectedToInternet].contains(url.code) else { return nil }
        }
        return attempt == 0 ? 2 : 6
    }
}
