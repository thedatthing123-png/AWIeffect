import Foundation
import UniformTypeIdentifiers
import UIKit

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
        "drawing_layers": ("POST", "/draw/layer", "optional linked timeline layer; defaults to the open draft. operation list/add/select/duplicate/delete/up/down/set, index, name, opacity, blend, visible, clipping, alphaLock"),
        "remove_ik": ("POST", "/rig/remove", "layer"),
        "move_keyframe_velocity": ("POST", "/keyframes/velocity", "layer, property, segment; inspect the editing guide"),
        "import_model": ("POST", "/layers/model", "file, previously imported into this project"),
        "apply_preset": ("POST", "/presets/apply", "layer, kind (text/title/look/layer), id, duration?"),
        "effect_catalog": ("GET", "/catalog", ""),
        "lut_preview": ("POST", "/studio/lut/preview", "layer, name, strength, time"),
        "rig": ("POST", "/editor/rig", "command, layer; use inspect first"),
    ]

    static var catalog: String {
        let names = routes.keys.sorted().map { "\($0) (\(routes[$0]?.hint ?? ""))" }.joined(separator: "\n")
        return """
        editor_action accepts action and args. Common native tools such as draw_strokes, draw_operation, cutout_subject, motion_path and expression also have dedicated calls.
        open_studio {studio,layer?}. Studio = \(ToolPanel.allCases.map(\.rawValue).joined(separator: ", ")), or artStudio. Optional layer ID selects a target.
        relight {layer,operation:inspect/generate/tune/addLight/removeLight/preview, reliefSoftness?,depthCleanup?,formSmoothing?,edgeRefinement?,depthRange?,normalStrength?,depth?, type?, light?, pass?, split?}. Works on image, video, group or precomp. For native material, maps and local light settings, inspect then patch relight fields.
        viewport {mode: 2d, 3d or camera}. Omit mode to inspect. Viewport controls do not convert layer geometry.
        library {query?, sounds?, folder?, offset?}. Overlay and Sound Library return IDs and folder names.
        insert_library {item}. Insert an existing library item at the playhead.
        rename_library_item {item,title}. Rename either an Overlay or Sound Library item by its ID.
        library_import is a dedicated tool for saving a whole file or time range to either library.
        text_template {operation:list/save/apply, layer?, id?, title?, fit?, wholeTitle?}. Native My Motion templates retain editable animators. fit scales timing to the destination layer's duration.
        import_web_media {url,title?}. Download a direct public HTTPS image, audio or video file and insert it at the playhead. Use only when the user requests bringing a web asset into the project. A web page is not a media file.
        recover_deleted_layer {layer}. Restore a known missing layer only when the latest undo entry is the deletion of that layer. Use only for an accidental removal of a layer needed for the current edit.
        library_folder {title, sounds?, parent?}. Create a folder in Overlay or Sound Library.
        select_layer {layer}. Select a real timeline layer by ID. create_drawing {name?} creates an editable Art Studio layer.
        letter_repeat {layer,start?,count?,copies?,lagMs?,spacing?,turn?,sharedTurn?}. Uses the current editor revision.
        Art brushes: \(BrushKind.allCases.map(\.rawValue).joined(separator: ", ")). draw_strokes takes brush, size, opacity, color and strokes of [x,y,pressure?] points. Use preview to verify the canvas.
        art_workspace {operation: inspect/save/send/undo/redo, output?}. Works on the open Art Studio draft. Use draw_preview to see the draft and drawing_layers for its parts. Send formats flattened, parts, frames or selected (with part layer ID). A saved draft stays in Art Studio; Send applies the artwork to the timeline.
        studio_status {}. Inspect the current timeline panel, selected layer and live Art Studio availability.
        Native formats: \(ExportFormat.allCases.map(\.rawValue).joined(separator: ", ")). Export saves to Files → AWIeffect → AWIeffect-Exports. Use export_status until complete.
        \(names)
        """
    }

    static func artStudio(_ args: [String: Any]) async throws -> (text: String, image: Data?) {
        let operation = args["operation"] as? String ?? "discover"
        if operation == "discover" {
            return ("""
            Art Studio uses the open draft. Choose one operation per call.
            open {layer?, sourceOnly?}. Pass an image/video layer and sourceOnly true to make an independent source-pixel draft before scene placement and grading (up to 12 MP and 8192 per side, otherwise composition fallback). A saved cutout is included. Send parts returns a placed precomp for native source drafts. inspect returns canvas size, active part, selection, controls and layers.
            files; new {name?}; openFile {id}; save {name?}; send {output:flattened/parts/frames/selected,part?}; undo; redo.
            layers {layerOperation:list/add/select/duplicate/delete/up/down/set/mergeDown,part?,index?,name?,opacity?,blend?,visible?,clipping?,alphaLock?}.
            tool {tool?,brush?,size?,opacity?,hardness?,stabilizer?,color?,snap?,subtract?,selectionMode?,sampleSource?,fillTolerance?,gapClose?,fillExpand?,wandContiguous?}. Tools: \(DrawTool.allCases.map(\.rawValue).joined(separator: ", ")).
            draw {strokes:[{points:[[x,y,pressure?],...]}],brush?,size?,opacity?,color?,mode:paint/smudge/blur,erase?}. With no mode override, use the current painting tool.
            line {from:[x,y],to:[x,y],brush?,size?,color?}. For all coordinates, use drawing pixels from the upper-left.
            selection {operations:[{name,point?,tolerance?}]}. Names: fill, eraseFill, selectWand, selectOpaque, clearSelection, invertSelection, deleteSelection, deleteOutside, liftSelection, flipHorizontal, flipVertical.
            aiBrush {points:[[x,y],...],radius?,snap:subject/edges/none,subtract?,mode:preview/erase/keep}. Preview keeps the painted selection without erasing artwork.
            refine {feather?,shift?,smooth?,output:selection/part/removeBackground/invert,name?}. Uses the current selection.
            partition {regions:[{name,points:[[x,y],...],rings?:[[[x,y],...],...],inkOnWhite?}],remainder?}. Split a visible normal layer in one undoable step. Trace source pixels front to back. First region wins. Optional rings on that same region use even-odd fill. Nested contours remove enclosed background, separate contours keep islands on this layer. Avoid overlapping rings. Unclaimed pixels become the remainder. Clear selection first. Seam counts indicate where to inspect and redraw before movement. For isolated ink features on solid white only, inkOnWhite:true separates soft ink onto transparency and rebuilds white beneath. Never use on color, tone or the outer silhouette. No hidden anatomy is invented.
            repair {mode:ink/edge/smooth/texture,name?}. Repairs a small selected gap on a separate editable layer using surrounding pixels.
            path {anchors:[{point:[x,y],handle:[dx,dy]?}],closed?,action:stroke/fill/select/draft,brush?,size?,color?,opacity?}. Bézier handles mirror around each anchor. Draft leaves anchors editable in the Pen tool.
            transform {translate:[x,y]?,scale:[x,y]?,rotationDegrees?}; animation {enabled?,fps?,onionSkin?,addFrame?,copyCurrent?,step?}; preview {region:[u,v,width,height]?, part?, testOffset:[dx,dy]?, background:light/dark/both?}. With a part ID and integer testOffset, inspect the assembled joint under a temporary displacement in source pixels without touching the draft or timeline. Crop coordinates are normalized from the top left of the full draft.
            """, nil)
        }
        if operation == "open" {
            var input = args
            input["studio"] = "artStudio"
            return (try await perform(["action": "open_studio", "args": input]), nil)
        }
        if operation == "partition" {
            guard let editor = AILink.shared.editor, let draft = editor.assistantArtWorkspace?.canvas?(),
                  draft.composition == editor.project.id, let regions = args["regions"] as? [[String: Any]] else {
                throw AssistantFailure.message("Open a draft and supply regions with names and source-pixel outlines.")
            }
            let plan = try JSONDecoder().decode([ArtPartition.Region].self, from: JSONSerialization.data(withJSONObject: regions))
            let parts = try await draft.engine.partitionActive(plan, remainder: args["remainder"] as? String ?? "Remainder")
            return (try json(["parts": parts, "review": "Inspect the seams and repair exposed areas before animation."]), nil)
        }
        if operation == "aiBrush" { return try await aiBrush(args) }
        let paths = ["layers": "/draw/layer", "draw": "/draw/strokes", "line": "/draw/strokes",
                     "selection": "/draw/operations", "preview": "/draw/preview"]
        if let path = paths[operation] {
            var body = args
            body.removeValue(forKey: "layer")
            if operation == "layers" { body["operation"] = args["layerOperation"] as? String ?? "list" }
            if operation == "line" {
                guard let from = args["from"] as? [Double], let to = args["to"] as? [Double],
                      from.count == 2, to.count == 2 else { throw AssistantFailure.message("Use from and to drawing coordinates.") }
                body["strokes"] = [["points": [from, to]]]
            }
            guard let editor = AILink.shared.editor, let active = editor.assistantArtWorkspace?.canvas?(),
                  active.composition == editor.project.id else {
                throw AssistantFailure.message("Open Art Studio before working on its draft.")
            }
            if operation == "preview" { return try artworkPreview(active.engine, args: args) }
            let payload = try JSONSerialization.data(withJSONObject: body)
            let reply = AILink.shared.handleEditingRequest(.init(method: "POST", path: path, query: [:], headers: [:], body: payload))
            guard reply.status == 200 else { throw AssistantFailure.message(String(decoding: reply.body, as: UTF8.self)) }
            if reply.type == "image/png" { return ("Rendered the open Art Studio draft.", reply.body) }
            return (String(decoding: reply.body, as: UTF8.self), nil)
        }
        return (try await perform(["action": "art_workspace", "args": args]), nil)
    }

    static func perform(_ input: [String: Any]) async throws -> String {
        let action = input["action"] as? String ?? ""
        var args = input["args"] as? [String: Any] ?? [:]
        let link = AILink.shared
        if action == "studio_status" || action == "art_workspace" {
            guard let editor = link.editor else { throw AssistantFailure.message("Open a project first.") }
            let workspace = editor.assistantArtWorkspace
            let active = workspace?.canvas?()
            if action == "studio_status" {
                return try json(["artStudio": active != nil, "openingArtStudio": editor.assistantArtOpening,
                                 "panel": editor.panel.rawValue, "layer": editor.selectedLayerID?.uuidString ?? ""])
            }
            guard let workspace, let active, active.composition == editor.project.id else {
                throw AssistantFailure.message("Open Art Studio and wait for its draft to appear.")
            }
            let engine = active.engine
            let operation = args["operation"] as? String ?? "inspect"
            if operation != "inspect", engine.hasActiveStroke || engine.isSelectingSubject || editor.isLiveGesture {
                throw AssistantFailure.message("Finish the current canvas gesture or selection first.")
            }
            switch operation {
            case "inspect":
                let tools = workspace.tools
                let brush = tools?.activeBrush ?? engine.brush
                return try json(["liveDraft": true, "width": engine.width, "height": engine.height,
                                 "layer": active.layer?.uuidString ?? "", "activePart": engine.activeIndex,
                                 "parts": engine.layers.map { ["id": $0.id.uuidString, "name": $0.name, "visible": $0.visible,
                                                                "opacity": $0.opacity, "clipping": $0.clipping, "alphaLock": $0.alphaLock] as [String: Any] },
                                 "tool": tools?.tool.rawValue ?? "", "brush": brush.kind.rawValue,
                                 "brushSize": brush.size, "brushOpacity": brush.opacity, "stabilizer": brush.stabilizer,
                                 "hasSelection": engine.hasSelection, "selectionMode": engine.selectionMode.rawValue,
                                 "sampleSource": engine.sampleSource.rawValue, "fillExpand": engine.fillExpand,
                                 "fillTolerance": tools?.fillTolerance ?? 0.12, "gapClose": tools?.gapClose ?? 0,
                                 "wandContiguous": tools?.wandContiguous ?? true,
                                 "animating": engine.animating, "fps": engine.fps,
                                 "undo": engine.canUndo, "redo": engine.canRedo])
            case "files":
                let drafts = workspace.drafts?() ?? []
                return try json(["drafts": drafts.map { ["id": $0.id.uuidString, "name": $0.name] }])
            case "new":
                guard workspace.newDraft?(args["name"] as? String) == true else {
                    throw AssistantFailure.message("Could not create and save a new Art Studio file.")
                }
                return "Created a new Art Studio file."
            case "openFile":
                guard let id = AILink.uuid(args["id"]), workspace.openDraft?(id) == true else {
                    throw AssistantFailure.message("Choose an Art Studio file ID returned by files.")
                }
                return "Opened the Art Studio file."
            case "tool":
                guard let tools = workspace.tools else { throw AssistantFailure.message("The new draft tools are still loading.") }
                try configureDrawingTool(tools, args: args)
                return try json(["tool": tools.tool.rawValue, "brush": tools.activeBrush.kind.rawValue, "size": tools.activeBrush.size])
            case "refine":
                return try refineDrawingSelection(engine, args: args)
            case "repair":
                guard engine.hasSelection, !engine.isFloating, !engine.isSelectingSubject, !engine.hasActiveStroke else {
                    throw AssistantFailure.message("Finish the current action and select a small gap on the artwork layer.")
                }
                let name = try artworkName(args)
                let existing = Set(engine.layers.map(\.id))
                switch args["mode"] as? String ?? "ink" {
                case "ink": engine.repairInkSelection()
                case "edge": engine.repairEdgeSelection()
                case "smooth": engine.repairSmoothSelection()
                case "texture": engine.repairTextureSelection()
                default: throw AssistantFailure.message("Use ink, edge, smooth or texture.")
                }
                do {
                    while engine.isSelectingSubject {
                        guard workspace.canvas?().engine === engine, AILink.shared.editor === editor else {
                            throw AssistantFailure.message("The active Art Studio draft changed.")
                        }
                        try await Task.sleep(for: .milliseconds(50))
                    }
                    try Task.checkCancellation()
                } catch {
                    if engine.isSelectingSubject { engine.cancelSubjectSelection() }
                    throw error
                }
                guard workspace.canvas?().engine === engine, AILink.shared.editor === editor,
                      let part = engine.activeLayer, !existing.contains(part.id), engine.selectionMessage == nil else {
                    throw AssistantFailure.message(engine.selectionMessage ?? "No repair was added. Inspect the selection and surrounding paint.")
                }
                if let name { engine.renameActive(name) }
                return try json(["part": part.id.uuidString, "name": part.name])
            case "path":
                guard let tools = workspace.tools else { throw AssistantFailure.message("The draft tools are still loading.") }
                try setDrawingPath(engine, tools: tools, args: args)
            case "transform":
                try transformDrawing(engine, args: args)
            case "animation":
                if let enabled = args["enabled"] as? Bool { engine.animating = enabled }
                if let fps = args["fps"] as? Double, fps.isFinite { engine.fps = min(60, max(1, fps)) }
                if let onionSkin = args["onionSkin"] as? Bool { engine.onionSkin = onionSkin }
                if args["addFrame"] as? Bool == true, engine.animating { engine.addFrame(copyCurrent: args["copyCurrent"] as? Bool ?? false) }
                if let step = args["step"] as? Int, engine.animating, !engine.frameLayers.isEmpty {
                    engine.stepFrame(step % engine.frameLayers.count)
                }
                return try json(["animating": engine.animating, "fps": engine.fps, "frames": engine.frameLayers.count])
            case "save":
                let name = try artworkName(args)
                engine.commitFloating()
                guard let saved = workspace.save?(name) else { throw AssistantFailure.message("The draft could not be saved.") }
                return try json(["draft": saved.id.uuidString, "name": saved.name])
            case "undo": engine.undo()
            case "redo": engine.redo()
            case "send":
                let output: DrawingOutput
                switch args["output"] as? String ?? "flattened" {
                case "flattened": output = .flattened
                case "parts": output = .parts
                case "frames": output = .frames
                case "selected":
                    guard let id = AILink.uuid(args["part"]), engine.layers.contains(where: { $0.id == id }) else {
                        throw AssistantFailure.message("Choose a part ID from drawing_layers.")
                    }
                    output = .selected(id)
                default: throw AssistantFailure.message("Choose flattened, parts, frames, or selected.")
                }
                guard workspace.send?(output) == true else { throw AssistantFailure.message("Art Studio could not send this draft to the timeline.") }
                return try json(["sent": true, "layer": editor.selectedLayerID?.uuidString ?? ""])
            default: throw AssistantFailure.message("Choose an operation from Art Studio discovery.")
            }
            return try json(["ok": true, "undo": engine.canUndo, "redo": engine.canRedo])
        }

        if action == "relight" {
            guard let editor = link.editor else { throw AssistantFailure.message("Open a project first.") }
            return try relightSurface(in: editor, args: args)
        }
        if action == "text_template" {
            return try textTemplate(args, editor: link.editor)
        }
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
        if action == "rename_library_item" {
            guard let id = args["item"] as? String, let title = args["title"] as? String,
                  let item = try UserLibrary.snapshot().items.first(where: { $0.id == id }) else {
                throw AssistantFailure.message("Choose a library item ID and give it a new title.")
            }
            try UserLibrary.rename(item, to: title)
            NotificationCenter.default.post(name: libraryChanged, object: nil)
            return try json(["item": item.id, "name": title.trimmingCharacters(in: .whitespacesAndNewlines)])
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
                let name = args["studio"] as? String ?? ""
                let sourceOnly = args["sourceOnly"] as? Bool == true
                if action == "open_studio", name.caseInsensitiveCompare("artStudio") == .orderedSame,
                   let active = e.assistantArtWorkspace?.canvas?() {
                    guard !sourceOnly, args["layer"] == nil || (target != nil && target == active.layer) else {
                        throw AssistantFailure.message("Art Studio already has a different draft open. Save or Send it before opening another timeline drawing.")
                    }
                    return "Art Studio is open on its active draft."
                }
                if args["layer"] != nil || action == "select_layer" {
                    guard let target, e.project.layers.contains(where: { $0.id == target }) else {
                        throw AssistantFailure.message("Choose a layer from the open timeline.")
                    }
                    e.select(target)
                }
                if action == "select_layer" { return try json(["selected": e.selectedLayerID?.uuidString ?? ""]) }
                if name.caseInsensitiveCompare("artStudio") == .orderedSame {
                    if sourceOnly {
                        guard target != nil, e.selectedLayer?.mediaFile != nil else {
                            throw AssistantFailure.message("Choose an existing image or video layer as the draft source.")
                        }
                    }
                    let id = sourceOnly || e.selectedLayer?.drawingID != nil ? e.selectedLayerID : nil
                    let userInfo: [AnyHashable: Any]? = id.map { ["layer": $0, "sourceOnly": sourceOnly] }
                    NotificationCenter.default.post(name: openArt, object: e, userInfo: userInfo)
                    for _ in 0..<40 where e.assistantArtOpening && e.assistantArtWorkspace?.canvas?() == nil {
                        try await Task.sleep(for: .milliseconds(50))
                    }
                    guard e.assistantArtWorkspace?.canvas?() != nil else {
                        let message = sourceOnly && !e.assistantArtOpening
                            ? "Could not copy visible pixels. Check the layer, playhead and canvas size (up to 12 MP)."
                            : "Art Studio has not finished opening. Check studio_status before drawing."
                        throw AssistantFailure.message(message)
                    }
                    return "Opened Art Studio. Drawing tools now target its active draft."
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

    private static func textTemplate(_ args: [String: Any], editor: EditorState?) throws -> String {
        let library = TextMotionLibrary()
        let operation = args["operation"] as? String ?? "list"
        if operation == "list" {
            let page = try library.load().map { template in
                ["id": template.id.uuidString, "name": template.name, "duration": template.duration,
                 "hasLetterTargets": template.hasLetterTargets] as [String: Any]
            }
            return try json(["templates": page])
        }
        guard let editor, !editor.isLiveGesture, !editor.editGroupOpen,
              let id = AILink.uuid(args["layer"]),
              let i = editor.project.layers.firstIndex(where: { $0.id == id && $0.text != nil }) else {
            throw AssistantFailure.message("Choose a text layer and finish the current timeline gesture.")
        }
        let layer = editor.project.layers[i]
        switch operation {
        case "save":
            guard let title = args["title"] as? String, let template = TextMotionTemplate(name: title, layer: layer) else {
                throw AssistantFailure.message("Give the template a name and use a text layer with editable motion.")
            }
            try library.save(template)
            return try json(["id": template.id.uuidString, "name": template.name, "duration": template.duration])
        case "apply":
            guard !layer.isLocked, var text = layer.text, let templateID = AILink.uuid(args["id"]),
                  let template = try library.load().first(where: { $0.id == templateID }),
                  let animator = template.apply(to: &text, start: layer.inPoint, duration: layer.outPoint - layer.inPoint,
                                                fit: args["fit"] as? Bool ?? true, wholeTitle: args["wholeTitle"] as? Bool ?? false) else {
                throw AssistantFailure.message("Choose an unlocked title and a compatible template from My Motion.")
            }
            editor.mutate("Apply Text Motion Template") { $0.layers[i].text = text }
            return try json(["layer": id.uuidString, "animator": animator.uuidString])
        default: throw AssistantFailure.message("Choose list, save or apply for My Motion templates.")
        }
    }

    private static func relightSurface(in editor: EditorState, args: [String: Any]) throws -> String {
        guard let id = AILink.uuid(args["layer"]),
              let i = editor.project.layers.firstIndex(where: { $0.id == id && $0.supportsRelight }) else {
            throw AssistantFailure.message("Choose an image, video, group or precomp layer.")
        }
        let layer = editor.project.layers[i]
        var surface = layer.relight ?? RelightSurface()
        let operation = args["operation"] as? String ?? "inspect"
        if operation == "inspect" {
            let settings = try JSONSerialization.jsonObject(with: JSONEncoder().encode(surface))
            return try json(["layer": id.uuidString, "configured": layer.relight != nil, "surface": settings])
        }
        guard !layer.isLocked, !editor.isLiveGesture, !editor.editGroupOpen else {
            throw AssistantFailure.message("Choose an unlocked layer and finish the current gesture.")
        }
        switch operation {
        case "tune":
            let controls: [(String, ClosedRange<Double>, WritableKeyPath<RelightSurface, Double?>)] = [
                ("reliefSoftness",0...1, \.reliefSoftness), ("depthCleanup",0...1, \.depthCleanup), ("formSmoothing",0...1, \.formSmoothing),
                ("edgeRefinement",0...1, \.edgeRefinement), ("depthRange",0.1...2, \.depthRange)]
            var changed = false
            for (key, bounds, path) in controls where args[key] != nil {
                guard let value = args[key] as? Double, bounds.contains(value) else {
                    throw AssistantFailure.message("Invalid " + key + " range " + String(describing: bounds))
                }
                surface[keyPath: path] = value
                changed = true
            }
            let maxNormal = surface.maps[.depth]?.usesEstimatedDepth == true && surface.maps[.normal] == nil ? 400.0 : 200.0
            if let strength = args["normalStrength"] as? Double, (0...maxNormal).contains(strength) {
                surface.normalStrength = strength
                changed = true
            }
            if let value = args["depth"] as? Double, (0...500).contains(value) {
                surface.depth = value
                changed = true
            }
            guard changed else { throw AssistantFailure.message("Supply a valid relief control.") }
        case "generate":
            if surface.generated == nil { surface.generated = GeneratedRelief() }
            surface.enabled = true
        case "addLight":
            let type = (args["type"] as? String ?? "point")
            guard let kind = LightType(rawValue: type), surface.hasSurface, (surface.localLights?.count ?? 0) < 6 else {
                throw AssistantFailure.message("Generate or load a surface and choose a native light type. A surface can hold up to six local lights.")
            }
            let light = RelightLocalLight.starter(type: kind, size: layer.size.value(at: editor.currentTime),
                                                 number: (surface.localLights?.count ?? 0) + 1)
            surface.enabled = true
            if surface.localLights == nil {
                surface.sceneLights = false
                surface.localLights = []
            }
            surface.localLights?.append(light)
            editor.mutate("Add Local Relight Light") { $0.layers[i].relight = surface }
            return try json(["layer": id.uuidString, "light": light.id.uuidString])
        case "removeLight":
            guard let lightID = AILink.uuid(args["light"]), surface.localLights?.contains(where: { $0.id == lightID }) == true else {
                throw AssistantFailure.message("Choose a local light ID from this layer.")
            }
            surface.localLights?.removeAll { $0.id == lightID }
        case "preview":
            let values: [String: RelightPreview] = ["split": .split, "depth": .depth, "normals": .normals, "matte": .matte, "baseColor": .baseColor, "rawDepth": .rawDepth, "diffuse": .diffuse, "specular": .specular]
            let name = args["pass"] as? String ?? "composite"
            guard name == "composite" || values[name] != nil else {
                throw AssistantFailure.message("Choose composite, split, rawDepth, depth, normals, matte, baseColor, diffuse or specular.")
            }
            editor.select(id)
            editor.panel = .relight
            editor.relightComparisonLayer = nil
            editor.relightPreview = values[name]
            if let split = args["split"] as? Double, split.isFinite { editor.relightSplit = min(1, max(0, split)) }
            return try json(["layer": id.uuidString, "preview": name])
        default: throw AssistantFailure.message("Choose an operation from the relight tool schema.")
        }
        editor.mutate("Relight Surface") { $0.layers[i].relight = surface }
        return try json(["layer": id.uuidString, "generated": surface.generated != nil])
    }

    private static func configureDrawingTool(_ tools: DrawSession, args: [String: Any]) throws {
        let tool = (args["tool"] as? String).flatMap(DrawTool.init(rawValue:))
        let kind = (args["brush"] as? String).flatMap(BrushKind.init(rawValue:))
        let snap = (args["snap"] as? String).flatMap(SelectBrushSnap.init(rawValue:))
        let color = AILink.color(args["color"])
        let selectionMode = (args["selectionMode"] as? String).flatMap(SelectionMode.init(rawValue:))
        let sampleSource = (args["sampleSource"] as? String).flatMap(SampleSource.init(rawValue:))
        guard args["selectionMode"] == nil || selectionMode != nil,
              args["sampleSource"] == nil || sampleSource != nil,
              args["tool"] == nil || tool != nil, args["brush"] == nil || kind != nil,
              args["snap"] == nil || snap != nil, args["color"] == nil || color != nil else {
            throw AssistantFailure.message("Choose a native drawing tool, brush, snap mode and valid hex color.")
        }
        if let tool { tools.tool = tool }
        var brush = tools.activeBrush
        if let kind { brush.kind = kind; tools.brushName = kind.title }
        if let value = args["size"] as? Double, value.isFinite { brush.size = min(512, max(0.5, value)) }
        if let value = args["opacity"] as? Double, value.isFinite { brush.opacity = min(1, max(0, value)) }
        if let value = args["hardness"] as? Double, value.isFinite { brush.hardness = min(1, max(0, value)) }
        if let value = args["stabilizer"] as? Double, value.isFinite { brush.stabilizer = min(1, max(0, value)) }
        if let color { brush.color = color }
        tools.activeBrush = brush
        if let snap { tools.selectSnap = snap }
        if let subtract = args["subtract"] as? Bool { tools.selectSubtract = subtract }
        if let selectionMode { tools.engine.selectionMode = selectionMode }
        if let sampleSource { tools.engine.sampleSource = sampleSource }
        if let tolerance = args["fillTolerance"] as? Double, tolerance.isFinite { tools.fillTolerance = min(1, max(0, tolerance)) }
        if let gap = args["gapClose"] as? Int { tools.gapClose = min(6, max(0, gap)) }
        if let expand = args["fillExpand"] as? Int { tools.engine.fillExpand = min(8, max(0, expand)) }
        if let contiguous = args["wandContiguous"] as? Bool { tools.wandContiguous = contiguous }
        tools.engine.touch()
    }

    private static func artworkName(_ args: [String: Any]) throws -> String? {
        guard let raw = args["name"] else { return nil }
        guard let name = raw as? String, !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw AssistantFailure.message("Use a nonempty artwork name.")
        }
        return String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(80))
    }

    private static func artworkPreview(_ engine: DrawEngine, args: [String: Any]) throws -> (text: String, image: Data?) {
        let width = CGFloat(engine.width), height = CGFloat(engine.height)
        let bounds = CGRect(x: 0, y: 0, width: width, height: height)
        var crop = bounds
        if let raw = args["region"] {
            guard let uv = raw as? [Double], uv.count == 4,
                  uv.allSatisfy({ (0...1).contains($0) }),
                  uv[2] > 0, uv[3] > 0, uv[0] < 1, uv[1] < 1,
                  uv[0] + uv[2] <= 1.000001, uv[1] + uv[3] <= 1.000001 else {
                throw AssistantFailure.message("Use a normalized crop [x,y,width,height] inside the Art Studio canvas.")
            }
            crop = CGRect(x: uv[0] * width, y: uv[1] * height, width: uv[2] * width, height: uv[3] * height)
                .integral.intersection(bounds)
        }

        let background = args["background"] as? String ?? "transparent"
        guard ["transparent", "light", "dark", "both"].contains(background) else {
            throw AssistantFailure.message("Use light, dark, both, or transparent for the preview background.")
        }
        let image: CGImage?
        if let raw = args["part"] {
            guard let text = raw as? String, let part = UUID(uuidString: text),
                  engine.layers.contains(where: { $0.id == part }) else {
                throw AssistantFailure.message("Choose a part ID from Art Studio inspect.")
            }
            if let offset = args["testOffset"] {
                guard let delta = offset as? [Int], delta.count == 2 else {
                    throw AssistantFailure.message("Use integer [dx,dy] pixels for the joint test.")
                }
                image = engine.jointPreview(part: part, dx: delta[0], dy: delta[1], region: crop)
            } else {
                image = engine.partImage(for: part, region: crop)
            }
        } else {
            guard args["testOffset"] == nil else { throw AssistantFailure.message("Select a visible part ID for the joint test.") }
            image = engine.flattenedImage(includeReference: false, region: crop)
        }
        guard let image else { throw AssistantFailure.message("Could not render the Art Studio preview.") }

        let source = UIImage(cgImage: image)
        let label = args["testOffset"] == nil ? "" : "Temporary displacement preview. "
        let description = label + "Art Studio crop x=\(Int(crop.minX)), y=\(Int(crop.minY)), \(image.width) × \(image.height) canvas pixels."
        if max(width,height) <= 960 && args["region"] == nil && args["part"] == nil && background == "transparent" {
            guard let png = source.pngData() else { throw AssistantFailure.message("Could not encode the Art Studio preview.") }
            return (description, png)
        }
        let count = background == "both" ? 2 : 1
        let scale = min(1, 1024 / max(CGFloat(count) * crop.width, crop.height))
        let panel = CGSize(width: max(1, floor(crop.width * scale)), height: max(1, floor(crop.height * scale)))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = background != "transparent"
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: panel.width * CGFloat(count), height: panel.height), format: format)
        let png = renderer.pngData { context in
            for index in 0..<count {
                let rect = CGRect(origin: CGPoint(x: CGFloat(index) * panel.width, y: 0), size: panel)
                if background != "transparent" {
                    let white: CGFloat = (background == "light" || (background == "both" && index == 0)) ? 0.94 : 0.13
                    context.cgContext.setFillColor(UIColor(white: white, alpha: 1).cgColor)
                    context.cgContext.fill(rect)
                }
                source.draw(in: rect)
            }
        }
        return (description + (count == 2 ? " Light on the left, dark on the right." : ""), png)
    }

    private static func refineDrawingSelection(_ engine: DrawEngine, args: [String: Any]) throws -> String {
        let output = args["output"] as? String ?? "selection"
        guard engine.hasSelection, !engine.isFloating,
              ["selection", "part", "removeBackground", "invert"].contains(output) else {
            throw AssistantFailure.message("Make an active selection and choose a Refine Edge output.")
        }
        let name = try artworkName(args)
        let feather = min(12, max(0, args["feather"] as? Int ?? 0))
        let smooth = min(6, max(0, args["smooth"] as? Int ?? 0))
        let shift = min(12, max(-12, args["shift"] as? Int ?? 0))
        if feather != 0 || shift != 0 || smooth != 0 { engine.refineSelection(feather: feather, shift: shift, smooth: smooth) }
        switch output {
        case "part":
            guard let part = engine.liftSelectionToLayer(name: name) else {
                throw AssistantFailure.message(engine.selectionMessage ?? "Could not copy the selection into a part.")
            }
            return try json(["part": part.id.uuidString, "name": part.name])
        case "removeBackground": engine.deleteOutsideSelection()
        case "invert": engine.invertSelection()
        default: break
        }
        return try json(["output": output, "hasSelection": engine.hasSelection])
    }

    private static func setDrawingPath(_ engine: DrawEngine, tools: DrawSession, args: [String: Any]) throws {
        let action = args["action"] as? String ?? "draft"
        guard ["draft", "stroke", "fill", "select"].contains(action),
              let entries = args["anchors"] as? [[String: Any]], (2...256).contains(entries.count),
              entries.count >= (["fill", "select"].contains(action) ? 3 : 2), !engine.isFloating else {
            throw AssistantFailure.message("Provide valid Bézier anchors and finish any floating transform.")
        }
        let maximum = 4 * Double(max(engine.width, engine.height))
        func point(_ input: Any?) -> SIMD2<Double>? {
            guard let vector = AILink.vec(input), vector.x.isFinite, vector.y.isFinite,
                  abs(vector.x) <= maximum, abs(vector.y) <= maximum else { return nil }
            return SIMD2(vector.x, vector.y)
        }
        let anchors = try entries.map { entry -> PenAnchor in
            guard let p = point(entry["point"]),
                  let handle = entry["handle"] == nil ? SIMD2<Double>(0, 0) : point(entry["handle"]) else {
                throw AssistantFailure.message("Each anchor needs a point and can include a handle offset in canvas pixels.")
            }
            return PenAnchor(point: p, handle: handle)
        }
        let closed = action == "fill" || action == "select" || args["closed"] as? Bool == true
        let path = PenPath(anchors: anchors, closed: closed)
        if action == "draft" {
            tools.tool = .pen
            tools.penPath = path
        } else if action == "select" {
            engine.selectPath(path)
        } else {
            try configureDrawingTool(tools, args: args)
            let original = engine.brush
            let originalMode = engine.strokeMode
            let erasing = engine.erasing
            defer { engine.brush = original; engine.strokeMode = originalMode; engine.erasing = erasing }
            engine.brush = tools.activeBrush
            engine.strokeMode = .paint
            engine.erasing = false
            engine.applyPath(path, filled: action == "fill")
        }
    }

    private static func transformDrawing(_ engine: DrawEngine, args: [String: Any]) throws {
        let movement = AILink.vec(args["translate"]) ?? Vec2(0, 0)
        let scale = AILink.vec(args["scale"]) ?? Vec2(1, 1)
        let degrees = args["rotationDegrees"] as? Double ?? 0
        guard movement.x.isFinite, movement.y.isFinite, abs(movement.x) <= 32_768, abs(movement.y) <= 32_768,
              (0.01...64).contains(abs(scale.x)), (0.01...64).contains(abs(scale.y)), degrees.isFinite,
              args["translate"] == nil || AILink.vec(args["translate"]) != nil,
              args["scale"] == nil || AILink.vec(args["scale"]) != nil,
              !engine.isFloating, engine.beginFloating(), let transform = engine.floating else {
            throw AssistantFailure.message("Finish any open transform, then choose a visible part and valid movement, scale or rotation.")
        }
        transform.translate = SIMD2(movement.x, movement.y)
        transform.scale = SIMD2(scale.x, scale.y)
        transform.rotation = degrees.truncatingRemainder(dividingBy: 360) * .pi / 180
        engine.commitFloating()
    }

    static func aiBrush(_ args: [String: Any]) async throws -> (text: String, image: Data?) {
        guard let editor = AILink.shared.editor, !editor.isLiveGesture, !editor.editGroupOpen else {
            throw AssistantFailure.message("Open the drawing and finish the active gesture first.")
        }
        let id = AILink.uuid(args["layer"])
        if args["layer"] != nil, id == nil { throw AssistantFailure.message("Choose a valid drawing layer.") }
        let active = editor.assistantArtWorkspace?.canvas?()
        let live = active.flatMap { draft in
            draft.composition == editor.project.id && (id == nil || id == draft.layer) ? draft.engine : nil
        }
        let layer = id.flatMap { id in editor.project.layers.first(where: { $0.id == id && !$0.isLocked }) }
        guard let engine = live ?? layer.flatMap({ editor.makeDrawEngine(editing: $0) }),
              !engine.hasActiveStroke, !engine.isSelectingSubject, !engine.isFloating else {
            throw AssistantFailure.message("Select an unlocked drawing or still image for the AI Brush.")
        }
        if live == nil, let layer, layer.drawingID == nil {
            guard case .image = layer.content, engine.layers.count >= 2 else {
                throw AssistantFailure.message("Use a readable still image or linked drawing. For video use Cutout Studio.")
            }
            // The native redraw engine places an empty paint layer above the rendered image.
            engine.activeIndex = engine.placementSource == nil ? engine.layers.count - 2 : 0
        }
        let mode = args["mode"] as? String ?? "preview"
        let snap = args["snap"] as? String ?? "subject"
        let radius = args["radius"] as? Double ?? 24
        guard ["preview", "erase", "keep"].contains(mode), ["subject", "edges", "none"].contains(snap),
              radius.isFinite, (0.5...256).contains(radius),
              let raw = args["points"] as? [[Double]], (1...2_000).contains(raw.count),
              raw.allSatisfy({ $0.count == 2 && (-radius...(Double(engine.width) + radius)).contains($0[0])
                  && (-radius...(Double(engine.height) + radius)).contains($0[1]) }),
              let first = raw.first else {
            throw AssistantFailure.message("Use drawing-space [x,y] points, radius 0.5–256, and preview, erase or keep.")
        }
        let snapshot = editor.project
        engine.beginSelectStroke(at: SIMD2(first[0], first[1]), radius: radius, subtract: args["subtract"] as? Bool ?? false)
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
        guard AILink.shared.editor === editor, editor.project == snapshot, !engine.hasActiveStroke,
              !editor.isLiveGesture, !editor.editGroupOpen else {
            throw AssistantFailure.message("The drawing changed during selection. Inspect it and retry.")
        }
        if let live {
            guard let current = editor.assistantArtWorkspace?.canvas?(), current.engine === live else {
                throw AssistantFailure.message("The active Art Studio file changed during selection.")
            }
            if mode == "preview" {
                guard let png = engine.selectionPreviewPNG() else { throw AssistantFailure.message("Could not render the selection.") }
                return ("The tinted area is the live draft selection. Artwork pixels are unchanged.", png)
            }
            if mode == "keep" { engine.invertSelection() }
            engine.deleteSelection()
            return ("Applied the AI Brush to the open draft. Use save or Send when ready.", engine.flattenedPNG())
        }
        if mode != "erase" { engine.invertSelection() }
        engine.deleteSelection()
        if mode == "preview" {
            guard let png = engine.flattenedPNG() else { throw AssistantFailure.message("Could not preview the brush selection.") }
            return ("AI Brush selection preview from the drawing. The project is unchanged.", png)
        }
        try editor.finishDrawing(engine, editing: layer?.drawingID == nil ? nil : id, output: .flattened)
        return (layer?.drawingID == nil ? "Saved the AI Brush result as a separate drawing above the source." :
                "Applied the AI Brush to the drawing in one undoable edit.", nil)
    }

    static func importLibraryMedia(_ args: [String: Any], attachment: AssistantAttachment?) async throws -> String {
        guard let rawDestination = args["destination"] as? String,
              let destination = LibraryMediaTransfer.Destination(rawValue: rawDestination) else {
            throw AssistantFailure.message("Choose destination overlay or sound.")
        }
        let folder = AILink.uuid(args["folder"])
        guard args["folder"] == nil || folder != nil else {
            throw AssistantFailure.message("Choose a destination folder ID returned by the library tool.")
        }
        let source: URL
        let temporary: Bool
        let title: String?
        switch args["source"] as? String ?? "attachment" {
        case "attachment":
            guard let attachment else { throw AssistantFailure.message("Choose an attached image, audio or video file.") }
            (source, temporary) = try attachment.localFile()
            title = args["title"] as? String ?? attachment.name
        case "web":
            guard let raw = args["url"] as? String, let url = URL(string: raw) else {
                throw AssistantFailure.message("Use a direct public HTTPS link to the media file.")
            }
            let download = try await AssistantMediaDownload.fetch(url, title: args["title"] as? String)
            source = download.0
            title = download.1
            temporary = true
        case "layer":
            guard let editor = AILink.shared.editor,
                  let id = AILink.uuid(args["layer"]),
                  let layer = editor.project.layers.first(where: { $0.id == id }) else {
                throw AssistantFailure.message("Choose a media layer from the active timeline.")
            }
            let file: String
            switch layer.content {
            case .image(let name, _, _), .video(let name, _, _, _), .audio(let name, _): file = name
            default: throw AssistantFailure.message("Choose an image, audio or video layer with a source file.")
            }
            source = editor.mediaURL(file)
            title = args["title"] as? String ?? layer.name
            temporary = false
        default: throw AssistantFailure.message("Choose source attachment, web or layer.")
        }
        defer { if temporary { try? FileManager.default.removeItem(at: source) } }
        let start = args["start"] as? Double
        let end = args["end"] as? Double
        guard args["start"] == nil || start != nil, args["end"] == nil || end != nil else {
            throw LibraryMediaTransfer.Failure.invalidRange
        }
        let item = try await LibraryMediaTransfer.save(source, to: destination, title: title, folder: folder, start: start, end: end)
        NotificationCenter.default.post(name: libraryChanged, object: nil)
        return try json(["item": item.id, "name": item.name, "destination": destination.rawValue])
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
