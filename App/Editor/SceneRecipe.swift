import Foundation

/// Data-only scene construction. Nothing in here is invoked by a frame evaluator.
/// IDs are resolved once while building a private value copy, then the change commits once.
@MainActor
enum SceneRecipe {
    struct Draft {
        var project: Project
        var ids: [String: UUID]
        var selected: UUID?
    }
    struct Failure: LocalizedError {
        let reason: String
        init(_ value: String) { reason = value }
        var errorDescription: String? { reason }
    }
    typealias Fields = [String: Any]
    static let example = """
    {"layers":[
      {"id":"disc","kind":"ellipse","size":[220,220],"color":"#BDFF52",
       "keys":{"scale":[[0,0,0],[0.42,105,105],[0.62,100,100]]}},
      {"id":"arc","kind":"path","stroke":9,"color":"#171A22",
       "points":[[-64,0,0,0,28,54],[64,0,-28,54,0,0]],
       "drive":{"rotation":"10*Math.sin(time*3)"}}
    ]}
    """
    static let schema = """
    Build editable layers atomically. args layers bottom to top [{id unique alias,kind rectangle|ellipse|polygon|star|path|text|solid|adjustment|camera|light|media,
    name?,source? existing media layer UUID for media,parent? earlier alias or existing UUID,position? [x,y],size? [w,h],scale? [x,y] percent,anchor? [x,y],rotation?,opacity?,z?,rotationX?,rotationY?,is3D?,color? #RRGGBB,corner?,start?,end?,text?,font?,fontSize?,tracking?,points? path local [[x,y] or [x,y,inX,inY,outX,outY]],closed?,stroke? px, blend? e.g. screen, lightType? point|spot|parallel|ambient, shadows?, dof?, ease? [outX,outY,inX,inY],
    keys? {position:[[seconds,x,y],...],opacity:[[seconds,value],...]}, interpolation? bezier|linear|hold, drive? {rotation:"time*12"}, effects? [{type,params,guide? earlier visual layer alias or UUID,drive?}]}]. Keys and drive accept position/scale/anchor/size/rotation/rotationX/rotationY/opacity/positionZ/cornerRadius, text tracking, shape stroke, camera zoom/focusDistance/aperture, light intensity/coneAngle/coneFeather, camera or light target [x,y] and targetZ. Extended numeric channels also take static values. Effects accept drive with parameter ID to expression mappings. Use @{alias}.position or @{alias}.sourceRectAtTime(time,false) in drive expressions to link by permanent ID, including forward references. Bounds give left/top/width/height of shaped text (true includes animation and style) or the local layer size. Values reflect pre-expression state. Times absolute. Optional previewOnly true for validation. Returns layers by alias. Use real media IDs and find_effects for standalone effects.
    """

    static func prepare(_ input: Fields, in original: Project) throws -> Draft {
        guard let rows = input["layers"] as? [Fields], !rows.isEmpty else { throw Failure("Expected a nonempty layers array.") }
        var p = original
        var ids: [String: UUID] = [:]
        var reserved: [String:UUID] = [:]
        for (index,row) in rows.enumerated() {
            let key = row["id"] as? String ?? "layer\(index+1)"
            guard reserved[key] == nil else { throw Failure("Duplicate layer ID \(key).") }
            reserved[key] = UUID()
        }
        var last: UUID?
        let allowed = Set("id kind name source parent position size scale anchor rotation opacity z rotationX rotationY is3D color corner start end text font fontSize tracking points closed stroke keys interpolation drive effects ease blend lightType shadows dof zoom focusDistance aperture intensity coneAngle coneFeather target targetZ".split(separator: " ").map(String.init))
        for (index, row) in rows.enumerated() {
            let tag = row["id"] as? String ?? "layer\(index + 1)"
            guard !tag.isEmpty, ids[tag] == nil, UUID(uuidString: tag) == nil,
                  tag.allSatisfy({ $0.isNumber || $0.isLetter || $0 == "_" }) else { throw Failure("Use unique short aliases for layer IDs.") }
            func error(_ message: String) -> Failure { Failure("\(tag) · \(message)") }
            if let field = row.keys.first(where: { !allowed.contains($0) }) { throw error("Unknown field \(field).") }
            func scalar(_ key: String, _ fallback: Double, _ range: ClosedRange<Double> = -1e6...1e6) throws -> Double {
                guard let raw = row[key] else { return fallback }
                guard let n = raw as? Double, n.isFinite, range.contains(n) else { throw error("Check \(key).") }
                return n
            }
            func pair(_ key: String, _ fallback: Vec2) throws -> Vec2 {
                guard let raw = row[key] else { return fallback }
                guard let a = raw as? [Double], a.count == 2, a.allSatisfy({ $0.isFinite && abs($0) <= 1e6 }) else {
                    throw error("Use a numeric pair for \(key).")
                }
                return Vec2(a[0],a[1])
            }
            let kind = row["kind"] as? String ?? ""
            let content: LayerContent
            var baseSize = Vec2(Double(p.width),Double(p.height))
            var media: Layer?
            switch kind {
            case "solid": content = .solid
            case "text": content = .text
            case "camera": content = .camera; baseSize = Vec2(1,1)
            case "light": content = .light; baseSize = Vec2(1,1)
            case "adjustment": content = .adjustment
            case "media":
                guard let ref = row["source"] as? String, let sourceID = UUID(uuidString: ref),
                      let src = original.layers.first(where: { $0.id == sourceID && $0.mediaFile != nil && !$0.isAudioOnly }) else {
                    throw error("Choose a registered image or video layer UUID.")
                }
                content = src.content
                baseSize = src.size.staticValue
                media = src
            default:
                guard let shape = ShapeKind(rawValue: kind) else { throw error("Unknown layer kind.") }
                content = .shape(shape)
                baseSize = Vec2(140,140)
            }
            let size = try pair("size",baseSize)
            guard min(size.x,size.y)>0, max(size.x,size.y)<=32768 else { throw error("Check dimensions.") }
            var l = p.makeLayer(name: row["name"] as? String ?? tag, content: content, size: size)
            if let assigned = reserved[tag] { l.id = assigned }
            if let m = media { l.sourceStart = m.sourceStart; l.speed = m.speed }
            l.inPoint = try scalar("start",0,0...3600)
            l.outPoint = try scalar("end",media.map { l.inPoint + ($0.outPoint - $0.inPoint) } ?? p.duration,0...3600)
            guard l.inPoint < l.outPoint, l.outPoint <= 3600 else { throw error("End must follow start within one hour.") }
            if let parent = row["parent"] {
                guard let name = parent as? String, let id = ids[name] ?? UUID(uuidString:name),
                      p.layers.contains(where: { $0.id == id }) else { throw error("Unknown parent. Put parents first.") }
                l.parentID = id
            }
            let hex = row["color"] as? String ?? "#FFFFFF"
            guard hex.count == 7, hex.first == "#", let rgb = UInt32(hex.dropFirst(),radix:16) else { throw error("Use #RRGGBB.") }
            let color = RGBA(hex:rgb)
            l.fill = Animated(color)
            if kind == "text" {
                guard let text = row["text"] as? String, !text.isEmpty else { throw error("Provide text.") }
                var data = TextData(string:text)
                if let font = row["font"] as? String { data.fontName = font }
                data.fontSize = try scalar("fontSize",120,1...4096)
                data.tracking = Animated(try scalar("tracking",0,-4096...4096))
                data.fill = Animated(color)
                l.text = data
            }
            if kind == "path" {
                guard let points = row["points"] as? [[Double]], points.count >= 2 else { throw error("Provide path points.") }
                let vertices = try points.map { a -> PathVertex in
                    guard [2,6].contains(a.count), a.allSatisfy({ $0.isFinite && abs($0) <= 1e6 }) else { throw error("Check vertex or handles.") }
                    var v = PathVertex(point: Vec2(a[0],a[1]))
                    if a.count == 6 { v.inTangent = Vec2(a[2],a[3]); v.outTangent = Vec2(a[4],a[5]) }
                    return v
                }
                let closed = row["closed"] as? Bool ?? (vertices.count > 2)
                l.path = Animated(BezierPath(vertices:vertices,closed:closed))
                if !closed { l.fill = Animated(RGBA(0,0,0,0)) }
                let stroke = try scalar("stroke",closed ? 0 : 4,0...4096)
                l.stroke.enabled = stroke > 0
                l.stroke.width = Animated(stroke)
                l.stroke.color = Animated(color)
            }
            let zoom = Double(max(p.width,p.height))
            if kind == "camera" { l.camera = CameraOptions(zoom:Animated(zoom),focusDistance:Animated(zoom)) }
            if kind == "light" { var light = LightOptions(); light.color = Animated(color); l.light = light }
            let keys = try channels(row["keys"], tag:tag)
            let drivers = try channels(row["drive"], tag:tag)
            let spatialKeys = ["rotationX","rotationY","positionZ","z"]
            let spatial = spatialKeys.contains { row[$0] != nil || keys[$0] != nil || drivers[$0] != nil }
            l.is3D = row["is3D"] as? Bool ?? (spatial || kind == "light")
            guard let interpolation = Interpolation(rawValue: row["interpolation"] as? String ?? "bezier") else { throw error("Check interpolation.") }
            let handles = try ease(row["ease"], tag: tag)
            func channel<V: Interpolatable>(_ name: String, _ start: V, _ width: Int, _ convert: ([Double])->V) throws -> Animated<V> {
                var prop = Animated(start)
                if let raw = keys[name] {
                    guard let list = raw as? [[Double]], !list.isEmpty else { throw error("Invalid key list for \(name).") }
                    var prior = -1.0
                    for item in list {
                        guard item.count == width+1, item.allSatisfy({ $0.isFinite && abs($0) <= 1e6 }),
                              item[0] >= 0, item[0] <= 3600, item[0] > prior else { throw error("Use increasing times and numeric values for \(name).") }
                        prior = item[0]
                        var key = Keyframe(time: prior, value: convert(Array(item.dropFirst())), interpolation: interpolation)
                        if let handles { key.easeOut = handles.0; key.easeIn = handles.1 }
                        prop.keyframes.append(key)
                    }
                }
                if let raw = drivers[name] {
                    guard let code = raw as? String, !code.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty else {
                        throw error("Missing expression for \(name).")
                    }
                    prop.expression = try linked(code, ids: reserved)
                }
                return prop
            }
            func vector(_ name: String, _ value: Vec2) throws -> Animated<Vec2> {
                try channel(name,pair(name,value),2) { Vec2($0[0],$0[1]) }
            }
            func number(_ name: String, _ value: Double, from source: String? = nil) throws -> Animated<Double> {
                try channel(name,scalar(source ?? name,value),1) { $0[0] }
            }
            l.transform.position = try vector("position",p.center)
            l.transform.scale = try vector("scale",Vec2(100,100))
            l.transform.anchor = try vector("anchor",.zero)
            l.transform.rotation = try number("rotation",0)
            l.transform.rotationX = try number("rotationX",0)
            l.transform.rotationY = try number("rotationY",0)
            l.transform.positionZ = try number("positionZ",kind == "camera" ? -zoom : 0,from:"z")
            l.transform.opacity = try number("opacity",100)
            l.cornerRadius = try number("cornerRadius",0,from:"corner")
            l.size = try vector("size",size)
            guard l.size.keyframes.allSatisfy({ min($0.value.x,$0.value.y) > 0 && max($0.value.x,$0.value.y) <= 32768 }) else { throw error("Invalid size key.") }
            let fields = Set(row.keys).union(keys.keys).union(drivers.keys)
            func requireKind(_ only: Set<String>, _ valid: Bool) throws {
                if !valid, let extra = fields.intersection(only).sorted().first { throw error("\(extra) is unavailable for \(kind).") }
            }
            try requireKind(["tracking","fontSize","font","text"],kind == "text")
            try requireKind(["zoom","dof","focusDistance","aperture"],kind == "camera")
            try requireKind(["lightType","intensity","coneAngle","coneFeather","shadows"],kind == "light")
            try requireKind(["target","targetZ"],kind == "camera" || kind == "light")
            try requireKind(["stroke"],ShapeKind(rawValue:kind) != nil)
            if fields.contains("blend") {
                guard let value = row["blend"] as? String, let mode = BlendMode(rawValue:value) else { throw error("Unknown blend mode.") }
                l.blendMode = mode
            }
            if fields.contains("stroke") {
                l.stroke.width = try number("stroke",4)
                l.stroke.enabled = l.stroke.width.staticValue > 0 || !l.stroke.width.keyframes.isEmpty || l.stroke.width.hasActiveExpression
            }
            if var text = l.text {
                text.tracking = try number("tracking",text.tracking.staticValue)
                l.text = text
            }
            if var camera = l.camera {
                camera.zoom = try number("zoom",zoom)
                camera.depthOfField = row["dof"] as? Bool ?? false
                camera.focusDistance = try number("focusDistance",zoom)
                camera.aperture = try number("aperture",25)
                if fields.contains("target") || fields.contains("targetZ") {
                    camera.pointOfInterest = try vector("target",p.center)
                    camera.pointOfInterestZ = try number("targetZ",0)
                }
                l.camera = camera
            }
            if var light = l.light {
                guard let type = LightType(rawValue:row["lightType"] as? String ?? "spot") else { throw error("Unknown light type.") }
                light.type = type
                light.intensity = try number("intensity",100)
                light.coneAngle = try number("coneAngle",70)
                light.coneFeather = try number("coneFeather",50)
                light.castsShadows = row["shadows"] as? Bool ?? false
                if fields.contains("target") || fields.contains("targetZ") {
                    light.pointOfInterest = try vector("target",p.center)
                    light.pointOfInterestZ = try number("targetZ",0)
                }
                l.light = light
            }
            p.duration = max(p.duration,l.outPoint)
            p.layers.insert(l,at:0)
            if let rawFX = row["effects"] {
                guard let fx = rawFX as? [Fields] else { throw error("Expected a list of effects.") }
                if !fx.isEmpty {
                    let linked = fx.map { entry -> Fields in
                        guard let key = entry["guide"] as? String, let uuid = ids[key] else { return entry }
                        var row = entry
                        row["guide"] = uuid.uuidString
                        return row
                    }
                    p = try AssistantEditor.audition(p,["layer":l.id.uuidString,"add":linked])
                    try driveEffects(fx, layer: &p.layers[0], tag: tag, ids: reserved)
                }
            }
            ids[tag] = l.id
            last = l.id
        }
        if rows.contains(where: { row in
            row["drive"] != nil || (row["effects"] as? [Fields])?.contains(where: { $0["drive"] != nil }) == true
        }) {
            _ = ExpressionResolver.resolve(p, time:0)
            let fresh = Set(ids.values)
            if let problem = ExpressionEngine.shared.consumeFirstIssue(for: fresh) {
                throw Failure("Driver failed at the start · " + problem)
            }
        }
        return Draft(project:p,ids:ids,selected:last)
    }

    static func channels(_ value: Any?, tag: String) throws -> Fields {
        guard let value else { return [:] }
        let allowed = Set(["position","scale","anchor","size","rotation","rotationX","rotationY","opacity","positionZ","cornerRadius","tracking","stroke","zoom","focusDistance","aperture","intensity","coneAngle","coneFeather","target","targetZ"])
        guard let fields = value as? Fields, Set(fields.keys).isSubset(of:allowed) else { throw Failure("Check channels for \(tag).") }
        return fields
    }

    static func commit(_ draft: Draft, original: Project, editor: EditorState) throws {
        guard editor.project == original, !editor.isLiveGesture, !editor.editGroupOpen else {
            throw Failure("The project changed. Preview the recipe again before building.")
        }
        editor.mutate("Build \(draft.ids.count) layers") { $0 = draft.project }
        guard let id = draft.selected, editor.project.layers.contains(where: { $0.id == id }) else {
            throw Failure("The build was cancelled.")
        }
        editor.selectedLayerID = id
        editor.redrawToken += 1
    }
}
