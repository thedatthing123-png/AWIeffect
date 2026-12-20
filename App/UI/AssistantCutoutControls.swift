import UIKit

@MainActor
enum AssistantCutoutControls {
    static func run(_ args: [String: Any]) async throws -> (text: String, image: Data?) {
        guard let editor = AILink.shared.editor, !editor.isLiveGesture, !editor.editGroupOpen,
              let id = (args["layer"] as? String).flatMap(UUID.init(uuidString:)),
              let layer = editor.project.layers.first(where: { $0.id == id && !$0.isLocked }),
              let file = layer.mediaFile else { throw AssistantFailure.message("Choose an unlocked image or video layer.") }
        switch layer.content {
        case .image, .video: break
        default: throw AssistantFailure.message("Cutout Studio requires an image or video.")
        }

        let op = args["operation"] as? String ?? "automatic"
        var settings = layer.cutout ?? CutoutSettings(mode: .object)
        try configure(&settings, args)
        if op == "inspect" { return (try summary(layer.cutout, layer: id), nil) }
        if op == "open" {
            editor.select(id); editor.pause(); editor.chooseViewport(.comp); editor.panel = .cutout
            return ("Opened native Cutout Studio. " + (try summary(layer.cutout, layer: id)), nil)
        }
        if op == "clear" {
            editor.select(id); editor.setCutout(nil)
            return ("Restored the original source alpha.", nil)
        }
        if op == "automatic" || op == "settings" {
            if op == "automatic" || layer.cutout == nil { settings.manualOnly = false }
            if settings != layer.cutout {
                editor.select(id); editor.setCutout(settings)
            }
            return (try summary(settings, layer: id), nil)
        }

        guard ["brush", "guided", "reset_frame", "copy_matte", "track_part", "source_frame"].contains(op) else {
            throw AssistantFailure.message("Use inspect, open, automatic, settings, brush, guided, track_part, source_frame, reset_frame, copy_matte or clear.")
        }
        guard layer.cutout != nil || ["guided", "source_frame"].contains(op) else {
            throw AssistantFailure.message("Apply Automatic Background Removal first, then refine its matte.")
        }
        editor.select(id); editor.pause()
        let original = editor.project
        let model = CutoutStudioModel(state: editor, layer: layer, url: editor.mediaURL(file))
        defer { model.finish() }
        model.settings.mode = settings.mode
        model.settings.edgeMode = settings.edgeMode
        model.settings.choke = settings.choke
        model.settings.feather = settings.feather
        model.settings.edgeContrast = settings.edgeContrast
        model.settings.stability = settings.stability
        model.settings.invert = settings.invert
        if let frame = args["frame"] as? Int {
            guard (0...model.lastFrame).contains(frame) else {
                throw AssistantFailure.message("Choose a source-frame index from 0 to \(model.lastFrame).")
            }
            model.go(to: frame)
        }
        while model.frameLoading {
            try await Task.sleep(for: .milliseconds(100))
        }
        try requireCurrent(editor, original, layer: id)
        guard model.picture != nil else { throw AssistantFailure.message("The source frame could not be decoded.") }
        let frame = model.frame

        switch op {
        case "source_frame":
            guard let png = model.picture?.pngData() else { throw AssistantFailure.message("Could not encode the source frame.") }
            return ("Original source frame \(frame) at \(Double(frame) / model.rate) seconds. Use this image for source-normalized Cutout Studio coordinates.", png)
        case "track_part":
            let direction = args["direction"] as? String ?? "forward"
            let seconds = args["seconds"] as? Double ?? 0.5
            guard ["forward", "backward"].contains(direction), (0.1...2).contains(seconds) else {
                throw AssistantFailure.message("Use forward or backward and 0.1–2 source seconds.")
            }
            model.tool = .guide
            guard model.canTrackSavedPart else {
                throw AssistantFailure.message("Apply a guided video part matte at this source frame before tracking.")
            }
            model.trackSeconds = seconds
            model.trackPart(forward: direction == "forward") {
                (try? requireCurrent(editor, original, layer: id)) != nil
            }
            while model.autoProgress != nil {
                try requireCurrent(editor, original, layer: id)
                try await Task.sleep(for: .milliseconds(100))
            }
            try Task.checkCancellation()
            guard AILink.shared.editor === editor, editor.project.id == original.id,
                  let after = editor.project.layers.first(where: { $0.id == id })?.cutout,
                  (after.bakeRevision ?? 0) > (layer.cutout?.bakeRevision ?? 0) else {
                throw AssistantFailure.message("No tracked change was saved. Check the seed, playback range, and any nearby hand-edited frames.")
            }
            let written = (after.bakeOverrides ?? [:]).compactMap { key, value in
                layer.cutout?.bakeOverrides?[key] == value ? nil : Int(key)
            }.sorted()
            let review = after.review?.frames.keys.sorted() ?? []
            let result: [String: Any] = ["seedFrame": frame, "trackedFrames": written, "reviewFrames": review]
            return (String(decoding: try JSONSerialization.data(withJSONObject: result), as: UTF8.self), nil)
        case "reset_frame": model.resetFrame()
        case "copy_matte":
            guard let offset = args["offset"] as? Int, [-1, 1].contains(offset) else {
                throw AssistantFailure.message("Use offset −1 or 1 to copy the adjacent saved matte.")
            }
            model.copyAdjacent(offset)
        case "brush":
            let kind = args["brush"] as? String ?? "keep"
            let rawRadius = args["radius"] as? Double ?? 0.025
            guard ["keep", "cut"].contains(kind), (0.001...0.25).contains(rawRadius),
                  let raw = args["points"] as? [[Double]], !raw.isEmpty,
                  raw.allSatisfy({ point($0) != nil }) else {
                throw AssistantFailure.message("Use keep or cut, source-normalized [x,y] points, and a radius from 0.001 to 0.25 of the long side.")
            }
            model.tool = .brush
            model.keepBrush = kind == "keep"
            model.snapEdges = args["smart"] as? Bool ?? true
            model.endStroke(raw.compactMap(point), radius: CGFloat(rawRadius))
        default:
            guard settings.mode != .realistic else { throw AssistantFailure.message("Use Object or Drawn mode for guided taps.") }
            guard let box = args["box"] as? [Double], box.count == 4,
                  box.allSatisfy({ $0.isFinite && (0...1).contains($0) }),
                  box[2] > 0.02, box[3] > 0.02, box[0] + box[2] <= 1, box[1] + box[3] <= 1,
                  let marks = args["marks"] as? [[String: Any]], (1...8).contains(marks.count),
                  marks.contains(where: { $0["exclude"] as? Bool != true }) else {
                throw AssistantFailure.message("Give a source-normalized box [x,y,width,height] and 1–8 inside marks, including a keep tap.")
            }
            let rect = CGRect(x: box[0], y: box[1], width: box[2], height: box[3])
            let taps = try marks.map { mark -> (CGPoint, Bool) in
                guard let uv = mark["point"] as? [Double], let p = point(uv), rect.contains(p) else {
                    throw AssistantFailure.message("Each mark needs a source-normalized point inside the guide box.")
                }
                return (p, mark["exclude"] as? Bool ?? false)
            }
            let target = args["target"] as? String ?? "margin"
            guard let selection = CutoutGuide.Target(rawValue: target) else {
                throw AssistantFailure.message("Use whole, margin or inside.")
            }
            model.tool = .guide
            model.drawGuide(rect)
            model.setGuideTarget(selection)
            model.setPartSelection(args["part"] as? Bool == true)
            for (p, exclude) in taps { model.excluding = exclude; model.markGuide(p) }
            model.previewGuide()
            while model.autoProgress != nil {
                try requireCurrent(editor, original, layer: id)
                try await Task.sleep(for: .milliseconds(100))
            }
            try requireCurrent(editor, original, layer: id)
            guard let matte = model.guidePreview else {
                throw AssistantFailure.message("No guided matte was found. Try a different box or taps, or switch between Subject and Part.")
            }
            if args["apply"] as? Bool != true {
                return ("Guided AI matte preview for source frame \(frame). White is retained coverage. The edit has not been applied.", matte.image()?.pngData())
            }
            model.applyGuide()
        }

        guard let after = editor.project.layers.first(where: { $0.id == id })?.cutout, after != layer.cutout else {
            throw AssistantFailure.message("That refinement did not change the saved matte. Check the source frame or choose smaller brush points.")
        }
        return ("Updated native Cutout Studio matte at source frame \(frame). Inspect the composite around that frame.", model.matteImage?.pngData())
    }

    private static func point(_ components: [Double]) -> CGPoint? {
        guard components.count == 2, components.allSatisfy({ $0.isFinite && (0...1).contains($0) }) else { return nil }
        return CGPoint(x: components[0], y: components[1])
    }

    private static func requireCurrent(_ editor: EditorState, _ project: Project, layer: UUID) throws {
        try Task.checkCancellation()
        guard AILink.shared.editor === editor, editor.project == project, editor.selectedLayerID == layer,
              !editor.isLiveGesture, !editor.editGroupOpen else {
            throw AssistantFailure.message("The cutout target changed. Refresh the timeline and retry.")
        }
    }

    private static func configure(_ settings: inout CutoutSettings, _ args: [String: Any]) throws {
        if let mode = args["mode"] as? String {
            let raw = ["person": "realistic", "anime": "drawn"][mode.lowercased()] ?? mode.lowercased()
            guard let value = CutoutMode(rawValue: raw) else { throw AssistantFailure.message("Use realistic, object or drawn.") }
            settings.mode = value
        }
        if let raw = args["edges"] as? String {
            guard let value = CutoutEdgeMode(rawValue: raw) else { throw AssistantFailure.message("Use original, soft or ink edges.") }
            settings.edgeMode = value
        }
        if let invert = args["invert"] as? Bool { settings.invert = invert }
        if let uv = args["pick"] as? [Double] {
            guard let p = point(uv) else { throw AssistantFailure.message("Pick a source-normalized [x,y] subject point.") }
            settings.pick = Vec2(Double(p.x), Double(p.y))
        } else if args["clearPick"] as? Bool == true { settings.pick = nil }
        for (name, range, key) in [
            ("choke", -20.0...20.0, \CutoutSettings.choke),
            ("feather", 0.0...20.0, \CutoutSettings.feather),
            ("edgeContrast", 0.0...100.0, \CutoutSettings.edgeContrast),
            ("stability", 0.0...100.0, \CutoutSettings.stability)
        ] where args[name] != nil {
            guard let number = args[name] as? Double, range.contains(number) else {
                throw AssistantFailure.message("\(name) must be between \(range.lowerBound) and \(range.upperBound).")
            }
            settings[keyPath: key] = number
        }
    }

    private static func summary(_ settings: CutoutSettings?, layer: UUID) throws -> String {
        guard let s = settings else { return "Cutout is off for layer \(layer.uuidString)." }
        let result: [String: Any] = ["layer": layer.uuidString, "mode": s.mode.rawValue, "edges": s.edgeMode.rawValue,
                                     "choke": s.choke, "feather": s.feather, "edgeContrast": s.edgeContrast,
                                     "stability": s.stability, "invert": s.invert, "automatic": s.manualOnly != true,
                                     "manualFrames": s.manualFrames.count]
        return String(decoding: try JSONSerialization.data(withJSONObject: result), as: UTF8.self)
    }
}