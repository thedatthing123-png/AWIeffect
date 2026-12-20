import Foundation

enum AssistantEditBatch {
    struct Step {
        let id: String
        let tool: String
        let args: [String: Any]
    }

    static func steps(_ args: [String: Any]) throws -> [Step] {
        guard let raw = args["steps"] as? [[String: Any]], !raw.isEmpty else {
            throw AssistantFailure.message("Provide an ordered, nonempty steps array.")
        }
        var ids = Set<String>()
        return try raw.enumerated().map { index, fields in
            let id = fields["id"] as? String ?? "step\(index + 1)"
            guard !id.isEmpty, id.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" }),
                  ids.insert(id).inserted, let tool = fields["tool"] as? String, !tool.isEmpty,
                  fields["args"] == nil || fields["args"] is [String: Any] else {
                throw AssistantFailure.message("Each step needs a unique ID, tool name, and optional arguments object.")
            }
            return Step(id: id, tool: tool, args: fields["args"] as? [String: Any] ?? [:])
        }
    }

    static func resolve(_ value: Any, values: [String: Any]) throws -> Any {
        if let object = value as? [String: Any] { return try object.mapValues { try resolve($0, values: values) } }
        if let list = value as? [Any] { return try list.map { try resolve($0, values: values) } }
        guard let string = value as? String, string.hasPrefix("$") else { return value }
        if string.hasPrefix("$$") { return String(string.dropFirst()) }
        let path = string.dropFirst().split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        var result: Any? = path.first.flatMap { values[$0] }
        for part in path.dropFirst() {
            if let array = result as? [Any], let index = Int(part), array.indices.contains(index) { result = array[index] }
            else { result = (result as? [String: Any])?[part] }
        }
        guard let result else { throw AssistantFailure.message("Unknown earlier result \(string).") }
        return result
    }

    static func payload(_ reply: String) throws -> Any {
        var raw = reply
        if raw.hasPrefix("HTTP "), let colon = raw.firstIndex(of: ":") {
            let code = Int(raw[raw.index(raw.startIndex, offsetBy: 5)..<colon])
            raw = raw[raw.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            guard let code, (200..<300).contains(code) else { throw AssistantFailure.message(raw) }
        }
        if let data = raw.data(using: .utf8), let object = try? JSONSerialization.jsonObject(with: data) {
            return object
        }
        return raw
    }

    static func summary(_ payload: Any) -> Any {
        if let data = try? JSONSerialization.data(withJSONObject: payload, options: .fragmentsAllowed), data.count <= 2_000 {
            return payload
        }
        if let object = payload as? [String: Any] {
            let keys: Set<String> = ["id", "layer", "item", "name", "status", "ok", "count", "sent"]
            var small = object.filter { keys.contains($0.key) }
            small["detailsOmitted"] = true
            return small
        }
        return String(String(describing: payload).prefix(800))
    }

    static func json(_ value: [String: Any]) throws -> String {
        String(decoding: try JSONSerialization.data(withJSONObject: value, options: .sortedKeys), as: UTF8.self)
    }
}
