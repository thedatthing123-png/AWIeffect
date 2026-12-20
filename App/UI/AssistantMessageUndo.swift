import Foundation

enum AssistantEditOrigin {
    @TaskLocal static var batchID: UUID?
    @TaskLocal static var messageID: UUID?
}

@MainActor
final class AssistantMessageUndo {
    static let shared = AssistantMessageUndo()

    private struct Change: Codable {
        let before: Project
        var after: Project
    }

    private struct Entry: Codable {
        var changes: [Change] = []
        var created: [Project] = []
        var deleted: [UUID]?
    }

    private let directory = URL.applicationSupportDirectory.appendingPathComponent("AWI-Assistant/MessageEdits", isDirectory: true)
    private var pending: [UUID: Entry] = [:]
    private var writes: [UUID: Task<Void, Never>] = [:]
    private var undone: Set<UUID> = []

    var suppressCurrentEdit: Bool {
        AssistantEditOrigin.messageID.map { undone.contains($0) } ?? false
    }

    func record(before: Project, after: Project, message: UUID) {
        guard before.id == after.id, before != after, !undone.contains(message) else { return }
        var record = pending[message] ?? (try? load(message)) ?? Entry()
        if record.changes.last?.after == before {
            record.changes[record.changes.count - 1].after = after
        } else {
            record.changes.append(Change(before: before, after: after))
        }
        pending[message] = record
        scheduleWrite(message)
    }

    func recordCreation(_ project: Project, message: UUID) {
        var record = pending[message] ?? (try? load(message)) ?? Entry()
        record.created.append(project)
        pending[message] = record
        scheduleWrite(message)
    }

    func recordDeletion(_ id: UUID, message: UUID) {
        var record = pending[message] ?? (try? load(message)) ?? Entry()
        var deleted = record.deleted ?? []
        if !deleted.contains(id) { deleted.append(id) }
        record.deleted = deleted
        pending[message] = record
        scheduleWrite(message)
    }

    private func url(_ message: UUID) -> URL {
        directory.appendingPathComponent(message.uuidString + ".json")
    }

    private func load(_ message: UUID) throws -> Entry {
        let file = url(message)
        guard FileManager.default.fileExists(atPath: file.path) else { return Entry() }
        return try JSONDecoder().decode(Entry.self, from: Data(contentsOf: file))
    }

    private func scheduleWrite(_ message: UUID) {
        writes[message]?.cancel()
        writes[message] = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(450)) } catch { return }
            self?.flush(message)
        }
    }

    func flush(_ message: UUID) {
        writes.removeValue(forKey: message)?.cancel()
        guard let entry = pending[message] else { return }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try JSONEncoder().encode(entry).write(to: url(message), options: [.atomic, .completeFileProtection])
            pending.removeValue(forKey: message)
        } catch {
            // Keep the in-memory history available if protected storage is temporarily unavailable.
            NSLog("AWIeffect could not store assistant message history: %@", error.localizedDescription)
        }
    }

    func restore(_ message: UUID, editor: EditorState?) throws -> Bool {
        let record = try pending[message] ?? load(message)
        let store = editor?.store ?? ProjectStore.shared
        let open = editor?.rootProject
        let deleted = Set(record.deleted ?? [])
        let ids = Set(record.changes.map { $0.before.id }).union(record.created.map(\.id)).union(deleted)
        guard !ids.isEmpty else {
            discard(message)
            return false
        }
        if let editor, let open, ids.contains(open.id), editor.isLiveGesture || editor.editGroupOpen {
            throw AssistantFailure.message("Finish the current timeline gesture, then undo the message.")
        }
        var updates: [Project] = []
        var remove: [UUID] = []
        var untrash: [UUID] = []
        for id in ids {
            let saved = FileManager.default.fileExists(atPath: store.folder(for: id).path) || open?.id == id
            if !saved && !deleted.contains(id) { continue }
            let current: Project
            if let open, open.id == id { current = open }
            else if saved { current = try store.load(id) }
            else { current = try store.loadDeleted(id) }
            var result = current
            for change in record.changes.reversed() where change.before.id == id {
                result = try Self.revert(before: change.before, after: change.after, current: result)
            }
            let removed = Self.layerIDs(in: current).subtracting(Self.layerIDs(in: result))
            if !removed.isEmpty, try Self.containsReference(to: removed, in: Self.document(result)) {
                throw AssistantFailure.message("Later edits link to a layer this message added. The project was preserved.")
            }
            if let created = record.created.first(where: { $0.id == id }),
               try Self.sameProjectContent(created, result) {
                if saved { remove.append(id) }
            } else {
                if !saved { untrash.append(id) }
                if current != result { updates.append(result) }
            }
        }

        // Resolve every conflict before changing anything. Write closed projects first.
        for id in untrash { try store.restoreDeleted(id) }
        for project in updates where project.id != open?.id { try store.save(project) }
        if let editor, let changed = updates.first(where: { $0.id == open?.id }) {
            editor.applyAssistantUndo(changed)
        }
        for id in remove {
            if editor?.rootProject.id == id {
                editor?.saveNow()
                AILink.closeProject?()
            }
            store.delete(id)
            guard !FileManager.default.fileExists(atPath: store.folder(for: id).path) else {
                throw AssistantFailure.message("Could not move the assistant-created project to Recently Deleted.")
            }
        }
        discard(message)
        if !untrash.isEmpty || !remove.isEmpty { NotificationCenter.default.post(name: AssistantNativeTools.libraryChanged, object: nil) }
        return !updates.isEmpty || !remove.isEmpty || !untrash.isEmpty
    }

    func discard(_ message: UUID) {
        undone.insert(message)
        writes.removeValue(forKey: message)?.cancel()
        pending.removeValue(forKey: message)
        try? FileManager.default.removeItem(at: url(message))
    }

    private static func document(_ project: Project) throws -> [String: Any] {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let object = try JSONSerialization.jsonObject(with: encoder.encode(project)) as? [String: Any] else {
            throw AssistantFailure.message("Could not read the project’s edit history.")
        }
        return object
    }

    private static func layerIDs(in project: Project) -> Set<String> {
        var ids = Set(project.layers.map { $0.id.uuidString.lowercased() })
        for nested in project.precomps { ids.formUnion(layerIDs(in: nested)) }
        return ids
    }

    private static func containsReference(to ids: Set<String>, in value: Any) -> Bool {
        if let text = value as? String { return ids.contains(text.lowercased()) }
        if let fields = value as? [String: Any] {
            return fields.contains { ids.contains($0.key.lowercased()) || containsReference(to: ids, in: $0.value) }
        }
        if let list = value as? [Any] { return list.contains { containsReference(to: ids, in: $0) } }
        return false
    }

    private static func sameProjectContent(_ lhs: Project, _ rhs: Project) throws -> Bool {
        var lhs = lhs
        lhs.modifiedAt = rhs.modifiedAt
        return try equal(document(lhs), document(rhs))
    }

    static func revert(before: Project, after: Project, current: Project) throws -> Project {
        var before = before
        var after = after
        before.modifiedAt = current.modifiedAt
        after.modifiedAt = current.modifiedAt
        let original = try document(before)
        let edited = try document(after)
        let live = try document(current)
        guard let result = try inverse(original, edited, live, path: []) else { return current }
        if equal(result, live) { return current }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        var restored = try decoder.decode(Project.self, from: JSONSerialization.data(withJSONObject: result))
        restored.fitAutoLength()
        restored.modifiedAt = Date()
        return restored
    }

    private static func equal(_ a: Any?, _ b: Any?) -> Bool {
        if a == nil || b == nil { return a == nil && b == nil }
        return (a as? NSObject)?.isEqual(b) == true
    }

    private static func inverse(_ before: Any?, _ after: Any?, _ current: Any?, path: [String]) throws -> Any? {
        if equal(before, after) || equal(before, current) { return current }
        if equal(after, current) { return before }
        if path.last == "modifiedAt" { return current }
        if path == ["duration"] { return current }
        if let before = before as? [String: Any], let after = after as? [String: Any], var current = current as? [String: Any] {
            for key in Set(before.keys).union(after.keys) {
                current[key] = try inverse(before[key], after[key], current[key], path: path + [key])
            }
            return current
        }
        if let before = rows(before), let after = rows(after), let current = rows(current) {
            return try inverseRows(before, after, current, path: path)
        }
        throw AssistantFailure.message("Later edits overlap this message’s changes. The project was preserved.")
    }

    private typealias Row = (id: String, value: [String: Any])

    private static func rows(_ json: Any?) -> [Row]? {
        guard let values = json as? [[String: Any]] else { return nil }
        let rows: [Row] = values.compactMap { value in (value["id"] as? String).map { ($0, value) } }
        guard values.count == rows.count, Set(rows.map(\.id)).count == rows.count else { return nil }
        return rows
    }

    private static func inverseRows(_ before: [Row], _ after: [Row], _ current: [Row], path: [String]) throws -> [[String: Any]] {
        let old = Dictionary(uniqueKeysWithValues: before.map { ($0.id, $0.value) })
        let changed = Dictionary(uniqueKeysWithValues: after.map { ($0.id, $0.value) })
        var values = Dictionary(uniqueKeysWithValues: current.map { ($0.id, $0.value) })
        for id in Set(old.keys).union(changed.keys) {
            values[id] = try inverse(old[id], changed[id], values[id], path: path + [id]) as? [String: Any]
        }
        var order = current.map(\.id).filter { values[$0] != nil }
        let common = Set(old.keys).intersection(changed.keys).intersection(values.keys)
        let previousOrder = before.map(\.id).filter { common.contains($0) }
        let changedOrder = after.map(\.id).filter { common.contains($0) }
        if previousOrder != changedOrder {
            let liveOrder = order.filter { common.contains($0) }
            if liveOrder == changedOrder {
                var restored = previousOrder.makeIterator()
                order = order.map { common.contains($0) ? (restored.next() ?? $0) : $0 }
            } else if liveOrder != previousOrder {
                throw AssistantFailure.message("Later edits reordered the same layers. The project was preserved.")
            }
        }
        for (index, row) in before.enumerated() where values[row.id] != nil && !order.contains(row.id) {
            if let next = before.dropFirst(index + 1).first(where: { order.contains($0.id) }),
               let at = order.firstIndex(of: next.id) {
                order.insert(row.id, at: at)
            } else if let previous = before.prefix(index).last(where: { order.contains($0.id) }),
                      let at = order.firstIndex(of: previous.id) {
                order.insert(row.id, at: at + 1)
            } else {
                order.append(row.id)
            }
        }
        return order.compactMap { values[$0] }
    }
}
