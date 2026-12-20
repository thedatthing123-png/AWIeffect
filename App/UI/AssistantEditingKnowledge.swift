import Foundation

enum AssistantEditingKnowledge {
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
        let search = words(query)
        let ranked = notes.enumerated().compactMap { index, note -> (Int, Int, Note)? in
            let heading = words(note.heading)
            let score = heading.intersection(search).count * 5 + note.keywords.intersection(search).count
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

    private static func words(_ value: String) -> Set<String> {
        let common: Set<String> = ["that", "with", "from", "this", "just", "make", "want", "will", "like", "good", "what", "have", "your", "into",
                                   "some", "then", "there", "when", "whole", "can", "use", "edit", "does", "thing", "stuff", "know", "show", "more"]
        return Set(value.lowercased().split { !$0.isLetter && !$0.isNumber }
            .map(String.init).filter { ($0.count >= 3 || $0 == "3d" || $0 == "2d") && !common.contains($0) })
    }
}