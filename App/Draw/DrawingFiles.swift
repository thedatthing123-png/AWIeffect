import ImageIO
import SwiftUI

enum DrawingOutput {
    case flattened, parts, frames, selected(UUID)
}

enum DrawingOutputError: LocalizedError {
    case empty
    var errorDescription: String? { "Choose a visible artwork layer with pixels to send or export." }
}

@MainActor
final class AssistantArtWorkspace {
    var canvas: (() -> (engine: DrawEngine, layer: UUID?, composition: UUID))?
    weak var tools: DrawSession?
    var save: ((String?) -> DrawingFiles.Draft?)?
    var send: ((DrawingOutput) -> Bool)?
    var newDraft: ((String?) -> Bool)?
    var drafts: (() -> [DrawingFiles.Draft])?
    var openDraft: ((UUID) -> Bool)?

    func detach() {
        canvas = nil
        tools = nil
        save = nil
        send = nil
        newDraft = nil
        drafts = nil
        openDraft = nil
    }
}

/// Drafts live with their project and are independent of the drawing already sent to the timeline.
struct DrawingFiles {
    /// A layer UUID survives media replacement and timeline undo. Resume only
    /// the draft of the actual source that is still on that layer.
    struct Source: Codable, Equatable {
        let file: String
        let document: UUID?
        let frameTime: Double?
        let matte: String?

        init?(_ layer: Layer, frameTime: Double?) {
            guard let file = layer.mediaFile else { return nil }
            self.file = file
            document = layer.drawingID
            if case .video = layer.content { self.frameTime = frameTime }
            else { self.frameTime = layer.isGIFImage ? frameTime : nil }
            matte = layer.cutout?.bakeID
        }
    }

    struct Draft: Codable, Identifiable {
        var id = UUID()
        var name: String
        var modified = Date()
        let composition: UUID
        fileprivate(set) var layer: UUID?
        fileprivate(set) var source: Source?
        fileprivate var generation = UUID()
        fileprivate var active = 0
        fileprivate var reference: Int?
        fileprivate var animating = false
        fileprivate var fps = 12.0
        fileprivate var previewFile: String?

        init(name: String, composition: UUID, layer: UUID?, source: Source? = nil) {
            self.name = name
            self.composition = composition
            self.layer = layer
            self.source = source
        }

        func matches(_ layer: Layer, frameTime: Double?) -> Bool {
            guard let source else { return false }
            return self.layer == layer.id && source == Source(layer, frameTime: frameTime)
        }
    }

    let folder: URL

    func list(in composition: UUID) -> [Draft] {
        let urls = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return urls.compactMap { url -> Draft? in
            guard let data = try? Data(contentsOf: url.appendingPathComponent("draft.json")),
                  let record = try? JSONDecoder().decode(Draft.self, from: data),
                  record.id.uuidString == url.lastPathComponent, record.composition == composition else { return nil }
            return record
        }.sorted { $0.modified > $1.modified }
    }

    private func directory(_ id: UUID) -> URL { folder.appendingPathComponent(id.uuidString, isDirectory: true) }

    func checkpoint(_ draft: Draft, engine: DrawEngine) throws -> Draft {
        var next = draft
        let directory = directory(draft.id)
        next.modified = Date()
        next.generation = UUID()
        next.active = engine.activeIndex
        next.reference = engine.layers.firstIndex { $0.id == engine.referenceLayerID }
        next.animating = engine.animating
        next.fps = engine.fps
        let staged = directory.appendingPathComponent(next.generation.uuidString, isDirectory: true)
        do {
            let saved = try engine.save(doc: next.id, folder: staged)
            next.previewFile = saved.layers.reversed().first {
                $0.visible && $0.id != engine.referenceLayerID
            }?.file
            try write(next)
        } catch {
            try? FileManager.default.removeItem(at: staged)
            throw error
        }
        let previous = directory.appendingPathComponent(draft.generation.uuidString, isDirectory: true)
        try? FileManager.default.removeItem(at: previous)
        return next
    }

    func open(_ draft: Draft) -> DrawEngine? {
        let path = directory(draft.id).appendingPathComponent(draft.generation.uuidString, isDirectory: true)
        guard let engine = DrawEngine.load(doc: draft.id, folder: path, requireComplete: true) else { return nil }
        engine.activeIndex = min(max(0, draft.active), max(0, engine.layers.count - 1))
        if let ref = draft.reference, engine.layers.indices.contains(ref) { engine.referenceLayerID = engine.layers[ref].id }
        engine.animating = draft.animating
        engine.fps = draft.fps
        return engine
    }

    func rename(_ draft: Draft, to name: String) throws -> Draft {
        var next = draft
        next.name = name
        try write(next)
        return next
    }

    func updateActiveLayer(_ index: Int, in draft: Draft) throws -> Draft {
        var next = draft
        next.active = index
        try write(next)
        return next
    }

    func relink(_ draft: Draft, to layer: Layer) throws -> Draft {
        var next = draft
        next.layer = layer.id
        next.source = Source(layer, frameTime: nil)
        try write(next)
        return next
    }

    func duplicate(_ draft: Draft) throws -> Draft {
        var next = draft
        next.id = UUID()
        next.name += " Copy"
        next.modified = Date()
        next.generation = UUID()
        let source = directory(draft.id).appendingPathComponent(draft.generation.uuidString, isDirectory: true)
        let destination = directory(next.id)
        let generation = destination.appendingPathComponent(next.generation.uuidString, isDirectory: true)
        next.layer = nil
        next.source = nil
        do {
            try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: source, to: generation)
            let document = generation.appendingPathComponent("draw-\(draft.id.uuidString).json")
            var contents = try JSONDecoder().decode(DrawingDoc.self, from: Data(contentsOf: document))
            contents.id = next.id
            try JSONEncoder().encode(contents).write(to: generation.appendingPathComponent("draw-\(next.id.uuidString).json"), options: .atomic)
            try FileManager.default.removeItem(at: document)
            try write(next)
        } catch {
            try? FileManager.default.removeItem(at: destination)
            throw error
        }
        return next
    }

    func delete(_ draft: Draft) throws { try FileManager.default.removeItem(at: directory(draft.id)) }

    func thumbnail(_ draft: Draft) -> CGImage? {
        guard let file = draft.previewFile else { return nil }
        let url = directory(draft.id).appendingPathComponent(draft.generation.uuidString).appendingPathComponent(file)
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                        kCGImageSourceThumbnailMaxPixelSize: 112]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    private func write(_ draft: Draft) throws {
        try JSONEncoder().encode(draft).write(to: directory(draft.id).appendingPathComponent("draft.json"), options: .atomic)
    }
}

struct DrawingFilesPanel: View {
    let files: DrawingFiles
    let drafts: [DrawingFiles.Draft]
    let active: UUID
    let open: (DrawingFiles.Draft) -> Void
    let create: () -> Void
    let close: () -> Void
    let rename: (DrawingFiles.Draft, String) -> Void
    let duplicate: (DrawingFiles.Draft) -> Void
    let delete: (DrawingFiles.Draft) -> Void
    @State private var renaming: DrawingFiles.Draft?
    @State private var removing: DrawingFiles.Draft?
    @State private var name = ""

    var body: some View {
        VStack(spacing: 6) {
            PopoverHeading(title: "Art Studio Files", icon: "folder", close: close)
            Button("New Drawing", action: create).buttonStyle(PrimaryButtonStyle())
            if drafts.isEmpty {
                ContentUnavailableView("No saved drawings", systemImage: "paintbrush")
            }
            ScrollView {
                LazyVStack(spacing: 6) {
                    ForEach(drafts) { draft in
                        HStack {
                            Button { open(draft) } label: {
                                HStack(spacing: 8) {
                                    ZStack {
                                        Theme.stage
                                        if let image = files.thumbnail(draft) {
                                            Image(decorative: image, scale: 1).resizable().scaledToFit()
                                        } else {
                                            Image(systemName: "paintbrush").foregroundStyle(Theme.textDim)
                                        }
                                    }
                                    .frame(width: 44, height: 44).clipShape(RoundedRectangle(cornerRadius: 6))
                                    VStack(alignment: .leading, spacing: 4) {
                                    Text(draft.name).font(.subheadline.weight(.semibold))
                                    Text(draft.modified.formatted(date: .abbreviated, time: .shortened))
                                        .font(.caption).foregroundStyle(Theme.textDim)
                                    }
                                }
                                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(draft.id == active ? .isSelected : [])
                            Menu {
                                Button("Rename") { name = draft.name; renaming = draft }
                                Button("Duplicate") { duplicate(draft) }
                                Button(draft.id == active ? "Discard Drawing" : "Delete", role: .destructive) { removing = draft }
                            } label: { Image(systemName: "ellipsis").frame(width: 44, height: 44) }
                            .accessibilityLabel("Options for \(draft.name)")
                        }
                        .padding(.leading, 10).glass(radius: 8)
                    }
                }
            }
        }
        .padding(12)
        .foregroundStyle(Theme.text)
        .alert("Rename Drawing", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Name", text: $name)
            Button("Save") {
                let cleaned = name.trimmingCharacters(in: .whitespacesAndNewlines)
                if let renaming, !cleaned.isEmpty { rename(renaming, cleaned) }
            }
            Button("Cancel", role: .cancel) {}
        }
        .alert("Delete Drawing?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } })) {
            Button("Delete", role: .destructive) { if let removing { delete(removing) } }
            Button("Cancel", role: .cancel) {}
        }
    }
}

struct ArtStudioWorkspace: View {
    let editor: EditorState
    let close: () -> Void
    private let files: DrawingFiles
    @State private var engine: DrawEngine
    @State private var draft: DrawingFiles.Draft
    @State private var savedRevision: Int?
    @State private var initialRevision: Int
    @State private var showFiles = false
    @State private var drafts: [DrawingFiles.Draft] = []
    @State private var error: String?
    @State private var assistantWorkspace = AssistantArtWorkspace()

    init(editor: EditorState, initial: DrawLauncher.Session, close: @escaping () -> Void) {
        self.editor = editor
        self.close = close
        let folder = editor.store.folder(for: editor.rootProject.id).appendingPathComponent("Drawings", isDirectory: true)
        let files = DrawingFiles(folder: folder)
        self.files = files
        let layer = editor.project.layers.first { $0.id == initial.layerID }
        let name = layer?.name ?? initial.sourceName ?? "Drawing"
        let frameTime = initial.engine.sourceInfo?.frameTime
        let source = layer.flatMap { DrawingFiles.Source($0, frameTime: frameTime) }
        // Older drafts with no source identity remain available through Files.
        let previous = layer.flatMap { candidate in
            files.list(in: editor.project.id).first { $0.matches(candidate, frameTime: frameTime) }
        }
        if let previous, let reopened = files.open(previous) {
            _draft = State(initialValue: previous)
            _engine = State(initialValue: reopened)
            _initialRevision = State(initialValue: reopened.revision)
            _savedRevision = State(initialValue: reopened.revision)
        } else {
            _draft = State(initialValue: .init(name: name, composition: editor.project.id,
                                               layer: layer?.id, source: source))
            _engine = State(initialValue: initial.engine)
            _initialRevision = State(initialValue: initial.engine.revision)
        }
    }

    var body: some View {
        DrawStudioView(engine: engine, onDone: { _ = send($0) }, onCancel: {
            if save() { close() }
        }, onFiles: {
            engine.commitFloating()
            if save() { reload(); showFiles = true }
        }, onCheckpoint: { if engine.canCheckpoint { _ = save() } }, onToolsReady: { assistantWorkspace.tools = $0 })
        .id(draft.id)
        .awiSheet(isPresented: $showFiles) {
            DrawingFilesPanel(files: files, drafts: drafts, active: draft.id, open: { _ = open($0) }, create: { _ = create() },
                              close: { showFiles = false }, rename: rename, duplicate: duplicate, delete: delete)
        }
        .alert("Art Studio", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(error ?? "") }
        .onAppear {
            assistantWorkspace.canvas = { (engine, draft.layer, draft.composition) }
            assistantWorkspace.save = { name in
                engine.commitFloating()
                guard save(force: true) else { return nil }
                if let name, name != draft.name {
                    do { draft = try files.rename(draft, to: name) }
                    catch { self.error = error.localizedDescription; return nil }
                }
                return draft
            }
            assistantWorkspace.send = { send($0) }
            assistantWorkspace.newDraft = { title in
                engine.commitFloating()
                return save() && create(named: title) && save(force: true)
            }
            assistantWorkspace.drafts = { files.list(in: editor.project.id) }
            assistantWorkspace.openDraft = { id in
                guard let record = files.list(in: editor.project.id).first(where: { $0.id == id }) else { return false }
                engine.commitFloating()
                return save() && open(record)
            }
            editor.assistantArtWorkspace = assistantWorkspace
            editor.assistantArtOpening = false
        }
    }

    @discardableResult
    private func save(force: Bool = false) -> Bool {
        guard engine.canCheckpoint else {
            error = "Finish the current stroke, selection or adjustment before saving."
            return false
        }
        let revision = engine.revision
        if !force && savedRevision == nil && initialRevision == revision && !engine.animating { return true }
        do {
            if savedRevision == revision, draft.animating == engine.animating, draft.fps == engine.fps {
                if draft.active != engine.activeIndex { draft = try files.updateActiveLayer(engine.activeIndex, in: draft) }
                return true
            }
            draft = try files.checkpoint(draft, engine: engine)
            savedRevision = revision
            return true
        } catch {
            self.error = "Couldn't save the draft. \(error.localizedDescription)"
            return false
        }
    }

    private func send(_ output: DrawingOutput) -> Bool {
        guard !engine.hasActiveStroke else { return false }
        engine.commitFloating()
        guard save() else { return false }
        do {
            let target = editor.project.layers.first { draft.matches($0, frameTime: engine.sourceInfo?.frameTime) }
            try editor.finishDrawing(engine, editing: target?.id, output: output)
            // Retire the old link on Send. Undoing on the timeline must reopen
            // the earlier layers and selection, even after a draft autosave.
            if case .flattened = output, savedRevision != nil, let target,
               let updated = editor.project.layers.first(where: { $0.id == target.id }),
               updated.drawingID != target.drawingID {
                do { draft = try files.relink(draft, to: updated) }
                catch { editor.recoveryNotice = "Drawing sent. Its draft couldn't be relinked. Recover it from Art Studio Files." }
            }
            close()
            return true
        } catch {
            self.error = error.localizedDescription
            return false
        }
    }

    private func reload() { drafts = files.list(in: editor.project.id) }

    private func open(_ record: DrawingFiles.Draft) -> Bool {
        if record.id == draft.id { showFiles = false; return true }
        guard let next = files.open(record) else { error = "Couldn't open “\(record.name)”."; showFiles = false; return false }
        engine = next
        assistantWorkspace.tools = nil
        draft = record
        if record.layer != nil && !editor.project.layers.contains(where: { record.matches($0, frameTime: next.sourceInfo?.frameTime) }) {
            draft.layer = nil
            draft.source = nil
            error = "The original layer changed. This draft will send as a separate drawing."
        }
        initialRevision = next.revision
        savedRevision = next.revision
        showFiles = false
        return true
    }

    private func create(named title: String? = nil) -> Bool {
        guard let next = editor.makeDrawEngine(editing: nil) else { error = "Couldn't create a drawing."; showFiles = false; return false }
        engine = next
        assistantWorkspace.tools = nil
        let name = String((title ?? "").trimmingCharacters(in: .whitespacesAndNewlines).prefix(80))
        draft = .init(name: name.isEmpty ? "Drawing \(files.list(in: editor.project.id).count + 1)" : name,
                      composition: editor.project.id, layer: nil)
        initialRevision = next.revision
        savedRevision = nil
        showFiles = false
        return true
    }

    private func rename(_ record: DrawingFiles.Draft, _ name: String) {
        do {
            let updated = try files.rename(record, to: name)
            if updated.id == draft.id { draft = updated }
            reload()
        } catch { self.error = error.localizedDescription; showFiles = false }
    }

    private func duplicate(_ record: DrawingFiles.Draft) {
        do { _ = try files.duplicate(record); reload() }
        catch { self.error = error.localizedDescription; showFiles = false }
    }

    private func delete(_ record: DrawingFiles.Draft) {
        do {
            if record.id == draft.id {
                guard let next = editor.makeDrawEngine(editing: draft.layer.flatMap { id in
                    editor.project.layers.first { $0.id == id }
                }) else { error = "Couldn't reset the drawing."; showFiles = false; return }
                try files.delete(record)
                engine = next
                draft = .init(name: draft.name, composition: draft.composition, layer: draft.layer, source: draft.source)
                initialRevision = next.revision
                savedRevision = nil
                showFiles = false
            } else {
                try files.delete(record)
            }
            reload()
        } catch { self.error = error.localizedDescription; showFiles = false }
    }
}
