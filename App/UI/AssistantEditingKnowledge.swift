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
        let urls = [
            Bundle.main.url(forResource: "AssistantCraftPlaybook", withExtension: "md"),
            Bundle.main.url(forResource: "AssistantEditingGuide", withExtension: "md")
        ].compactMap { $0 } + (Bundle.main.urls(forResourcesWithExtension: "md", subdirectory: "references") ?? [])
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
