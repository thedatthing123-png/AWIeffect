import Foundation
import UIKit

extension AILink {
    func motionPathCommand(_ command: String, _ args: [String: Any], _ editor: EditorState) -> HTTPResponse {
        guard let id = Self.uuid(args["layer"]),
              let layer = editor.project.layers.first(where: { $0.id == id && !$0.isLocked }),
              !layer.isAudioOnly, layer.content != .light, layer.content != .adjustment else {
            return Self.need("unlocked visual layer or camera")
        }
        guard editor.motionPathCapture == nil else {
            return .json(["error": "Finish the active motion capture first."], status: 409)
        }
        if command == "simplifyMotionPath" {
            let tolerance = args["tolerance"] as? Double ?? 6
            guard (0.1...500).contains(tolerance), (4...2_000).contains(layer.transform.position.keyframes.count) else {
                return Self.need("4–2000 position keys and tolerance in layer pixels")
            }
            editor.select(id)
            editor.simplifyPositionKeys(tolerance: tolerance)
            return .json(["ok": true, "keys": editor.selectedLayer?.transform.position.keyframes.count ?? 0])
        }
        if command == "writeMotionPath" {
            guard let input = args["samples"] as? [[Double]], (2...512).contains(input.count),
                  input.allSatisfy({ $0.count == 3 && $0.allSatisfy(\.isFinite) }) else {
                return Self.need("2–512 samples of [composition seconds, local x, local y]")
            }
            let fps = max(1, editor.project.fps)
            let ordered = input.sorted { $0[0] < $1[0] }
            guard let first = ordered.first, let last = ordered.last, first[0] >= layer.inPoint,
                  last[0] <= layer.outPoint, last[0] - first[0] >= 1 / fps,
                  ordered.allSatisfy({ abs($0[1]) <= 65_536 && abs($0[2]) <= 65_536 }),
                  Set(ordered.map { ($0[0] * fps).rounded() }).count == ordered.count else {
                return Self.need("unique frame times inside the layer and bounded position values")
            }
            let smoothing = args["smoothing"] as? Double ?? 0
            guard (0...1).contains(smoothing) else { return Self.need("smoothing from 0 to 1") }
            let source = MotionPathSource(samples: ordered.map {
                .init(time: $0[0], position: Vec2($0[1], $0[2]), depth: 0)
            }, start: first[0], end: last[0], plane: .front, scope: nil)
            editor.mutate("Motion Path Take") { project in
                guard let index = project.layers.firstIndex(where: { $0.id == id }) else { return }
                source.apply(to: &project.layers[index].transform, fps: fps, smoothing: smoothing,
                             ease: args["ease"] as? Bool ?? false)
                project.layers[index].transform.motionPathSource = source
            }
            let showStudio = args["showStudio"] as? Bool == true
            if showStudio {
                editor.select(id)
                editor.panel = .motionPath
                editor.viewMode = .comp
                if layer.content == .camera { editor.cameraView = false }
                editor.showMotionPath = true
            }
            return .json(["ok": true, "samples": ordered.count, "studioVisible": showStudio])
        }
        let mode: MotionPathCaptureMode
        switch args["mode"] as? String {
        case "record": mode = .record
        case "draw":
            let duration = args["duration"] as? Double ?? 1
            guard (0.1...30).contains(duration) else { return Self.need("draw duration from 0.1 to 30 seconds") }
            mode = .draw(duration)
        default: return Self.need("draw or record mode")
        }
        var range: MotionPathRange?
        if args["start"] != nil || args["end"] != nil {
            guard let start = args["start"] as? Double, let end = args["end"] as? Double,
                  start >= layer.inPoint, end <= layer.outPoint, end > start else { return Self.need("range inside the layer") }
            range = MotionPathRange(start: start, end: end, matchEnds: args["matchEnds"] as? Bool ?? true)
        } else if editor.currentTime >= layer.outPoint {
            return Self.need("playhead before the layer out point")
        }
        let smoothing = args["smoothing"] as? Double ?? 0
        guard (0...1).contains(smoothing) else { return Self.need("smoothing from 0 to 1") }
        let plane = (args["plane"] as? String).flatMap(MotionPathPlane.init(rawValue:)) ?? .front
        editor.pause()
        editor.select(id)
        editor.panel = .motionPath
        editor.showMotionPath = true
        editor.viewMode = .comp
        if layer.content == .camera { editor.cameraView = false }
        editor.motionPathCapture = MotionPathShot(mode: mode, range: range,
            plane: layer.content == .camera && EditorState.cameraIs3D(layer) ? plane : .front,
            smooth: smoothing, ease: args["ease"] as? Bool ?? false,
            countdown: mode == .record && (args["countdown"] as? Bool ?? false))
        return .json(["ok": true, "status": "waiting for canvas gesture"])
    }

    func lutCommand(preview: Bool, _ args: [String: Any], _ editor: EditorState) -> HTTPResponse {
        guard let id = Self.uuid(args["layer"]),
              let index = editor.project.layers.firstIndex(where: { $0.id == id && !$0.isLocked }) else {
            return Self.need("unlocked layer ID")
        }
        let name = args["name"] as? String
        if let name, !(LUTLibrary.builtInFiles + LUTLibrary.shared.names()).contains(name) {
            return Self.need("LUT name from the library")
        }
        let strength = args["strength"] as? Double
        if let strength, !(0...100).contains(strength) { return Self.need("strength from 0 to 100") }
        func apply(_ project: inout Project) {
            let definition = EffectRegistry.grade
            var effects = project.layers[index].effects
            if let slot = effects.firstIndex(where: { $0.typeID == definition.id }) {
                var fields = effects[slot].text ?? [:]
                fields["lut"] = name
                effects[slot].text = fields.isEmpty ? nil : fields
                if let strength { effects[slot].params["lutStrength"] = .number(Animated(strength)) }
            } else if let name {
                var grade = definition.makeInstance()
                grade.text = ["lut": name]
                if let strength { grade.params["lutStrength"] = .number(Animated(strength)) }
                effects.append(grade)
            }
            project.layers[index].effects = effects
        }
        if !preview {
            editor.mutate("Set LUT", apply)
            return .json(["ok": true, "lut": name ?? ""])
        }
        guard UIApplication.shared.applicationState != .background, let renderer = Renderer.shared else {
            return .json(["error": "Open AWIeffect in the foreground to render a LUT preview."], status: 409)
        }
        var project = editor.canvasProject
        guard project.layers.indices.contains(index), project.layers[index].id == id else {
            return .json(["error": "Layer changed. Refresh the timeline and retry."], status: 409)
        }
        apply(&project)
        let time = args["time"] as? Double ?? editor.currentTime
        guard (0...project.duration).contains(time) else { return Self.need("time inside the composition") }
        let store = editor.store, root = editor.rootProject.id
        guard let frame = renderer.renderImage(project: project, time: time, maxDimension: 720,
                                               mediaURL: { store.mediaURL($0, projectID: root) }),
              let png = frame.pngData() else { return .json(["error": "LUT preview failed"], status: 500) }
        return HTTPResponse(status: 200, type: "image/png", body: png)
    }
}
