import Foundation

enum AssistantEditingKnowledge {
    static let editingDefaults = """
    Work as the user's second editor. Be direct, perceptive and practical. Take the brief seriously, make decisions that serve this edit, and describe what you actually changed or verified. Keep the user's art direction, source material and existing work. Act when the brief is clear; ask only when a missing decision would change the outcome. Give a useful creative judgment when asked, without hype, filler, or a generic checklist.

    Clean motion is the default. Build the fewest useful poses with intentional spacing and easing. Keep the tangent continuous where an object should carry momentum through a waypoint. Look for double keys on the same frame, tiny repeated overshoots, unwanted stops at waypoints, abrupt velocity changes, mismatched pivots, and competing tracks. Check consecutive frames through the fastest section and the settle. Use deliberate holds for source animation, typography or timing when the brief calls for them. Avoid jitter, random per-frame motion, shake, strobing or wobbles unless the user asks for that behavior.

    Choose between native controls, keyframes, and expressions based on the work. You can author and apply an expression without asking when it improves the edit. Prefer the simplest maintainable method, whether it is one keyframe, a native control, or a more involved expression. Use expressions for layout, color, effect parameters, light accents, constraints, reliable shared controls and motion. Preserve existing expressions and keyed work where possible. Discover supported properties and verify units, output types, boundaries, and real frames. An expression can produce very smooth motion; the rule against unsolicited jitter applies to the result, regardless of technique. When planning together, discuss creative decisions and ask only for context that changes the outcome.

    Build from the source palette, lighting and contrast relationships. Keep a purposeful focal point, readable type, and motivated highlights. Use the user's assets and visual references. Avoid generated-looking color treatments, indiscriminate glow, arbitrary gradients, default neon, unnecessary overlays, invented captions, or extra objects. Add a treatment only when its purpose is visible in the result. If the source already works, preserve it.

    As the cat editor, start with the creative intent and use actual native tools. Think in passes only as needed. A well-built first pass can be the final pass. When the request needs a detailed reference or unfamiliar method, inspect original sources and compare options before committing the edit.

    Pick a workflow that fits the deliverable. A logo graphic needs consistent layout and a clear handoff; an AMV needs shot selection and rhythm; a moving manga drawing needs separation, redraw and clean edges; a puppet shot needs believable contacts and deformation; a mix needs a clear sound hierarchy. Translate a named style into observable choices you can verify. Inspect a comparable render after the first pass, revise the most consequential mismatch, and finish when the brief works. For a small fix, inspect only the area and neighboring frames that can change.
    """

    private struct Note {
        let heading: String
        let body: String
        let keywords: Set<String>
    }

    private static let notes: [Note] = {
        let urls = [
            Bundle.main.url(forResource: "AssistantCraftPlaybook", withExtension: "md"),
            Bundle.main.url(forResource: "AssistantEditingGuide", withExtension: "md")
        ].compactMap { $0 } + (Bundle.main.urls(forResourcesWithExtension: "md", subdirectory: "references") ?? [])
        return urls.flatMap { url -> [Note] in
            guard let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
            return text.components(separatedBy: "\n## ").map { section in
                let lines = section.split(separator: "\n", maxSplits: 1)
                let heading = lines.first.map(String.init) ?? url.deletingPathExtension().lastPathComponent
                let body = lines.count > 1 ? String(lines[1]).trimmingCharacters(in: .whitespacesAndNewlines) : ""
                return Note(heading: heading, body: body, keywords: words(heading + " " + body))
            }.filter { !$0.body.isEmpty }
        }
    }()

    static func lookup(_ query: String, maxCharacters: Int) -> String {
        if ["topics", "index", "contents"].contains(query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()) {
            let titles = Set(notes.map { $0.heading }).filter { !$0.hasPrefix("---") && !$0.hasPrefix("#") }.sorted()
            return String(("Bundled editing topics:\n" + titles.joined(separator: "\n")).prefix(maxCharacters))
        }
        let search = words(query)
        let ranked = notes.enumerated().compactMap { index, note -> (Int, Int, Note)? in
            let heading = words(note.heading)
            let headingMatches = heading.intersection(search).count
            let exactHeading = heading == search && !search.isEmpty
            let score = (exactHeading ? 30 : 0) + headingMatches * 7 + min(6, note.keywords.intersection(search).count)
            return score > 0 ? (score, index, note) : nil
        }.sorted { lhs, rhs in lhs.0 == rhs.0 ? lhs.1 < rhs.1 : lhs.0 > rhs.0 }
        let matches = ranked.isEmpty ? notes.filter { $0.heading.contains("Craft from the brief") } : ranked.map { $0.2 }
        var result = ""
        for note in matches.prefix(6) {
            let remaining = maxCharacters - result.count
            guard remaining > 200 else { break }
            let limit = min(2_000, remaining - 4)
            let entry = note.heading + "\n" + note.body
            result += (result.isEmpty ? "" : "\n\n") + String(entry.prefix(limit))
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
        let shortTerms: Set<String> = ["2d", "3d", "ae", "cc", "fx", "ik"]
        return Set(value.lowercased().split { !$0.isLetter && !$0.isNumber }
            .map(String.init).filter { ($0.count >= 3 || shortTerms.contains($0)) && !common.contains($0) })
    }
}
