import Foundation
import UIKit

extension AILink {
    static let advancedEditingRoutes = [
        "/editor/layer/patch", "/layers/batch-patch", "/puppet/pin", "/physics/bake",
        "/physics/soft-body", "/text/animators", "/layers/remap", "/keyframes/velocity",
        "/project/patch", "/layers/text3d", "/layers/model", "/layers/shape-gradient", "/layers/parent"
    ]

    func handleAdvancedEditor(_ request: HTTPRequest, _ args: [String: Any], _ editor: EditorState) -> HTTPResponse? {
        guard request.method == "POST", Self.advancedEditingRoutes.contains(request.path) else { return nil }
        func number(_ key: String, _ fallback: Double, _ range: ClosedRange<Double>) -> Double {
            guard let value = args[key] as? Double, value.isFinite else { return fallback }
            return min(range.upperBound, max(range.lowerBound, value))
        }
        let id = Self.uuid(args["layer"] ?? args["id"])
        let layer = editor.project.layers.first { $0.id == id && !$0.isLocked }
        let original = editor.project
        switch request.path {
        case "/editor/layer/patch", "/layers/batch-patch":
            let patches = request.path == "/editor/layer/patch" ? [args] : args["patches"] as? [[String: Any]] ?? []
            return patchNativeLayers(patches, editor)
        case "/layers/shape-gradient":
            guard let layer else { return Self.need("existing unlocked shape layer") }
            return shapeGradient(args, layer: layer, editor: editor)
        case "/layers/parent":
            guard let layer else { return Self.need("existing unlocked layer") }
            editor.select(layer.id)
            if args["clear"] as? Bool == true {
                editor.setParent(nil)
            } else {
                guard let parent = Self.uuid(args["parent"]), editor.canParent(to: parent) else {
                    return Self.need("a valid parent without a cycle")
                }
                editor.setParent(parent)
            }
            return .json(["ok": true, "parent": editor.selectedLayer?.parentID?.uuidString ?? ""])
        case "/project/patch":
            return patchNativeComposition(args, editor)
        case "/layers/text3d":
            guard let text = args["text"] as? String, !text.isEmpty, text.count <= 512 else { return Self.need("1–512 text characters") }
            editor.addModelLayer(text: text, fileURL: nil, startingAt: editor.currentTime)
        case "/layers/model":
            guard let file = args["file"] as? String, !file.isEmpty, file == (file as NSString).lastPathComponent,
                  !file.contains("\\"), ["obj", "usdz", "glb", "gltf"].contains((file as NSString).pathExtension.lowercased()),
                  FileManager.default.fileExists(atPath: editor.mediaURL(file).path) else {
                return Self.need("uploaded 3D model")
            }
            editor.addModelLayer(text: nil, fileURL: editor.mediaURL(file), startingAt: editor.currentTime)
            return .json(["status": "importing", "file": file], status: 202)
        case "/text/animators":
            guard let layer, let text = layer.text else { return Self.need("unlocked text layer") }
            var animators = text.animators
            switch args["operation"] as? String {
            case "list":
                guard let data = try? JSONEncoder().encode(animators),
                      let result = try? JSONSerialization.jsonObject(with: data) else { return Self.need("serializable animators") }
                return .json(["animators": result])
            case "add":
                animators.append(TextAnimator(name: args["name"] as? String ?? "Animator"))
            case "remove":
                guard let animator = Self.uuid(args["animator"]), animators.contains(where: { $0.id == animator }) else {
                    return Self.need("existing animator ID")
                }
                animators.removeAll { $0.id == animator }
            default: return Self.need("list, add, or remove")
            }
            editor.mutate("Text Animators") { project in
                if let index = project.layers.firstIndex(where: { $0.id == layer.id }) {
                    project.layers[index].text?.animators = animators
                }
            }
            return .json(["ok": true, "animators": animators.map { $0.id.uuidString }])
        case "/puppet/pin":
            guard let layer, PhysicsSelection.supports(layer) else { return Self.need("unlocked visual layer") }
            editor.select(layer.id)
            let index = args["index"] as? Int ?? -1
            let point = Self.vec(args["point"]).flatMap { p in
                abs(p.x) <= 65_536 && abs(p.y) <= 65_536 ? p : nil
            }
            switch args["operation"] as? String {
            case "add", "starch":
                guard let point else { return Self.need("canvas point") }
                editor.addPuppetPin(atComp: point, kind: args["operation"] as? String == "starch" ? .starch : .position)
            case "move":
                guard editor.puppetPins.indices.contains(index), let point else { return Self.need("pin index and canvas point") }
                editor.movePuppetPin(index, toComp: point)
            case "remove":
                guard editor.puppetPins.indices.contains(index) else { return Self.need("pin index") }
                editor.removePuppetPin(index)
            case "reset": editor.resetPuppetPose()
            default: return Self.need("add, starch, move, remove, or reset")
            }
        case "/physics/bake":
            guard let dynamic = args["dynamic"] as? [String] else { return Self.need("dynamic layer IDs") }
            let solid = args["static"] as? [String] ?? []
            let movingIDs = Set(dynamic.compactMap(UUID.init(uuidString:)))
            let solidIDs = Set(solid.compactMap(UUID.init(uuidString:)))
            let choices = PhysicsSelection(original, moving: movingIDs, solid: solidIDs)
            guard !choices.moving.isEmpty, choices.moving == movingIDs, solidIDs.isSubset(of: choices.solid) else {
                return Self.need("valid dynamic and static layers")
            }
            var settings = PhysicsSettings()
            settings.gravity = number("gravity", settings.gravity, -20_000...20_000)
            settings.bounciness = number("bounciness", settings.bounciness, 0...1)
            settings.friction = number("friction", settings.friction, 0...1)
            settings.duration = number("duration", settings.duration, 0.1...30)
            settings.substeps = min(16, max(1, args["substeps"] as? Int ?? settings.substeps))
            if let wind = Self.vec(args["wind"]), abs(wind.x) <= 20_000, abs(wind.y) <= 20_000 { settings.wind = wind }
            if let launch = Self.vec(args["launch"]), abs(launch.x) <= 20_000, abs(launch.y) <= 20_000 { settings.launch = launch }
            Task { await editor.bakePhysicsInBackground(choices, settings: settings) }
            return .json(["status": "baking"], status: 202)
        case "/physics/soft-body":
            guard let layer, PhysicsSelection.supports(layer),
                  let material = (args["material"] as? String).flatMap(SoftMaterial.init(rawValue:)) else {
                return Self.need("unlocked visual layer and soft material")
            }
            editor.select(layer.id)
            editor.bakeSoftBody(material, drop: number("drop", 200, 0...8192),
                                gravity: number("gravity", 1800, 0...20_000),
                                duration: number("duration", 3, 0.1...10),
                                floorAtBottom: args["floorAtBottom"] as? Bool ?? true)
        case "/layers/remap":
            guard let layer, layer.supportsSourceTiming else { return Self.need("unlocked media or precomp layer") }
            if args["clear"] as? Bool == true {
                editor.select(layer.id)
                editor.disableTimeRemap()
            } else {
                guard let points = args["points"] as? [[String: Double]], (2...3600).contains(points.count) else {
                    return Self.need("2–3600 time/source points")
                }
                var remap = Animated(layer.sourceTime(at: layer.inPoint))
                var times = Set<Double>()
                for point in points {
                    guard let time = point["time"], let source = point["source"], source.isFinite, source >= 0,
                          (layer.inPoint...max(layer.inPoint, layer.outPoint)).contains(time), times.insert(time).inserted else {
                        return Self.need("unique in-range times and nonnegative source seconds")
                    }
                    remap.insertKeyframe(Keyframe(time: time, value: source, interpolation: .linear))
                }
                editor.mutate("Time Remap") { project in
                    if let index = project.layers.firstIndex(where: { $0.id == layer.id }) { project.layers[index].timeRemap = remap }
                }
                AudioPreview.shared.invalidate()
            }
        case "/keyframes/velocity":
            guard let layer else { return Self.need("unlocked layer") }
            editor.select(layer.id)
            if let time = args["time"] as? Double, time.isFinite { editor.seek(time) }
            editor.applyKeyframeVelocity(inInfluence: number("inInfluence", 33.33, 0.1...100),
                                         inSpeed: number("inSpeed", 0, -100_000...100_000),
                                         outInfluence: number("outInfluence", 33.33, 0.1...100),
                                         outSpeed: number("outSpeed", 0, -100_000...100_000))
        default: return nil
        }
        guard editor.project != original else { return .json(["error": "operation made no project change"], status: 409) }
        return .json(["ok": true, "layer": editor.selectedLayerID?.uuidString ?? ""])
    }

    private func shapeGradient(_ args: [String: Any], layer: Layer, editor: EditorState) -> HTTPResponse {
        var items = layer.editableShapeContents
        let index: Int?
        if args["component"] != nil {
            guard let id = Self.uuid(args["component"]) else { return Self.need("shape component ID") }
            index = items.firstIndex { $0.id == id && $0.component != nil }
        } else {
            let components = items.indices.filter { items[$0].component != nil }
            guard components.count == 1 else {
                return .json(["error": "Choose a shape path by component ID.",
                              "components": components.map { ["id": items[$0].id.uuidString, "name": items[$0].name] }], status: 400)
            }
            index = components.first
        }
        guard let index, var component = items[index].component else { return Self.need("editable shape path") }
        let target = args["target"] as? String ?? "fill"
        let mode = args["mode"] as? String ?? "linear"
        let time = args["time"] as? Double ?? editor.currentTime
        let keyframe = args["keyframe"] as? Bool == true
        guard ["fill", "stroke"].contains(target), ["solid", "linear", "radial"].contains(mode), time.isFinite,
              !keyframe || (layer.inPoint...layer.outPoint).contains(time) else {
            return Self.need("fill or stroke, solid/linear/radial, and a valid keyframe time")
        }
        if mode == "solid" {
            if target == "stroke" { component.strokeGradient = nil }
            else { component.fillGradient = nil }
        } else {
            let previous = target == "stroke" ? component.strokeGradient : component.fillGradient
            var gradient = previous ?? ShapeGradient()
            gradient.radial = mode == "radial"
            let bounds = component.base(at: time).bounds
            let mid = (bounds.min + bounds.max) * 0.5
            let span = max(1, (bounds.max.x - bounds.min.x) * 0.5)
            if previous == nil {
                gradient.start = Animated(mode == "radial" ? mid : mid - Vec2(span, 0))
                gradient.end = Animated(mid + Vec2(span, 0))
            }
            for (name, path) in [("first", \ShapeGradient.first), ("last", \ShapeGradient.last)] where args[name] != nil {
                guard let color = Self.color(args[name]), [color.r, color.g, color.b, color.a].allSatisfy({ (0...1).contains($0) }) else {
                    return Self.need("colors as #RRGGBB or RGB(A) values from 0 to 1")
                }
                if keyframe { gradient[keyPath: path].insertKeyframe(Keyframe(time: time, value: color)) }
                else { gradient[keyPath: path].set(color, at: time) }
            }
            for (name, path) in [("start", \ShapeGradient.start), ("end", \ShapeGradient.end)] where args[name] != nil {
                guard let point = Self.vec(args[name]), point.x.isFinite, point.y.isFinite else {
                    return Self.need("path-local gradient points [x,y]")
                }
                if keyframe { gradient[keyPath: path].insertKeyframe(Keyframe(time: time, value: point)) }
                else { gradient[keyPath: path].set(point, at: time) }
            }
            let axis = gradient.end.value(at: time) - gradient.start.value(at: time)
            guard axis.x != 0 || axis.y != 0 else { return Self.need("different start and end points") }
            if target == "stroke" {
                component.stroke.enabled = true
                component.strokeGradient = gradient
            } else {
                component.fillOn = true
                component.fillGradient = gradient
            }
        }
        items[index].component = component
        let updated = items
        editor.mutate("Shape Gradient") { project in
            if let i = project.layers.firstIndex(where: { $0.id == layer.id }) { project.layers[i].shapeContents = updated }
        }
        return .json(["ok": true, "layer": layer.id.uuidString, "component": items[index].id.uuidString,
                      "mode": mode, "target": target])
    }

    static let nativeEditableLayerFields: Set<String> = [
        "name", "tag", "transform", "size", "text", "outlineText", "path", "shapeContents",
        "effects", "masks", "fill", "stroke", "cornerRadius", "sides", "innerRatio",
        "motionBlur", "isVisible", "isLocked", "isSolo", "camera", "light", "timeFX", "timeRemap",
        "speed", "sourceStart", "inPoint", "outPoint", "volume", "frameBlending", "audioFX", "layerMarkers",
        "relight", "shapeOps", "blendMode", "is3D", "spatialRepeater", "extrude", "cutout",
        "clipToBelow", "trackMatte", "maskBelow", "matteSourceID", "isCollider", "model3D", "ik", "bone",
        "boneSkin", "artworkRig", "boneMesh", "artworkRigBoneID", "castsShadows", "acceptsShadows",
        "receivesLightOverride", "smoothSceneStrength", "groupCollapsed", "groupCanvasSize"
    ]

    func patchNativeLayers(_ patches: [[String: Any]], _ editor: EditorState) -> HTTPResponse {
        let allowed = Self.nativeEditableLayerFields
        guard (1...256).contains(patches.count) else { return Self.need("1–256 layer patches") }
        let encoder = JSONEncoder()
        let decoder = JSONDecoder()
        var replacements: [UUID: Layer] = [:]
        do {
            for patch in patches {
                guard let id = Self.uuid(patch["layer"] ?? patch["id"]), replacements[id] == nil,
                      let original = editor.project.layers.first(where: { $0.id == id }),
                      let fields = patch["set"] as? [String: Any], !fields.isEmpty,
                      Set(fields.keys).isSubset(of: allowed) else {
                    return .json(["error": "Invalid layer, duplicate target, or unsupported field.", "allowed": allowed.sorted()], status: 400)
                }
                guard !original.isLocked || Set(fields.keys) == ["isLocked"] else {
                    return .json(["error": "The layer is locked. Set isLocked to false in its own patch before editing it."], status: 409)
                }
                let raw = try JSONSerialization.jsonObject(with: encoder.encode(original))
                let data = try JSONSerialization.data(withJSONObject: Self.mergeFields(raw, fields))
                let updated = try decoder.decode(Layer.self, from: data)
                guard updated.id == id, Set(updated.effects.map(\.id)).count == updated.effects.count,
                      Set((updated.shapeContents ?? []).map(\.id)).count == (updated.shapeContents ?? []).count,
                      Set(updated.masks.map(\.id)).count == updated.masks.count,
                      updated.inPoint.isFinite, updated.outPoint.isFinite, updated.outPoint > updated.inPoint,
                      updated.speed.isFinite, updated.sourceStart.isFinite,
                      updated.matteSourceID == nil || editor.project.layers.contains(where: { $0.id == updated.matteSourceID && $0.id != id }) else {
                    return Self.need("valid timing, matte source, unique item IDs and unchanged identity")
                }
                replacements[id] = updated
            }
        } catch {
            return .json(["error": "invalid native layer fields: \(error.localizedDescription)"], status: 400)
        }
        editor.mutate("Patch Layers") { project in
            for index in project.layers.indices {
                if let replacement = replacements[project.layers[index].id] { project.layers[index] = replacement }
            }
        }
        editor.redrawToken &+= 1
        AudioPreview.shared.invalidate()
        return .json(["ok": true, "layers": replacements.count,
                      "revision": editor.project.id.uuidString + "/" + String(editor.geometryRevision)])
    }

    private func patchNativeComposition(_ args: [String: Any], _ editor: EditorState) -> HTTPResponse {
        let allowed: Set<String> = ["name", "width", "height", "fps", "duration", "background",
                                    "motionBlurEnabled", "blurAllLayers", "shutterAngle", "shutterPhase", "blurSamples", "autoLength", "smoothMotion", "markers", "compMarkers", "guides"]
        guard var fields = args["set"] as? [String: Any], !fields.isEmpty,
              Set(fields.keys).isSubset(of: allowed) else { return .json(["allowed": allowed.sorted()], status: 400) }
        for (publicName, storageName) in [
            ("motionBlurEnabled", "motionBlurOn"), ("blurAllLayers", "blurAllLayersStore"),
            ("shutterAngle", "shutterAngleStore"), ("shutterPhase", "shutterPhaseStore"),
            ("autoLength", "autoLengthStore"), ("smoothMotion", "smoothMotionStore"), ("markers", "markerTimes")
        ] {
            if let value = fields.removeValue(forKey: publicName) { fields[storageName] = value }
        }
        if let samples = fields.removeValue(forKey: "blurSamples") {
            guard let count = samples as? Int, (2...64).contains(count) else { return Self.need("2–64 blur samples") }
            fields["blurSamplesStore"] = count
        }
        do {
            let original = editor.project
            let raw = try JSONSerialization.jsonObject(with: JSONEncoder().encode(original))
            let data = try JSONSerialization.data(withJSONObject: Self.mergeFields(raw, fields))
            let updated = try JSONDecoder().decode(Project.self, from: data)
            guard (16...8192).contains(updated.width), (16...8192).contains(updated.height),
                  (1...120).contains(updated.fps), (0.1...3600).contains(updated.duration),
                  (2...64).contains(updated.blurSamples) else { return Self.need("valid composition dimensions, timing and blur samples") }
            editor.mutate("Patch Composition") { $0 = updated }
            AudioPreview.shared.invalidate()
            return .json(["ok": true, "composition": updated.id.uuidString])
        } catch {
            return .json(["error": "invalid native composition fields: \(error.localizedDescription)"], status: 400)
        }
    }
}
