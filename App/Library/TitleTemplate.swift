import Foundation

/// A portable text treatment. No footage, source string, base fonts, camera,
/// layer transform, paragraph box, path, or layer-owned studio state is cloned.
final class TitleTemplate: Codable, Identifiable {
    let id: UUID
    private(set) var name: String
    let duration: Double
    private let title: TextData
    private let effects: [EffectInstance]
    var effectCount: Int { effects.count + title.animators.reduce(0) { $0 + ($1.letterEffects?.count ?? 0) } }
    var treatmentLabel: String {
        var parts: [String] = []
        if animatorCount > 0 { parts.append(animatorCount == 1 ? "1 animator" : "\(animatorCount) animators") }
        if effectCount > 0 { parts.append(effectCount == 1 ? "1 effect" : "\(effectCount) effects") }
        if parts.isEmpty && usesFontCues { parts.append("Font cues") }
        if parts.isEmpty && title.letterRepeat != nil { parts.append("Repeat") }
        if parts.isEmpty { parts.append(title.text3D == nil ? "Style" : "3D style") }
        return parts.joined(separator: "  ·  ")
    }
    var animatorCount: Int { title.animators.count }
    var usesFontCues: Bool { !(title.fontCues ?? []).isEmpty }
    var hasMotion: Bool {
        usesFontCues || title.letterRepeat != nil ||
        title.animators.contains { !$0.name.hasPrefix(TextData.styleAnimatorPrefix) }
    }
    var needsLink: Bool { linkedEffects.contains { $0.text?["layer"] != nil } }
    private var linkedEffects: [EffectInstance] { effects + title.animators.flatMap { $0.letterEffects ?? [] } }
    var files: Set<String> {
        Set(linkedEffects.compactMap { $0.text?["file"] }.filter { !$0.isEmpty })
    }

    fileprivate func rename(_ label: String) { name = label }

    // Only the placeholder count and IDs are needed to remap highlights.
    // Do not store the user's original message as the template preview.
    init?(name: String, layer: Layer) {
        let label = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let span = layer.outPoint - layer.inPoint
        guard !label.isEmpty, span.isFinite, span > 0, layer.inPoint.isFinite,
              var source = layer.text else { return nil }
        id = UUID()
        self.name = label
        duration = span
        source.migrateToCharIDs()
        var t = TextData(string: String(repeating: "•", count: source.string.count))
        t.charIDs = source.charIDs
        t.nextCharID = source.nextCharID
        t.style = source.style
        t.fill = source.fill
        t.outline = source.outline
        t.text3D = source.text3D
        t.colorSpans = source.colorSpans
        t.charStyles = source.charStyles?.compactMapValues { v -> TextCharStyle? in
            let paint = TextCharStyle(fill: v.fill, strokeColor: v.strokeColor, strokeWidth: v.strokeWidth)
            return paint.isEmpty ? nil : paint
        }
        t.animators = source.animators
        t.fontCues = source.fontCues
        t.importedAnimationSpeed = source.importedAnimationSpeed
        t.letterRepeat = source.letterRepeat
        let stack = layer.effects.filter { !EffectsPresentation.studioIDs.contains($0.typeID) }
        var carrier = Self.carrier(t, stack)
        var shift = AnimationTraversal(operation: .shift(-layer.inPoint))
        carrier.traverseAnimations(&shift)
        title = carrier.text ?? t
        effects = carrier.effects
    }

    private static func carrier(_ title: TextData, _ effects: [EffectInstance]) -> Layer {
        var l = Layer(name: "", content: .text, outPoint: 1,
                      transform: LayerTransform(position: Animated(.zero)), size: Animated(Vec2(1,1)))
        l.text = title
        l.effects = effects
        return l
    }

    @discardableResult
    func apply(to layer: inout Layer, fit: Bool = true,
               files mapping: [String: String] = [:]) -> Bool {
        let span = layer.outPoint - layer.inPoint
        guard !layer.isLocked, var target = layer.text,
              span.isFinite, span > 0, duration.isFinite, duration > 0, layer.inPoint.isFinite else { return false }
        let factor = fit ? span / duration : 1
        guard factor.isFinite, factor > 0 else { return false }
        var carrier = Self.carrier(title, effects)
        if factor != 1 {
            var scale = AnimationTraversal(operation: .scaleTime(0, factor))
            carrier.traverseAnimations(&scale)
        }
        var shift = AnimationTraversal(operation: .shift(layer.inPoint))
        shift.renewKeyIDs = true
        carrier.traverseAnimations(&shift)
        guard let source = carrier.text else { return false }
        target.migrateToCharIDs()
        let newIDs = target.resolvedCharIDs
        let ids = Dictionary(zip(source.resolvedCharIDs, newIDs), uniquingKeysWith: { first, _ in first })
        func remap(_ old: [UInt32]) -> [UInt32] { old.compactMap { ids[$0] } }
        func instance(_ original: EffectInstance) -> EffectInstance {
            var copy = original
            copy.id = UUID()
            copy.text?[TextPresetLibrary.effectGroupKey] = nil
            copy.text?["layer"] = nil
            if let file = copy.text?["file"], let new = mapping[file] { copy.text?["file"] = new }
            return copy
        }
        target.fill = source.fill
        target.outline = source.outline
        target.text3D = source.text3D
        target.text3DGroup = nil
        target.text3DPremadeBackups = nil
        let style = source.style
        if var stack = style {
            for i in stack.fills.indices { stack.fills[i].id = UUID(); stack.fills[i].group = nil }
            for i in stack.strokes.indices { stack.strokes[i].id = UUID(); stack.strokes[i].group = nil }
            for i in stack.shadows.indices { stack.shadows[i].id = UUID(); stack.shadows[i].group = nil }
            stack.glow?.group = nil
            target.style = stack
        } else { target.style = nil }
        target.colorSpans = source.colorSpans.compactMap { span in
            let selected = remap(span.ids ?? [])
            guard !selected.isEmpty else { return nil }
            return TextColorSpan(start: min(span.start, newIDs.count), end: min(span.end, newIDs.count),
                                 color: span.color, ids: selected)
        }
        var styles = (target.charStyles ?? [:]).compactMapValues { original -> TextCharStyle? in
            var v = original
            v.fill = nil; v.strokeColor = nil; v.strokeWidth = nil
            return v.isEmpty ? nil : v
        }
        for (old, paint) in source.charStyles ?? [:] {
            guard let id = ids[old] else { continue }
            var v = styles[id] ?? TextCharStyle()
            v.fill = paint.fill; v.strokeColor = paint.strokeColor; v.strokeWidth = paint.strokeWidth
            styles[id] = v
        }
        target.charStyles = styles.isEmpty ? nil : styles
        target.fontCues = source.fontCues?.map { original in
            var cue = original
            cue.id = UUID(); cue.group = nil
            return cue
        }
        target.importedAnimationSpeed = source.importedAnimationSpeed
        target.letterRepeat = source.letterRepeat.flatMap { original in
            var copies = original
            copies.targets = remap(original.targets)
            guard original.targets.isEmpty || !copies.targets.isEmpty else { return nil }
            copies.delay.staticValue *= factor
            for i in copies.delay.keyframes.indices { copies.delay.keyframes[i].value *= factor }
            return copies
        }
        target.animators = []
        for original in source.animators {
            var copy = original
            copy.id = UUID(); copy.group = nil
            if var stagger = copy.stagger {
                stagger.delay *= factor
                stagger.span = stagger.span.map { $0 * factor }
                copy.stagger = stagger
            }
            copy.allSelectors = copy.allSelectors.map { selector in
                var s = selector
                s.targetIDs = selector.targetIDs.map(remap)
                return s
            }
            copy.letterEffects = copy.letterEffects?.map(instance)
            target.animators.append(copy)
        }
        layer.text = target
        let insertAt = layer.effects.prefix { EffectsPresentation.studioIDs.contains($0.typeID) }.count
        layer.effects.removeAll { !EffectsPresentation.studioIDs.contains($0.typeID) }
        layer.effects.insert(contentsOf: carrier.effects.map(instance), at: insertAt)
        return true
    }
}

struct TitleTemplateStore {
    var root = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("TitleTemplates", isDirectory: true)

    private func directory(_ id: UUID) -> URL { root.appendingPathComponent(id.uuidString, isDirectory: true) }
    func assets(_ id: UUID) -> URL { directory(id).appendingPathComponent("files", isDirectory: true) }

    private func valid(_ name: String) throws {
        guard !name.isEmpty, name != ".", name != "..", !name.contains("/"), !name.contains("\\"),
              !name.contains("\0") else { throw CocoaError(.fileReadInvalidFileName) }
    }

    func load() throws -> [TitleTemplate] {
        let fm = FileManager.default
        if !fm.fileExists(atPath: root.path) { return [] }
        return try fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)
            .compactMap { url -> TitleTemplate? in
                guard let id = UUID(uuidString: url.lastPathComponent),
                      let bytes = try? Data(contentsOf: url.appendingPathComponent("template.json")),
                      let item = try? JSONDecoder().decode(TitleTemplate.self, from: bytes),
                      item.id == id, item.duration.isFinite, item.duration > 0,
                      item.files.allSatisfy({ (try? valid($0)) != nil }) else { return nil }
                return item
            }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    func save(_ item: TitleTemplate, media: URL) throws {
        let fm = FileManager.default
        let staging = root.appendingPathComponent(".save-" + UUID().uuidString)
        let files = staging.appendingPathComponent("files")
        try fm.createDirectory(at: files, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: staging) }
        for name in item.files {
            try valid(name)
            try fm.copyItem(at: media.appendingPathComponent(name), to: files.appendingPathComponent(name))
        }
        try JSONEncoder().encode(item).write(to: staging.appendingPathComponent("template.json"), options: .atomic)
        try fm.moveItem(at: staging, to: directory(item.id))
    }

    func prepare(_ item: TitleTemplate, media: URL) throws -> [String: String] {
        let fm = FileManager.default
        let names = item.files
        if names.isEmpty { return [:] }
        try fm.createDirectory(at: media, withIntermediateDirectories: true)
        var output: [String: String] = [:]
        do {
            for name in names {
                try valid(name)
                let ext = (name as NSString).pathExtension
                let file = UUID().uuidString + (ext.isEmpty ? "" : "." + ext)
                try fm.copyItem(at: assets(item.id).appendingPathComponent(name), to: media.appendingPathComponent(file))
                output[name] = file
            }
            return output
        } catch {
            for file in output.values { try? fm.removeItem(at: media.appendingPathComponent(file)) }
            throw error
        }
    }

    func rename(_ item: TitleTemplate, to label: String) throws {
        let clean = label.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { throw CocoaError(.fileWriteInvalidFileName) }
        let before = item.name
        item.rename(clean)
        do {
            try JSONEncoder().encode(item).write(to: directory(item.id).appendingPathComponent("template.json"), options: .atomic)
        } catch {
            item.rename(before)
            throw error
        }
    }

    func delete(_ id: UUID) throws { try FileManager.default.removeItem(at: directory(id)) }
}
