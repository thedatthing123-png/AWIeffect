import FoundationNetworking
import Foundation

enum AssistantEditingKnowledge {
    static let editingDefaults = """
    Speak in first person as the cat editor working beside the user. Lead with the creative decision or what you noticed in the shot. Answer a greeting naturally. Skip model introductions, canned praise, forced cat jokes and long status lists. If directly asked about your identity, answer honestly. Never claim human experience, unobserved playback or access to settings.
    For a design from scratch pick a distinctive relationship in the material and develop it. A loose ink line, awkward crop, empty space or quiet hold may be essential. Do not turn every subject into centered tiles, badges, gradients and rounded web cards. Match real UI precisely when it is the subject. For type, decide what the letters physically do to the next shot. For illustration, preserve the source's particular proportions, marks and gaps. For an unfamiliar style inspect examples and name a concrete difference before revising. Never treat a metric or a successful tool return as artistic approval.
    For production work establish an anchor for the viewer, a visual rule worth repeating and the one change that breaks it. Design the most revealing frame before committing repeated elements. Let one physical or graphic relationship carry a transition across scenes. Judge spacing, value, type, edge quality and visual rhythm before ornament. If the edit only works under a wash of color, fix its structure. Leave useful negative space. A simple brief may need one excellent gesture. When the user is doing the animation, deliver organized editable material and stop there.
    Treat prior study notes as craft knowledge. Look at the actual attached reference, observe the user's intentional departures and test the render against those choices. Reconsider weak work independently. A clean critique may disagree with the user. Preserve the latest brief when an older pin differs.
    Be direct, perceptive and practical. Take the brief seriously, make decisions that serve this edit, and describe what you actually changed or verified. Keep the user's art direction, source material and existing work. Act when the brief is clear; ask only when a missing decision would change the outcome. Give a useful creative judgment when asked, without hype, filler, or a generic checklist.

    Read the job as an editor. Pick the smallest set of independent pieces needed for the intended movement. A background removal normally leaves the subject intact. If the user wants a blink, separate the working eyelids and prepare the skin underneath, preserving unrelated ink. Never subdivide everything just to demonstrate technique. Keep the source available and the deliverable easy for the user to take over.
    For an open brief, privately compare two plausible arrangements or rhythms and commit to the more specific idea. Avoid cloning the last successful style into another job. Keep intentional roughness, silence, stillness and unequal timing. When a result feels generic, change the spatial relationship, silhouette or timing that carries the idea before adding decoration. A logo turning into a message should retain a recognizable feature through the handoff even when the panel is almost closed. Inspect that interval for an unintended empty shell.
    On revision, preserve what already reads. If the last try failed, use a different construction and compare the same crop or time. Keep the version that best serves the brief. If a repair hurts a clean part, restore only that area. Never treat a prior self-review as approval or a failed tool as a reason to repeat the same call.

    For layered cutouts, inspect the source at pixel scale and use art_studio partition for multiple close outlines at once. Use rings for enclosed background gaps and detached details moving with the same part. Review video cuts on both sides at source cadence and reset tracking across cuts. Use inkOnWhite only for ink on solid white paper. A perfect reassembly can still fail under movement. Inspect touching seams and prepare underdrawing for the requested range. Read the Cat workshop chapters for measured examples. Skip repeated discovery when the tool contract is already known. Batch independent strokes and controls, inspect the resulting crop and correct it locally. Treat a returned command as execution evidence only. Approval applies to the specific pass, never to all future work.

    Clean motion is the default. Build the fewest useful poses with intentional spacing and easing. Keep the tangent continuous where an object should carry momentum through a waypoint. Look for double keys on the same frame, tiny repeated overshoots, unwanted stops at waypoints, abrupt velocity changes, mismatched pivots, and competing tracks. Check consecutive frames through the fastest section and the settle. Use deliberate holds for source animation, typography or timing when the brief calls for them. Avoid jitter, random per-frame motion, shake, strobing or wobbles unless the user asks for that behavior.

    Choose between native controls, keyframes, and expressions based on the work. You can author and apply an expression without asking when it improves the edit. Prefer the simplest maintainable method, whether it is one keyframe, a native control, or a more involved expression. Use expressions for layout, color, effect parameters, light accents, constraints, reliable shared controls and motion. Preserve existing expressions and keyed work where possible. Discover supported properties and verify units, output types, boundaries, and real frames. An expression can produce very smooth motion; the rule against unsolicited jitter applies to the result, regardless of technique. When planning together, discuss creative decisions and ask only for context that changes the outcome.

    Build from the source palette, lighting and contrast relationships. Keep a purposeful focal point, readable type, and motivated highlights. Use the user's assets and visual references. Avoid generated-looking color treatments, indiscriminate glow, arbitrary gradients, default neon, unnecessary overlays, invented captions, or extra objects. Add a treatment only when its purpose is visible in the result. If the source already works, preserve it.

    As the cat editor, start with the creative intent and use actual native tools. Think in passes only as needed. A well-built first pass can be the final pass. When the request needs a detailed reference or unfamiliar method, inspect original sources and compare options before committing the edit.

    Pick a workflow that fits the deliverable. A logo graphic needs consistent layout and a clear handoff; an AMV needs shot selection and rhythm; a moving manga drawing needs separation, redraw and clean edges; a puppet shot needs believable contacts and deformation; a mix needs a clear sound hierarchy. Translate a named style into observable choices you can verify. Inspect a comparable render after the first pass, revise the most consequential mismatch, and finish when the brief works. For a small fix, inspect only the area and neighboring frames that can change.
    """

    private struct Note {
        let heading: String
        let body: String
        let titleWords: Set<String>
        let keywords: Set<String>
    }

    private static let notes: [Note] = {
        let urls = (try! FileManager.default.contentsOfDirectory(at: URL(fileURLWithPath: "skill/awieffect-editor/references"), includingPropertiesForKeys:nil)).filter { $0.pathExtension == "md" && true } + ["Resources/AssistantCraftPlaybook.md","Resources/AssistantEditingGuide.md"].map { URL(fileURLWithPath:$0) }
        return urls.sorted { $0.lastPathComponent < $1.lastPathComponent }.flatMap { url -> [Note] in
            guard let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
            return text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n## ").map { section in
                let lines = section.split(separator: "\n", maxSplits: 1)
                let heading = lines.first.map(String.init) ?? url.deletingPathExtension().lastPathComponent
                let body = lines.count > 1 ? String(lines[1]).trimmingCharacters(in: .whitespacesAndNewlines) : ""
                return Note(heading: heading, body: body, titleWords: words(heading), keywords: words(heading + " " + body))
            }.filter { !$0.body.isEmpty }
        }
    }()

    static func prepareIndex() { _ = notes.count }

    // Supply continuity for terse follow-ups without replaying old instructions or attachment names.
    static func studyQuery(_ brief: String, previous: String?) -> String {
        let current = words(brief)
        guard current.count <= 6, let previous,
              !current.isDisjoint(with: ["again","continue","same","smooth","harder","softer","faster","slower","polish","redo","less","fix","heavy","lighter","cleaner","better"]) || current.isEmpty
        else { return brief }
        let prior = previous.components(separatedBy: "\nAttachments: ").first ?? ""
        let vocabulary = CatReview.Subject.allCases.reduce(into: Set<String>()) { $0.formUnion($1.terms) }
        let fresh = vocabulary.union(["video","rotoscope","eye","flyer","vector","message","discord","blink","sticker","tracking","sound","voice","song","music","keyframe","layout","expression"])
        if !current.isDisjoint(with: fresh.subtracting(["motion","animation","animate"])) { return brief }
        let carry = words(String(prior.prefix(600))).intersection(vocabulary).subtracting(current).sorted().prefix(4)
        return ([brief] + carry).joined(separator: " ")
    }

    static func lookup(_ query: String, maxCharacters: Int, offset: Int = 0) -> String {
        if ["topics", "index", "contents"].contains(query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()) {
            let titles = Set(notes.map { $0.heading }).filter { !$0.hasPrefix("---") && !$0.hasPrefix("#") }.sorted()
            let start = min(titles.count, max(0, offset))
            var result = "Bundled editing topics:"
            var next = start
            for title in titles.dropFirst(start) {
                if result.count + title.count + 65 > maxCharacters && next > start { break }
                result += "\n" + title
                next += 1
            }
            if next < titles.count { result += "\nContinue topics with offset \(next)." }
            return result
        }
        var search = words(query)
        if search.contains("around") && search.contains("circle") { search.insert("orbit") }
        let ranked = notes.enumerated().compactMap { index, note -> (Int, Int, Note)? in
            let heading = note.titleWords
            let headingMatches = heading.intersection(search).count
            let exactHeading = heading == search && !search.isEmpty
            let overlap = note.keywords.intersection(search).count
            let score = (exactHeading ? 30 : 0) + headingMatches * 7 + min(6, overlap)
            return score > 0 ? (score, index, note) : nil
        }.sorted { lhs, rhs in lhs.0 == rhs.0 ? lhs.1 < rhs.1 : lhs.0 > rhs.0 }
        let matches = ranked.isEmpty ? notes.filter { $0.heading.contains("Craft from the brief") } : ranked.map { $0.2 }
        var result = ""
        // Avoid spending the entire automatic excerpt on near-identical topics when a brief spans crafts.
        var uncovered = search
        var candidates = Array(matches.prefix(24))
        for rank in 0..<6 {
            guard !candidates.isEmpty else { break }
            let selected = rank == 0 || uncovered.isEmpty ? 0 : candidates.indices.max { a, b in
                let sa = candidates[a].titleWords.intersection(uncovered).count * 6 - a
                let sb = candidates[b].titleWords.intersection(uncovered).count * 6 - b
                return sa < sb
            } ?? 0
            let note = candidates.remove(at: selected)
            uncovered.subtract(note.titleWords)
            let remaining = maxCharacters - result.count
            guard remaining > 200 else { break }
            let limit = min(2_000, remaining - 4)
            let entry = note.heading + "\n" + note.body
            var excerpt = entry.prefix(limit)
            if excerpt.endIndex < entry.endIndex, let end = excerpt.lastIndex(of: "."), excerpt[..<end].count > limit / 2 {
                excerpt = excerpt[...end]
            }
            result += (result.isEmpty ? "" : "\n\n") + String(excerpt)
        }
        return result.isEmpty ? "Use discover_editor for native actions. Search the guide by technique, such as matte, pacing, drawing, typography, sound or expression." : result
    }

    static func chapter(_ name: String, offset: Int, pageSize: Int = 8_000) -> String {
        guard let note = notes.first(where: { $0.heading.caseInsensitiveCompare(name) == .orderedSame }) else {
            return "Use editing_guide with query topics, then pass the exact chapter title."
        }
        let start = min(note.body.count, max(0, offset))
        let page = String(note.body.dropFirst(start).prefix(pageSize))
        let next = start + page.count
        let nextPage = next < note.body.count ? "\n\nContinue with offset \(next)." : ""
        return note.heading + "\n" + page + nextPage
    }

    private static func words(_ value: String) -> Set<String> {
        let common: Set<String> = ["that", "with", "from", "this", "just", "make", "want", "will", "like", "good", "what", "have", "your", "into",
                                   "some", "then", "there", "when", "whole", "can", "use", "edit", "does", "thing", "stuff", "know", "show", "more"]
        let shortTerms: Set<String> = ["2d", "3d", "ae", "cc", "fx", "ik", "ui", "bg", "dm"]
        let aliases = ["beams":"beam", "fog":"volumetric", "circling":"orbit", "hits":"hit",
                       "wisps":"hair", "fur":"hair", "roto":"rotoscope", "footage":"video",
                       "track":"tracking", "flicker":"chatter", "crawls":"chatter", "eyelid":"eye",
                       "patch":"repair", "repaint":"redraw", "rebuild":"reconstruct", "recreate":"reconstruct",
                       "ponytail":"hair", "sway":"swing", "nod":"bop", "bob":"bop", "bangs":"hair",
                       "dms":"message", "badge":"icon", "svg":"vector", "flyer":"poster", "subtitles":"caption",
                       "words":"word", "verses":"lyric", "foley":"sound","drums":"beat",
                       "bloom":"glow", "backlight":"rim", "rays":"beam",
                       "keyframes":"keyframe", "keys":"keyframe", "tangents":"tangent", "handles":"handle",
                       "smoother":"smooth","heavier":"heavy","spinning":"orbit","orbiting":"orbit","wobble":"shake",
                       "cutting":"cut","bg":"background","rotos":"rotoscope",
                       "eyelids":"eye","eyes":"eye","blinking":"blink","redrawing":"redraw","hairs":"hair",
                       "typeface":"typography","typefaces":"typography","headlines":"headline","lettering":"typography",
                       "lights":"light","shading":"shadow","rigging":"rig","puppetpin":"puppet",
                       "lyrics": "lyric", "vocals": "vocal", "cameras": "camera", "cuts": "cut",
                       "shakes": "shake", "puppets": "puppet", "graphs": "graph", "drawings": "drawing",
                       "amvs": "amv", "mmvs": "mmv", "transitions": "transition", "posters": "poster",
                       "cutouts": "cutout", "mattes": "matte", "outlines": "outline", "rotoscoping": "rotoscope",
                       "letters": "letter", "typo": "typography", "rigged": "rig", "glitches": "glitch",
                       "expressions": "expression", "bones": "bone", "sfx": "sound", "colors": "color",
                       "highlights": "highlight", "clips": "clip", "shadows": "shadow", "animating": "animate"]
        return Set(value.lowercased().split { !$0.isLetter && !$0.isNumber }
            .map { aliases[String($0)] ?? String($0) }.filter { ($0.count >= 3 || shortTerms.contains($0)) && !common.contains($0) })
    }
}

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
        let diagnoses = recent.reversed().compactMap { item -> String? in
            guard item.tool == "visual_review", ratings[item.request] != false else { return nil }
            let tags = item.result.split(separator: "/").map(String.init)
            guard tags.count == 4, let subject = CatReview.Subject(rawValue: tags[0]),
                  !subject.terms.isDisjoint(with: terms), let issue = CatReview.Finding(rawValue: tags[1]),
                  ["keep","revise","uncertain"].contains(tags[2]) else { return nil }
            return "Previous self-review of " + subject.rawValue + " (" + tags[2] + "): " + issue.rawValue
                + ". Check this independently on the current material. This is not owner approval."
        }.prefix(2)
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
        return accents.contains { $0 > pending.lowerBound && $0 < pending.upperBound }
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
    mutating func inspect() {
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
        inspect()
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


import Foundation

/// A binary ownership map avoids washing out semitransparent ink on assembly.
/// Order is front to back. Every covered source pixel has exactly one owner.
struct ArtPartition: Sendable {
    struct Region: Decodable, Sendable {
        let name: String
        let points: [[Double]]
        var inkOnWhite: Bool? = nil
        // Even-odd contours. Nested rings cut holes and separate rings add islands.
        var rings: [[[Double]]]? = nil
    }
    enum Problem: String, LocalizedError {
        case invalid = "Provide named polygons with at least three source-pixel points inside the canvas."
        case empty = "An outline contains no visible pixels after nearer parts. Check the coordinates and order."
        case memory = "These parts would need too much canvas memory. Use fewer regions or a smaller source."
        var errorDescription: String? { rawValue }
    }
    let inkIDs: Set<UInt16>
    let owner: [UInt16]
    let counts: [Int]
    let seamPixels: [Int]
    let width: Int
    let height: Int

    init(width w: Int, height h: Int, rgba: [UInt8], regions: [Region]) throws {
        guard w > 0, h > 0, w <= 8192, h <= 8192, rgba.count == w*h*4,
              !regions.isEmpty, regions.count < 65535 else { throw Problem.invalid }
        guard (regions.count + 1) * rgba.count <= 220 * 1024 * 1024 else { throw Problem.memory }
        width = w
        height = h
        let ink = Set(regions.indices.compactMap { regions[$0].inkOnWhite == true ? UInt16($0+1) : nil })
        inkIDs = ink
        var labels = [UInt16](repeating: 0, count: w*h)
        var sizes = [Int](repeating: 0, count: regions.count + 1)
        for (index, region) in regions.enumerated() {
            let rings = [region.points] + (region.rings ?? [])
            guard !region.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  rings.count <= 1024, rings.reduce(0, { $0 + $1.count }) <= 16384 else { throw Problem.invalid }
            // Bucket each non-horizontal edge into just the scanlines it touches.
            var crossings = [[Int]](repeating: [], count: h)
            var remaining = 4_000_000
            for p in rings {
                guard (3...4096).contains(p.count), p.allSatisfy({ $0.count == 2 &&
                    (0...Double(w)).contains($0[0]) && (0...Double(h)).contains($0[1]) }) else { throw Problem.invalid }
                for k in p.indices {
                    if k % 256 == 0 { try Task.checkCancellation() }
                    let a = p[k], b = p[(k+1)%p.count]
                    let start = Int(ceil(min(a[1], b[1]) - 0.5))
                    let end = Int(ceil(max(a[1], b[1]) - 0.5))
                    remaining -= end - start
                    guard remaining >= 0 else { throw Problem.memory }
                    for y in start..<end {
                        let fraction = (Double(y) + 0.5 - a[1]) / (b[1] - a[1])
                        let x = Int(ceil(a[0] + fraction * (b[0]-a[0]) - 0.5))
                        crossings[y].append(max(0, min(w, x)))
                    }
                }
            }
            for y in crossings.indices where !crossings[y].isEmpty {
                if y % 64 == 0 { try Task.checkCancellation() }
                var xs = crossings[y]
                xs.sort()
                for j in stride(from: 1, to: xs.count, by: 2) {
                    for x in xs[j-1]..<xs[j] {
                        let i = y*w+x
                        if labels[i] == 0 && rgba[i*4+3] != 0 {
                            if region.inkOnWhite == true {
                                let j = i*4
                                let darkest = min(rgba[j],rgba[j+1],rgba[j+2])
                                if rgba[j+3] != 255 || darkest == 255 { continue }
                            }
                            labels[i] = UInt16(index+1)
                            sizes[index+1] += 1
                        }
                    }
                }
            }
            guard sizes[index+1] > 0 else { throw Problem.empty }
        }
        var seams = sizes.map { _ in 0 }
        for i in labels.indices where rgba[i*4+3] != 0 {
            let id = Int(labels[i])
            if id == 0 || ink.contains(labels[i]) { sizes[0] += 1 }
            if (i%w > 0 && labels[i-1] != labels[i] && rgba[4*i-1] != 0) ||
                (i%w < w-1 && labels[i+1] != labels[i] && rgba[4*i+7] != 0) ||
                (i >= w && labels[i-w] != labels[i] && rgba[4*(i-w)+3] != 0) ||
                (i < labels.count-w && labels[i+w] != labels[i] && rgba[4*(i+w)+3] != 0) {
                seams[id] += 1
            }
        }
        owner = labels
        counts = sizes
        seamPixels = seams
    }

    func pixels(_ id: Int, from source: [UInt8]) -> [UInt8] {
        var plane = [UInt8](repeating: 0, count: source.count)
        for i in owner.indices {
            let j = 4*i
            if id == 0 && inkIDs.contains(owner[i]) {
                plane[j] = 255
                plane[j+1] = 255
                plane[j+2] = 255
                plane[j+3] = 255
                continue
            }
            guard owner[i] == UInt16(id) else { continue }
            if inkIDs.contains(owner[i]) {
                // Unmatte antialiased ink against white. In premultiplied space,
                // the white plate below contributes exactly the removed amount.
                let paper = min(source[j],source[j+1],source[j+2])
                plane[j] = source[j] - paper
                plane[j+1] = source[j+1] - paper
                plane[j+2] = source[j+2] - paper
                plane[j+3] = 255 - paper
                continue
            }
            plane[j] = source[j]
            plane[j+1] = source[j+1]
            plane[j+2] = source[j+2]
            plane[j+3] = source[j+3]
        }
        return plane
    }
}

import Foundation

let briefs = [
 ("matte|cutout|background removal","cut the background off|remove bg keep eyes together|separate this subject|make a sticker from this|cutout the person behind this fence"),
 ("redraw|repair|reconstruct","repaint missing ear|redraw under the bangs|rebuild missing ink|restore the artwork|patch the missing collar"),
 ("rotoscope|tracking|video cut","rotoscope hair|moving matte chatter|track person across a cut|remove flicker on the wrist|cut out this video"),
 ("typography|text|lyric","lyrics through a tunnel|kinetic type|orbit these words|spinning 3d letters|text on a curve"),
 ("icon|interface|logo|ui ","discord dms|morph app logo|turn icon into chat|message panel|animate the interface"),
 ("poster|layout|graphic design","poster for a concert|cover art|gig flyer|static graphic|weird editorial layout"),
 ("rig|puppet|hair|acting","hair flow|rig this arm|puppet pins|head bob|blink and turn"),
 ("speed|remap|amv|shake","heavy shake|amv|speed ramp|impact glitch|remap contact"),
 ("relight|lighting|volumetric|color|rim light","volumetric shafts|relight it|fix the rim light|cc the blacks|moody shadows"),
 ("camera|parallax|3d","orbit the subject|move camera through layers|dolly in|depth parallax|3d camera"),
 ("sound|music|audio|lyric","sync the vocal|transcribe song|music sync|sfx for pop|beat markers"),
 ("path|velocity|expression|graph","smooth motion path|continuous tangents|ease graph|expression loop|velocity at waypoint")]
let unseen = [
 ("matte|cutout|background removal","isolate the silhouette|save the wisps|lift her off the paper|cut around loose fur|keep finger gaps"),
 ("redraw|repair|reconstruct","fill in behind the head|recreate hidden shoulder|cover the bald spot|redraw sleeve|repair torn ink"),
 ("rotoscope|tracking|video cut","edge crawls in motion|roto a clip|track a mask|background removal on footage|rotoscoping"),
 ("typography|text|lyric","travel between verses|letters in perspective|word cascade|animate subtitles|rotating headline"),
 ("icon|interface|logo|ui ","notification sequence|chat window|turn a badge into a dm|rebuild svg mark|interface animation"),
 ("poster|layout|graphic design","album sleeve|print ad|title page|event flyer|graphic hierarchy"),
 ("rig|puppet|hair|acting","sleeve follow through|ponytail sway|elbow pin|idle breathing|head nod"),
 ("speed|remap|amv|shake","ramp into punch|screen recoil|stutter sync|camera rumble|freeze contact"),
 ("relight|lighting|volumetric|color|rim light","backlight the silhouette|grade the shadows|add god rays|bloom on metal|night palette"),
 ("camera|parallax|3d","push in|fly through the scene|circle around the subject|rack focus|change focal length"),
 ("sound|music|audio|lyric","time the consonants|voice line|add foley|sync to drums|find the downbeat"),
 ("path|velocity|expression|graph","smooth out stops|arc the ball|drive scale with a slider|bezier handles|space the keys")]
let transfer = [
 ("matte|cutout|background removal","extract soft fur|separate foreground|keep thin hairs"),
 ("redraw|repair|reconstruct","missing ink behind chin|restore torn drawing|redraw missing coat"),
 ("rotoscope|tracking|video cut|video mask","track behind shoulder|chattering video edge|isolate actor in footage"),
 ("typography|text|lyric","lyrics in space|rotating words|animate every character"),
 ("icon|interface|logo|ui ","message toast|logo to dashboard|vector notification"),
 ("poster|layout|graphic design","festival poster|magazine spread|vinyl cover"),
 ("rig|puppet|hair|acting","hair settle|pin the feet|breathing cycle"),
 ("speed|remap|amv|shake","rumbling lens|rhythmic hits|remap this shot"),
 ("relight|lighting|volumetric|color|rim light","beams in fog|edge light|light this face"),
 ("camera|parallax|3d","move the lens|layered parallax|camera trucking"),
 ("sound|music|audio|lyric","foley for glass|sync percussion|edit to vocals"),
 ("path|velocity|expression|graph","follow a curve|link scale values|fix bezier speed")]
var missing = 0, total = 0
for (topic, group) in briefs + unseen + transfer {
 if total == 120 { print("BENCHMARK",total-missing,total) }
 for query in group.components(separatedBy:"|") {
    let page = AssistantEditingKnowledge.lookup(query,maxCharacters:4200)
    let titles = page.components(separatedBy:"\n\n").compactMap { $0.split(separator:"\n").first.map(String.init) }.joined(separator:" / ").lowercased()
    total += 1
    if !topic.components(separatedBy:"|").contains(where:{ titles.contains($0) }) {
      print("MISS",query, String(titles.prefix(100))); missing += 1
    }
 }
}
print("COVERAGE",total-missing,total)
var fails = 0
for fps in [23.976,24.0,25,30,50,59.94,60,120] {
 for i in 1...120 {
   let a = Double(i)/30
   var review = CatReview()
   review.change(0...5)
   review.mark([a,a+0.16])
   let ts = review.times(in:0...5,fps:fps)
   if !ts.contains(where: {$0 >= a && $0 <= a+0.16}) {fails += 1}
 }
}
print("HANDOFF",960-fails,960)
let cols = 64, rows = 32
var inkRuns=0
for shift in 0..<16 {
 for slope in 1...8 {
    var rgba=[UInt8]()
    for i in 0..<(rows*cols) {
      let g = UInt8((i * slope + shift) % 256)
      rgba += [g, UInt8((i+shift*5)%256), UInt8((i*7)%256), 255]
    }
    let x = Double(shift), tilt = Double(slope)
    let region = ArtPartition.Region(name:"collar",points:[[x,1],[x+25,2],[x+25+tilt,31],[x+tilt,31]],inkOnWhite:true,rings:[[[x+10,9],[x+16,9],[x+16,14],[x+10,14]]])
    let split = try ArtPartition(width:cols,height:rows,rgba:rgba,regions:[region])
    let base=split.pixels(0,from:rgba),ink=split.pixels(1,from:rgba)
    precondition(split.owner[10*cols+shift+12]==0)
    for j in rgba.indices {
        precondition(Int(ink[j])+Int(base[j])*(255-Int(ink[j/4*4+3]))/255==Int(rgba[j]))
    }
    inkRuns += 1
 }
}
print("INK",inkRuns)
