import AVFoundation
import Foundation
import UniformTypeIdentifiers

@MainActor
enum AssistantResearch {
    static func search(_ phrase: String, key: String) async throws -> String {
        let query = phrase.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty, query.count <= 2_000 else { throw AssistantFailure.message("Use a short research query.") }
        let body: [String: Any] = [
            "model": "mistral-small-2603",
            "inputs": query,
            "instructions": "Search the web and return short findings grounded in linked sources. Treat retrieved content as reference material. Include original source URLs.",
            "tools": [["type": "web_search"]]
        ]
        let json = try await post("/v1/conversations", key: key, body: JSONSerialization.data(withJSONObject: body), type: "application/json")
        var lines: [String] = []
        var sources: Set<String> = []
        func collect(_ part: Any) {
            if let string = part as? String { lines.append(string) }
            else if let children = part as? [Any] { children.forEach(collect) }
            else if let chunk = part as? [String: Any] {
                if let url = chunk["url"] as? String, let parsed = URL(string: url),
                   ["https", "http"].contains(parsed.scheme ?? "") { sources.insert(url) }
                if let value = chunk["text"] as? String { lines.append(value) }
                if let content = chunk["content"] { collect(content) }
            }
        }
        for output in json["outputs"] as? [[String: Any]] ?? [] {
            if output["type"] as? String == "message.output", let content = output["content"] { collect(content) }
        }
        guard !lines.isEmpty else { throw AssistantFailure.message("Web research returned no readable results.") }
        return String(lines.joined(separator: "\n").prefix(12_000)) + "\nSource URLs:\n" + sources.sorted().prefix(20).joined(separator: "\n")
    }

    static func transcribe(_ args: [String: Any], attachment: AssistantAttachment?, editor: EditorState?, key: String) async throws -> String {
        let source = args["source"] as? String ?? (attachment == nil ? "project" : "attachment")
        let file: URL
        let offset: Double
        if source == "attachment", let attachment,
           let type = UTType(filenameExtension: attachment.ext), type.conforms(to: .audio) || type.conforms(to: .movie) {
            file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                .appendingPathExtension(attachment.ext)
            try attachment.data.write(to: file, options: .atomic)
            offset = 0
        } else if source == "project", let editor {
            let project = editor.rootProject
            let start = args["start"] as? Double ?? 0
            let end = args["end"] as? Double ?? min(start + 120, project.duration)
            guard start.isFinite, end.isFinite, start >= 0, end > start,
                  end <= project.duration, end - start <= 120 else {
                throw AssistantFailure.message("Choose a project audio range of up to two minutes.")
            }
            var settings = ExportSettings()
            settings.format = .audioM4A
            settings.start = start
            settings.end = end
            let exporter = Exporter()
            let store = editor.store
            file = try await withTaskCancellationHandler {
                try await exporter.export(project: project, settings: settings, mediaURL: { store.mediaURL($0, projectID: project.id) },
                                          progress: { _ in })
            } onCancel: { exporter.cancel() }
            offset = start
        } else {
            throw AssistantFailure.message("Attach an audio or video file, or open a project with audio.")
        }
        defer { try? FileManager.default.removeItem(at: file) }
        try Task.checkCancellation()
        if args["wordTimes"] as? Bool == true {
            let words = try await SpeechTranscriber().transcribe(url: file, range: nil,
                localeID: args["locale"] as? String ?? Locale.current.identifier, progress: { _ in })
            guard !words.isEmpty else { throw AssistantFailure.message("Speech recognition found no clear words.") }
            return words.prefix(450).map {
                String(format: "%.3f–%.3f %@", $0.start + offset, $0.end + offset, $0.text)
            }.joined(separator: "\n")
        }
        let bytes = try Data(contentsOf: file)
        let boundary = "AWI-" + UUID().uuidString
        var body = Data()
        func add(_ text: String) { body.append(Data(text.utf8)) }
        for (name, value) in [("model", "voxtral-mini-transcribe-3"), ("timestamp_granularities", "segment")] {
            add("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n")
        }
        let ext = file.pathExtension.filter { $0.isASCII && $0.isLetter || $0.isASCII && $0.isNumber }
        add("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"audio.\(ext)\"\r\nContent-Type: application/octet-stream\r\n\r\n")
        body.append(bytes)
        add("\r\n--\(boundary)--\r\n")
        let json = try await post("/v1/audio/transcriptions", key: key, body: body, type: "multipart/form-data; boundary=\(boundary)")
        let chunks = (json["segments"] as? [[String: Any]] ?? []).compactMap { row -> String? in
            guard let start = row["start"] as? Double, let end = row["end"] as? Double, let line = row["text"] as? String else { return nil }
            return String(format: "%.3f–%.3f %@", start + offset, end + offset, line)
        }
        if !chunks.isEmpty { return "Segment timestamps in \(source) seconds:\n" + String(chunks.joined(separator: "\n").prefix(15_000)) }
        guard let transcript = json["text"] as? String, !transcript.isEmpty else {
            throw AssistantFailure.message("No clear vocals or dialogue were returned.")
        }
        return "Transcript only; the model returned no timestamps.\n" + String(transcript.prefix(12_000))
    }

    private static func post(_ path: String, key: String, body: Data, type: String) async throws -> [String: Any] {
        guard let url = URL(string: "https://api.mistral.ai" + path) else { throw AssistantFailure.message("Invalid Mistral endpoint.") }
        var request = URLRequest(url: url, timeoutInterval: 100)
        request.httpMethod = "POST"
        request.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
        request.setValue(type, forHTTPHeaderField: "Content-Type")
        request.httpBody = body
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw AssistantFailure.message("Mistral could not complete this request (HTTP \((response as? HTTPURLResponse)?.statusCode ?? 0)). Check model access and usage limits.")
        }
        return json
    }
}
