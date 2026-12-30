import Foundation

/// Local evidence, scoped to one conversation. No prompts, arguments, keys,
/// artwork or raw tool responses are duplicated in the history.
struct CatPractice: Codable {
    struct Attempt: Codable {
        var request: UUID
        var tool: String
        var result: String
        var count = 1
        var observation: CatObservation?
    }
    var recent = [Attempt]()
    var ratings = [UUID: Bool]()
    mutating func record(_ request: UUID, _ tool: String, _ result: String, observation: CatObservation? = nil) {
        guard !tool.isEmpty, tool.count <= 64,
              tool.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" }) else { return }
        if let i = recent.indices.last, recent[i].request == request,
           recent[i].tool == tool, recent[i].result == result, recent[i].observation == observation {
            recent[i].count += 1
        } else {
            recent.append(Attempt(request: request, tool: tool, result: result, observation: observation))
        }
        if recent.count > 160 { recent.removeFirst(recent.count - 160) }
        let retained = Set(recent.map(\.request))
        ratings = ratings.filter { retained.contains($0.key) }
    }
    func advice(for brief: String, project: Project? = nil, media: Set<CatObservation.Media> = []) -> String {
        let terms = Set(brief.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init))
        let families: [(Set<String>, Set<String>)] = [
            (["cutout","cut","redraw","art","draw","separate","hair","manga","eyes","mmv"],["art_studio","ai_brush","cutout_studio","partition","repair","path","refine"]),
            (["relight","lights","lighting","depth","glow"],["relight","add_effect","find_effects","tune"]),
            (["3d","camera","type","typography","animate","shake","motion","animation"],["motion_path","patch_layer","add_layer","preview_motion","review_cut","set_keyframes"]),
            (["transcribe","song","audio","lyrics","music"],["transcribe_audio","listen_audio","audio_cues","waveform"])]
        let relevant = families.filter { !$0.0.isDisjoint(with: terms) }.reduce(into: Set<String>()) { $0.formUnion($1.1) }
        let items = recent.filter { relevant.contains($0.tool) }.suffix(12)
        var seen = Set<String>()
        var reviewed = Set<UUID>()
        let diagnoses = recent.reversed().compactMap { item -> (Int,String)? in
            guard item.tool == "visual_review", ratings[item.request] != false else { return nil }
            let tags = item.result.split(separator: "/").map(String.init)
            guard tags.count == 4, let subject = CatReview.Subject(rawValue: tags[0]),
                  !subject.terms.isDisjoint(with: terms), let issue = CatReview.Finding(rawValue: tags[1]),
                  ["keep","revise","uncertain"].contains(tags[2]),
                  ["single","rechecked"].contains(tags[3]), reviewed.insert(item.request).inserted else { return nil }
            var rank = 0
            let approved = ratings[item.request] == true && tags[2] == "keep"
            var note = (approved ? "Owner accepted a reviewed pass of " : "Previous self-review of ")
                + subject.rawValue + " (" + tags[2] + "): " + issue.rawValue
            if let proof = item.observation {
                if !media.isEmpty && !proof.media.isEmpty && media.isDisjoint(with: proof.media) { return nil }
                if !media.isDisjoint(with: proof.media) { rank += 4 }
                if project != nil && proof.format == CatObservation.format(project) { rank += 2 }
                note += ". " + proof.format.rawValue + ", " + tags[3]
                if !proof.frames.isEmpty { note += ", sampled at " + proof.frames.map { String(format: "%.3f", $0) }.joined(separator: ", ") + "s" }
                if !proof.failed.isEmpty { note += ". Previously failed: " + proof.failed.joined(separator: ", ") }
                if approved {
                    let usable = proof.actions.filter { !proof.failed.contains($0) }
                    if !usable.isEmpty { note += ". Tools used: " + usable.joined(separator: ", ") }
                }
            }
            return (rank + (approved ? 3 : 0),note + ". Recheck on this material. Never reuse old times or approvals.")
        }.enumerated().sorted { lhs, rhs in
            lhs.element.0 == rhs.element.0 ? lhs.offset < rhs.offset : lhs.element.0 > rhs.element.0
        }.prefix(2).map { $0.element.1 }
        let advice: [String] = items.reversed().compactMap { item -> String? in
            guard seen.insert(item.tool).inserted else { return nil }
            if item.result == "failed" { return item.tool + " failed previously. Inspect inputs and state before another attempt." }
            guard let rating = ratings[item.request] else { return nil }
            return item.tool + (rating ? " was part of an owner-approved pass. Recheck suitability." :
                " was in a rejected pass. Reassess the approach and compare the result before delivery.")
        }
        return (Array(diagnoses) + advice).joined(separator: " ")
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


/// Local review evidence. Only controlled vocabulary is allowed back into a future prompt.
struct CatReview {
    enum Subject: String, CaseIterable {
        case matte, drawing, rig, typography, camera, rhythm, layout, lighting, motion, color
        var terms: Set<String> {
            switch self {
            case .matte: return ["matte","cutout","cut","mask","hair","separate","erase","background","rotoscope","cutouts"]
            case .drawing: return ["draw","drawing","redraw","illustration","linework","ink","smudge","artwork","manga"]
            case .rig: return ["rig","bones","bone","rigging","hair","puppet","mmv","bend","wave","ik"]
            case .typography: return ["type","typography","letters","letter","text","caption","captions","lyric","lyrics"]
            case .camera: return ["3d","orbit","camera","parallax","dolly","depth","perspective"]
            case .rhythm: return ["amv","beat","cut","remap","transition","lyrics","sync","impact"]
            case .layout: return ["layout","icon","poster","graphic","logo","interface","ui","shape","design"]
            case .lighting: return ["relight","light","lighting","glow","volumetric","beam","shadow"]
            case .motion: return ["motion","animate","animation","shake","shakes","bounce","movement","velocity"]
            case .color: return ["color","colour","grade","cc","palette","contrast"]
            }
        }
    }
    enum Finding: String, CaseIterable {
        case clear, seam, fringe, drift, overlap, clipping, legibility, spacing, silhouette, timing, overshoot, contrast, banding, depth, continuity, palette
    }
    private(set) var pending: ClosedRange<Double>?
    private(set) var last: ClosedRange<Double>?
    private(set) var samples = 0
    private(set) var observed = false
    private(set) var revisited = false
    private var changedSinceObservation = false
    private(set) var proofTimes = [Double]()
    private var timeDriven = false
    mutating func requireMotion() { timeDriven = true }

    mutating func invalidate() {
        if observed { changedSinceObservation = true }
        observed = false
    }
    mutating func change(_ range: ClosedRange<Double>) {
        invalidate()
        if let p = pending {
            pending = min(range.lowerBound,p.lowerBound)...max(range.upperBound,p.upperBound)
        } else { pending = range }
    }
    var needsSequence: Bool {
        guard let pending, pending.upperBound > pending.lowerBound else { return false }
        return timeDriven || accents.contains { $0 > pending.lowerBound && $0 < pending.upperBound }
    }
    private var accents = Set<Double>()
    private var fadeOut = Set<Double>()
    private var fadeIn = Set<Double>()
    mutating func markOpacity(_ points: [(Double,Double)]) {
        for (a,b) in zip(points,points.dropFirst()) where a.0.isFinite && b.0.isFinite && a.0 < b.0 {
            if a.1 > 1 && b.1 <= 1 && fadeOut.count < 256 { fadeOut.insert(b.0) }
            if a.1 <= 1 && b.1 > 1 && fadeIn.count < 256 { fadeIn.insert(a.0) }
        }
    }
    private var previousTimes = [Double]()
    mutating func mark(_ times: [Double]) {
        for time in times where time.isFinite && accents.count < 512 { accents.insert(time) }
    }
    mutating func inspect(times: [Double] = []) {
        proofTimes = times
        timeDriven = false
        accents.removeAll(keepingCapacity: true)
        fadeIn.removeAll(keepingCapacity: true)
        fadeOut.removeAll(keepingCapacity: true)
        if changedSinceObservation { revisited = true }
        changedSinceObservation = false
        observed = true
        pending = nil
    }
    mutating func sampled(_ range: ClosedRange<Double>, times: [Double] = []) {
        previousTimes = times
        samples += 1
        last = range
        inspect(times: times)
    }
    func times(in range: ClosedRange<Double>, fps: Double) -> [Double] {
        let rate = max(1, fps)
        let low = range.lowerBound, high = range.upperBound
        if last == range && !previousTimes.isEmpty { return previousTimes }
        let base = Array(Set((0...6).map { index -> Double in
            let t = low + (high-low) * Double(index) / 6
            return min(high,max(low,(t * rate).rounded() / rate))
        })).sorted()
        // Preserve the overview. Spend the eighth slot on a short handoff or isolated key.
        let keys = accents.filter { range.contains($0) }.sorted()
        guard !keys.isEmpty, high > low else { return base }
        var extra: Double?
        var best = 0.0
        func consider(_ t: Double, weight: Double) {
            let sample = min(high,max(low,(t * rate).rounded() / rate))
            let gap = base.map { abs($0 - sample) }.min() ?? 0
            guard gap * rate > 0.49, gap * weight > best else { return }
            best = gap * weight
            extra = sample
        }
        for k in keys { consider(k, weight: 1) }
        for (a,b) in zip(keys,keys.dropFirst()) where b-a >= 1.5/rate && b-a <= 0.45 {
            consider((a+b)/2, weight: 3)
        }
        // A fade-out followed by a later fade-in can leave an empty card.
        // Prefer a frame inside that gap to a nearby point on either fade.
        let arrivals = fadeIn.filter { range.contains($0) }.sorted()
        for end in fadeOut.filter({ range.contains($0) }).sorted() {
            guard let start = arrivals.first(where: { $0 >= end }), start-end <= 0.65,
                  !base.contains(where: { $0 >= end && $0 <= start }) else { continue }
            let inside = ((end+start)*0.5*rate).rounded()/rate
            if inside >= end && inside <= start { return (base + [inside]).sorted() }
        }
        guard let extra else { return base }
        return (base + [extra]).sorted()
    }
    // An optional footer rides on the existing response. It never triggers a new provider call.
    func finish(_ message: String) -> (text: String, evidence: String?) {
        let clean = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let marker = clean.range(of: "[[take ", options: .backwards) else { return (message,nil) }
        let footer = clean[marker.lowerBound...]
        guard footer.hasPrefix("[[take "), footer.hasSuffix("]]") else { return (message,nil) }
        let body = String(clean[..<marker.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
        let text = body.isEmpty ? "No summary returned." : body
        let words = footer.dropFirst(7).dropLast(2).split(separator: " ").map(String.init)
        guard observed, words.count == 3, let subject = Subject(rawValue: words[0]),
              let finding = Finding(rawValue: words[1]), ["keep","revise","uncertain"].contains(words[2])
        else { return (text,nil) }
        return (text,[subject.rawValue,finding.rawValue,words[2],revisited ? "rechecked" : "single"].joined(separator:"/"))
    }
}
