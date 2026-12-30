import Foundation
import UIKit

/// Imports Alight Motion project exports (.xml): scene settings, layers with timing, transforms, keyframes with
/// AM bezier easing, and source-identified effects. AM-internal media isn't inside the XML,
/// so media layers come in as placeholders to relink with Replace Media.
enum AMImporter {
    // MARK: Tiny XML tree

    final class Node {
        let name: String
        let attrs: [String: String]
        var children: [Node] = []
        var text = ""
        init(_ name: String, _ attrs: [String: String]) { self.name = name; self.attrs = attrs }
        func child(_ n: String) -> Node? { children.first { $0.name == n } }
        func all(_ n: String) -> [Node] { children.filter { $0.name == n } }
        subscript(_ k: String) -> String? { attrs[k] }
    }

    private final class TreeBuilder: NSObject, XMLParserDelegate {
        var stack: [Node] = [Node("#root", [:])]
        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String] = [:]) {
            guard stack.count < 128 else { parser.abortParsing(); return }
            let n = Node(name, attributes)
            stack.last?.children.append(n)
            stack.append(n)
        }
        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) { _ = stack.popLast() }
        func parser(_ parser: XMLParser, foundCharacters string: String) { stack.last?.text += string }
        func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
            stack.last?.text += String(decoding: CDATABlock, as: UTF8.self)
        }
    }

    static func parse(_ data: Data) -> Node? {
        let p = XMLParser(data: data)
        let b = TreeBuilder()
        p.shouldResolveExternalEntities = false
        p.delegate = b
        guard p.parse() else { return nil }
        return b.stack.first?.children.first
    }

    static func isAMProject(_ data: Data) -> Bool {
        AEPXReader.isAlight(data)
    }

    // MARK: Values

    static func nums(_ s: String?) -> [Double] {
        let fields = (s ?? "").split(separator: ",", omittingEmptySubsequences: false)
        let values = fields.compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
        return values.count == fields.count && values.allSatisfy(\.isFinite) ? values : []
    }
    static func color(_ s: String?) -> RGBA? {
        guard var h = s?.trimmingCharacters(in: .whitespaces), h.hasPrefix("#") else { return nil }
        h.removeFirst()
        guard let v = UInt64(h, radix: 16) else { return nil }
        if h.count == 8 {   // AM writes #AARRGGBB
            return RGBA(Double((v >> 16) & 0xFF) / 255, Double((v >> 8) & 0xFF) / 255, Double(v & 0xFF) / 255, Double((v >> 24) & 0xFF) / 255)
        }
        return RGBA(Double((v >> 16) & 0xFF) / 255, Double((v >> 8) & 0xFF) / 255, Double(v & 0xFF) / 255)
    }

    /// Keyframes / static value of an AM property node. AM key times are 0…1 across the layer's duration.
    static func animated<V: Interpolatable>(_ node: Node?, inPoint: Double, length: Double, _ convert: ([Double]) -> V?) -> Animated<V>? {
        animatedProperty(node, inPoint: inPoint, length: length) { convert(nums($0)) }
    }

    private static func animatedProperty<V: Interpolatable>(_ node: Node?, inPoint: Double, length: Double,
                                                               _ convert: (String?) -> V?) -> Animated<V>? {
        guard let node else { return nil }
        let kfs = node.all("kf")
        if kfs.isEmpty {
            guard let v = convert(node["value"]) else { return nil }
            return Animated(v)
        }
        let parsed: [(t: Double, v: V, e: String?)] = kfs.compactMap { k in
            guard let tt = Double(k["t"] ?? ""), let v = convert(k["v"]) else { return nil }
            let time = inPoint + tt * length
            return time.isFinite ? (time, v, k["e"]) : nil
        }.sorted { $0.t < $1.t }
        guard let first = parsed.first else { return nil }
        var a = Animated(first.v)
        var keys: [Keyframe<V>] = parsed.map { Keyframe(time: $0.t, value: $0.v, interpolation: .linear) }
        // AM puts the easing of a segment on the key it arrives at: "cubicBezier x1 y1 x2 y2".
        for i in parsed.indices where i > 0 {
            guard let e = parsed[i].e else { continue }
            let parts = e.split(whereSeparator: { $0.isWhitespace }).map(String.init)
            guard parts.dropFirst(parts.first == "local" ? 2 : 1).allSatisfy({ Double($0)?.isFinite != false }) else { continue }
            if parts.first == "cubicBezier", parts.count >= 5, let x1 = Double(parts[1]), let y1 = Double(parts[2]),
               let x2 = Double(parts[3]), let y2 = Double(parts[4]) {
                keys[i - 1].interpolation = .bezier
                keys[i - 1].easeOut = EaseHandle(x: x1, y: y1)
                keys[i].easeIn = EaseHandle(x: x2, y: y2)
            } else if parts.first == "hold" {
                keys[i - 1].interpolation = .hold
            } else if parts.count >= 6, parts[0] == "local", let x1 = Double(parts[2]), let y1 = Double(parts[3]),
                      let x2 = Double(parts[4]), let y2 = Double(parts[5]) {
                // AM "local elastic/cyclic a b c d": keep the curve's handles (springy overshoot is approximated).
                keys[i - 1].interpolation = .bezier
                keys[i - 1].easeOut = EaseHandle(x: min(max(x1, 0), 1), y: y1)
                keys[i].easeIn = EaseHandle(x: min(max(x2, 0), 1), y: y2)
            }
        }
        for k in keys { a.insertKeyframe(k) }
        return a
    }

    static func double(_ node: Node?, _ inPoint: Double, _ length: Double, scale: Double = 1, offset: Double = 0) -> Animated<Double>? {
        animated(node, inPoint: inPoint, length: length) {
            guard let value = $0.first else { return nil }
            let output = value * scale + offset
            return output.isFinite ? output : nil
        }
    }

    // A hard, zero-offset shadow is common in XML. Adding a default blurred
    // drop-shadow effect here changes every glyph, even on unstyled titles.
    private static func textShadow(_ node: Node, _ start: Double, _ length: Double) -> TextShadowLayer? {
        let offset: Animated<Vec2> = animated(node.child("offset"), inPoint: start, length: length) {
            guard $0.count >= 2 else { return nil }
            return Vec2(min(8192, max(-8192, $0[0])), min(8192, max(-8192, $0[1])))
        } ?? Animated(Vec2(0, 0))
        let blur: Animated<Double> = animated(node.child("blur") ?? node.child("size"), inPoint: start, length: length) {
            $0.first.map { min(512, max(0, $0)) }
        } ?? Animated(0.0)
        let base = offset.staticValue
        guard offset.isAnimated || blur.isAnimated || blur.staticValue > 0 || base.x != 0 || base.y != 0 else { return nil }
        var result = TextShadowLayer(kind: node["direction"] == "inside" ? .inner : .drop,
                                     distance: hypot(base.x, base.y), blur: 0)
        result.blur = blur
        result.color = animatedProperty(node.child("color"), inPoint: start, length: length, color)
            ?? Animated(color(node["color"]) ?? .black)
        result.opacity = double(node.child("alpha") ?? node.child("opacity"), start, length, scale: 100) ?? Animated(100.0)
        // XML animates Cartesian offsets. Interpolating just the two polar
        // endpoints turns a straight translation through the origin into an arc.
        var previous = atan2(base.x, -base.y) * 180 / Double.pi
        result.angle = Animated(previous)
        let keys = offset.keyframes
        for i in keys.indices {
            let key = keys[i]
            let hold = key.interpolation == .hold
            let steps = hold || i + 1 == keys.count ? 1 : 8
            for j in 0..<steps {
                let time = j == 0 ? key.time : key.time + (keys[i + 1].time - key.time) * Double(j) / Double(steps)
                let point = offset.value(at: time)
                let distance = hypot(point.x, point.y)
                if distance > 0.0001 {
                    let degrees = atan2(point.x, -point.y) * 180 / Double.pi
                    previous += (degrees - previous).remainder(dividingBy: 360)
                }
                result.angle.keyframes.append(Keyframe(time: time, value: previous, interpolation: hold ? .hold : .linear))
                result.distance.keyframes.append(Keyframe(time: time, value: distance, interpolation: hold ? .hold : .linear))
            }
        }
        return result
    }

    // MARK: Effects

    private static let hostEffectIDs: [String: String] = [
        "com.alightcreative.effects.shake2": "shake2",
        "com.alightcreative.effects.scaleassist": "scaleassist",
        "com.alightcreative.effects.randomdisplace": "randomdisplace",
        "com.alightcreative.effects.oscillate3": "oscillate",
        "com.alightcreative.effects.motionblur": "motionblur",
        "com.alightcreative.effects.motionblur4": "motionblur",
        "com.alightcreative.effects.textprogress": "textprogress",
        "com.alightcreative.effects.textspacing": "textspacing",
        "com.alightcreative.effects.texttransform": "texttransform"
    ]

    /// Adds the source effect at its original stack position.
    static func applyEffect(_ fx: Node, to layer: inout Layer, project: inout Project, inPoint: Double, length: Double,
                            report: inout ImportReport) {
        let full = fx["id"] ?? "Unknown Alight Motion effect"
        report.effectUsage[full, default: 0] += 1
        let stackStart = layer.effects.count
        let reportStart = report.entries.count
        let original = capture(fx)
        let base = hostEffectIDs[full] ?? ""
        let reference = ImportedEffectRenderers.xmlFragments[full]
        let enabled = fx["hidden"] != "true" && fx["enabled"] != "false"
        let layerSettings = ["motionblur", "textprogress", "textspacing", "texttransform"]
        defer {
            // Layer flags and text animators render through their existing editor controls.
            let entry = report.entries.count > reportStart ? report.entries.last : nil
            if layer.effects.count == stackStart {
                let support: ImportedEffect.Support = layerSettings.contains(base) && entry?.status != .missing ? .layerSettings : .unavailable
                var saved = EffectInstance(typeID: "source.unavailable.am." + full, params: [:])
                saved.isEnabled = enabled
                saved.imported = ImportedEffect(format: .alightMotion, matchName: full, displayName: entry?.item ?? full,
                                                support: support, properties: [original])
                layer.effects.append(saved)
            } else {
                for i in stackStart..<layer.effects.count {
                    layer.effects[i].typeID = base == "randomdisplace" ? "source.am.v2." + full : ImportedEffectRenderers.alightMotionTypeID(full)
                    layer.effects[i].isEnabled = enabled
                    layer.effects[i].imported = ImportedEffect(format: .alightMotion, matchName: full,
                        displayName: entry?.item ?? full, support: entry?.status == .approximate ? .approximation : .nativeAdapter,
                        properties: [original], phaseOrigin: inPoint, sourceDuration: length)
                }
            }
        }
        if !enabled && layerSettings.contains(base) {
            report.add(layer.name, full, .approximate, "Disabled in the source. Settings retained without changing the layer.")
            return
        }
        var props: [String: Node] = [:]
        for p in fx.all("property") { if let n = p["name"] { props[n] = p } }
        func num(_ k: String, scale: Double = 1, offset: Double = 0) -> ParamValue? {
            double(props[k], inPoint, length, scale: scale, offset: offset).map { .number($0) }
        }
        func make(_ def: EffectDefinition, _ params: [String: ParamValue?]) {
            var e = def.makeInstance()
            for (k, v) in params { if let v { e.params[k] = v } }
            layer.effects.append(e)
        }
        let name = layer.name
        if let definition = reference?.definition ?? ImportedEffectRenderers.xmlPrograms[full] {
            var instance = definition.makeInstance()
            let parameters = reference?.parameters ?? definition.params.map { control in
                ReferenceFragmentParameter(definition: control, slot: 0,
                    scalarScale: full == "com.alightcreative.replacecolor" ? 0.01 : 1)
            }
            for parameter in parameters {
                let control = parameter.definition
                // A single XML vec3 may feed three inspector tracks. Preserve
                // the individual curves even when hue crosses 360 degrees.
                if props[control.id] == nil,
                   let suffix = ["_hue", "_saturation", "_bias"].first(where: { control.id.hasSuffix($0) }),
                   let vector = props[String(control.id.dropLast(suffix.count))], vector["type"] == "vec3" {
                    let component = parameter.component
                    if let track: Animated<Double> = animated(vector, inPoint: inPoint, length: length, { values in
                        guard values.indices.contains(component), values[component].isFinite else { return nil }
                        return values[component]
                    }) { instance.params[control.id] = .number(track) }
                    continue
                }
                guard let property = props[control.id] else { continue }
                switch control.kind {
                case .number:
                    let scale = parameter.scalarScale == 0 ? 1 : 1 / Double(parameter.scalarScale)
                    if let track = double(property, inPoint, length, scale: scale) { instance.params[control.id] = .number(track) }
                case .angle:
                    if let track = double(property, inPoint, length) { instance.params[control.id] = .number(track) }
                case .point:
                    if let track = animated(property, inPoint: inPoint, length: length, { values -> Vec2? in
                        guard values.count == 2 else { return nil }
                        return Vec2(values[0], values[1])
                    }) { instance.params[control.id] = .point(track) }
                case .color:
                    if let track = animatedProperty(property, inPoint: inPoint, length: length, color) {
                        instance.params[control.id] = .color(track)
                    }
                case .toggle:
                    importDiscrete(property, key: control.id, inPoint: inPoint, length: length, into: &instance,
                                   value: { $0 == 1 ? .toggle(true) : .toggle(false) }) { raw in
                        switch raw.lowercased() {
                        case "true", "1": return 1
                        case "false", "0": return 0
                        default: return nil
                        }
                    }
                case .choice(let options):
                    importDiscrete(property, key: control.id, inPoint: inPoint, length: length, into: &instance,
                                   value: ParamValue.choice) { raw in
                        Int(raw).flatMap { parameter.choiceValues.firstIndex(of: $0) }
                            ?? options.firstIndex { $0.caseInsensitiveCompare(raw) == .orderedSame }
                    }
                }
            }
            layer.effects.append(instance)
            if reference != nil {
                report.add(name, definition.name, .native, "Loaded the bundled shader for this source ID.")
            } else {
                report.add(name, definition.name, .approximate, "Using the XML controls and source timing. Pixel parity is unverified.")
            }
            return
        }
        switch base {
        case "shake2":
            make(EffectRegistry.xmlShake, ["freq":num("freq"),"mag":num("mag"),"seed":num("seed"),
                 "evolution":num("evolution"),"angle":num("angle"),"slack":num("slack"),"zshake":num("zshake")])
            report.add(name,"Auto-Shake",.approximate,"Source controls and clock retained. Random path may differ.")
        case "randomdisplace":
            make(EffectRegistry.xmlDisplace, ["mag":num("mag"),"evolution":num("evolution"),
                 "seed":num("seed"),"scatter":num("scatter")])
            report.add(name,"Random Displacement",.approximate,"Position-dependent source controls. Noise may differ.")
        case "scaleassist":
            make(EffectRegistry.xmlScale, ["scale":num("scale"),"damp":num("damp")])
            if let axis = props["axis"], var effect = layer.effects.last {
                importDiscrete(axis,key:"axis",inPoint:inPoint,length:length,into:&effect,value:ParamValue.choice) {
                    guard let n = Int($0), (0...3).contains(n) else { return nil }
                    return n
                }
                layer.effects[layer.effects.count-1] = effect
            }
            report.add(name,"Scale Assist",.native,"Source axis and damping applied separately.")
        case "oscillate":
            let direction = props["direction"]
            let hasDepthMode = ((direction?["value"]).flatMap(Int.init) ?? 0) != 0
                || (direction?.all("kf").contains { ($0["v"].flatMap(Int.init) ?? 0) != 0 } ?? false)
            guard !hasDepthMode else {
                report.add(name, "Oscillate", .missing, "Depth and orbit modes require a compatible 3D source renderer.")
                return
            }
            make(EffectRegistry.importedOscillate, ["distance": num("mag"), "frequency": num("freq"), "direction": num("angle"),
                "phase": num("phase")])
            if let type = props["type"] ?? props["wave"], var effect = layer.effects.last {
                importDiscrete(type, key: "wave", inPoint: inPoint, length: length, into: &effect, value: ParamValue.choice) {
                    switch $0.lowercased() {
                    case "triangle", "1": return 1
                    case "sine", "0": return 0
                    default: return nil
                    }
                }
                layer.effects[layer.effects.count - 1] = effect
            }
            report.add(name, "Oscillate", .native, "Source frequency is cumulative over the layer clock.")
        case "motionblur":
            layer.motionBlur = true
            project.motionBlurEnabled = true
            report.add(name, "Motion Blur", .approximate, "Layer motion blur enabled. Source shutter tuning is retained with the slot.")
        case "textprogress":
            // Typewriter: reveal characters by the "end" amount.
            if layer.text != nil, let end = double(props["end"], inPoint, length, scale: 100) {
                var a = TextAnimator(name: "Typewriter")
                a.importedStart = inPoint
                a.selector.start = end
                a.selector.end = Animated(100)
                a.properties.opacity = Animated(0)
                layer.text?.animators.append(a)
                report.add(name, "Text Progress", .native, "Became a typewriter animator.")
            }
        case "textspacing":
            if let ls = double(props["letterspacing"], inPoint, length, scale: 20) { layer.text?.tracking = ls }
            report.add(name, "Text Spacing", .native)
        case "texttransform":
            guard layer.text != nil else {
                report.add(name, "Text Transform", .missing, "Requires a text layer. Source settings were kept.")
                return
            }
            var animator = TextAnimator(name: "Text Transform")
            animator.importedStart = inPoint
            animator.selector.start = double(props["start"], inPoint, length, scale: 100) ?? Animated(0)
            animator.selector.end = double(props["end"], inPoint, length, scale: 100) ?? Animated(100)
            if props["overlap"] != nil || props["easeIn"] != nil || props["easeOut"] != nil {
                animator.selector.unitOverlap = double(props["overlap"], inPoint, length, scale: 100) ?? Animated(0)
                animator.selector.easeLowAnim = double(props["easeIn"], inPoint, length, scale: 100)
                animator.selector.easeHighAnim = double(props["easeOut"], inPoint, length, scale: 100)
            }
            switch (props["basedOn"]?["value"] ?? "").lowercased() {
            case "word", "words": animator.selector.basedOn = .words
            case "line", "lines": animator.selector.basedOn = .lines
            default: break
            }
            animator.properties.position = animated(props["offset"], inPoint: inPoint, length: length) {
                guard $0.count == 2 else { return nil }
                return Vec2($0[0], $0[1])
            }
            animator.properties.rotation = double(props["angle"], inPoint, length)
            animator.properties.scale = animated(props["stretch"], inPoint: inPoint, length: length) { values in
                values.first.map { Vec2(max(0, 100 * (1 + $0)), 100) }
            }
            guard animator.properties.position != nil || animator.properties.rotation != nil || animator.properties.scale != nil else {
                report.add(name, "Text Transform", .missing, "This version has no transform controls AWIeffect can render. Source settings were kept.")
                return
            }
            layer.text?.animators.append(animator)
            report.add(name, "Text Transform", .approximate, "Range, offset, rotation, stretch, overlap and easing use an editable animator. Overlap timing is approximate.")
        default:
            report.add(name, full, .missing, "Source parameters retained. A compatible renderer is unavailable.")
        }
    }

    private static func importDiscrete(_ property: Node, key: String, inPoint: Double, length: Double,
                                       into instance: inout EffectInstance, value: (Int) -> ParamValue,
                                       parse: (String) -> Int?) {
        if let raw = property["value"], let decoded = parse(raw) { instance.params[key] = value(decoded) }
        var keys: [EffectStackR4.HoldKey] = []
        for keyframe in property.all("kf") {
            guard let normalized = keyframe["t"].flatMap(Double.init), normalized.isFinite,
                  let raw = keyframe["v"], let decoded = parse(raw) else { continue }
            keys.append(.init(time: inPoint + normalized * length, value: decoded))
        }
        if let encoded = EffectStackR4.encode(keys) {
            var text = instance.text ?? [:]
            text[EffectStackR4.holdPrefix + key] = encoded
            instance.text = text
        }
    }

    private static func capture(_ node: Node) -> ImportedProperty {
        let text = node.text.trimmingCharacters(in: .whitespacesAndNewlines)
        return ImportedProperty(name: node.name, attributes: node.attrs.isEmpty ? nil : node.attrs,
                                text: text.isEmpty ? nil : text, children: node.children.map(capture))
    }

    // MARK: Scene

    static func blend(_ s: String?) -> BlendMode {
        let token = (s ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased().replacingOccurrences(of: "_", with: "-")
        switch token {
        case "screen", "lighten-add": return .screen
        case "add": return .add
        case "linear-dodge": return .linearDodge
        case "lighter-color": return .lighterColor
        case "darker-color": return .darkerColor
        case "linear-light": return .linearLight
        case "vivid-light": return .vividLight
        case "pin-light": return .pinLight
        case "hard-mix": return .hardMix
        case "multiply": return .multiply
        case "overlay", "soft-overlay": return .overlay
        case "soft-light": return .softLight
        case "hard-light": return .hardLight
        case "color-dodge": return .colorDodge
        case "color-burn": return .colorBurn
        case "linear-burn": return .linearBurn
        case "hue": return .hue
        case "saturation": return .saturation
        case "color": return .color
        case "luminosity": return .luminosity
        case "subtract": return .subtract
        case "divide": return .divide
        case "lighten": return .lighten
        case "darken": return .darken
        case "difference": return .difference
        case "exclusion": return .exclusion
        default: return .normal
        }
    }

    /// Builds this app's layers from one AM scene element (recursing into groups as pre-comps).
    static func layers(of scene: Node, project: inout Project, media: [String: Node], report: inout ImportReport,
                       depth: Int = 0) -> [Layer] {
        let w = Double(project.width), h = Double(project.height), fps = project.fps
        var out: [Layer] = []
        var idMap: [String: UUID] = [:]
        var ambiguousIDs = Set<String>()
        var parentOf: [UUID: String] = [:]
        var n = 0
        for node in scene.children where ["shape", "text", "image", "video", "embedScene", "audio", "nullobj", "drawing", "camera"].contains(node.name) {
            n += 1
            let start = (Double(node["startTime"] ?? "") ?? 0) / 1000
            let end = (Double(node["endTime"] ?? "") ?? project.duration * 1000) / 1000
            let label = node["label"] ?? "\(node.name.capitalized) \(n)"
            guard start.isFinite, end.isFinite, end > start,
                  abs(start * fps) < Double(Int.max), abs(end * fps) < Double(Int.max) else {
                report.add(label, "Layer timing", .missing, "The layer has an invalid time range.")
                continue
            }
            let length = end - start
            let tr = node.child("transform")
            var l = project.makeLayer(name: label, content: .solid, size: Vec2(w, h))
            l.isVisible = node["hidden"] != "true"
            l.inPoint = start; l.outPoint = end
            if let loc = animated(tr?.child("location"), inPoint: start, length: length, { v in v.count >= 2 ? Vec2(v[0], v[1]) : nil }) { l.transform.position = loc }
            // AM stores an XYZ triplet even on purely planar motion. Repeated
            // zero Z samples must not switch XY keys onto the 3D camera path.
            if let z = animated(tr?.child("location"), inPoint: start, length: length, { v in v.count >= 3 ? v[2] : nil }),
               z.staticValue != 0 || z.keyframes.contains(where: { $0.value != 0 }) {
                l.transform.positionZ = z; l.is3D = true
            }
            if let sc = animated(tr?.child("scale"), inPoint: start, length: length, { v -> Vec2? in
                guard let x = v.first else { return nil }
                let scale = Vec2(x * 100, (v.count >= 2 ? v[1] : x) * 100)
                return scale.x.isFinite && scale.y.isFinite ? scale : nil
            }) { l.transform.scale = sc }
            if let r = double(tr?.child("rotation"), start, length) { l.transform.rotation = r }
            if let o = double(tr?.child("opacity"), start, length, scale: 100) { l.transform.opacity = o }
            if let pv = animated(tr?.child("pivot"), inPoint: start, length: length, { v in v.count >= 2 ? Vec2(v[0], v[1]) : nil }) { l.transform.anchor = pv }
            if let fill = animatedProperty(node.child("fillColor"), inPoint: start, length: length, color) {
                l.fill = fill
            }
            l.blendMode = blend(node["blending"])
            switch node["blending"]?.lowercased() {
            case "mask": l.maskBelow = .alpha
            case "exclude": l.maskBelow = .alphaInverted
            default: break
            }
            let sizeProperty = node.all("property").first { $0["name"] == "size" }
            let shapeID = (node["s"] ?? "").split(separator: ".").last.map(String.init) ?? ""
            // These live shapes omit unchanged parameters. Their default handles
            // are ±100 local units, independent of the scene and media size.
            let usesShapeBounds = node.name == "shape" && ["rect", "roundrect", "circle"].contains(shapeID)
            if let size = animated(sizeProperty, inPoint: start, length: length, { v in
                v.count >= 2 ? Vec2(v[0] * 2, v[1] * 2) : nil }) {
                l.size = size
            } else if usesShapeBounds {
                l.size = Animated(Vec2(200, 200))
            }
            if usesShapeBounds && shapeID == "roundrect" {
                l.cornerRadius = double(node.all("property").first { $0["name"] == "cornerRadius" }, start, length) ?? Animated(25)
            }

            switch node.name {
            case "camera":
                l.content = .camera
                l.is3D = true
                // AM measures view angle along the scene's longer dimension.
                // https://support.alightmotion.com/hc/en-us/articles/10536993608977
                let halfGate = max(w, h) / 2
                let zoom = animated(node.child("fov"), inPoint: start, length: length) { values in
                    values.first.map { halfGate / tan(min(179, max(1, $0)) * .pi / 360) }
                } ?? Animated(halfGate / tan(.pi / 6))
                var camera = CameraOptions(zoom: zoom, focusDistance: zoom)
                if zoom.isAnimated { camera.sourceHalfGate = halfGate }
                camera.affects2D = true
                if let focus = node.child("focus-blur") {
                    camera.depthOfField = focus["enabled"] == "true"
                    if let distance = double(focus.child("distance"), start, length) { camera.focusDistance = distance }
                }
                l.camera = camera
                report.add(label, "Camera", .native)
            case "nullobj":
                l.isNull = true
                l.size = Animated(Vec2(100, 100))
                l.fill = Animated(RGBA(1, 1, 1, 0))
                report.add(label, "Null", .native)
            case "text":
                l.content = .text
                if node.child("fillColor") == nil { l.fill = Animated(.white) }
                var t = TextData(string: node.child("content")?.text ?? label)
                if node["vertical"] == "true" || node["orientation"] == "vertical" { t.vertical = true }
                // AM text "size" is in points before the layer's scale; ×10 matches its on-screen size.
                let points = Double(node["size"] ?? "") ?? 12
                t.fontSize = points.isFinite && points > 0 ? min(4000, points * 10) : 120
                if let width = Double(node["wrapWidth"] ?? ""), width.isFinite, width > 0 { t.boxWidth = width }
                t.fill = l.fill
                t.alignment = node["align"] == "left" ? .left : (node["align"] == "right" ? .right : .center)
                let sourceFont = node["font"] ?? ""
                if !sourceFont.isEmpty {
                    t.importedFontReference = sourceFont
                    let query = URLComponents(string: sourceFont)?.queryItems
                    let fontName = query?.first(where: { $0.name == "name" })?.value ?? sourceFont
                    let weight = query?.first(where: { $0.name == "weight" })?.value
                    let stem = (fontName as NSString).deletingPathExtension
                    let weighted = weight.flatMap { Int($0) }.map {
                        stem.replacingOccurrences(of: " ", with: "") + ($0 >= 700 ? "-Bold" : ($0 >= 500 ? "-Medium" : "-Regular"))
                    }
                    let candidates = [weighted, stem, UIFont.fontNames(forFamilyName: fontName).first].compactMap { $0 }
                    if let face = candidates.lazy.compactMap({ UIFont(name: $0, size: 12)?.fontName }).first {
                        t.fontName = face
                        report.add(label, "Text", .native, "Using installed source font \(face).")
                    } else {
                        t.fontName = "Helvetica"
                        report.add(label, "Text", .approximate, "Source font \(fontName) is unavailable. Install it and select it in Text Studio.")
                    }
                } else {
                    report.add(label, "Text", .native)
                }
                for shadow in node.all("shadow") where shadow["enabled"] != "false" {
                    guard let value = textShadow(shadow, start, length) else { continue }
                    if t.style == nil { t.style = TextStyleStack() }
                    t.style?.shadows.append(value)
                }
                l.text = t
            case "drawing":
                // Each pen stroke becomes an open path with a stroke.
                var strokes: [Layer] = []
                for (si, st) in node.all("stroke").enumerated() {
                    let pts = (st["points"] ?? "").split(separator: ";").compactMap { tri -> Vec2? in
                        let v = nums(String(tri))
                        return v.count >= 2 ? Vec2(v[0], v[1]) : nil
                    }
                    guard pts.count >= 2 else { continue }
                    var sl = l
                    sl.id = UUID()
                    sl.name = "\(label) stroke \(si + 1)"
                    sl.content = .shape(.path)
                    sl.path = Animated(BezierPath.smoothed(pts, closed: false))
                    sl.fill = Animated(RGBA(0, 0, 0, 0))
                    sl.stroke.enabled = true
                    sl.stroke.color = Animated(color(st["color"]) ?? .white)
                    let width = Double(st["width"] ?? "") ?? 8
                    sl.stroke.width = Animated(width.isFinite && width > 0 ? width : 8)
                    strokes.append(sl)
                }
                for fx in node.all("effect") {
                    if fx["id"] == "com.alightcreative.effects.drawing.progress" {
                        let id = "com.alightcreative.effects.drawing.progress"
                        report.effectUsage[id, default: 0] += 1
                        let enabled = fx["hidden"] != "true" && fx["enabled"] != "false"
                        let original = capture(fx)
                        var pr: [String: Node] = [:]
                        for p in fx.all("property") { if let k = p["name"] { pr[k] = p } }
                        let endTrack = double(pr["end"], start, length)
                        let startTrack = double(pr["start"], start, length)
                        for i in strokes.indices {
                            if enabled {
                                if let endTrack { strokes[i].stroke.trimEnd = endTrack }
                                if let startTrack { strokes[i].stroke.trimStart = startTrack }
                            }
                            var slot = EffectInstance(typeID: "source.unavailable.am." + id, params: [:])
                            slot.isEnabled = enabled
                            slot.imported = ImportedEffect(format: .alightMotion, matchName: id, displayName: "Drawing Progress",
                                support: .layerSettings, properties: [original], phaseOrigin: start, sourceDuration: length)
                            strokes[i].effects.append(slot)
                        }
                        report.add(label, "Drawing Progress", .native, enabled ? "Became Trim Paths." : "Disabled in the source.")
                    } else {
                        for i in strokes.indices {
                            applyEffect(fx, to: &strokes[i], project: &project, inPoint: start, length: length, report: &report)
                        }
                    }
                }
                report.add(label, "Drawing (\(strokes.count) strokes)", .native)
                if let first = strokes.first, let nid = node["id"], !nid.isEmpty {
                    if idMap.updateValue(first.id, forKey: nid) != nil { ambiguousIDs.insert(nid) }
                }
                if let pid = node["parent"] {
                    for stroke in strokes { parentOf[stroke.id] = pid }
                }
                out += strokes
                continue
            case "embedScene":
                if let inner = node.child("scene"), depth < 6 {
                    let iw = Int(inner["width"] ?? "") ?? project.width, ih = Int(inner["height"] ?? "") ?? project.height
                    let innerFPS = Double(inner["fps"] ?? "") ?? fps
                    let innerDuration = (Double(inner["totalTime"] ?? "") ?? length * 1000) / 1000
                    guard (1...8192).contains(iw), (1...8192).contains(ih), (1...240).contains(innerFPS),
                          innerDuration.isFinite, innerDuration > 0, innerDuration * innerFPS < Double(Int.max) else {
                        report.add(label, "Group", .missing, "The nested scene has invalid settings.")
                        continue
                    }
                    var comp = Project.new(name: inner["title"] ?? label, width: iw, height: ih, fps: innerFPS,
                                           duration: innerDuration,
                                           background: RGBA(0, 0, 0, 0))
                    comp.importedFormat = .alightMotion
                    comp.autoLength = false
                    comp.smoothMotion = false
                    var localMedia = media
                    for entry in inner.all("media") {
                        if let uri = entry["uri"] { localMedia[uri] = entry }
                    }
                    comp.layers = layers(of: inner, project: &comp, media: localMedia, report: &report, depth: depth + 1)
                    comp.markers = bookmarks(inner)
                    // Project is a value type. Detach descendants BEFORE appending the child
                    // or each ancestor serializes another copy of every nested composition.
                    let descendants = comp.precomps
                    comp.precompList = nil
                    var all = project.precomps
                    all.append(comp)
                    all.append(contentsOf: descendants)
                    project.precomps = all
                    l.content = .precomp(id: comp.id)
                    l.size = Animated(Vec2(Double(iw), Double(ih)))
                    if let offset = Double(node["inTime"] ?? ""), offset.isFinite { l.sourceStart = offset / 1000 }
                    if let rate = Double(node["speed"] ?? ""), rate.isFinite { l.speed = rate }
                    report.add(label, "Group", .native, "Became a pre-comp.")
                } else {
                    report.add(label, "Group", .missing, "The nested scene is unavailable or exceeds the playback depth.")
                    continue
                }
            case "audio":
                let uri = node["src"] ?? ""
                let sourceName = media[uri]?["name"] ?? label
                l.importedFootage = ImportedFootage(name: sourceName, sourceReference: uri, soundOnly: true)
                if node["label"] == nil { l.name = sourceName }
                l.fill = Animated(RGBA(0,0,0,0))
                l.size = Animated(Vec2(1,1))
                l.tag = .green
                if let offset = Double(node["inTime"] ?? ""), offset.isFinite { l.sourceStart = offset / 1000 }
                if let rate = Double(node["speed"] ?? ""), rate.isFinite { l.speed = rate }
                report.add(label, "Audio", .missing, "Link a sound or movie to this timed audio layer. Gain keys are preserved.")
            default:
                let sk = node["s"] ?? ""
                let isMediaNode = node.name == "video" || node.name == "image"
                if node["fillType"] == "media" || isMediaNode,
                   let uri = node["fillVideo"] ?? node["fillImage"] ?? node["src"] {
                    let m = media[uri]
                    let mw = Double(m?["width"] ?? "").flatMap { $0.isFinite && $0 > 0 ? $0 : nil } ?? w
                    let mh = Double(m?["height"] ?? "").flatMap { $0.isFinite && $0 > 0 ? $0 : nil } ?? h
                    l.importedFootage = ImportedFootage(name: m?["name"] ?? label, sourceReference: uri)
                    l.fill = Animated(RGBA(0.25, 0.2, 0.35))
                    if let offset = Double(node["inTime"] ?? ""), offset.isFinite { l.sourceStart = offset / 1000 }
                    if let sp = Double(node["speed"] ?? ""), sp.isFinite { l.speed = sp }
                    if sizeProperty == nil && !usesShapeBounds { l.size = Animated(Vec2(mw, mh)) }
                    report.add(label, "Media", .missing, "Media isn't inside AM exports — Replace Media on this layer relinks your clip (timing kept).")
                } else if sk.contains("ellipse") || sk.contains("circle") { l.content = .shape(.ellipse); report.add(label, "Ellipse", .native) }
                else if sk.contains("star") || sk.contains("foil") { l.content = .shape(.star); report.add(label, "Star", .native) }
                else if sk.contains("poly") || sk.contains("triangle") || sk.contains("hex") { l.content = .shape(.polygon); report.add(label, "Polygon", .native) }
                else if sk.contains("rect") || sk.contains("square") { l.content = .shape(.rectangle); report.add(label, "Rectangle", .native) }
                else { report.add(label, node.name, .approximate, "Imported as a solid.") }
            }
            if let gain = double(node.child("gain"), start, length, scale: 100) { l.volume = gain }
            for fx in node.all("effect") {
                applyEffect(fx, to: &l, project: &project, inPoint: start, length: length, report: &report)
            }
            if let nid = node["id"], !nid.isEmpty {
                if idMap.updateValue(l.id, forKey: nid) != nil { ambiguousIDs.insert(nid) }
            }
            if let pid = node["parent"] { parentOf[l.id] = pid }
            out.append(l)
        }
        // Parenting (AM "parent" attribute → this app's parent links; positions are already parent-relative).
        let lookup = Dictionary(uniqueKeysWithValues: out.indices.map { (out[$0].id, $0) })
        let candidates: [Int?] = out.map { layer in
            guard let pid = parentOf[layer.id], !pid.isEmpty else { return nil }
            guard !ambiguousIDs.contains(pid), let id = idMap[pid], let i = lookup[id] else {
                report.add(layer.name, "Parent", .missing, "The parent reference is missing or ambiguous.")
                return nil
            }
            return i
        }
        let parents = ImportedParentLinks.resolved(candidates) { i in
            report.add(out[i].name, "Parent", .missing, "A cyclic parent link was detached.")
        }
        for i in out.indices {
            if let index = parents[i] {
                let parent = out[index].id
                out[i].parentID = parent
            }
        }
        // AM lists bottom layer first; this app lists top first.
        return out.reversed()
    }

    static func load(data: Data, fallbackName: String) throws -> AEPImportResult {
        guard let scene = parse(data), scene.name == "scene" else {
            throw NSError(domain: "AM", code: 1, userInfo: [NSLocalizedDescriptionKey: "Not an Alight Motion project export."])
        }
        let w = Int(scene["width"] ?? "") ?? 1080, h = Int(scene["height"] ?? "") ?? 1920
        let fps = Double(scene["fps"] ?? "") ?? 30
        let seconds = (Double(scene["totalTime"] ?? "") ?? 10_000) / 1000
        guard (1...8192).contains(w), (1...8192).contains(h), (1...240).contains(fps),
              seconds.isFinite, seconds > 0, seconds * fps < Double(Int.max) else {
            throw NSError(domain: "AM", code: 2, userInfo: [NSLocalizedDescriptionKey: "This XML has unsupported composition dimensions, duration or frame rate."])
        }
        let duration = max(1 / fps, seconds)
        var project = Project.new(name: scene["title"] ?? fallbackName, width: w, height: h, fps: fps, duration: duration,
                                  background: color(scene["bgcolor"]) ?? .black)
        var report = ImportReport()
        report.compName = project.name
        var media: [String: Node] = [:]
        for m in scene.all("media") { if let u = m["uri"] { media[u] = m } }
        project.importedFormat = .alightMotion
        project.autoLength = false
        project.smoothMotion = false
        project.layers = layers(of: scene, project: &project, media: media, report: &report)
        project.markers = bookmarks(scene)
        project.identifyFootageSources()
        return AEPImportResult(project: project, report: report)
    }

    private static func bookmarks(_ scene: Node) -> [Double] {
        scene.all("bookmark").compactMap {
            guard let time = Double($0["t"] ?? ""), time.isFinite else { return nil }
            return time / 1000
        }
    }
}
