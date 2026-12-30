import Foundation
import UIKit

/// The rest of the editor over AI Link: projects, layers, properties + keyframes, effects, presets, easing and
/// contact sheets — everything you can do in the editor except Settings (key / connection) and deleting projects.
/// Every change is one undo step in the app.
extension AILink {
    /// Set by the root view: opens a project in the editor.
    static var openProject: ((Project) -> Void)?
    static var closeProject: (() -> Void)?

    private func rigAction(_ a: [String: Any], _ e: EditorState) -> HTTPResponse {
        let command = a["command"] as? String ?? "inspect"
        func point(_ value: Any?) -> Vec2? {
            guard let pair = value as? [Double], pair.count == 2, pair.allSatisfy(\.isFinite) else { return nil }
            return Vec2(pair[0], pair[1])
        }
        let id = UUID(uuidString: a["bone"] as? String ?? a["id"] as? String ?? "")
        switch command {
        case "inspect":
            return .json(["bones": e.project.layers.compactMap { layer -> [String: String]? in
                guard let bone = layer.bone else { return nil }
                return ["id": layer.id.uuidString, "name": layer.name, "artwork": bone.artworkID.uuidString]
            }])
        case "add_bone":
            guard let art = (a["artwork"] as? String).flatMap(UUID.init(uuidString:)),
                  let start = point(a["start"]), let end = point(a["end"]),
                  let added = e.addBone(artworkID: art, parentID: (a["parent"] as? String).flatMap(UUID.init(uuidString:)), start: start, end: end) else { return Self.need("artwork, start, end") }
            return .json(["ok": true, "id": added.uuidString])
        case "select_bone": guard let id else { return Self.need("bone") }; e.selectAuthoringBone(id)
        case "reparent_bone":
            guard let id, let parent = (a["parent"] as? String).flatMap(UUID.init(uuidString:)) else { return Self.need("bone, parent") }
            e.reparentAuthoringBone(id, to: parent)
        case "delete_bone": guard let id else { return Self.need("bone") }; e.deleteAuthoringBone(id)
        case "move_rest_joint": guard let id, let p = point(a["point"]) else { return Self.need("bone, point") }; e.moveBoneRestJoint(id, to: p)
        case "pose_bone": guard let id, let p = point(a["point"]) else { return Self.need("bone, point") }; e.poseBone(id, atCanvas: p)
        default: return .json(["error": "unsupported rig command"], status: 400)
        }
        return .json(["ok": true])
    }

    private struct DrawingTarget {
        let engine: DrawEngine
        let layer: UUID?
        let isDraft: Bool
    }

    private func drawingTarget(_ a: [String: Any], _ e: EditorState, allowNew: Bool = false) throws -> DrawingTarget {
        let id = Self.uuid(a["layer"])
        if a["layer"] != nil, id == nil { throw AssistantFailure.message("Choose a valid drawing layer ID.") }
        if e.assistantArtOpening { throw AssistantFailure.message("Art Studio is still opening.") }
        if let draft = e.assistantArtWorkspace?.canvas?(), draft.composition == e.project.id, id == nil || id == draft.layer {
            guard !draft.engine.hasActiveStroke, !draft.engine.isSelectingSubject else {
                throw AssistantFailure.message("The Art Studio canvas is busy. Let the current stroke or selection finish.")
            }
            return DrawingTarget(engine: draft.engine, layer: draft.layer, isDraft: true)
        }
        let layer = id.flatMap { id in e.project.layers.first { $0.id == id } }
        guard (id == nil ? allowNew : layer?.drawingID != nil), let engine = e.makeDrawEngine(editing: layer) else {
            throw AssistantFailure.message("Choose a linked drawing or open an Art Studio draft.")
        }
        return DrawingTarget(engine: engine, layer: id, isDraft: false)
    }

    private func finishDrawingTarget(_ target: DrawingTarget, in e: EditorState, result: [String: Any]) -> HTTPResponse {
        var result = result
        result["ok"] = true
        result["liveDraft"] = target.isDraft
        if target.isDraft {
            result["layer"] = target.layer?.uuidString ?? ""
            return .json(result)
        }
        do { try e.finishDrawing(target.engine, editing: target.layer, output: .flattened) }
        catch { return .json(["error": "could not save drawing: \(error)"], status: 500) }
        result["layer"] = e.selectedLayerID?.uuidString ?? ""
        return .json(result)
    }

    private func drawingAction(_ a: [String: Any], _ e: EditorState) -> HTTPResponse {
        let target: DrawingTarget
        do { target = try drawingTarget(a, e) }
        catch { return .json(["error": error.localizedDescription], status: 409) }
        let engine = target.engine
        let operation = a["operation"] as? String ?? ""
        if operation == "list" {
            return .json(["layers": engine.layers.enumerated().map { index, part in
                ["id": part.id.uuidString, "index": index, "name": part.name, "visible": part.visible, "opacity": part.opacity] as [String: Any]
            }, "activeIndex": engine.activeIndex, "liveDraft": target.isDraft])
        }
        let index: Int
        if a["part"] != nil {
            guard let part = Self.uuid(a["part"]), let found = engine.layers.firstIndex(where: { $0.id == part }) else {
                return Self.need("existing Art Studio part ID")
            }
            index = found
        } else {
            index = a["index"] as? Int ?? engine.activeIndex
        }
        guard engine.layers.indices.contains(index),
              ["add", "duplicate", "delete", "up", "down", "set", "select", "mergeDown"].contains(operation) else {
            return Self.need("valid drawing layer index and operation")
        }
        engine.activeIndex = index
        switch operation {
        case "add":
            guard engine.addLayer(name: a["name"] as? String) != nil else {
                return .json(["error": "could not allocate drawing layer"], status: 500)
            }
        case "select": return .json(["ok": true, "activeIndex": index, "part": engine.layers[index].id.uuidString,
                                      "liveDraft": target.isDraft])
        case "duplicate": engine.duplicateActiveLayer()
        case "delete": engine.deleteActiveLayer()
        case "mergeDown": engine.mergeDown()
        case "up": engine.moveLayer(from: index, to: min(index + 1, engine.layers.count - 1))
        case "down": engine.moveLayer(from: index, to: max(index - 1, 0))
        case "set":
            guard let active = engine.activeLayer else { return Self.need("drawing layer") }
            if let name = a["name"] as? String { active.name = name }
            if let opacity = a["opacity"] as? Double, opacity.isFinite { active.opacity = min(1, max(0, opacity)) }
            if let blend = (a["blend"] as? String).flatMap(BlendMode.init(rawValue:)) { active.blend = blend }
            if let visible = a["visible"] as? Bool { active.visible = visible }
            if let clipping = a["clipping"] as? Bool { active.clipping = clipping }
            if let alphaLock = a["alphaLock"] as? Bool { active.alphaLock = alphaLock }
            engine.revision += 1
        default: return .json(["error": "unsupported drawing operation"], status: 400)
        }
        return finishDrawingTarget(target, in: e, result: ["layers": engine.layers.count, "activeIndex": engine.activeIndex,
                                                          "part": engine.activeLayer?.id.uuidString ?? ""])
    }

    func handleEditor(_ r: HTTPRequest) -> HTTPResponse? {
        let a = ((try? JSONSerialization.jsonObject(with: r.body)) as? [String: Any]) ?? [:]
        if r.method == "GET" && (r.path == "/editor/capabilities" || r.path == "/capabilities") {
            return .json(["rig": ["inspect", "add_bone", "select_bone", "reparent_bone", "delete_bone", "move_rest_joint", "pose_bone"],
                          "artStudio": ["strokes", "fill", "eraseFill", "selectWand", "selectOpaque", "clearSelection", "flipHorizontal", "flipVertical", "add", "duplicate", "delete", "up", "down", "set"],
                          "export": ["start", "status", "cancel", "temporaryAudioTransfer"],
                          "actions": ["openMotionPath", "motionPathCapture", "simplifyMotionPath", "writeMotionPath", "addBeatMarker"],
                          "lutRoutes": ["/studio/luts", "/studio/lut/apply", "/studio/lut/preview"],
                          "editingRoutes": ["/timeline", "/groups/create", "/groups/ungroup", "/editor/group",
                                            "/precomp/open", "/precomp/close", "/masks/path", "/layers/expression", "/effects/expression",
                                            "/layers/graph", "/rig/ik", "/rig/remove"] + Self.advancedEditingRoutes])
        }
        switch (r.method, r.path) {
        case ("GET", "/studio/luts"):
            return .json(["luts": Array(Set(LUTLibrary.builtInFiles + LUTLibrary.shared.names())).sorted()])
        case ("POST", "/export/start"): return startLinkExport(a)
        case ("POST", "/export/status"): return linkExportStatus(a)
        case ("GET", "/export/audio"):
            guard let id = Self.uuid(r.query["job"]), let job = exportJobs[id],
                  job["status"] as? String == "completed", let path = job["file"] as? String else {
                return .json(["error": "Use a completed audio export job from this app session."], status: 404)
            }
            let url = URL(fileURLWithPath: path)
            let type: String
            switch url.pathExtension.lowercased() {
            case "wav": type = "audio/wav"
            case "m4a": type = "audio/mp4"
            default: return Self.need("an Audio WAV or Audio M4A export job")
            }
            guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize else {
                return .json(["error": "Export file is unavailable."], status: 404)
            }
            guard size <= 8 * 1024 * 1024 else {
                return .json(["error": "Audio exceeds 8 MiB. Export a shorter range or use M4A."], status: 413)
            }
            guard let bytes = try? Data(contentsOf: url, options: .mappedIfSafe) else {
                return .json(["error": "Could not read the completed export."], status: 404)
            }
            return HTTPResponse(status: 200, type: type, body: bytes)
        case ("POST", "/export/cancel"):
            guard let id = (a["job"] as? String).flatMap(UUID.init(uuidString:)), let exporter = activeExports[id] else { return Self.need("active job") }
            exporter.cancel()
            return .json(["ok": true])
        case ("GET", "/projects"):
            let query = r.query["query"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let list = ProjectStore.shared.list().filter { query.isEmpty || $0.name.localizedCaseInsensitiveContains(query) }.map { ["id": $0.id.uuidString, "name": $0.name, "width": $0.width, "height": $0.height,
                                                         "fps": $0.fps, "duration": $0.duration, "open": $0.id == editor?.rootProject.id] as [String: Any] }
            return .json(["projects": list])
        case ("POST", "/projects/create"):
            guard let open = Self.openProject else { return .json(["error": "Project navigation is unavailable."], status: 409) }
            editor?.saveNow()
            if let error = editor?.saveError { return .json(["error": error], status: 409) }
            let w = (a["width"] as? Int) ?? 1080, h = (a["height"] as? Int) ?? 1920
            var p = Project.new(name: (a["name"] as? String) ?? "AI Project", width: min(8192, max(16, w / 2 * 2)), height: min(8192, max(16, h / 2 * 2)),
                                fps: (a["fps"] as? Double) ?? 30, duration: 5, background: Self.color(a["background"]) ?? .black)
            p.autoLength = true
            do { try ProjectStore.shared.save(p) }
            catch { return .json(["error": "Could not save the new project."], status: 500) }
            open(p)
            return .json(["ok": true, "id": p.id.uuidString, "note": "opened in the editor"])
        case ("POST", "/projects/open"):
            guard let id = Self.uuid(a["id"]) else { return Self.need("project ID") }
            if editor?.rootProject.id == id { return .json(["ok": true, "id": id.uuidString]) }
            guard let open = Self.openProject else { return .json(["error": "Project navigation is unavailable."], status: 409) }
            guard let p = try? ProjectStore.shared.load(id) else { return .json(["error": "project not found"], status: 404) }
            editor?.saveNow()
            if let error = editor?.saveError { return .json(["error": error], status: 409) }
            open(p)
            return .json(["ok": true, "id": id.uuidString])
        case ("POST", "/projects/duplicate"):
            guard let id = Self.uuid(a["id"]), let p = try? ProjectStore.shared.duplicate(id) else { return .json(["error": "project not found"], status: 404) }
            return .json(["ok": true, "id": p.id.uuidString])
        case ("POST", "/projects/rename"):
            guard let e = editor, let name = a["name"] as? String else { return .noProject }
            e.mutate("Rename") { $0.name = name }
            return .json(["ok": true])
        default: break
        }
        guard let e = editor else { return r.path.hasPrefix("/layers") || r.path.hasPrefix("/effects") || r.path.hasPrefix("/presets") || r.path.hasPrefix("/ease") || r.path == "/render/sheet" || r.path == "/timeline" ? .noProject : nil }
        switch (r.method, r.path) {
        case ("GET", "/timeline"):
            return .json(["time": e.currentTime, "duration": e.project.duration,
                          "composition": e.project.id.uuidString, "selected": e.selectedLayerID?.uuidString ?? "",
                          "fps": e.project.fps, "playing": e.isPlaying,
                          "revision": e.project.id.uuidString + "/" + String(e.geometryRevision),
                          "busy": e.isLiveGesture || e.editGroupOpen,
                          "beatMarkers": e.project.markers,
                          "layers": e.project.layers.map { layer in
                ["id": layer.id.uuidString, "name": layer.name, "inPoint": layer.inPoint,
                 "outPoint": layer.outPoint, "visible": layer.isVisible, "is3D": layer.is3D, "locked": layer.isLocked,
                 "effects": layer.effects.map { ["id": $0.id.uuidString, "type": $0.typeID] }] as [String: Any]
            }])
        case ("POST", "/groups/create"), ("POST", "/groups/ungroup"), ("POST", "/editor/group"):
            let command = r.path == "/groups/create" ? "create" :
                (r.path == "/groups/ungroup" ? "ungroup" : a["command"] as? String)
            if command == "create" {
                guard let raw = a["layers"] as? [String], !raw.isEmpty else { return Self.need("layers") }
                let ids = Set(raw.compactMap(UUID.init(uuidString:)))
                guard ids.count == raw.count, ids.allSatisfy({ id in
                    e.project.layers.contains { $0.id == id && !$0.isLocked && $0.content != .camera && $0.content != .light }
                }) else { return Self.need("valid unlocked layers") }
                e.multiSelection = ids
                e.groupSelected()
                guard let group = e.selectedLayer, group.isGroup, !ids.contains(group.id) else {
                    return .json(["error": "could not group layers"], status: 409)
                }
                return .json(["ok": true, "id": group.id.uuidString])
            }
            guard let id = Self.uuid(a["group"] ?? a["layer"]),
                  e.project.layers.contains(where: { $0.id == id && $0.isGroup && !$0.isLocked }) else { return Self.need("unlocked group") }
            if command == "ungroup" {
                e.select(id)
                e.ungroupSelected()
                guard !e.project.layers.contains(where: { $0.id == id }) else {
                    return .json(["error": "could not ungroup layers"], status: 409)
                }
                return .json(["ok": true])
            }
            if command == "duplicate" {
                e.duplicateGroup(id)
                guard let group = e.selectedLayer, group.isGroup, group.id != id else {
                    return .json(["error": "could not duplicate group"], status: 409)
                }
                return .json(["ok": true, "id": group.id.uuidString])
            }
            return Self.need("create, ungroup, or duplicate")
        case ("POST", "/precomp/open"):
            guard let id = Self.uuid(a["layer"] ?? a["id"]),
                  let layer = e.project.layers.first(where: { $0.id == id }),
                  case .precomp = layer.content else { return Self.need("precomp layer") }
            let previous = e.project.id
            e.select(id)
            e.openPrecomp()
            guard e.project.id != previous else { return .json(["error": "could not open precomp"], status: 409) }
            return .json(["ok": true, "composition": e.project.id.uuidString])
        case ("POST", "/precomp/close"):
            guard e.isInPrecomp else { return .json(["error": "no nested composition is open"], status: 409) }
            e.closePrecomp()
            return .json(["ok": true, "composition": e.project.id.uuidString])
        case ("POST", "/editor/rig"): return rigAction(a, e)
        case ("POST", "/draw/layer"): return drawingAction(a, e)
        case ("POST", "/draw/strokes"): return drawingStrokes(a, e)
        case ("POST", "/draw/preview"):
            guard UIApplication.shared.applicationState != .background else {
                return .json(["error": "Open AWIeffect to preview the drawing."], status: 409)
            }
            do {
                let target = try drawingTarget(a, e)
                guard let png = target.engine.flattenedPNG(includeReference: target.isDraft) else {
                    return .json(["error": "Could not render the drawing."], status: 500)
                }
                return HTTPResponse(status: 200, type: "image/png", body: png)
            } catch { return .json(["error": error.localizedDescription], status: 409) }
        case ("POST", "/draw/operations"): return drawingOperations(a, e)
        case ("POST", "/studio/lut/apply"), ("POST", "/studio/lut/preview"):
            return lutCommand(preview: r.path.hasSuffix("/preview"), a, e)
        case ("POST", "/rig/ik"):
            guard let upper = Self.uuid(a["upper"]), let lower = Self.uuid(a["lower"]), upper != lower,
                  [upper, lower].allSatisfy({ id in e.project.layers.contains { $0.id == id && !$0.isLocked } }),
                  e.project.layers.first(where: { $0.id == lower })?.ik == nil else {
                return Self.need("distinct unlocked upper and lower layers without an existing IK owner")
            }
            let controller = Self.uuid(a["controller"])
            if a["controller"] != nil {
                guard let controller, controller != upper, controller != lower,
                      e.project.layers.contains(where: { $0.id == controller && !$0.isLocked }) else {
                    return Self.need("valid unlocked controller")
                }
            }
            e.select(lower)
            e.makeIK(upper: upper, controller: controller)
            guard e.project.layers.first(where: { $0.id == lower })?.ik != nil else {
                return .json(["error": "native IK engine could not bind these layers"], status: 409)
            }
            return .json(["ok": true, "layer": lower.uuidString])
        case ("POST", "/rig/remove"):
            guard let id = Self.uuid(a["layer"]),
                  e.project.layers.contains(where: { $0.id == id && !$0.isLocked && $0.ik != nil }) else {
                return Self.need("unlocked IK owner layer")
            }
            e.select(id)
            e.removeIK()
            guard e.project.layers.first(where: { $0.id == id })?.ik == nil else {
                return .json(["error": "could not remove IK"], status: 409)
            }
            return .json(["ok": true])
        case ("POST", "/masks/path"):
            guard let id = Self.uuid(a["layer"]),
                  let index = e.project.layers.firstIndex(where: { $0.id == id && !$0.isLocked }),
                  let points = a["points"] as? [[Double]], (3...512).contains(points.count),
                  points.allSatisfy({ $0.count == 2 && $0.allSatisfy { $0.isFinite && abs($0) <= 65_536 } }) else {
                return Self.need("unlocked layer and 3–512 layer-local [x,y] vertices")
            }
            let mode = (a["mode"] as? String).flatMap(MaskMode.init(rawValue:)) ?? .add
            let path = BezierPath(vertices: points.map { PathVertex(point: Vec2($0[0], $0[1])) })
            var mask = LayerMask(name: a["name"] as? String ?? "Mask", path: Animated(path))
            mask.mode = mode
            mask.inverted = a["inverted"] as? Bool ?? false
            mask.feather = Animated(min(1024, max(0, a["feather"] as? Double ?? 0)))
            e.mutate("Add Mask") { $0.layers[index].masks.append(mask) }
            return .json(["ok": true, "id": mask.id.uuidString])
        case ("POST", "/layers/expression"), ("POST", "/layers/graph"):
            guard let id = Self.uuid(a["layer"]),
                  e.project.layers.contains(where: { $0.id == id && !$0.isLocked }),
                  let key = (a["property"] as? String).flatMap(PropertyKey.init(rawValue:)) else {
                return Self.need("unlocked layer and valid property")
            }
            if r.path == "/layers/expression" {
                e.select(id)
                let clear = a["clear"] as? Bool == true || a["expression"] is NSNull
                let source = (a["expression"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                guard clear || (source.map { !$0.isEmpty } ?? false) else {
                    return Self.need("expression text, or clear true")
                }
                e.setExpression(key, clear ? nil : source, enable: true)
            } else {
                guard let out = Self.vec(a["out"]), let into = Self.vec(a["in"]),
                      [out.x, out.y, into.x, into.y].allSatisfy(\.isFinite),
                      (0...1).contains(out.x), (0...1).contains(into.x) else {
                    return Self.need("normalized out and in handles")
                }
                e.select(id)
                e.setEase(key, segment: a["segment"] as? Int,
                          interpolation: (a["interpolation"] as? String).flatMap(Interpolation.init(rawValue:)) ?? .bezier,
                          out: EaseHandle(x: out.x, y: out.y), into: EaseHandle(x: into.x, y: into.y))
            }
            return .json(["ok": true])
        case ("POST", "/layers/add"): return addLayer(a, e)
        case ("POST", "/layers/edit"): return editLayer(a, e)
        case ("POST", "/layers/delete"):
            guard let id = Self.uuid(a["id"]), e.project.layers.contains(where: { $0.id == id && !$0.isLocked }) else {
                return Self.need("existing unlocked layer id")
            }
            e.select(id)
            e.deleteSelected()
            guard !e.project.layers.contains(where: { $0.id == id }) else {
                return .json(["error": "Layer could not be deleted."], status: 409)
            }
            return .json(["ok": true, "deleted": id.uuidString])
        case ("POST", "/layers/duplicate"):
            guard let id = Self.uuid(a["id"]) else { return Self.need("id") }
            e.select(id); e.duplicateSelected(); return .json(["ok": true, "id": e.selectedLayerID?.uuidString ?? ""])
        case ("POST", "/layers/reorder"):
            guard let id = Self.uuid(a["id"]), let from = e.project.layers.firstIndex(where: { $0.id == id }), let to = a["index"] as? Int else { return Self.need("id, index") }
            e.reorderLayer(from: from, to: max(0, min(e.project.layers.count - 1, to))); return .json(["ok": true])
        case ("POST", "/layers/split"):
            guard let id = Self.uuid(a["id"]) else { return Self.need("id") }
            e.select(id); e.seek((a["time"] as? Double) ?? e.currentTime); e.splitSelected(); return .json(["ok": true])
        case ("POST", "/effects/add"):
            guard let id = Self.uuid(a["layer"]),
                  let layer = e.project.layers.first(where: { $0.id == id && !$0.isLocked }),
                  let type = a["type"] as? String, let definition = EffectRegistry.definition(type) else {
                return Self.need("unlocked layer and installed effect type")
            }
            let previous = Set(layer.effects.map(\.id))
            e.select(id)
            e.addEffect(definition)
            guard let effect = e.project.layers.first(where: { $0.id == id })?.effects.last,
                  !previous.contains(effect.id) else { return .json(["error": "Effect could not be added."], status: 409) }
            if let params = a["params"] as? [String: Any] {
                setParams(e, layer: id, effect: effect.id, params, at: a["time"] as? Double, key: a["keyframe"] as? Bool ?? false)
            }
            return .json(["ok": true, "effect": effect.id.uuidString])
        case ("POST", "/effects/set"):
            guard let id = Self.uuid(a["layer"]), let eid = Self.uuid(a["effect"]), let params = a["params"] as? [String: Any],
                  let layer = e.project.layers.first(where: { $0.id == id && !$0.isLocked }),
                  let effect = layer.effects.first(where: { $0.id == eid }) else {
                return Self.need("unlocked layer, effect instance and params")
            }
            guard params.allSatisfy({ effect.params[$0.key] != nil }) else { return Self.need("registered effect parameter IDs") }
            setParams(e, layer: id, effect: eid, params, at: a["time"] as? Double, key: a["keyframe"] as? Bool ?? false)
            return .json(["ok": true])
        case ("POST", "/effects/expression"):
            guard let id = Self.uuid(a["layer"]), let eid = Self.uuid(a["effect"]), let key = a["param"] as? String,
                  let i = e.project.layers.firstIndex(where: { $0.id == id && !$0.isLocked }),
                  let j = e.project.layers[i].effects.firstIndex(where: { $0.id == eid }),
                  let param = e.project.layers[i].effects[j].params[key] else {
                return Self.need("unlocked layer, effect instance and parameter ID")
            }
            let clear = a["clear"] as? Bool == true || a["expression"] is NSNull
            let source = (a["expression"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            guard clear || (source.map { !$0.isEmpty } ?? false) else {
                return Self.need("expression text or clear true")
            }
            let value = clear ? nil : source
            let enabled = a["enabled"] as? Bool ?? true
            func apply<V: ExpressionValue>(_ animation: Animated<V>) -> Animated<V> {
                var copy = animation
                copy.expression = value
                copy.expressionEnabled = enabled
                return copy
            }
            let edited: ParamValue
            switch param {
            case .number(let animation): edited = .number(apply(animation))
            case .point(let animation): edited = .point(apply(animation))
            case .color(let animation): edited = .color(apply(animation))
            default: return Self.need("numeric, point or color effect parameter")
            }
            e.mutate("Effect Expression") { $0.layers[i].effects[j].params[key] = edited }
            return .json(["ok": true, "effect": eid.uuidString, "param": key])
        case ("POST", "/effects/remove"):
            guard let id = Self.uuid(a["layer"]), let eid = Self.uuid(a["effect"]) else { return Self.need("layer, effect") }
            e.mutate("AI Remove Effect") { p in if let i = p.layers.firstIndex(where: { $0.id == id }) { p.layers[i].effects.removeAll { $0.id == eid } } }
            return .json(["ok": true])
        case ("POST", "/presets/apply"):
            guard let id = Self.uuid(a["layer"]), let kind = a["kind"] as? String, let pid = a["id"] as? String else { return Self.need("layer, kind (text|title|layer), id") }
            e.select(id)
            if let t = a["time"] as? Double { e.seek(t) }
            switch kind {
            case "text":
                guard let p = TextPresetLibrary.animation(pid) else { return .json(["error": "unknown text animation"], status: 404) }
                e.applyLibraryPreset(p, duration: a["duration"] as? Double, snapToBeats: a["snapToBeats"] as? Bool ?? false)
            case "title", "look":
                if let s = TitleStyles.all.first(where: { $0.id == pid }) { e.applyTitleStyle(s) }
                else if let l = TextPresetLibrary.look(pid) { e.applyTextLook(l) }
                else { return .json(["error": "unknown title style"], status: 404) }
            default: guard let p = PresetLibrary.all.first(where: { $0.id == pid }) else { return .json(["error": "unknown layer preset"], status: 404) }; e.applyPreset(p)
            }
            return .json(["ok": true])
        case ("POST", "/ease"):
            // {layer, property (position/scale/rotation/opacity/anchor/positionZ/rotationX/rotationY), curve: EaseCurve kind or "easy"/"linear"/"hold", segment?}
            guard let id = Self.uuid(a["layer"]), let prop = (a["property"] as? String).flatMap(PropertyKey.init(rawValue:)), let c = a["curve"] as? String else {
                return Self.need("layer, property, curve")
            }
            e.select(id)
            let seg = a["segment"] as? Int
            if let kind = EaseCurve.Kind(rawValue: c) {
                e.setEase(prop, segment: seg, interpolation: .bezier, out: .easyOut, into: .easyIn, curve: EaseCurve(kind))
            } else if let p = EasePreset.all.first(where: { $0.id == c || $0.name.lowercased() == c.lowercased() }) {
                e.setEase(prop, segment: seg, interpolation: p.interpolation, out: p.out, into: p.into, curve: nil)
            } else { return .json(["error": "unknown curve", "curves": EaseCurve.Kind.allCases.map(\.rawValue) + EasePreset.all.map(\.id)], status: 404) }
            return .json(["ok": true])
        case ("POST", "/render/sheet") where UIApplication.shared.applicationState == .background:
            return .json(["error": "AWIeffect is in the background: come back to the app to preview frames (edits still work)."], status: 409)
        case ("POST", "/render/sheet"):
            // start/end (seconds) give a dense strip over a range: scrub-like motion check, frame numbers labeled.
            if let value = a["times"] {
                let lastFrame = max(0, e.project.duration - 1 / Double(max(e.project.fps, 1)))
                guard let times = value as? [Double], (1...8).contains(times.count),
                      times.allSatisfy({ $0.isFinite && $0 >= 0 && $0 <= lastFrame }) else {
                    return Self.need("1–8 valid composition timestamps")
                }
                return contactSheet(e, count: times.count, size: 360, explicitTimes: times.sorted())
            }
            return contactSheet(e, count: max(1, min(36, Int(r.query["count"] ?? "") ?? 6)), size: Double(r.query["size"] ?? "") ?? 360,
                                start: Double(r.query["start"] ?? ""), end: Double(r.query["end"] ?? ""))
        default:
            return handleAdvancedEditor(r, a, e)
        }
    }

    private func drawingStrokes(_ a: [String: Any], _ e: EditorState) -> HTTPResponse {
        guard UIApplication.shared.applicationState != .background else {
            return .json(["error": "Open AWIeffect to draw on the Metal canvas."], status: 409)
        }
        guard let strokes = a["strokes"] as? [[String: Any]], !strokes.isEmpty, strokes.count <= 100 else {
            return Self.need("1–100 strokes")
        }
        var paths: [[(SIMD2<Double>, Double)]] = []
        for stroke in strokes {
            guard let raw = stroke["points"] as? [[NSNumber]], !raw.isEmpty, raw.count <= 2_000 else { return Self.need("1–2000 points per stroke") }
            var points: [(SIMD2<Double>, Double)] = []
            for item in raw {
                guard item.count >= 2, item.count <= 3 else { return Self.need("[x,y,pressure?] points") }
                let x = item[0].doubleValue, y = item[1].doubleValue
                guard x.isFinite, y.isFinite, abs(x) <= 32_768, abs(y) <= 32_768 else { return Self.need("finite canvas coordinates") }
                let pressure = item.count == 3 ? min(1, max(0.01, item[2].doubleValue)) : 1
                points.append((SIMD2(x, y), pressure))
            }
            paths.append(points)
        }
        let target: DrawingTarget
        do { target = try drawingTarget(a, e, allowNew: true) }
        catch { return .json(["error": error.localizedDescription], status: 409) }
        let engine = target.engine
        let previous = (engine.brush, engine.strokeMode, engine.erasing)
        defer { (engine.brush, engine.strokeMode, engine.erasing) = previous }
        if let kind = a["brush"] as? String, let selected = BrushKind(rawValue: kind) { engine.brush.kind = selected }
        if let size = a["size"] as? Double, size.isFinite { engine.brush.size = min(512, max(0.5, size)) }
        if let opacity = a["opacity"] as? Double, opacity.isFinite { engine.brush.opacity = min(1, max(0, opacity)) }
        if let color = Self.color(a["color"]) { engine.brush.color = color }
        let tool = target.isDraft ? e.assistantArtWorkspace?.tools?.tool : nil
        switch a["mode"] as? String {
        case "paint": engine.strokeMode = .paint
        case "smudge": engine.strokeMode = .smudge
        case "blur": engine.strokeMode = .blur
        default: engine.strokeMode = tool == .smudge ? .smudge : tool == .blur ? .blur : .paint
        }
        engine.erasing = a["erase"] as? Bool ?? (tool == .eraser)
        for points in paths {
            engine.beginStroke(at: points[0].0, pressure: points[0].1)
            for (position, pressure) in points.dropFirst() { engine.continueStroke(to: position, pressure: pressure) }
            engine.endStroke()
        }
        return finishDrawingTarget(target, in: e, result: ["strokes": paths.count])
    }

    private func drawingOperations(_ a: [String: Any], _ e: EditorState) -> HTTPResponse {
        guard UIApplication.shared.applicationState != .background else {
            return .json(["error": "Open AWIeffect to edit the drawing canvas."], status: 409)
        }
        guard let operations = a["operations"] as? [[String: Any]], !operations.isEmpty, operations.count <= 100 else {
            return Self.need("1–100 drawing operations")
        }
        let allowed: Set<String> = ["fill", "eraseFill", "selectWand", "selectOpaque", "clearSelection", "invertSelection",
                                    "deleteSelection", "deleteOutside", "liftSelection", "flipHorizontal", "flipVertical"]
        guard operations.allSatisfy({ allowed.contains($0["name"] as? String ?? "") }) else {
            return .json(["error": "unsupported drawing operation", "supported": Array(allowed).sorted()], status: 400)
        }
        guard operations.allSatisfy({ operation in
            guard ["fill", "eraseFill", "selectWand"].contains(operation["name"] as? String ?? "") else { return true }
            guard let point = Self.vec(operation["point"]) else { return false }
            return point.x.isFinite && point.y.isFinite
        }) else { return Self.need("valid point for each fill or wand operation") }
        let target: DrawingTarget
        do { target = try drawingTarget(a, e, allowNew: true) }
        catch { return .json(["error": error.localizedDescription], status: 409) }
        let engine = target.engine
        let tools = target.isDraft ? e.assistantArtWorkspace?.tools : nil
        for operation in operations {
            let name = operation["name"] as? String ?? ""
            let point = Self.vec(operation["point"])
            let gap = min(6, max(0, operation["gapClose"] as? Int ?? tools?.gapClose ?? 0))
            let contiguous = operation["contiguous"] as? Bool ?? tools?.wandContiguous ?? true
            let requestedTolerance = operation["tolerance"] as? Double ?? tools?.fillTolerance ?? 0.15
            let tolerance = requestedTolerance.isFinite ? min(1, max(0, requestedTolerance)) : 0.15
            switch name {
            case "fill": guard let point else { return Self.need("point") }; engine.fill(at: SIMD2(point.x, point.y), tolerance: tolerance, gapClose: gap)
            case "eraseFill": guard let point else { return Self.need("point") }; engine.eraseFill(at: SIMD2(point.x, point.y), tolerance: tolerance, gapClose: gap)
            case "selectWand": guard let point else { return Self.need("point") }; engine.selectWand(at: SIMD2(point.x, point.y), tolerance: tolerance, contiguous: contiguous, gapClose: gap)
            case "selectOpaque": engine.selectOpaque()
            case "clearSelection": engine.clearSelection(recordUndo: true)
            case "invertSelection": engine.invertSelection()
            case "deleteSelection": engine.deleteSelection()
            case "deleteOutside": engine.deleteOutsideSelection()
            case "liftSelection": engine.liftSelectionToLayer()
            case "flipHorizontal": engine.flipActive(horizontal: true)
            case "flipVertical": engine.flipActive(horizontal: false)
            default: break
            }
        }
        return finishDrawingTarget(target, in: e, result: ["operations": operations.count])
    }

    private func linkExportStatus(_ a: [String: Any]) -> HTTPResponse {
        guard let id = (a["job"] as? String).flatMap(UUID.init(uuidString:)), let state = exportJobs[id] else { return Self.need("job") }
        return .json(state)
    }

    private func startLinkExport(_ a: [String: Any]) -> HTTPResponse {
        guard let e = editor else { return .noProject }
        var settings = ExportSettings()
        settings.format = (a["format"] as? String).flatMap(ExportFormat.init(rawValue:)) ?? .mp4
        let transferOnly = a["transferOnly"] as? Bool == true
        guard !transferOnly || settings.format.isAudioOnly else { return Self.need("audio format for temporary transfer") }
        settings.codec = (a["codec"] as? String).flatMap(VideoCodec.init(rawValue:)) ?? .h264
        if let scale = a["scale"] as? Double, scale.isFinite { settings.scale = min(2, max(0.1, scale)) }
        if let fps = a["fps"] as? Double, fps.isFinite { settings.fps = min(120, max(1, fps)) }
        if let bitrate = a["bitrateMbps"] as? Double, bitrate.isFinite { settings.bitrateMbps = min(200, max(1, bitrate)) }
        if let start = a["start"] as? Double, start.isFinite { settings.start = max(0, start) }
        if let end = a["end"] as? Double, end.isFinite { settings.end = end }
        let project = e.rootProject
        guard settings.hasOutput(in: project.duration) else { return Self.need("valid start and end") }
        let id = UUID(), exporter = Exporter(), store = e.store, projectID = project.id
        activeExports[id] = exporter
        exportJobs[id] = ["job": id.uuidString, "status": "running", "progress": 0.0]
        Task { @MainActor in
            do {
                let output = try await exporter.export(project: project, settings: settings,
                    mediaURL: { store.mediaURL($0, projectID: projectID) },
                    progress: { [weak self] value in
                        Task { @MainActor in
                            guard self?.exportJobs[id]?["status"] as? String == "running" else { return }
                            self?.exportJobs[id] = ["job": id.uuidString, "status": "running", "progress": value]
                        }
                    })
                defer { try? FileManager.default.removeItem(at: output) }
                let files = FileManager.default
                let folder = transferOnly
                    ? files.temporaryDirectory.appendingPathComponent("AWIeffect-AudioTransfers", isDirectory: true)
                    : files.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("AWIeffect-Exports", isDirectory: true)
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let saved = folder.appendingPathComponent(id.uuidString + "." + settings.format.fileExtension)
                try FileManager.default.moveItem(at: output, to: saved)
                exportJobs[id] = ["job": id.uuidString, "status": "completed", "progress": 1.0, "file": saved.path]
                if transferOnly {
                    Task { @MainActor in
                        try? await Task.sleep(for: .seconds(900))
                        try? FileManager.default.removeItem(at: saved)
                        exportJobs[id] = ["job": id.uuidString, "status": "expired"]
                    }
                }
            } catch {
                exportJobs[id] = ["job": id.uuidString, "status": "failed", "error": error.localizedDescription]
            }
            activeExports[id] = nil
        }
        return .json(["job": id.uuidString, "status": "running"])
    }

    // MARK: Layers

    private func addLayer(_ a: [String: Any], _ e: EditorState) -> HTTPResponse {
        let type = (a["type"] as? String) ?? "shape"
        let previous = Set(e.project.layers.map(\.id))
        switch type {
        case "text":
            e.addText(); e.endTyping()
            if let s = a["text"] as? String { e.editText("AI Text") { $0.setString(s) } }
        case "shape": e.addShape(ShapeKind(rawValue: (a["shape"] as? String) ?? "rectangle") ?? .rectangle)
        case "solid": e.addSolid()
        case "adjustment": e.addAdjustmentLayer()
        case "null": e.addNull()
        case "camera": e.addCamera()
        case "light": e.addLight(LightType(rawValue: (a["light"] as? String) ?? "spot") ?? .spot)
        case "particles": e.addParticleLayer()
        case "image":
            guard let f = a["file"] as? String, let data = try? Data(contentsOf: e.mediaURL(f)) else { return Self.need("file (from upload_media)") }
            e.addImage(data: data, ext: (f as NSString).pathExtension)
        case "video":
            guard let f = a["file"] as? String else { return Self.need("file (from upload_media)") }
            guard e.addVideo(from: e.mediaURL(f)) else {
                return .json(["error": "The source video could not be added."], status: 409)
            }
        default:
            return .json(["error": "unknown type", "types": ["text", "shape", "solid", "adjustment", "null", "camera", "light", "particles", "image", "video"]], status: 400)
        }
        guard let id = e.selectedLayerID, !previous.contains(id) else {
            return .json(["error": "A new layer could not be created."], status: 409)
        }
        // Extra fields (position, size, fill, font...) are edit_layer's "set" values.
        var set = (a["set"] as? [String: Any]) ?? [:]
        for (k, v) in a where !["type", "shape", "text", "file", "light", "set"].contains(k) { set[k] = v }
        if !set.isEmpty { _ = editLayer(["id": id.uuidString, "set": set], e) }
        return .json(["ok": true, "id": id.uuidString])
    }

    /// {id, time?, keyframe?: true, set: {position:[x,y], scale:[x,y], rotation, opacity, anchor:[x,y], positionZ, rotationX, rotationY,
    ///  fill:[r,g,b,a], name, inPoint, outPoint, speed, blend, is3D, parent (id or null), text, font, fontSize, tracking, visible, motionBlur}}
    private func editLayer(_ a: [String: Any], _ e: EditorState) -> HTTPResponse {
        guard let id = Self.uuid(a["id"]) else { return Self.need("id") }
        let set = (a["set"] as? [String: Any]) ?? a
        let t = (a["time"] as? Double) ?? e.currentTime
        let key = (a["keyframe"] as? Bool) ?? false
        var unknown: [String] = []
        if let p = set["parent"] { e.select(id); e.setParent(Self.uuid(p)) }
        e.mutate("AI Edit Layer") { proj in
            guard let i = proj.layers.firstIndex(where: { $0.id == id }) else { return }
            var l = proj.layers[i]
            func put<V: Interpolatable>(_ anim: inout Animated<V>, _ v: V) {
                if key { anim.insertKeyframe(Keyframe(time: t, value: v, interpolation: .bezier)) } else { anim.set(v, at: t) }
            }
            for (k, v) in set {
                switch k {
                case "position": if let p = Self.vec(v) { put(&l.transform.position, p) }
                case "scale": if let p = Self.vec(v) { put(&l.transform.scale, p) } else if let d = v as? Double { put(&l.transform.scale, Vec2(d, d)) }
                case "anchor": if let p = Self.vec(v) { put(&l.transform.anchor, p) }
                case "rotation": if let d = v as? Double { put(&l.transform.rotation, d) }
                case "opacity": if let d = v as? Double { put(&l.transform.opacity, d) }
                case "positionZ": if let d = v as? Double { put(&l.transform.positionZ, d) }
                case "rotationX": if let d = v as? Double { put(&l.transform.rotationX, d) }
                case "rotationY": if let d = v as? Double { put(&l.transform.rotationY, d) }
                case "fill": if let c = Self.color(v) { if l.text != nil { put(&l.text!.fill, c) } else { put(&l.fill, c) } }
                case "size": if let p = Self.vec(v) { put(&l.size, p) }
                case "name": if let s = v as? String { l.name = s }
                case "inPoint": if let d = v as? Double { l.inPoint = max(0, d) }
                case "outPoint": if let d = v as? Double { l.outPoint = max(l.inPoint + 0.01, d) }
                case "speed":
                    // Apply GIF timing after layer bounds, independent of JSON field order.
                    if !l.isGIFImage, let d = v as? Double { l.speed = max(0.05, d) }
                case "blend": if let s = v as? String, let b = BlendMode(rawValue: s) { l.blendMode = b }
                case "is3D": if let b = v as? Bool { l.is3D = b }
                case "visible": if let b = v as? Bool { l.isVisible = b }
                case "motionBlur": if let b = v as? Bool { l.motionBlur = b }
                case "clip", "clipToBelow": if let b = v as? Bool { l.clipToBelow = b }
                case "text": if let s = v as? String { l.text?.setString(s) }
                case "font":
                    // A font family from the library (e.g. "Unbounded") downloads first if needed; else a PostScript name.
                    if let s = v as? String {
                        let lib = FontLibrary.shared
                        if let fam = FontLibrary.catalog.first(where: { $0.name.caseInsensitiveCompare(s) == .orderedSame })?.name {
                            if let ps = lib.installed[fam]?.last { l.text?.fontName = ps }
                            else {
                                let lid = l.id
                                lib.download(fam) { ok in
                                    guard ok, let ps = lib.installed[fam]?.last else { return }
                                    e.mutate("Font") { p in if let k = p.layers.firstIndex(where: { $0.id == lid }) { p.layers[k].text?.fontName = ps } }
                                    e.redrawToken += 1
                                }
                            }
                        } else { l.text?.fontName = s }
                    }
                case "fontSize": if let d = v as? Double { l.text?.fontSize = d }
                case "tracking": if let d = v as? Double, l.text != nil { put(&l.text!.tracking, d) }
                case "parent", "id", "time", "keyframe", "set", "type", "shape", "light", "file": break
                default: unknown.append(k)
                }
            }
            if l.isGIFImage, let d = set["speed"] as? Double {
                if !l.isLocked, l.timeRemap == nil, d.isFinite, abs(d) >= 0.05, abs(d) <= l.maximumPlaybackRate(frameDuration: proj.frameDuration) {
                    if (l.speed < 0) != (d < 0) {
                        l.sourceStart = l.sourceTime(at: max(l.inPoint, l.outPoint - proj.frameDuration))
                    }
                    l.speed = d
                } else { unknown.append("speed") }
            }
            proj.layers[i] = l
        }
        e.redrawToken += 1
        let out: [String: Any] = unknown.isEmpty ? ["ok": true] : ["ok": true, "ignored": unknown]
        return .json(out)
    }

    private func setParams(_ e: EditorState, layer: UUID, effect: UUID, _ params: [String: Any], at time: Double?, key: Bool) {
        let t = time ?? e.currentTime
        e.mutate("AI Effect Settings") { p in
            guard let i = p.layers.firstIndex(where: { $0.id == layer }), let j = p.layers[i].effects.firstIndex(where: { $0.id == effect }) else { return }
            var fx = p.layers[i].effects[j]
            for (k, v) in params {
                func put<V: Interpolatable>(_ a: Animated<V>, _ val: V) -> Animated<V> {
                    var a = a
                    if key { a.insertKeyframe(Keyframe(time: t, value: val, interpolation: .bezier)) } else { a.set(val, at: t) }
                    return a
                }
                switch (fx.params[k], v) {
                case (.number(let a)?, let d as Double): fx.params[k] = .number(put(a, d))
                case (.number(let a)?, let d as Int): fx.params[k] = .number(put(a, Double(d)))
                case (.point(let a)?, _): if let p2 = Self.vec(v) { fx.params[k] = .point(put(a, p2)) }
                case (.color(let a)?, _): if let c = Self.color(v) { fx.params[k] = .color(put(a, c)) }
                case (.toggle?, let b as Bool): fx.params[k] = .toggle(b)
                case (.choice?, let n as Int): fx.params[k] = .choice(n)
                default: break
                }
            }
            p.layers[i].effects[j] = fx
        }
    }

    // MARK: Contact sheet

    private func contactSheet(_ e: EditorState, count: Int, size: Double, start: Double? = nil, end: Double? = nil,
                              explicitTimes: [Double]? = nil) -> HTTPResponse {
        guard let r = Renderer.shared else { return .json(["error": "no renderer"], status: 500) }
        let pid = e.rootProject.id, store = e.store
        let t0 = max(0, start ?? 0)
        let ranged = start != nil || end != nil
        let t1 = min(max(e.project.duration, 0.1), end ?? e.project.duration)
        let span = max(t1 - t0, 0.01)
        // A range includes both ends (every frame step); the whole-clip sheet keeps its old spacing.
        let times = explicitTimes ?? (0..<count).map { k in
            ranged ? t0 + span * Double(k) / Double(max(count - 1, 1)) : t0 + span * Double(k) / Double(count)
        }
        let fps = Double(max(e.project.fps, 1))
        let frames: [(Double, UIImage)] = times.compactMap { t in
            r.renderImage(project: e.project, time: t, maxDimension: size, mediaURL: { store.mediaURL($0, projectID: pid) }).map { (t, $0) }
        }
        guard frames.count == times.count, let first = frames.first?.1 else {
            return .json(["error": "A requested frame failed to render. Inspect a shorter range before assessing motion."], status: 500)
        }
        let cols = min(count, count > 16 ? 6 : 4), rows = (frames.count + cols - 1) / cols
        let cw = first.size.width, ch = first.size.height
        let format = UIGraphicsImageRendererFormat()
        if explicitTimes != nil { format.scale = 1 }
        let sheet = UIGraphicsImageRenderer(size: CGSize(width: cw * CGFloat(cols), height: ch * CGFloat(rows)), format: format).image { ctx in
            UIColor.black.setFill(); ctx.fill(CGRect(x: 0, y: 0, width: cw * CGFloat(cols), height: ch * CGFloat(rows)))
            for (k, frame) in frames.enumerated() {
                let (t, im) = frame
                im.draw(in: CGRect(x: CGFloat(k % cols) * cw, y: CGFloat(k / cols) * ch, width: cw, height: ch))
                let label = String(format: "%.2fs  f%d", t, Int((t * fps).rounded())) as NSString
                label.draw(at: CGPoint(x: CGFloat(k % cols) * cw + 6, y: CGFloat(k / cols) * ch + 4),
                           withAttributes: [.font: UIFont.boldSystemFont(ofSize: 14), .foregroundColor: UIColor.white])
            }
        }
        guard let png = sheet.pngData() else { return .json(["error": "encode failed"], status: 500) }
        return HTTPResponse(status: 200, type: "image/png", body: png)
    }

    // MARK: Helpers

    static func uuid(_ v: Any?) -> UUID? { (v as? String).flatMap(UUID.init(uuidString:)) }
    static func vec(_ v: Any?) -> Vec2? {
        if let a = v as? [Double], a.count >= 2 { return Vec2(a[0], a[1]) }
        if let a = v as? [Int], a.count >= 2 { return Vec2(Double(a[0]), Double(a[1])) }
        if let a = v as? [NSNumber], a.count >= 2 { return Vec2(a[0].doubleValue, a[1].doubleValue) }
        return nil
    }
    static func color(_ v: Any?) -> RGBA? {
        if let s = v as? String, s.hasPrefix("#"), let n = UInt32(s.dropFirst(), radix: 16) { return RGBA(hex: n) }
        if let a = v as? [NSNumber], a.count >= 3 { return RGBA(a[0].doubleValue, a[1].doubleValue, a[2].doubleValue, a.count > 3 ? a[3].doubleValue : 1) }
        return nil
    }
    static func need(_ what: String) -> HTTPResponse { .json(["error": "needs \(what)"], status: 400) }
}
