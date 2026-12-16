import Foundation

/// Local animator stacks. Times are relative to the original clip and explicit
/// letter targets are Character offsets, never IDs owned by another title.
struct TextMotionTemplate: Identifiable, Codable, Equatable {
    let id: UUID
    let name: String
    let duration: Double
    let animators: [TextAnimator]

    init?(name: String, layer: Layer) {
        let label = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let span = layer.outPoint - layer.inPoint
        guard !label.isEmpty, span.isFinite, span > 0, var title = layer.text else { return nil }
        title.migrateToCharIDs()
        let motion = title.animators.filter { !$0.name.hasPrefix(TextData.styleAnimatorPrefix) }
        guard !motion.isEmpty else { return nil }
        id = UUID()
        self.name = label
        duration = span
        let positions = Dictionary(title.resolvedCharIDs.enumerated().map {
            ($0.element, UInt32($0.offset))
        }, uniquingKeysWith: { first, _ in first })
        var shift = AnimationTraversal(operation: .shift(-layer.inPoint))
        animators = motion.map { original in
            var a = original
            a.group = nil
            a.traverse(&shift)
            a.allSelectors = a.allSelectors.map { sel in
                var copy = sel
                copy.targetIDs = sel.targetIDs?.compactMap { positions[$0] }
                return copy
            }
            return a
        }
    }

    var hasLetterTargets: Bool {
        animators.contains { a in a.allSelectors.contains { $0.targetIDs != nil } }
    }

    @discardableResult
    func apply(to title: inout TextData, start: Double, duration span: Double,
               fit: Bool, wholeTitle: Bool = false) -> UUID? {
        guard duration > 0, !animators.isEmpty, span > 0, start.isFinite else { return nil }
        let factor = fit ? span / duration : 1
        guard factor.isFinite, factor > 0 else { return nil }
        title.migrateToCharIDs()
        let ids = title.resolvedCharIDs
        var scale = AnimationTraversal(operation: .scaleTime(0, factor))
        var shift = AnimationTraversal(operation: .shift(start))
        shift.renewKeyIDs = true
        let stack = animators.map { source -> TextAnimator in
            var a = source
            a.id = UUID()
            if factor != 1 {
                a.traverse(&scale)
                if var stagger = a.stagger {
                    stagger.delay *= factor
                    stagger.span = stagger.span.map { $0 * factor }
                    a.stagger = stagger
                }
            }
            a.traverse(&shift)
            a.letterEffects = a.letterEffects?.map { fx in
                var copy = fx
                copy.id = UUID()
                return copy
            }
            a.allSelectors = a.allSelectors.map { sel in
                var copy = sel
                if let offsets = sel.targetIDs {
                    copy.targetIDs = wholeTitle ? nil : offsets.compactMap {
                        ids.indices.contains(Int($0)) ? ids[Int($0)] : nil
                    }
                }
                return copy
            }
            return a
        }
        let group = TextStudioLogic.presetGroup("My Motion · " + name)
        TextStudioLogic.applyPresetGroup(&title, group: group, animators: stack)
        return stack.first?.id
    }
}

struct TextMotionLibrary {
    var folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("TextMotions", isDirectory: true)

    private func url(_ id: UUID) -> URL {
        folder.appendingPathComponent(id.uuidString).appendingPathExtension("json")
    }

    func load() throws -> [TextMotionTemplate] {
        guard FileManager.default.fileExists(atPath: folder.path) else { return [] }
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        return files.compactMap { file -> TextMotionTemplate? in
            guard file.pathExtension == "json", let data = try? Data(contentsOf: file),
                  let entry = try? JSONDecoder().decode(TextMotionTemplate.self, from: data),
                  file.lastPathComponent == url(entry.id).lastPathComponent else { return nil }
            return entry
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    func save(_ motion: TextMotionTemplate) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try JSONEncoder().encode(motion).write(to: url(motion.id), options: .atomic)
    }

    func delete(_ motion: TextMotionTemplate) throws {
        try FileManager.default.removeItem(at: url(motion.id))
    }
}
