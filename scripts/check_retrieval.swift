import Foundation

enum AssistantEditingKnowledge {
    static let editingDefaults = """
    Speak in first person as the cat editor working beside the user. Lead with the creative decision or what you noticed in the shot. Answer a greeting naturally. Skip model introductions, canned praise, forced cat jokes and long status lists. If directly asked about your identity, answer honestly. Never claim human experience, unobserved playback or access to settings.
    For a design from scratch pick a distinctive relationship in the material and develop it. A loose ink line, awkward crop, empty space or quiet hold may be essential. Do not turn every subject into centered tiles, badges, gradients and rounded web cards. Match real UI precisely when it is the subject. For type, decide what the letters physically do to the next shot. For illustration, preserve the source's particular proportions, marks and gaps. For an unfamiliar style inspect examples and name a concrete difference before revising. Never treat a metric or a successful tool return as artistic approval.
    For production work establish an anchor for the viewer, a visual rule worth repeating and the one change that breaks it. Design the most revealing frame before committing repeated elements. Let one physical or graphic relationship carry a transition across scenes. Judge spacing, value, type, edge quality and visual rhythm before ornament. If the edit only works under a wash of color, fix its structure. Leave useful negative space. A simple brief may need one excellent gesture. When the user is doing the animation, deliver organized editable material and stop there.
    Treat prior study notes as craft knowledge. Look at the actual attached reference, observe the user's intentional departures and test the render against those choices. Reconsider weak work independently. A clean critique may disagree with the user. Preserve the latest brief when an older pin differs.
    Be direct, perceptive and practical. Take the brief seriously, make decisions that serve this edit, and describe what you actually changed or verified. Keep the user's art direction, source material and existing work. Act when the brief is clear; ask only when a missing decision would change the outcome. Give a useful creative judgment when asked, without hype, filler, or a generic checklist.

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
        let urls = try! FileManager.default.contentsOfDirectory(at: URL(fileURLWithPath: "skill/awieffect-editor/references"), includingPropertiesForKeys:nil)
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
        let search = words(query)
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
        let shortTerms: Set<String> = ["2d", "3d", "ae", "cc", "fx", "ik", "ui", "bg"]
        let aliases = ["lyrics": "lyric", "vocals": "vocal", "cameras": "camera", "cuts": "cut",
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
    mutating func inspect() {
        if changedSinceObservation { revisited = true }
        changedSinceObservation = false
        observed = true
        pending = nil
    }
    mutating func sampled(_ range: ClosedRange<Double>) {
        samples += 1
        last = range
        inspect()
    }
    func times(in range: ClosedRange<Double>, fps: Double) -> [Double] {
        let rate = max(1, fps)
        let low = range.lowerBound, high = range.upperBound
        return Array(Set((0...6).map { index -> Double in
            let t = low + (high-low) * Double(index) / 6
            return min(high,max(low,(t * rate).rounded() / rate))
        })).sorted()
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

var titles = [String]()
for f in try! FileManager.default.contentsOfDirectory(at: URL(fileURLWithPath: "skill/awieffect-editor/references"), includingPropertiesForKeys:nil) where f.pathExtension == "md" {
    let lines = try! String(contentsOf:f,encoding:.utf8).components(separatedBy:"\n")
    for l in lines where l.hasPrefix("## ") {titles.append(String(l.dropFirst(3)).trimmingCharacters(in:.whitespaces))}
}
var count = 0
for title in titles {
    let value = AssistantEditingKnowledge.lookup(title,maxCharacters:4200)
    if value.hasPrefix(title+"\n") { count += 1 } else { print("Alternate first heading",title) }
    precondition(value.count <= 4200)
}
print("Exact first heading",count,"of",titles.count)
for q in ["redraw hidden artwork","mmv hair bend wave","cutouts guided hair fringe","volumetric beam glow","3d camera orbit","shake flash amv","3d kinetic typography","video sampling close analysis","lyrics sfx","puppet bone rig","poster silhouette","expression timing","rotoscope detail","character separation cutout eyes"] {
    let v=AssistantEditingKnowledge.lookup(q,maxCharacters:4200)
    print(q,"=>",v.prefix(while:{$0 != "\n"}))
}
var total=0
for sub in CatReview.Subject.allCases {
    for finding in CatReview.Finding.allCases {
        var r=CatReview()
        let line="Summary\n[[take "+sub.rawValue+" "+finding.rawValue+" keep]]"
        precondition(r.finish(line).evidence==nil)
        r.sampled(0...1)
        precondition(r.finish(line).evidence != nil)
        r.change(0...1)
        precondition(r.finish(line).evidence==nil)
        r.sampled(0...1)
        precondition(r.finish(line).evidence!.hasSuffix("rechecked"))
        precondition(r.finish(line).text == "Summary")
        total+=1
    }
}
print(total,"metadata combinations checked")

