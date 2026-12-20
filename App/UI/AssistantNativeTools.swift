import Foundation
import UniformTypeIdentifiers

@MainActor
enum AssistantNativeTools {
    static let libraryChanged = Notification.Name("AWIeffectAssistantLibraryChanged")
    static let openArt = Notification.Name("AWIeffectAssistantOpenArt")

    // Named native dispatch only. No raw paths, account settings or relay operations.
    private static let routes: [String: (method: String, path: String, hint: String)] = [
        "export": ("POST", "/export/start", "format, codec, start, end, fps, scale, bitrate"),
        "export_status": ("POST", "/export/status", "job"),
        "cancel_export": ("POST", "/export/cancel", "job"),
        "duplicate_project": ("POST", "/projects/duplicate", "id"),
        "rename_project": ("POST", "/projects/rename", "name (current project)"),
        "drawing_layers": ("POST", "/draw/layer", "layer, operation list/add/duplicate/delete/up/down/set, index, name, opacity, blend, visible, clipping, alphaLock"),
        "remove_ik": ("POST", "/rig/remove", "layer"),
        "move_keyframe_velocity": ("POST", "/keyframes/velocity", "layer, property, segment; inspect the editing guide"),
        "import_model": ("POST", "/layers/model", "file, previously imported into this project"),
        "apply_preset": ("POST", "/presets/apply", "layer, preset, duration"),
        "effect_catalog": ("GET", "/catalog", ""),
        "lut_preview": ("POST", "/studio/lut/preview", "layer, name, strength, time"),
        "rig": ("POST", "/editor/rig", "command, layer; use inspect first"),
    ]

    static var catalog: String {
        let names = routes.keys.sorted().map { "\($0) (\(routes[$0]?.hint ?? ""))" }.joined(separator: "\n")
        return """
        editor_action accepts action and args. Common native tools such as draw_strokes, draw_operation, cutout_subject, motion_path and expression also have dedicated calls.
        open_studio {studio,layer?}. Studio = \(ToolPanel.allCases.map(\.rawValue).joined(separator: ", ")), or artStudio. Optional layer ID selects a target.
        viewport {mode: 2d, 3d or camera}. Omit mode to inspect. Viewport controls do not convert layer geometry.
        library {query?, sounds?, folder?, offset?}. Overlay and Sound Library return IDs and folder names.
        insert_library {item}. Insert an existing library item at the playhead.
        import_web_media {url,title?}. Download a direct public HTTPS image, audio or video file and insert it at the playhead. Use only when the user requests bringing a web asset into the project. A web page is not a media file.
        recover_deleted_layer {layer}. Restore a known missing layer only when the latest undo entry is the deletion of that layer. Use only for an accidental removal of a layer needed for the current edit.
        library_folder {title, sounds?, parent?}. Create a folder in Overlay or Sound Library.
        select_layer {layer}. Select a real timeline layer by ID. create_drawing {name?} creates an editable Art Studio layer.
        letter_repeat {layer,start?,count?,copies?,lagMs?,spacing?,turn?,sharedTurn?}. Uses the current editor revision.
        Art brushes: \(BrushKind.allCases.map(\.rawValue).joined(separator: ", ")). draw_strokes takes brush, size, opacity, color and strokes of [x,y,pressure?] points. Use preview to verify the canvas.
        Native formats: \(ExportFormat.allCases.map(\.rawValue).joined(separator: ", ")). Export saves to Files → AWIeffect → AWIeffect-Exports. Use export_status until complete.
        \(names)
        """
    }

    static func perform(_ input: [String: Any]) async throws -> String {
        let action = input["action"] as? String ?? ""
        var args = input["args"] as? [String: Any] ?? [:]
        let link = AILink.shared

        if action == "library" {
            let snapshot = try UserLibrary.snapshot()
            let sounds = args["sounds"] as? Bool ?? false
            let folder = (args["folder"] as? String).flatMap(UUID.init(uuidString:))
            let items = snapshot.matches(args["query"] as? String ?? "", folder: folder, sounds: sounds)
            let offset = max(0, args["offset"] as? Int ?? 0)
            let page = items.dropFirst(offset).prefix(60).map {
                ["id": $0.id, "name": $0.name, "folder": $0.folder?.uuidString ?? ""]
            }
            let folders = snapshot.folders.filter { ($0.sounds ?? false) == sounds }.map {
                ["id": $0.id.uuidString, "name": $0.name, "parent": $0.parent?.uuidString ?? ""]
            }
            return try json(["items": page, "folders": folders, "total": items.count])
        }
        if action == "library_folder" {
            guard let title = (args["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty else {
                throw AssistantFailure.message("Give the library folder a name.")
            }
            let folder = try UserLibrary.createFolder(title, parent: (args["parent"] as? String).flatMap(UUID.init(uuidString:)),
                                                      sounds: args["sounds"] as? Bool ?? false)
            return try json(["folder": folder.id.uuidString, "name": folder.name])
        }
        if ["viewport", "open_studio", "insert_library", "import_web_media", "recover_deleted_layer", "select_layer", "letter_repeat", "create_drawing"].contains(action) {
            guard let e = link.editor else { throw AssistantFailure.message("Open a project first.") }
            guard !e.isLiveGesture, !e.editGroupOpen else { throw AssistantFailure.message("Finish the active timeline gesture first.") }
            switch action {
            case "create_drawing":
                guard let engine = e.makeDrawEngine(editing: nil) else {
                    throw AssistantFailure.message("Art Studio couldn’t create a canvas for this composition.")
                }
                try e.finishDrawing(engine, editing: nil, output: .flattened)
                guard let id = e.selectedLayerID else { throw AssistantFailure.message("No drawing layer was created.") }
                if let name = (args["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
                    e.mutate("Rename Drawing") { project in
                        if let index = project.layers.firstIndex(where: { $0.id == id }) { project.layers[index].name = name }
                    }
                }
                return try json(["layer": id.uuidString])
            case "viewport":
                if let mode = (args["mode"] as? String)?.lowercased() {
                    switch mode {
                    case "2d": e.cameraView = false; e.chooseViewport(.comp)
                    case "3d": e.chooseViewport(.orbit)
                    case "camera": e.chooseViewport(.comp); e.cameraView = true
                    default: throw AssistantFailure.message("Use 2d, 3d or camera.")
                    }
                }
                return try json(["mode": e.cameraView ? "camera" : (e.canvasMode == .orbit ? "3d" : "2d")])
            case "open_studio", "select_layer":
                let target = (args["layer"] as? String).flatMap(UUID.init(uuidString:))
                if args["layer"] != nil || action == "select_layer" {
                    guard let target, e.project.layers.contains(where: { $0.id == target }) else {
                        throw AssistantFailure.message("Choose a layer from the open timeline.")
                    }
                    e.select(target)
                }
                if action == "select_layer" { return try json(["selected": e.selectedLayerID?.uuidString ?? ""]) }
                let name = args["studio"] as? String ?? ""
                if name.caseInsensitiveCompare("artStudio") == .orderedSame {
                    let id = e.selectedLayer?.drawingID != nil ? e.selectedLayerID : nil
                    NotificationCenter.default.post(name: openArt, object: e, userInfo: id.map { ["layer": $0] })
                    return "Requested the native Art Studio workspace."
                }
                guard let panel = ToolPanel.allCases.first(where: { $0.rawValue.caseInsensitiveCompare(name) == .orderedSame }) else {
                    throw AssistantFailure.message("Choose a studio listed in discover_editor.")
                }
                e.panel = panel
                if panel == .motionPath { e.chooseViewport(.comp); e.showMotionPath = true }
                return try json(["openStudio": panel.rawValue])
            case "recover_deleted_layer":
                guard let id = (args["layer"] as? String).flatMap(UUID.init(uuidString:)),
                      let latest = e.undoStack.last, latest.label == "Delete Layer",
                      !e.project.layers.contains(where: { $0.id == id }),
                      Set(latest.project.layers.map(\.id)).subtracting(e.project.layers.map(\.id)) == [id],
                      Set(e.project.layers.map(\.id)).isSubset(of: latest.project.layers.map(\.id)) else {
                    throw AssistantFailure.message("The missing layer isn’t the sole latest deletion. Keep newer edits and recover the source without global Undo.")
                }
                e.undo()
                return try json(["restored": id.uuidString])
            case "import_web_media":
                guard let raw = args["url"] as? String, let url = URL(string: raw),
                      AssistantMediaDownload.isHTTPSMediaSource(url) else {
                    throw AssistantFailure.message("Use a direct public HTTPS link to the media file.")
                }
                let original = e.project
                let (local, title) = try await AssistantMediaDownload.fetch(url, title: args["title"] as? String)
                defer { try? FileManager.default.removeItem(at: local) }
                guard AILink.shared.editor === e, e.project == original,
                      !e.isLiveGesture, !e.editGroupOpen else {
                    throw AssistantFailure.message("The timeline changed while downloading. Refresh the timeline and retry on the intended composition.")
                }
                let layer = try await insertMedia(local, title: title, editor: e)
                return try json(["layer": layer.uuidString, "source": url.absoluteString, "name": title])
            case "insert_library":
                guard let id = args["item"] as? String,
                      let item = try UserLibrary.snapshot().items.first(where: { $0.id == id }) else {
                    throw AssistantFailure.message("Choose an item ID returned by the library tool.")
                }
                let layer = try await insertMedia(item.url, title: item.name, editor: e)
                return try json(["layer": layer.uuidString, "name": item.name])
            default:
                args["name"] = "workspace"
                args["op"] = "repeat"
                args["revision"] = e.project.id.uuidString + "/" + String(e.geometryRevision)
                return try dispatch("POST", "/action", args)
            }
        }
        guard let route = routes[action] else { throw AssistantFailure.message("Choose a native operation from discover_editor.") }
        if action == "export" {
            args.removeValue(forKey: "transferOnly")
            if let raw = args["format"] as? String {
                guard let format = ExportFormat.allCases.first(where: { $0.rawValue.caseInsensitiveCompare(raw) == .orderedSame }) else {
                    throw AssistantFailure.message("Choose a supported export format from discover_editor.")
                }
                args["format"] = format.rawValue
            }
        }
        let reply = try dispatch(route.method, route.path, args)
        if action == "duplicate_project", let message = AssistantEditOrigin.messageID,
           let data = reply.data(using: .utf8), let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let id = (json["id"] as? String).flatMap(UUID.init(uuidString:)), let copy = try? ProjectStore.shared.load(id) {
            AssistantMessageUndo.shared.recordCreation(copy, message: message)
            NotificationCenter.default.post(name: libraryChanged, object: nil)
        }
        return reply
    }

    static func aiBrush(_ args: [String: Any]) async throws -> (text: String, image: Data?) {
        guard let editor = AILink.shared.editor, !editor.isLiveGesture, !editor.editGroupOpen,
              let id = (args["layer"] as? String).flatMap(UUID.init(uuidString:)),
              let layer = editor.project.layers.first(where: { $0.id == id && !$0.isLocked }),
              let engine = editor.makeDrawEngine(editing: layer) else {
            throw AssistantFailure.message("Select an unlocked drawing or still image for the AI Brush.")
        }
        if layer.drawingID == nil {
            guard case .image = layer.content, engine.layers.count >= 3 else {
                throw AssistantFailure.message("Use a readable still image or linked drawing. For video use Cutout Studio.")
            }
            // The native redraw engine places an empty paint layer above the rendered image.
            engine.activeIndex = engine.layers.count - 2
        }
        let mode = args["mode"] as? String ?? "preview"
        let snap = args["snap"] as? String ?? "subject"
        let radius = args["radius"] as? Double ?? 24
        guard ["preview", "erase", "keep"].contains(mode), ["subject", "edges", "none"].contains(snap),
              radius.isFinite, (0.5...256).contains(radius),
              let raw = args["points"] as? [[Double]], (1...2_000).contains(raw.count),
              raw.allSatisfy({ $0.count == 2 && $0[0].isFinite && $0[1].isFinite }),
              let first = raw.first else {
            throw AssistantFailure.message("Use drawing-space [x,y] points, radius 0.5–256, and preview, erase or keep.")
        }
        let snapshot = editor.project
        engine.beginSelectStroke(at: SIMD2(first[0], first[1]), radius: radius, subtract: false)
        for point in raw.dropFirst() { engine.continueSelectStroke(to: SIMD2(point[0], point[1])) }
        engine.endSelectStroke(snapToSubject: snap == "subject", snapToEdges: snap == "edges")
        let deadline = ContinuousClock.now + .seconds(30)
        while engine.isSelectingSubject && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(100))
        }
        try Task.checkCancellation()
        guard !engine.isSelectingSubject, engine.hasSelection else {
            throw AssistantFailure.message(engine.selectionMessage ?? "The brush did not produce a selection.")
        }
        if mode != "erase" { engine.invertSelection() }
        engine.deleteSelection()
        if mode == "preview" {
            guard let png = engine.flattenedPNG() else { throw AssistantFailure.message("Could not preview the brush selection.") }
            return ("AI Brush selection preview from the drawing. The project is unchanged.", png)
        }
        guard AILink.shared.editor === editor, editor.project == snapshot,
              !editor.isLiveGesture, !editor.editGroupOpen else {
            throw AssistantFailure.message("The drawing changed during selection. Inspect it and retry.")
        }
        try editor.finishDrawing(engine, editing: layer.drawingID == nil ? nil : id, output: .flattened)
        return (layer.drawingID == nil ? "Saved the AI Brush result as a separate drawing above the source." :
                "Applied the AI Brush to the drawing in one undoable edit.", nil)
    }

    static func insertMedia(_ url: URL, title: String, editor: EditorState) async throws -> UUID {
        guard !editor.isLiveGesture, !editor.editGroupOpen else {
            throw AssistantFailure.message("Finish the active timeline gesture first.")
        }
        let time = editor.currentTime
        let existing = Set(editor.project.layers.map(\.id))
        if UserLibrary.isSound(url) {
            let snapshot = editor.project
            let root = editor.rootProject.id
            let store = editor.store
            let worker = Task.detached(priority: .userInitiated) { try await RelinkCopy.prepareSound(url, store: store, projectID: root) }
            let copy = try await withTaskCancellationHandler(operation: { try await worker.value }, onCancel: { worker.cancel() })
            var inserted = false
            defer { if !inserted { try? FileManager.default.removeItem(at: copy.storedURL) } }
            try Task.checkCancellation()
            guard AILink.shared.editor === editor, editor.project == snapshot, !editor.isLiveGesture, !editor.editGroupOpen,
                  case .audio(_, let duration) = copy.content else {
                throw AssistantFailure.message("The editor changed during import. Try again in the target composition.")
            }
            editor.mutate("Import Sound") { project in
                var layer = project.makeLayer(name: title, content: copy.content, size: Vec2(1, 1))
                layer.inPoint = project.insertionTime(time)
                layer.outPoint = layer.inPoint + duration
                layer.tag = .green
                project.layers.append(layer)
                editor.selectedLayerID = layer.id
                inserted = true
            }
            AudioPreview.shared.invalidate()
        } else {
            try await editor.addPickedFile(url, title: title, startingAt: time)
        }
        guard AILink.shared.editor === editor,
              let id = editor.project.layers.first(where: { !existing.contains($0.id) })?.id else {
            throw AssistantFailure.message("The import did not add a layer in the active composition.")
        }
        return id
    }

    private static func dispatch(_ method: String, _ path: String, _ arguments: [String: Any]) throws -> String {
        let body = try JSONSerialization.data(withJSONObject: arguments)
        let reply = AILink.shared.handleEditingRequest(.init(method: method, path: path, query: [:], headers: [:], body: body))
        guard reply.type != "image/png" else { return "Preview rendered. Use the dedicated preview tool to inspect its image." }
        let content = String(String(decoding: reply.body, as: UTF8.self).prefix(24_000))
        guard (200..<300).contains(reply.status) else { throw AssistantFailure.message(content) }
        return content
    }

    private static func json(_ value: [String: Any]) throws -> String {
        String(decoding: try JSONSerialization.data(withJSONObject: value), as: UTF8.self)
    }
}