import Foundation
import UIKit
import AVFoundation

// Uses the existing paired /action transport so old two-tool clients can negotiate
// capabilities without a separate network listener or a Settings endpoint.
@MainActor
extension AILink {
    private static var jobs = [UUID: [String: Any]]()
    private static let workspaceGuide = """
    Call run_action with name=workspace, op=<operation>. Start with inspect.
    inspect returns revision, composition, playhead, busy, preview and layer IDs.
    layer {layer:UUID} reads the native tracks. patch {revision,layer,set:{...}}
    deep merges objects; arrays replace whole arrays. Re-read before editing arrays.
    A conflict means the owner edited; inspect and merge only your intended fields.
    Use catalog for parameter ranges. Use render_frame / render_sheet to check real frames.
    preview {adapt:true} requests cached preview when measured frame cost exceeds budget. preview {quality:1|0.5|0.25|0.125,cached:bool,play:bool} changes preview only.
    library {sounds:bool,query?,folder?,offset?}, folder {title,sounds,parent?},
    save {file,title,folder?}, insert {item OR file}, import {file} for AWI/XML/AEP.
    file is a filename returned by upload_media in this open project. Poll job {id}.
    Import saves a new project. Open with open_project. No private settings.
    Text: set text.letterRepeat with native tracks sourceLag (ms), sharedTurn (bool),
    count, spread, direction, spacing, depth, falloff. Use character IDs for targets.
    repeat {revision,layer,start,count,copies,lagMs,spacing,turn,sharedTurn} selects a zero-based character range. Omit start to preserve selection. A zero count means whole text.
    Keep original animator poses. For a held vowel start with lag 50 ms, sharedTurn true,
    and key spread from 0 to 100. Compose flat letters on tilted planes before extrusion.
    Morph: add awi.landmarkMorph; set effects entry text.layer to destination UUID.
    surfaceMode 1 reshapes alpha; 0 warps photos. Pair from0/to0 etc in local UV.
    Animate progress 0 to 100. Use key poses, inspect contact sheets and correct clipping.
    """
    private func enqueue(_ work: @escaping @MainActor () async throws -> [String: Any]) -> HTTPResponse {
        if Self.jobs.count >= 32 {
            guard let key = Self.jobs.first(where: { $0.value["done"] as? Bool == true })?.key else {
                return .json(["error":"Busy"],status:429)
            }
            Self.jobs.removeValue(forKey:key)
        }
        let id = UUID()
        Self.jobs[id] = ["done":false]
        Task {
            do {
                var result = try await work()
                result["done"] = true
                Self.jobs[id] = result
            } catch {
                Self.jobs[id] = ["done":true,"error":"Operation failed. Check the file and open project."]
            }
        }
        return .json(["id":id.uuidString,"done":false])
    }

    private static func mergeFields(_ old: Any?, _ new: Any) -> Any {
        guard var base = old as? [String:Any], let change = new as? [String:Any] else { return new }
        for (key,value) in change { base[key] = mergeFields(base[key],value) }
        return base
    }

    func workspace(_ a: [String:Any], _ e: EditorState) -> HTTPResponse {
        let op = a["op"] as? String ?? "guide"
        let revision = e.project.id.uuidString + "/" + String(e.geometryRevision)
        let busy = e.isLiveGesture || e.editGroupOpen
        if busy && !["guide","inspect","layer","job","library"].contains(op) {
            return .json(["error":"Owner editing. Inspect again."],status:409)
        }
        do {
            switch op {
            case "guide": return .json(["guide":Self.workspaceGuide])
            case "inspect":
                let layers = e.canvasProject.layers.map { l -> [String:Any] in
                    ["id":l.id.uuidString,"name":l.name,"in":l.inPoint,"out":l.outPoint,
                     "visible":l.isVisible,"locked":l.isLocked,"effects":l.effects.map { $0.typeID }]
                }
                return .json(["revision":revision,"busy":busy,"composition":e.project.name,
                    "time":e.currentTime,"fps":e.project.fps,"playing":e.isPlaying,
                    "frameCostMs":frameMilliseconds,"sampleAge":ProcessInfo.processInfo.systemUptime - frameSampleTime,
                    "quality":e.previewQuality.rawValue,"cached":e.renderPreviewEnabled,
                    "preparing":e.preparingPreview,"previewError":e.previewError ?? "",
                    "foreground":UIApplication.shared.applicationState == .active,
                    "selected":e.selectedLayerID?.uuidString ?? "","layers":layers])
            case "repeat":
                guard let id = Self.uuid(a["layer"]), let l = e.project.layers.first(where: { $0.id == id }),
                      var text = l.text, !l.isLocked, a["revision"] as? String == revision else {
                    return .json(["error":"Read the unlocked text layer again."],status:409)
                }
                var train = text.letterRepeat ?? LetterRepeat()
                train.enabled = true
                if let start = a["start"] as? Int {
                    let ids = text.resolvedCharIDs
                    let count = a["count"] as? Int ?? 1
                    guard start >= 0, start <= ids.count, count >= 0, count <= ids.count-start else { return Self.need("valid character range") }
                    train.targets = Array(ids[start..<(start+count)])
                }
                let t = e.currentTime
                if let lag = a["lagMs"] as? Double {
                    var track = train.sourceLag ?? Animated(0.0)
                    track.set(max(-500,min(500,lag)),at:t)
                    train.sourceLag = track
                }
                if let count = a["copies"] as? Double { train.count.set(max(0,min(48,count)),at:t) }
                if let space = a["spacing"] as? Double { train.spacing.set(max(-500,min(500,space)),at:t) }
                if let turn = a["turn"] as? Double { train.rotation.set(turn,at:t) }
                if let same = a["sharedTurn"] as? Bool { train.sharedTurn = same }
                text.letterRepeat = train
                e.mutate("Assistant repeat") { p in
                    if let index = p.layers.firstIndex(where:{$0.id==id}) { p.layers[index].text = text }
                }
                e.redrawToken &+= 1
                return .json(["ok":true,"revision":e.project.id.uuidString + "/" + String(e.geometryRevision)])
            case "layer","patch":
                guard let id = Self.uuid(a["layer"]), let layer = e.canvasProject.layers.first(where:{$0.id==id}) else { return Self.need("layer") }
                let enc = JSONEncoder()
                enc.dateEncodingStrategy = .iso8601
                let raw = try JSONSerialization.jsonObject(with:enc.encode(layer))
                if op == "layer" { return .json(["revision":revision,"layer":raw,"busy":busy]) }
                guard a["revision"] as? String == revision, !layer.isLocked else {
                    return .json(["error":"Locked or stale revision. Read layer again."],status:409)
                }
                let allowed:Set<String> = ["name","transform","text","path","shapeContents","effects","masks","fill","stroke","cornerRadius","motionBlur","isVisible","camera","light","ik","bone","boneSkin","artworkRig","boneMesh","relight","timeFX","shapeOps","blendMode","is3D","castsShadows","acceptsShadows","isCollider"]
                guard let fields = a["set"] as? [String:Any], !fields.isEmpty, Set(fields.keys).isSubset(of:allowed) else {
                    return .json(["allowed":allowed.sorted()],status:400)
                }
                let dec = JSONDecoder()
                dec.dateDecodingStrategy = .iso8601
                let data = try JSONSerialization.data(withJSONObject:Self.mergeFields(raw,fields))
                let next = try dec.decode(Layer.self,from:data)
                guard next.id == id, next != layer, Set(next.effects.map { $0.id }).count == next.effects.count else { return Self.need("valid changed layer fields") }
                e.mutate("Assistant edit") { project in
                    if let i = project.layers.firstIndex(where:{$0.id==id}) { project.layers[i] = next }
                }
                e.redrawToken &+= 1
                return .json(["ok":true,"revision":e.project.id.uuidString + "/" + String(e.geometryRevision)])
            case "preview":
                if a["adapt"] as? Bool == true, ProcessInfo.processInfo.systemUptime - frameSampleTime < 2,
                   frameMilliseconds > 1200.0 / max(1.0,Double(e.project.fps)), !e.renderPreviewEnabled {
                    let resume = e.isPlaying
                    e.renderPreviewEnabled = true
                    if resume { e.play() }
                }
                if let q = a["quality"] as? Double, let quality = PreviewQuality(rawValue:q) { e.previewQuality = quality }
                if let mode = a["cached"] as? Bool { e.renderPreviewEnabled = mode }
                if let play = a["play"] as? Bool { if play { e.play() } else { e.pause() } }
                return .json(["playing":e.isPlaying,"preparing":e.preparingPreview,"cached":e.renderPreviewEnabled,"quality":e.previewQuality.rawValue])
            case "job":
                guard let id = Self.uuid(a["id"]), let result = Self.jobs[id] else { return Self.need("job id") }
                return .json(result)
            case "library":
                let snap = try UserLibrary.snapshot()
                let sounds = a["sounds"] as? Bool ?? false
                let items = snap.matches(a["query"] as? String ?? "",folder:Self.uuid(a["folder"]),sounds:sounds)
                let page = items.dropFirst(max(0,a["offset"] as? Int ?? 0)).prefix(60)
                let folders = snap.folders.filter { ($0.sounds ?? false) == sounds }.map {
                    ["id":$0.id.uuidString,"name":$0.name,"parent":$0.parent?.uuidString ?? ""]
                }
                return .json(["folders":folders,"total":items.count,"items":page.map { ["id":$0.id,"name":$0.name,"folder":$0.folder?.uuidString ?? ""] }])
            case "folder":
                guard let title = a["title"] as? String else { return Self.need("title") }
                let f = try UserLibrary.createFolder(title,parent:Self.uuid(a["parent"]),sounds:a["sounds"] as? Bool ?? false)
                return .json(["folder":f.id.uuidString])
            case "insert","save","import":
                let url: URL
                let root = e.rootProject.id
                if op == "insert", let item = a["item"] as? String, let found = try UserLibrary.snapshot().items.first(where:{$0.id==item}) {
                    url = found.url
                } else {
                    guard let file = a["file"] as? String, file == (file as NSString).lastPathComponent,
                          UUID(uuidString:(file as NSString).deletingPathExtension) != nil else { return Self.need("uploaded file") }
                    url = e.store.mediaURL(file,projectID:root)
                }
                if op == "save" {
                    let folder = Self.uuid(a["folder"])
                    let title = a["title"] as? String
                    return enqueue {
                        try await Task.detached { try UserLibrary.save(file:url,name:title,to:folder) }.value
                        return ["saved":true]
                    }
                }
                if op == "import" {
                    let worker = RenderStackExecutor(name:"Assistant Project Import")
                    return enqueue {
                        let newID = try await Task.detached(executorPreference:worker) {
                            let data = try Data(contentsOf:url,options:.mappedIfSafe)
                            if ProjectPackage.isPackage(data) { return try ProjectPackage.importPackage(data).id }
                            let result = AMImporter.isAMProject(data) ? try AMImporter.load(data:data,fallbackName:"Imported") : try AEPImporter.importData(data,projectName:"Imported",compositionID:nil)
                            try ProjectStore.shared.save(result.project)
                            return result.project.id
                        }.value
                        return ["project":newID.uuidString]
                    }
                }
                let start = e.currentTime
                return enqueue { [weak e] in
                    guard let e, self.editor === e, e.rootProject.id == root else { throw CancellationError() }
                    if UserLibrary.isSound(url) {
                        let copy = try await RelinkCopy.prepareSound(url,store:e.store,projectID:root)
                        guard self.editor === e, revision == e.project.id.uuidString + "/" + String(e.geometryRevision),
                              !e.isLiveGesture, !e.editGroupOpen, case .audio(_,let duration) = copy.content else {
                            try? FileManager.default.removeItem(at:copy.storedURL)
                            throw CancellationError()
                        }
                        e.mutate("Insert sound") { p in
                            var l = p.makeLayer(name:"Sound",content:copy.content,size:Vec2(1,1))
                            l.inPoint = start
                            l.outPoint = start+duration
                            l.tag = .green
                            p.duration = max(p.duration,l.outPoint)
                            p.layers.append(l)
                            e.selectedLayerID = l.id
                        }
                    } else {
                        try await e.addPickedFile(url,startingAt:start)
                    }
                    return ["layer":e.selectedLayerID?.uuidString ?? ""]
                }
            default: return .json(["guide":Self.workspaceGuide],status:400)
            }
        } catch { return .json(["error":"Invalid workspace request or unreadable media"],status:400) }
    }
}
