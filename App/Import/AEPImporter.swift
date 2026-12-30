import Foundation
import UIKit

// MARK: - Generic AE property tree

/// One node of an AE property tree (match name + payload).
struct AEProp {
    enum Kind {
        case group([AEProp])
        case value(RIFXChunk)       // LIST tdbs
        case effect(RIFXChunk)      // LIST sspc (effect instance)
        case other(RIFXChunk)
    }
    let matchName: String
    let kind: Kind
    var sourceChunk: RIFXChunk? = nil

    var children: [AEProp] { if case .group(let c) = kind { return c }; return [] }
    func find(_ name: String) -> AEProp? { children.first { $0.matchName == name } }
}

/// A decoded animatable value: static components, keyframes (seconds), expression.
struct AEValue {
    struct Key {
        var time: Double
        var value: [Double]
        var interpolationOut: Int   // 1 linear, 2 bezier, 3 hold
        var inSpeed: Double, inInfluence: Double, outSpeed: Double, outInfluence: Double
        var interpolationIn: Int = 1
        var tangentIn: [Double]? = nil
        var tangentOut: [Double]? = nil
        var arcLength: Double? = nil
        var yEase: (Double, Double, Double, Double)? = nil
        var zEase: (Double, Double, Double, Double)? = nil
    }
    var staticValue: [Double]
    var keys: [Key]
    var expression: String?
    var isColor: Bool
    var expressionEnabled = true
}

// MARK: - Import report

struct ImportReport {
    enum Status: String { case native = "Native", approximate = "Approximate", missing = "Missing" }
    struct Entry: Identifiable {
        let id = UUID()
        let layer: String
        let item: String
        let status: Status
        let detail: String
    }
    struct Composition: Identifiable {
        let id: UInt32
        let name: String
        let width: Int
        let height: Int
        let fps: Double
    }
    var compName = ""
    var entries: [Entry] = []
    /// Effect match name -> number of uses across the whole file (effect scanner).
    var effectUsage: [String: Int] = [:]
    var comps: [String] = []
    var compositions: [Composition] = []
    var selectedCompositionID: UInt32?

    var nativeCount: Int { entries.filter { $0.status == .native }.count }
    var approximateCount: Int { entries.filter { $0.status == .approximate }.count }
    var missingCount: Int { entries.filter { $0.status == .missing }.count }

    mutating func add(_ layer: String, _ item: String, _ s: Status, _ d: String = "") {
        entries.append(Entry(layer: layer, item: item, status: s, detail: d))
    }
}

struct AEPImportResult {
    var project: Project
    var report: ImportReport
}

// MARK: - Importer

/// Imports After Effects projects (.aep) into AWIeffect projects.
enum AEPImporter {
    struct Comp {
        let id: UInt32
        let name: String
        let chunk: RIFXChunk
        var width: Int, height: Int, fps: Double, duration: Double, timebase: Double
        var background: RGBA
    }

    struct Footage {
        let id: UInt32
        var name: String
        var kind: String          // "Soli", "png!", "MOoV", ...
        var width: Int, height: Int
        var solidColor: RGBA?
    }

    static func load(url: URL, compName: String? = nil) throws -> AEPImportResult {
        try importData(try Data(contentsOf: url), compName: compName, projectName: url.deletingPathExtension().lastPathComponent)
    }

    static func importData(_ data: Data, compName: String? = nil, projectName: String? = nil,
                           compositionID: UInt32? = nil) throws -> AEPImportResult {
        let root: RIFXChunk
        if data.starts(with: "RIFX".utf8) { root = try RIFXParser.parse(data) }
        else { root = try AEPXReader.read(data) }
        var comps: [Comp] = []
        var footage: [UInt32: Footage] = [:]
        var compByID: [UInt32: Comp] = [:]
        collectItems(root, comps: &comps, footage: &footage)
        for c in comps { compByID[c.id] = c }
        var report = ImportReport()
        report.comps = comps.map(\.name)
        report.compositions = comps.map { ImportReport.Composition(id: $0.id, name: $0.name, width: $0.width, height: $0.height, fps: $0.fps) }
        guard !comps.isEmpty else { throw RIFXError.notAEP }

        // A finished edit can be a handful of sections, with hundreds of layers
        // in one nested section. Always honor the composition picker's choice.
        let comp = compositionID.flatMap { compByID[$0] } ?? comps.first { $0.name == compName }
            ?? defaultComposition(comps)
        guard (1...8192).contains(comp.width), (1...8192).contains(comp.height), (1...240).contains(comp.fps) else {
            throw NSError(domain: "AEP", code: 2, userInfo: [NSLocalizedDescriptionKey: "This composition has unsupported dimensions or frame rate."])
        }
        report.compName = comp.name
        report.selectedCompositionID = comp.id

        let fileName = projectName?.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = fileName.flatMap { $0.isEmpty ? nil : $0 } ?? (comp.name.isEmpty ? "Imported" : comp.name)
        var project = Project.new(name: name, width: comp.width, height: comp.height,
                                  fps: comp.fps, duration: max(comp.duration, 1 / comp.fps), background: comp.background)
        project.importedFormat = .afterEffects
        project.autoLength = false
        project.smoothMotion = false
        // Effect scanner over every comp.
        for c in comps {
            for lc in c.chunk.children("Layr") {
                guard let tdgp = lc.child("tdgp") else { continue }
                // Count the parade without constructing every shape, mask and
                // effect parameter tree a second time on large imports.
                var inParade = false
                for child in tdgp.children {
                    if child.id == "tdmn" { inParade = child.string == "ADBE Effect Parade"; continue }
                    guard inParade, child.key == "tdgp" else { continue }
                    var match: String?
                    for field in child.children {
                        if field.id == "tdmn" {
                            match = field.string
                            if match == "ADBE Group End" { break }
                        } else if field.key == "sspc", let id = match {
                            report.effectUsage[id, default: 0] += 1
                            match = nil
                        }
                    }
                    break
                }
            }
        }

        var cache: [UInt32: Project] = [:]
        // Decode leaves first. A 9-level cut no longer loses whole editable
        // sections at depth five, or recurses through importer stack frames.
        let order = nestedOrder(root: comp, byID: compByID)
        for id in order {
            guard let c = compByID[id] else { continue }
            var nested = Project.new(name: c.name, width: c.width, height: c.height, fps: c.fps,
                                     duration: max(c.duration, 1 / c.fps), background: c.background)
            nested.importedFormat = .afterEffects
            nested.autoLength = false
            nested.smoothMotion = false
            nested.layers = buildLayers(c, footage: footage, comps: compByID, report: &report, cache: cache)
            cache[id] = nested
        }
        project.layers = buildLayers(comp, footage: footage, comps: compByID, report: &report, cache: cache)
        project.precomps = order.compactMap { cache[$0] }
        project.identifyFootageSources()
        return AEPImportResult(project: project, report: report)
    }

    /// A reference to an unfinished ancestor is a cycle. It stays out of
    /// the cache during layer decoding, unlike a shared finished composition.
    private static func nestedOrder(root: Comp, byID: [UInt32: Comp]) -> [UInt32] {
        var pending: [(UInt32, Bool)] = [(root.id, false)]
        var visited = Set<UInt32>()
        var result = [UInt32]()
        while let (id, finish) = pending.popLast() {
            if finish {
                if id != root.id { result.append(id) }
                continue
            }
            guard visited.insert(id).inserted, let comp = byID[id],
                  (1...8192).contains(comp.width), (1...8192).contains(comp.height),
                  (1...240).contains(comp.fps) else { continue }
            pending.append((id, true))
            for layer in comp.chunk.children("Layr").reversed() {
                guard let data = layer.child("ldta"), data.data.count >= 44 else { continue }
                let child = data.u32(40)
                if byID[child] != nil && !visited.contains(child) { pending.append((child, false)) }
            }
        }
        return result
    }

    /// Score top-level timelines by the work assembled under them. Each layer
    /// contributes once, shared sections split their weight between parents.
    /// Leaf-to-root propagation avoids recursive traversal of reused sections.
    static func defaultComposition(_ comps: [Comp]) -> Comp {
        let ids = Set(comps.map(\.id))
        var owners: [UInt32: [UInt32]] = [:]
        var remaining: [UInt32: Int] = [:]
        var score: [UInt32: Double] = [:]
        var queue: [UInt32] = []
        for comp in comps where remaining[comp.id] == nil {
            let layers = comp.chunk.children("Layr")
            var linked = Set<UInt32>()
            for layer in layers {
                guard let data = layer.child("ldta"), data.data.count >= 44 else { continue }
                let id = data.u32(40)
                if id != comp.id && ids.contains(id) && linked.insert(id).inserted {
                    owners[id, default: []].append(comp.id)
                }
            }
            score[comp.id] = Double(layers.count)
            remaining[comp.id] = linked.count
            if linked.isEmpty { queue.append(comp.id) }
        }
        var cursor = 0
        while cursor < queue.count {
            let id = queue[cursor]
            cursor += 1
            guard let parents = owners[id], !parents.isEmpty else { continue }
            let contribution = score[id, default: 0] / Double(parents.count)
            for parent in parents {
                score[parent, default: 0] += contribution
                remaining[parent, default: 0] -= 1
                if remaining[parent] == 0 { queue.append(parent) }
            }
        }
        let valid = comps.filter {
            (1...8192).contains($0.width) && (1...8192).contains($0.height) && (1...240).contains($0.fps)
        }
        let roots = valid.filter { owners[$0.id] == nil }
        // Corrupt cyclic graphs may have no root. The layer decoder guards cycles.
        return (roots.isEmpty ? valid : roots).max {
            (score[$0.id] ?? 0) < (score[$1.id] ?? 0)
        } ?? comps[0]
    }

    /// Imports a comp's layers (AE order = top to bottom, same as AWIeffect), importing nested comps into `cache`.
    private static func buildLayers(_ comp: Comp, footage: [UInt32: Footage], comps: [UInt32: Comp], report: inout ImportReport,
                                    cache: [UInt32: Project]) -> [Layer] {
        var layers: [Layer] = []
        var idMap: [UInt32: Int] = [:]
        var parentIDs: [UInt32] = []
        var matteIDs: [UInt32?] = []
        var modes: [UInt8] = []
        var slots: [Int: UUID] = [:]
        for (slot, lc) in comp.chunk.children("Layr").enumerated() {
            if let data = lc.child("ldta"),
               let l = importLayer(lc, comp: comp, footage: footage, comps: comps, report: &report, cache: cache) {
                let sourceID = data.u32(0)
                if sourceID != 0 { idMap[sourceID] = layers.count }
                slots[slot + 1] = l.id
                parentIDs.append(data.u32(0x84))
                // Modern ldta records have a matte layer ID. Older records use adjacency.
                matteIDs.append(data.data.count >= 0xA4 ? data.u32(0xA0) : nil)
                modes.append(data.u8(0x6B))
                layers.append(l)
            }
        }
        resolveLayerControls(&layers, slots: slots)
        let parents = ImportedParentLinks.resolved(parentIDs.map { idMap[$0] }) { i in
            report.add(layers[i].name, "Parent", .missing, "A cyclic parent link was detached.")
        }
        for index in layers.indices {
            guard let parentIndex = parents[index] else { continue }
            let parent = layers[parentIndex]
            layers[index].parentID = parent.id
            // Preserve every native child key, spatial tangent and hold. Sampling
            // both tracks just at the union of their keys loses between-key arcs.
            guard parent.content != .camera, parent.content != .light else { continue }
            let usesSourceOrigin = parent.shapeContents != nil || parent.text?.importedBaseline != nil
            let size = usesSourceOrigin ? Vec2.zero : parent.size.staticValue * 0.5
            let anchor = parent.transform.anchor
            let moving = anchor.isAnimated || anchor.hasActiveExpression
            if moving { layers[parentIndex].transform.sourceChildrenUseOrigin = true }
            func relativeToAnchor(_ source: Animated<Vec2>) -> Animated<Vec2> {
                let origin = moving ? size : anchor.staticValue + size
                var position = source
                position.staticValue = source.staticValue - origin
                for key in position.keyframes.indices { position.keyframes[key].value = position.keyframes[key].value - origin }
                return position
            }
            layers[index].transform.position = relativeToAnchor(layers[index].transform.position)
            if let target = layers[index].light?.pointOfInterest {
                layers[index].light?.pointOfInterest = relativeToAnchor(target)
            }
            if let target = layers[index].camera?.pointOfInterest {
                layers[index].camera?.pointOfInterest = relativeToAnchor(target)
            }
        }
        for index in layers.indices {
            let mode: TrackMatte
            switch modes[index] {
            case 1: mode = .alpha
            case 2: mode = .alphaInverted
            case 3: mode = .luma
            case 4: mode = .lumaInverted
            default: continue
            }
            if let source = matteIDs[index] {
                guard source != 0 else { continue }
                guard let matte = idMap[source], matte != index else {
                    report.add(layers[index].name, "Track Matte", .missing, "The linked source layer is unavailable.")
                    continue
                }
                layers[index].matteSourceID = layers[matte].id
            } else if index == 0 {
                continue
            }
            layers[index].trackMatte = mode
        }
        return layers
    }

    // MARK: Items

    private static func collectItems(_ chunk: RIFXChunk, comps: inout [Comp], footage: inout [UInt32: Footage]) {
        for c in chunk.children {
            if c.key == "Item" {
                guard let idta = c.child("idta") else { continue }
                let type = idta.u16(0)
                let id = idta.u32(16)
                let name = c.child("Utf8")?.string ?? ""
                if type == 4, let cdta = c.child("cdta") {
                    comps.append(parseComp(id: id, name: name, chunk: c, cdta: cdta))
                } else if type == 7 {
                    footage[id] = parseFootage(id: id, name: name, item: c)
                }
            }
            if !c.children.isEmpty { collectItems(c, comps: &comps, footage: &footage) }
        }
    }

    private static func parseComp(id: UInt32, name: String, chunk: RIFXChunk, cdta: RIFXChunk) -> Comp {
        let timebase = Double(cdta.u32(8))
        let fpsRaw = Double(cdta.u16(156)) + Double(cdta.u16(158)) / 65536
        let fps = fpsRaw > 0 && fpsRaw < 1000 ? fpsRaw : 30
        let duration = cdta.ratio(44, signed: false)
        let w = Int(cdta.u16(140)), h = Int(cdta.u16(142))
        let bg = RGBA(Double(cdta.u8(52)) / 255, Double(cdta.u8(53)) / 255, Double(cdta.u8(54)) / 255)
        return Comp(id: id, name: name, chunk: chunk, width: max(16, w), height: max(16, h), fps: fps,
                    duration: duration.isFinite && duration > 0 ? duration : 10,
                    timebase: timebase > 0 ? timebase : fps * 1024, background: bg)
    }

    private static func parseFootage(id: UInt32, name: String, item: RIFXChunk) -> Footage {
        var f = Footage(id: id, name: name, kind: "", width: 0, height: 0, solidColor: nil)
        if let pin = item.child("Pin ") {
            // AEP often leaves the project-item title blank. Keep just the
            // alias basename for relinking, never read or retain a host path.
            if f.name.isEmpty, let alias = pin.child("Als2")?.child("alas"),
               alias.data.count <= 65536,
               let info = try? JSONSerialization.jsonObject(with: alias.data) as? [String: Any],
               let full = info["fullpath"] as? String,
               let last = full.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last {
                f.name = String(last.prefix(512))
            }
            if let sspc = pin.child("sspc") {
                f.kind = String(decoding: sspc.data.dropFirst(22).prefix(4), as: UTF8.self)
                f.width = Int(sspc.u16(32))
                f.height = Int(sspc.u16(36))
            }
            if let opti = pin.child("opti") {
                let t = String(decoding: opti.data.prefix(4), as: UTF8.self)
                if t == "Soli" {
                    f.kind = "Soli"
                    // "Soli" + 6 bytes, then float32 A, R, G, B (verified against AE sample solids).
                    let a = Double(opti.f32(10)), r = Double(opti.f32(14)), g = Double(opti.f32(18)), b = Double(opti.f32(22))
                    if [a, r, g, b].allSatisfy({ $0.isFinite && $0 >= 0 && $0 <= 1.0001 }) {
                        f.solidColor = RGBA(r, g, b, a)
                    }
                }
            }
        }
        return f
    }

    // MARK: Property tree

    static func walkGroup(_ tdgp: RIFXChunk) -> [AEProp] {
        var out: [AEProp] = []
        var pendingName: String?
        for c in tdgp.children {
            if c.id == "tdmn" {
                let n = c.string
                if n == "ADBE Group End" { break }
                pendingName = n
                continue
            }
            guard let name = pendingName else { continue }
            // Masks put an `mkif` info chunk between the match name and the mask's property group: step over it.
            if c.id == "mkif" { continue }
            switch c.key {
            case "tdgp": out.append(AEProp(matchName: name, kind: .group(walkGroup(c)), sourceChunk: name.hasPrefix("ADBE Vector") || name.hasPrefix("ADBE Mask ") ? c : nil))
            case "tdbs": out.append(AEProp(matchName: name, kind: .value(c)))
            case "sspc":
                // Effect instance: params live in the nested tdgp.
                if let g = c.child("tdgp") {
                    out.append(AEProp(matchName: name, kind: .group(walkGroup(g)), sourceChunk: c))
                } else {
                    out.append(AEProp(matchName: name, kind: .effect(c)))
                }
            default: out.append(AEProp(matchName: name, kind: .other(c)))
            }
            pendingName = nil
        }
        return out
    }

    /// Orientation has a dedicated list. The tdbs stream carries timing,
    /// while each otda holds three big-endian angles in degrees.
    static func orientation(_ block: RIFXChunk, timebase: Double, start: Double) -> SourceOrientation? {
        guard let stream = block.child("tdbs"), let metadata = stream.child("tdb4"),
              let samples = block.child("otky")?.children("otda"), !samples.isEmpty,
              samples.allSatisfy({ $0.data.count == 24 }) else { return nil }
        let values = samples.map { [$0.f64(0), $0.f64(8), $0.f64(16)] }
        guard values.allSatisfy({ $0.allSatisfy { $0.isFinite && abs($0) <= 1e7 } }) else { return nil }
        var track = AEValue(staticValue: values[0], keys: [], expression: nil, isColor: false)
        if let list = stream.child("list") {
            guard let header = list.child("lhd3"), let data = list.child("ldat") else { return nil }
            let count = Int(header.u32(8)), stride = Int(header.u32(16))
            let stored = Double(metadata.u32(12))
            let rate = stored > 0 ? stored : timebase
            guard stride == 80, count == values.count, count <= data.data.count / stride,
                  rate.isFinite, rate > 0 else { return nil }
            for k in 0..<count {
                let offset = k * stride
                let tick = data.s32(offset)
                guard tick != Int32.min else { continue }
                var degrees = values[k]
                if let last = track.keys.last {
                    for axis in 0..<3 {
                        var delta = (degrees[axis] - last.value[axis]).truncatingRemainder(dividingBy: 360)
                        if delta > 180 { delta -= 360 }
                        if delta < -180 { delta += 360 }
                        degrees[axis] = last.value[axis] + delta
                    }
                }
                track.keys.append(.init(time: start + Double(tick) / rate, value: degrees,
                                        interpolationOut: Int(data.u8(offset + 5)),
                                        inSpeed: data.f64(offset + 24), inInfluence: data.f64(offset + 32),
                                        outSpeed: data.f64(offset + 40), outInfluence: data.f64(offset + 48),
                                        interpolationIn: Int(data.u8(offset + 4))))
            }
        } else if values.count != 1 { return nil }
        func axis(_ i: Int) -> Animated<Double> {
            animated(track, fallback: 0) { [$0[i]] }
        }
        return SourceOrientation(x: axis(0), y: axis(1), z: axis(2))
    }

    /// Decodes a `tdbs` property: static value, keyframes and expression.
    static func readValue(_ tdbs: RIFXChunk, timebase: Double, layerStart: Double) -> AEValue {
        let tdb4 = tdbs.child("tdb4")
        let dims = max(1, Int(tdb4?.u16(2) ?? 1))
        let isColor = ((tdb4?.u8(0x3B) ?? 0) & 1) == 1
        let storedTimebase = Double(tdb4?.u32(0x0C) ?? 0)
        let streamTimebase = storedTimebase > 0 ? storedTimebase : timebase
        var stat: [Double] = []
        if let cdat = tdbs.child("cdat") {
            let n = min(cdat.data.count / 8, isColor ? 4 : dims)
            stat = (0..<n).map { cdat.f64($0 * 8) }
        }
        let expr = tdbs.children.first { $0.id == "Utf8" }?.string
        var keys: [AEValue.Key] = []
        if let list = tdbs.child("list"), let lhd3 = list.child("lhd3"), let ldat = list.child("ldat") {
            let count = Int(lhd3.u32(8)), size = Int(lhd3.u32(16))
            if size > 8, count > 0, count <= ldat.data.count / size {
                for k in 0..<count {
                    let o = k * size
                    guard ldat.s32(o) != Int32.min else { continue }
                    let units = Double(ldat.s32(o))
                    let interp = Int(ldat.u8(o + 5))
                    let p = o + 8
                    var value: [Double] = [], speeds = (0.0, 0.0, 0.0, 0.0)
                    var tangentIn: [Double]?, tangentOut: [Double]?
                    var yEase: (Double, Double, Double, Double)?
                    var zEase: (Double, Double, Double, Double)?
                    switch size {
                    case 152: // color: ease block (after 16 bytes) + ARGB 0-255
                        speeds = (ldat.f64(p + 16), ldat.f64(p + 24), ldat.f64(p + 32), ldat.f64(p + 40))
                        let a = ldat.f64(p + 48), r = ldat.f64(p + 56), g = ldat.f64(p + 64), b = ldat.f64(p + 72)
                        value = [r / 255, g / 255, b / 255, a / 255]
                    case 104, 128 where size == 104 || isSpatial(tdb4):
                        let n = size == 104 ? 2 : 3
                        speeds = (ldat.f64(p + 16), ldat.f64(p + 24), ldat.f64(p + 32), ldat.f64(p + 40))
                        value = (0..<n).map { ldat.f64(p + 48 + $0 * 8) }
                        tangentIn = (0..<n).map { ldat.f64(p + 48 + (n + $0) * 8) }
                        tangentOut = (0..<n).map { ldat.f64(p + 48 + (2 * n + $0) * 8) }
                    case 48, 88, 128:
                        let n = size == 48 ? 1 : (size == 88 ? 2 : 3)
                        value = (0..<n).map { ldat.f64(p + $0 * 8) }
                        // Non-spatial streams store a signed speed and influence per dimension.
                        if n == 3 {
                            zEase = (ldat.f64(p + 40), ldat.f64(p + 64), ldat.f64(p + 88), ldat.f64(p + 112))
                        }
                        if n >= 2 {
                            yEase = (ldat.f64(p + n * 8 + 8), ldat.f64(p + 2 * n * 8 + 8),
                                     ldat.f64(p + 3 * n * 8 + 8), ldat.f64(p + 4 * n * 8 + 8))
                        }
                        speeds = (ldat.f64(p + n * 8), ldat.f64(p + 2 * n * 8), ldat.f64(p + 3 * n * 8), ldat.f64(p + 4 * n * 8))
                    default:
                        continue
                    }
                    let time = units / streamTimebase + layerStart
                    guard time.isFinite, value.allSatisfy(\.isFinite) else { continue }
                    keys.append(AEValue.Key(time: time, value: value, interpolationOut: interp,
                                            inSpeed: speeds.0, inInfluence: speeds.1, outSpeed: speeds.2, outInfluence: speeds.3,
                                            interpolationIn: Int(ldat.u8(o + 4)), tangentIn: tangentIn, tangentOut: tangentOut,
                                            arcLength: tangentOut == nil ? nil : ldat.f64(o + 16), yEase: yEase, zEase: zEase))
                }
            }
        }
        if isColor, stat.count == 4 { stat = [stat[1] / 255, stat[2] / 255, stat[3] / 255, stat[0] / 255] }
        return AEValue(staticValue: stat, keys: keys, expression: expr, isColor: isColor,
                       expressionEnabled: (tdb4?.u8(0x77) ?? 0) & 1 == 0)
    }

    private static func isSpatial(_ tdb4: RIFXChunk?) -> Bool { ((tdb4?.u8(5) ?? 0) >> 3) & 1 == 1 }

    /// Converts an AEValue to an AWIeffect Animated with AE speed/influence easing mapped to bezier handles.
    static func animated<V: ExpressionValue>(_ v: AEValue, fallback: V, spatial3D: Bool = false, map: ([Double]) -> [Double] = { $0 }) -> Animated<V> {
        let staticValue = map(v.staticValue)
        var a = Animated(staticValue.allSatisfy(\.isFinite) ? V(exprComponents: staticValue) ?? fallback : fallback)
        var sourceKeys: [AEValue.Key] = []
        for k in v.keys {
            let components = map(k.value)
            guard components.allSatisfy(\.isFinite), let val = V(exprComponents: components) else { continue }
            var key = Keyframe(time: k.time, value: val)
            if val is Vec2 {
                func tangent(_ raw: [Double]?) -> Vec2? {
                    guard let raw else { return nil }
                    let delta = zip(map(zip(k.value, raw).map { $0 + $1 }), components).map { $0 - $1 }
                    guard delta.count == 2, delta.allSatisfy(\.isFinite), delta.contains(where: { $0 != 0 }) else { return nil }
                    return Vec2(delta[0], delta[1])
                }
                key.spatialIn = tangent(k.tangentIn)
                key.spatialOut = tangent(k.tangentOut)
                if k.arcLength != nil { key.spatialDistancePacing = true }
            }
            if let last = sourceKeys.last, abs(last.time - k.time) < 1e-6 {
                sourceKeys.removeLast()
                a.keyframes.removeLast()
            }
            sourceKeys.append(k)
            a.keyframes.append(key)
        }
        for i in 0..<max(0, a.keyframes.count - 1) {
            let k0 = sourceKeys[i], k1 = sourceKeys[i + 1]
            if k0.interpolationOut == 3 || k1.interpolationIn == 3 {
                // An incoming-only hold jumps just after the preceding key.
                // An outgoing hold keeps the preceding value until the next key.
                a.keyframes[i].interpolation = .hold
                if k0.interpolationOut != 3 { a.keyframes[i].reversedSegment = true }
                continue
            }
            if spatial3D, k0.value.count >= 3, k1.value.count >= 3,
               let outgoing = k0.tangentOut, outgoing.count >= 3,
               let incoming = k1.tangentIn, incoming.count >= 3 {
                let d = SIMD3(k1.value[0] - k0.value[0], k1.value[1] - k0.value[1], k1.value[2] - k0.value[2])
                let o = SIMD3(outgoing[0], outgoing[1], outgoing[2])
                let h = SIMD3(incoming[0], incoming[1], incoming[2])
                if (d.z != 0 || o.z != 0 || h.z != 0), (o != .zero || h != .zero),
                   [d, o, h].allSatisfy({ $0.x.isFinite && $0.y.isFinite && $0.z.isFinite }) {
                    a.keyframes[i].spatialArc = SpatialArc(d, o, h)
                }
            }
            guard k0.interpolationOut == 2 || k1.interpolationIn == 2 else { continue }
            a.keyframes[i].interpolation = .bezier
            let dt = max(1e-6, k1.time - k0.time)
            // AE stores speed in the stream's original units, including fractions for opacity and scale.
            let delta = zip(k1.value, k0.value).map { $0 - $1 }
            let chord = delta.count == 1 ? delta[0] : sqrt(delta.reduce(0) { $0 + $1 * $1 })
            let dv = k0.arcLength.flatMap { $0.isFinite && $0 > 0 ? $0 : nil } ?? chord
            let outX = k0.interpolationOut == 2 ? min(max(k0.outInfluence, 0), 1) : 1 / 6.0
            let inX = k1.interpolationIn == 2 ? min(max(k1.inInfluence, 0), 1) : 1 / 6.0
            if k0.value.count == 1, k1.value == k0.value, let base = a.keyframes[i].value as? Double {
                // Equal-value Bezier keys can still depart and return. Apply
                // the property's unit conversion before storing either offset.
                let leave = k0.interpolationOut == 2 ? k0.outSpeed * outX * dt : 0
                let arrive = k1.interpolationIn == 2 ? -k1.inSpeed * inX * dt : 0
                if leave.isFinite, arrive.isFinite, leave != 0 || arrive != 0,
                   let outValue = map([k0.value[0] + leave]).first,
                   let inValue = map([k1.value[0] + arrive]).first,
                   (outValue - base).isFinite, (inValue - base).isFinite {
                    a.keyframes[i].returnControls = [outValue - base, inValue - base]
                    a.keyframes[i].easeOut = EaseHandle(x: outX, y: 0)
                    a.keyframes[i + 1].easeIn = EaseHandle(x: 1 - inX, y: 1)
                    continue
                }
            }
            let outY = k0.interpolationOut == 2 ? (abs(dv) > 1e-9 ? k0.outSpeed * outX * dt / dv : 0) : outX
            let inY = k1.interpolationIn == 2 ? (abs(dv) > 1e-9 ? k1.inSpeed * inX * dt / dv : 0) : inX
            a.keyframes[i].easeOut = EaseHandle(x: outX, y: outY.isFinite ? outY : 0)
            a.keyframes[i + 1].easeIn = EaseHandle(x: 1 - inX, y: 1 - (inY.isFinite ? inY : 0))
        }
        if let e = v.expression, !e.isEmpty {
            a.expression = e
            a.expressionEnabled = v.expressionEnabled
        }
        return a
    }

    // MARK: Layers

    /// ldta stores AE's internal transfer-mode index (AE SDK PF_Xfer order: 2 = normal, 4 = add...).
    private static func blendMode(_ raw: UInt8) -> (BlendMode, Bool) {
        switch raw {
        case 0, 2: return (.normal, true)
        case 4: return (.add, true)
        case 5: return (.multiply, true)
        case 6: return (.screen, true)
        case 7: return (.overlay, true)
        case 8: return (.softLight, true)
        case 9: return (.hardLight, true)
        case 13: return (.hue, true)
        case 14: return (.saturation, true)
        case 15: return (.color, true)
        case 16: return (.luminosity, true)
        case 10: return (.darken, true)
        case 11: return (.lighten, true)
        case 12: return (.difference, false) // Classic Difference
        case 23: return (.colorDodge, false)
        case 24: return (.colorBurn, false)
        case 25: return (.exclusion, true)
        case 26: return (.difference, true)
        case 27: return (.colorDodge, true)
        case 28: return (.colorBurn, true)
        case 29: return (.linearDodge, true)
        case 30: return (.linearBurn, true)
        case 31: return (.linearLight, true)
        case 32: return (.vividLight, true)
        case 33: return (.pinLight, true)
        case 34: return (.hardMix, true)
        case 35: return (.lighterColor, true)
        case 36: return (.darkerColor, true)
        case 37: return (.subtract, true)
        case 38: return (.divide, true)
        default: return (.normal, false)
        }
    }

    // AE omits some unchanged controls in the property tree. Its spot
    // defaults are white, 90 degrees and 100% shadow darkness.
    static func lightOptions(_ type: LightType, group: AEProp?, timebase: Double, start: Double) -> LightOptions {
        func stream(_ name: String) -> AEValue? {
            guard case .value(let c)? = group?.find(name)?.kind else { return nil }
            return readValue(c, timebase: timebase, layerStart: start)
        }
        func number(_ name: String, _ fallback: Double) -> Animated<Double> {
            guard let v = stream(name) else { return Animated(fallback) }
            return animated(v, fallback: fallback)
        }
        var options = LightOptions(type: type, color: Animated(RGBA.white))
        if let v = stream("ADBE Light Color") { options.color = animated(v, fallback: RGBA.white) }
        options.intensity = number("ADBE Light Intensity", 100)
        options.coneAngle = number("ADBE Light Cone Angle", 90)
        options.coneFeather = number("ADBE Light Cone Feather 2", 50)
        options.shadowDarkness = number("ADBE Light Shadow Darkness", 100).value(at: start)
        options.shadowBlur = number("ADBE Light Shadow Diffusion", 0).value(at: start)
        options.castsShadows = type != .ambient && number("ADBE Casts Shadows", 0).value(at: start) > 0.5
        let profile = number("ADBE Light Falloff Type", 1).value(at: start)
        if (type == .spot || type == .point) && (profile == 2 || profile == 3) {
            options.falloffProfile = profile == 2 ? .smooth : .inverseSquare
            options.falloffRadius = number("ADBE Light Falloff Start", 500)
            options.fadeDistanceTrack = number("ADBE Light Falloff Distance", 500)
        }
        return options
    }

    private static func importLayer(_ lc: RIFXChunk, comp: Comp, footage: [UInt32: Footage], comps: [UInt32: Comp],
                                    report: inout ImportReport, cache: [UInt32: Project]) -> Layer? {
        guard let ldta = lc.child("ldta") else { return nil }
        let rawName = lc.children.first { $0.id == "Utf8" }?.string ?? ""
        let sourceName = footage[ldta.u32(40)]?.name ?? comps[ldta.u32(40)]?.name ?? ""
        let name = !rawName.isEmpty ? rawName : (!sourceName.isEmpty ? sourceName : "Layer")
        let clock = AELayerClock(ldta)
        let start = clock.origin
        let inPoint = clock.first
        let outPoint = clock.last
        let flags1 = ldta.u8(38), flags2 = ldta.u8(39)
        let isAdjustment = (flags1 >> 1) & 1 == 1
        let isNull = (flags1 >> 7) & 1 == 1
        let visible = flags2 & 1 == 1
        let layerType = ldta.u8(131)
        let sourceID = ldta.u32(40)
        let tree = lc.child("tdgp").map(walkGroup) ?? []

        var size = Vec2(Double(comp.width), Double(comp.height))
        var content: LayerContent = .solid
        var fill = RGBA(0.5, 0.5, 0.5)
        var textString: String?
        var textFont: String?
        var textDocument: AETextDocument?
        var vectors: [ShapeContent]?
        var missingFootage: ImportedFootage?

        switch layerType {
        case 3:
            content = .text
            let extracted = extractText(tree)
            textString = extracted.text ?? name
            textFont = extracted.font
            textDocument = extracted.document
            report.add(name, "Text layer", .approximate, "Text, font reference and supported animator tracks retained. Source document styling is partial.")
        case 4:
            let items = vectorContents(tree, timebase: comp.timebase, start: start)
            if let first = items.first?.component {
                vectors = items
                content = .shape(first.kind)
                size = first.size.staticValue
                fill = first.fillOn ? first.fill.staticValue : RGBA(0, 0, 0, 0)
                report.add(name, "Shape layer", .approximate,
                           "\(items.count) editable paths with group transforms. Complex paint stacks and operators may differ.")
            } else {
                content = .shape(.rectangle)
                fill = RGBA(0, 0, 0, 0)
                report.add(name, "Shape layer", .missing, "No supported paths. The layer remains transparent.")
            }
        case 1:
            guard ldta.u8(0x8B) <= 3 else {
                report.add(name, "Environment light", .missing, "This light type has no compatible renderer.")
                return nil
            }
            content = .light
            report.add(name, "Light", .approximate, "Editable light, color, intensity, cone and reach. Shadows use initial settings. Aim and shading may differ.")
        case 2:
            content = .camera
            report.add(name, "Camera", .approximate, "Camera position, rotation and lens tracks are editable.")
        default:
            if isAdjustment {
                content = .adjustment
                report.add(name, "Adjustment layer", .native)
            } else if isNull {
                size = footage[sourceID].map { Vec2(Double(max(1, $0.width)), Double(max(1, $0.height))) } ?? Vec2(100, 100)
                report.add(name, "Null", .native)
                fill = RGBA(0, 0, 0, 0)
            } else if let f = footage[sourceID] {
                size = Vec2(Double(max(1, f.width)), Double(max(1, f.height)))
                if f.kind == "Soli" {
                    fill = f.solidColor ?? fill
                    report.add(name, "Solid", .native)
                } else {
                    let ext = (f.name as NSString).pathExtension.lowercased()
                    let sound = f.kind == "MP3A" || ["mp3","wav","aif","aiff","flac","m4a","aac","caf"].contains(ext)
                    fill = sound ? RGBA(0,0,0,0) : RGBA(0.25, 0.2, 0.35)
                    missingFootage = ImportedFootage(name: f.name, sourceReference: String(sourceID),
                                                      soundOnly: sound ? true : nil)
                    report.add(name, "Footage “\(f.name)”", .missing, sound
                        ? "Link the original sound or a movie with audio to keep this cue in time."
                        : "Media files aren't inside .aep files. Replace this placeholder with your clip.")
                }
            } else if let c = comps[sourceID] {
                size = Vec2(Double(c.width), Double(c.height))
                if let nested = cache[sourceID] {
                    content = .precomp(id: nested.id)
                    report.add(name, "Pre-comp “\(c.name)”", .native, "\(nested.layers.count) layers imported as a nested comp.")
                } else {
                    fill = RGBA(0, 0, 0, 0)
                    report.add(name, "Pre-comp “\(c.name)”", .missing, "The nested composition exceeds playback limits or refers to an ancestor.")
                }
            }
        }

        // A reverse-stretched source can end before comp zero. Clipping only
        // its start to zero creates an inverted range, while forcing it onto
        // frame zero causes a flash. Keep offscreen layers in their own time.
        let end = outPoint > inPoint ? outPoint : inPoint + 1 / comp.fps
        var layer = Layer(name: name, content: content, outPoint: end,
                          transform: LayerTransform(position: Animated(Vec2(Double(comp.width) / 2, Double(comp.height) / 2))),
                          size: Animated(size))
        layer.inPoint = end <= 0 ? inPoint : max(0, inPoint)
        layer.importedFootage = missingFootage
        layer.shapeContents = vectors
        layer.isVisible = missingFootage?.soundOnly == true ? flags2 & 2 != 0 : visible
        if flags2 & 2 == 0 {
            if case .precomp = content { layer.volume = Animated(0) }
            else if missingFootage != nil && missingFootage?.soundOnly != true { layer.volume = Animated(0) }
        }
        layer.isNull = isNull
        layer.is3D = flags1 & 0x04 != 0 || content == .camera || content == .light
        if flags1 & 1 != 0 {
            layer.transform.autoOrient = true
            if layer.is3D { layer.transform.sourcePath3D = true }
        } else if layer.is3D, flags1 & 0x20 != 0, content != .camera, content != .light {
            layer.transform.sourceFacesCamera = true
        }
        if content == .camera {
            let group = tree.first { $0.matchName == "ADBE Camera Options Group" }
            func cameraTrack(_ property: String, fallback: Double) -> Animated<Double> {
                guard case .value(let c)? = group?.find("ADBE Camera " + property)?.kind else { return Animated(fallback) }
                return animated(readValue(c, timebase: comp.timebase, layerStart: start), fallback: fallback)
            }
            let zoom = cameraTrack("Zoom", fallback: Double(comp.width) / 0.72)
            layer.camera = CameraOptions(zoom: zoom, depthOfField: cameraTrack("Depth of Field", fallback: 0).staticValue > 0.5,
                                         focusDistance: cameraTrack("Focus Distance", fallback: zoom.staticValue),
                                         aperture: cameraTrack("Aperture", fallback: 25),
                                         blurLevel: cameraTrack("Blur Level", fallback: 100))
            layer.transform.positionZ = Animated(-zoom.value(at: start))
        }
        if content == .light {
            let type = [LightType.parallel, .spot, .point, .ambient][Int(ldta.u8(0x8B))]
            layer.light = lightOptions(type, group: tree.first { $0.matchName == "ADBE Light Options Group" },
                                       timebase: comp.timebase, start: start)
        } else if layer.is3D, let material = tree.first(where: { $0.matchName == "ADBE Material Options Group" }) {
            func materialFlag(_ name: String) -> Bool? {
                guard case .value(let v)? = material.find(name)?.kind else { return nil }
                let track = readValue(v, timebase: comp.timebase, layerStart: start)
                return track.staticValue.first.map { $0 > 0.5 }
            }
            layer.receivesLightOverride = materialFlag("ADBE Accepts Lights")
            layer.acceptsShadows = materialFlag("ADBE Accepts Shadows") ?? true
            layer.castsShadows = materialFlag("ADBE Casts Shadows") ?? false
        }
        layer.fill = Animated(fill)
        let transfer = ldta.u8(99)
        switch transfer {
        case 17: layer.maskBelow = .alpha
        case 18: layer.maskBelow = .luma
        case 19: layer.maskBelow = .alphaInverted
        case 20: layer.maskBelow = .lumaInverted
        default:
            let bm = blendMode(transfer)
            layer.blendMode = bm.0
            if !bm.1 { report.add(name, "Blend mode", .approximate, "Blend mode #\(transfer) mapped to \(bm.0.title).") }
        }
        if content == .text {
            var t = TextData(string: textString ?? name, fontSize: textDocument?.size ?? 100)
            // Use the project's font when iOS has it (Arial, Helvetica, Futura...), else keep the default.
            if let f = textFont {
                t.importedFontReference = f
                t.fontName = UIFont(name: f, size: 12)?.fontName ?? "Helvetica"
            }
            if let document = textDocument, let baseline = document.baseline {
                t.importedBaseline = baseline
                t.alignment = document.alignment ?? .left
                t.boxWidth = document.boxWidth
                t.tracking = Animated(document.tracking ?? 0)
                t.lineSpacing = Animated(document.leading.map { $0 / t.fontSize } ?? 1.2)
            }
            t.fill = Animated(textDocument?.fill ?? (textDocument?.fillDisabled == true ? RGBA(0,0,0,0) : .white))
            textDocument?.applyCharacterRuns(to: &t)
            if let document = textDocument, let width = document.strokeWidth, let paint = document.stroke {
                if document.fill == nil && document.runs.isEmpty {
                    t.fill = Animated(paint)
                    t.outline = width
                } else {
                    var stroke = TextStrokeLayer()
                    stroke.color = Animated(paint)
                    stroke.width = Animated(width)
                    stroke.position = .center
                    var stack = TextStyleStack()
                    stack.strokes = [stroke]
                    t.style = stack
                }
            }
            t.animators = TextAnimatorImport.animators(in: tree, timebase: comp.timebase, layerStart: start).map {
                var animator = $0
                // The traversal later maps this from layer to comp time.
                animator.importedStart = start + (layer.inPoint - start) / clock.stretch
                return animator
            }
            layer.text = t
        }

        // Transform.
        if let tr = tree.first(where: { $0.matchName == "ADBE Transform Group" }) {
            let tb = comp.timebase
            func val(_ m: String) -> AEValue? {
                if case .value(let c)? = tr.find(m)?.kind { return readValue(c, timebase: tb, layerStart: start) }
                return nil
            }
            let usesSourceOrigin = vectors != nil || layer.text?.importedBaseline != nil
            let half = usesSourceOrigin ? Vec2.zero : Vec2(size.x / 2, size.y / 2)
            if let v = val("ADBE Anchor Point"), content != .camera, content != .light {
                layer.transform.anchor = animated(v, fallback: .zero, spatial3D: layer.is3D) { c in [c[safe: 0].map { $0 - half.x } ?? 0, c[safe: 1].map { $0 - half.y } ?? 0] }
            } else if let v = val("ADBE Anchor Point"), content == .camera, flags1 & 0x40 != 0,
                      v.staticValue.count >= 3 || v.keys.contains(where: { $0.value.count >= 3 }) {
                layer.camera?.pointOfInterest = animated(v, fallback: Vec2(Double(comp.width) / 2, Double(comp.height) / 2), spatial3D: true) { Array($0.prefix(2)) }
                layer.camera?.pointOfInterestZ = animated(v, fallback: 0, spatial3D: true) { Array($0.dropFirst(2).prefix(1)) }
            } else if content == .light, flags1 & 0x40 != 0,
                      layer.light?.type == .spot || layer.light?.type == .parallel,
                      let v = val("ADBE Anchor Point"), v.staticValue.count >= 3 || v.keys.contains(where: { $0.value.count >= 3 }) {
                layer.light?.pointOfInterest = animated(v, fallback: Vec2(Double(comp.width) / 2, Double(comp.height) / 2), spatial3D: true) { Array($0.prefix(2)) }
                layer.light?.pointOfInterestZ = animated(v, fallback: 0, spatial3D: true) { Array($0.dropFirst(2).prefix(1)) }
            }
            let combined = val("ADBE Position")
            if let split = separatedPosition(tr, combined: combined, timebase: tb, layerStart: start) {
                layer.transform.position = split
                if layer.is3D, let z = val("ADBE Position_2") {
                    layer.transform.positionZ = animated(z, fallback: layer.transform.positionZ.staticValue)
                } else if layer.is3D, let combined {
                    layer.transform.positionZ = animated(combined, fallback: layer.transform.positionZ.staticValue) { Array($0.dropFirst(2).prefix(1)) }
                }
            } else if let v = combined {
                layer.transform.position = animated(v, fallback: Vec2(Double(comp.width) / 2, Double(comp.height) / 2), spatial3D: layer.is3D) { Array($0.prefix(2)) }
                if layer.is3D {
                    layer.transform.positionZ = animated(v, fallback: layer.transform.positionZ.staticValue, spatial3D: true) { Array($0.dropFirst(2).prefix(1)) }
                }
            }
            // Scale and opacity are stored as 0-1 fractions (py-aep `_PERCENT_MATCH_NAMES`).
            let sourceScale = val("ADBE Scale")
            if let v = sourceScale { layer.transform.scale = scaleTrack(v) }
            if layer.is3D, content != .camera, content != .light {
                var depth = SourceDepth()
                if let v = sourceScale, v.staticValue.count >= 3 || v.keys.contains(where: { $0.value.count >= 3 }) {
                    depth.scale = scaleDepthTrack(v)
                }
                if let v = val("ADBE Anchor Point"), v.staticValue.count >= 3 || v.keys.contains(where: { $0.value.count >= 3 }) {
                    depth.anchor = animated(v, fallback: 0, spatial3D: true) { [$0[safe: 2] ?? 0] }
                }
                if depth != SourceDepth() { layer.transform.sourceDepth = depth }
            }
            if layer.is3D || content == .camera || content == .light,
               case .other(let block)? = tr.find("ADBE Orientation")?.kind, block.key == "otst" {
                layer.transform.sourceOrientation = orientation(block, timebase: tb, start: start)
            }
            if let v = val("ADBE Rotate X") { layer.transform.rotationX = animated(v, fallback: 0) }
            if let v = val("ADBE Rotate Y") { layer.transform.rotationY = animated(v, fallback: 0) }
            if let v = val("ADBE Rotate Z") { layer.transform.rotation = animated(v, fallback: 0) }
            if let v = val("ADBE Opacity") { layer.transform.opacity = animated(v, fallback: 100) { $0.map { $0 * 100 } } }
            for p in [layer.transform.position.expression, layer.transform.scale.expression, layer.transform.rotation.expression,
                      layer.transform.opacity.expression].compactMap({ $0 }) {
                report.add(name, "Expression", .native, String(p.prefix(60)))
            }
        }

        // Effects.
        if let parade = tree.first(where: { $0.matchName == "ADBE Effect Parade" }) {
            for e in parade.children {
                var instance = importEffect(e, timebase: comp.timebase, layerStart: start, layer: name, report: &report)
                if e.matchName == "S_BlurMoCurves" {
                    var data = instance.text ?? [:]
                    data["ae.sourceFPS"] = String(comp.fps)
                    instance.text = data
                }
                if e.matchName == "ADBE Geometry2" {
                    var data = instance.text ?? [:]
                    data["ae.positionSeed"] = String(UInt64(ldta.u32(0)) * 101 + UInt64(layer.effects.count))
                    instance.text = data
                }
                instance.isEnabled = instance.isEnabled && (flags2 & 0x04 != 0)
                layer.effects.append(instance)
            }
        }
        // Masks (AE "ADBE Mask Parade"): path, mode, inverted, feather, opacity, expansion.
        if let parade = tree.first(where: { $0.matchName == "ADBE Mask Parade" }) {
            // Text and vector masks already use layer-space pixels. Footage and
            // solid masks store normalized coordinates relative to the top left.
            let inPixels = layerType == 3 || layerType == 4
            let half = inPixels ? Vec2.zero : Vec2(size.x / 2, size.y / 2)
            let infos = parade.sourceChunk?.children("mkif") ?? lc.allMkif
            for (mi, atom) in parade.children.filter({ $0.matchName == "ADBE Mask Atom" }).enumerated() {
                guard case .other(let shapeChunk)? = atom.find("ADBE Mask Shape")?.kind else { continue }
                guard let path = pathTrack(shapeChunk, timebase: comp.timebase, start: start,
                                           scale: inPixels ? nil : size, offset: half) else {
                    report.add(name, "Mask \(mi + 1)", .missing, "Unreadable mask path or inconsistent timing data.")
                    continue
                }
                let title = atom.sourceChunk?.child("tdsn")?.child("Utf8")?.string ?? ""
                let maskName = title.isEmpty || title == "-_0_/-" ? "Mask \(mi + 1)" : title
                var m = LayerMask(name: maskName, path: path)
                func num(_ mn: String) -> AEValue? {
                    if case .value(let c)? = atom.find(mn)?.kind { return readValue(c, timebase: comp.timebase, layerStart: start) }
                    return nil
                }
                if let f = num("ADBE Mask Feather") { m.feather = animated(f, fallback: 0) { [$0.first ?? 0] } }
                if let o = num("ADBE Mask Opacity") { m.opacity = animated(o, fallback: 100) { $0.map { $0 * 100 } } }
                if let e = num("ADBE Mask Offset") { m.expansion = animated(e, fallback: 0) }
                if mi < infos.count {
                    let info = infos[mi]
                    m.inverted = info.u8(0) != 0
                    let modes: [MaskMode] = [.none, .add, .subtract, .intersect, .lighten, .darken, .difference]
                    let raw = Int(info.u16(6))
                    if raw < modes.count { m.mode = modes[raw] }
                }
                // Open AE masks are editable paths, never an implicit closing edge.
                if !path.staticValue.closed && !path.keyframes.contains(where: { $0.value.closed }) { m.mode = .none }
                layer.masks.append(m)
                let mixed = path.keyframes.contains { $0.value.vertices.count != path.staticValue.vertices.count }
                report.add(name, m.name, mixed ? .approximate : .native,
                           "\(path.staticValue.vertices.count)-point mask, \(m.mode.title), \(path.keyframes.count) keys"
                           + (mixed ? ". Vertex count changes between keys." : ""))
            }
        }
        clock.apply(to: &layer, tree: tree, timebase: comp.timebase)
        if layer.timeRemap != nil {
            report.add(name, "Time Remap", .native, "Editable source seconds on the composition timeline.")
        }
        return layer
    }

    static func importEffect(_ effect: AEProp, timebase: Double, layerStart: Double, layer: String, report: inout ImportReport) -> EffectInstance {
        let match = effect.matchName
        var adapter = ImportedEffectRenderers.afterEffects(match)
        let ranges = match == SourceHueRanges.match ? SourceHueRanges.unpack(effect) : nil
        if match == SourceHueRanges.match && ranges == nil { adapter = nil }
        let curves = match == SourceCurves.match ? SourceCurves.unpack(effect) : nil
        if match == SourceCurves.match && curves == nil { adapter = nil }
        // An effect instance may be renamed ("Beat" instead of "Slider Control").
        // Keep the authored title for pick-whip references without changing its ID.
        func title(_ chunk: RIFXChunk?) -> String? {
            guard let chunk, chunk.data.count >= 8, chunk.data.prefix(4).elementsEqual("Utf8".utf8) else { return nil }
            let length = Int(chunk.u32(4))
            guard length > 0, length <= 4096, length <= chunk.data.count - 8 else { return nil }
            let name = String(decoding: chunk.data.dropFirst(8).prefix(length).prefix { $0 != 0 }, as: UTF8.self)
            return name.isEmpty || name == "-_0_/-" ? nil : name
        }
        let custom = title(effect.sourceChunk?.child("tdgp")?.child("tdsn"))
        let source = title(effect.sourceChunk?.child("fnam"))
        let displayName = custom ?? source ?? adapter?.name ?? PluginSwap.lookup(match)?.plugin ?? match
        var instance = adapter.map { effectInstance($0, from: effect, timebase: timebase, layerStart: layerStart) }
            ?? EffectInstance(typeID: ImportedEffectRenderers.afterEffectsTypeID(match), params: [:])
        if match == "ADBE Layer Control" || match == "ADBE Set Matte3",
           case .value(let chunk)? = effect.find("\(match)-0001")?.kind,
           let n = readValue(chunk, timebase: timebase, layerStart: layerStart).staticValue.first,
           let slot = Int(exactly: n), slot > 0 {
            instance.text = ["ae.layerSlot": String(slot)]
        }
        // The individual FX switch lives on the parameter group. Even a
        // disabled effect keeps its source controls for re-enabling and FFX.
        if let switches = effect.sourceChunk?.child("tdgp")?.child("tdsb"), switches.data.count >= 4 {
            instance.isEnabled = switches.u32(0) & 1 != 0
        }
        if let ranges { instance.params.merge(ranges) { _, source in source } }
        instance.typeID = ImportedEffectRenderers.afterEffectsTypeID(match)
        let support: ImportedEffect.Support = adapter == nil ? .unavailable : .approximation
        instance.imported = ImportedEffect(format: .afterEffects, matchName: match, displayName: displayName,
                                           support: support, version: 2, properties: [capture(effect)], sourceCurves: curves)
        if match == "Videocopilot Twitch" { instance.imported?.phaseOrigin = layerStart }
        let detail: String
        switch match {
        case "Keylight 906":
            detail = "Approximate screen matte and despill. Screen color, gain, balance, pre-blur, clipping and softness are editable. Bias, masks and correction groups are stored only."
        case "Videocopilot Twitch":
            detail = "Approximate seeded slide, light, color, scale and blur. Random patterns can differ. Time jumps and advanced operator settings are stored only."
        case "ADBE Lumetri":
            detail = "Approximate Basic, Creative adjustments and Vignette. LUTs, curves, wheels, split toning, HDR and secondary keys are stored only."
        case "PEDG":
            detail = "Approximate multiscale glow. Radius, exposure, threshold, softness, tint and source opacity are editable. External masks and advanced style settings are stored only."
        case "Universe_Utilities_Unmult_Premi":
            detail = "Approximate black or white background removal. Check the alpha of fine highlights and soft shadows."
        case "Universe_Generators_Gradient_Ra":
            detail = "Approximate two or three color gradient. Stops, falloff and alpha are editable. Non-normal blend modes are stored only."
        case "CC Sphere":
            detail = "Approximate sphere projection, rotation order, face selection and material lighting. External reflections, internal shadows and transparency falloff are retained only."
        case "CC Jaws":
            detail = "Approximate split wipe. Tooth shape, spacing and the feathered seam may differ."
        case "CC Toner":
            detail = "Approximate luminance mapping. Check source color space and blend against the original."
        case "S_DropShadow":
            detail = "Approximate alpha shadow inside the layer bounds. Separate background and matte inputs, expansion and compositing switches are stored only."
        case "S_Vignette":
            detail = "Approximate shaped vignette, color and selective blur. Mocha and alternate modes are stored only."
        case "S_Invert", "S_EdgeDetect":
            detail = "Approximate channel processing. External masks and Mocha controls are stored only."
        case "S_BlurMoCurves":
            detail = "Approximate curve-based motion exposure. Shift, zoom, rotation, pivot, shutter, bias and wrapping are editable. Mocha, crop and quality options are stored only."
        case "BCC Fast Lens Blur":
            detail = "Approximate iris defocus. Scale, aspect, iris shape, curvature, rotation, shading, gamma, alpha and mix are editable. Depth map, Mocha, noise and post modes are stored only."
        case "BCC3Directional Blur":
            detail = "Approximate directional blur. Amount, angle, thin, spread, threshold and original mix are editable. Advanced compositing and displacement are stored only."
        default:
            detail = "Source controls loaded. Pixel parity is unverified."
        }
        report.add(layer, displayName, adapter == nil ? .missing : .approximate,
                   adapter == nil ? "Source parameters retained. A compatible renderer is unavailable." : detail)
        return instance
    }

    // Keep the original one-based slot in the captured property tree. Resolve it
    // once, after forward references and skipped records have been accounted for.
    static func resolveLayerControls(_ layers: inout [Layer], slots: [Int: UUID]) {
        for i in layers.indices {
            for j in layers[i].effects.indices {
                let name = layers[i].effects[j].imported?.matchName
                guard name == "ADBE Layer Control" || name == "ADBE Set Matte3" else { continue }
                var text = layers[i].effects[j].text ?? [:]
                guard let raw = text.removeValue(forKey: "ae.layerSlot") else { continue }
                if let slot = Int(raw), let id = slots[slot] { text["layer"] = id.uuidString }
                layers[i].effects[j].text = text.isEmpty ? nil : text
            }
        }
    }

    private static func capture(_ property: AEProp) -> ImportedProperty {
        if let original = property.sourceChunk {
            return ImportedProperty(name: property.matchName, attributes: ["chunk": original.key], bytes: original.data)
        }
        switch property.kind {
        case .group(let children):
            return ImportedProperty(name: property.matchName, children: children.map(capture))
        case .value(let chunk), .effect(let chunk), .other(let chunk):
            return ImportedProperty(name: property.matchName, attributes: ["chunk": chunk.key], bytes: chunk.data)
        }
    }

    /// Builds an AWIeffect effect from an AE effect group, mapping params by their `-000N` index.
    static func effectInstance(_ def: EffectDefinition, from e: AEProp, timebase: Double, layerStart: Double) -> EffectInstance {
        var inst = def.makeInstance()
        // The native motion pass is opt-in for effects reconstructed from an
        // AE project. Keep the existing source playback rule until parity is verified.
        inst.params["continuousSpeed"] = nil
        for pd in def.params {
            guard let idx = pd.aeIndex else { continue }
            let pname = "\(e.matchName)-\(String(format: "%04d", idx))"
            guard case .value(let c)? = e.find(pname)?.kind else { continue }
            let v = readValue(c, timebase: timebase, layerStart: layerStart)
            switch pd.kind {
            case .number, .angle:
                // The native file stores Fill opacity as a fraction and Drop
                // Shadow opacity as a byte. The inspectors display percentages.
                let scale: Double
                switch (e.matchName, idx) {
                case ("ADBE Drop Shadow", 2): scale = 100.0 / 255.0
                case ("ADBE Fill", 5), ("CC Toner", 4), ("CC Jaws", 1), ("CC Jaws", 4): scale = 100
                default: scale = 1
                }
                inst.params[pd.id] = .number(animated(v, fallback: inst.number(pd.id, 0)) { $0.map { $0 * scale } })
            case .color:
                inst.params[pd.id] = .color(animated(v, fallback: .white))
            case .point:
                // Effect points are stored as 0-1 fractions of the layer, same as AWIeffect.
                if e.matchName == "ADBE Point3D Control" {
                    inst.params[pd.id] = .point(animated(v, fallback: Vec2(0.5, 0.5)) { Array($0.prefix(2)) })
                    inst.params["depth"] = .number(animated(v, fallback: 0.0) { $0.count > 2 ? [$0[2] * 100] : [] })
                } else {
                    inst.params[pd.id] = .point(animated(v, fallback: Vec2(0.5, 0.5)))
                }
            case .toggle:
                if let value = v.staticValue.first { inst.params[pd.id] = .toggle(value != 0) }
                applyDiscreteKeys(v, key: pd.id, to: &inst) { $0 == 0 ? 0 : 1 }
            case .choice(let opts):
                // AE popups are 1-based.
                guard !opts.isEmpty else { continue }
                func index(_ value: Double) -> Int {
                    if e.matchName == "ADBE 4ColorGradient", idx == 14 {
                        return ImportedEffectRenderers.gradientMenu.firstIndex { Double($0) == value.rounded() } ?? 0
                    }
                    if e.matchName == "ADBE Turbulent Displace", idx == 1 || idx == 12 {
                        let menu = idx == 1 ? ImportedEffectRenderers.turbulenceModes : ImportedEffectRenderers.pinModes
                        return menu.firstIndex { Double($0) == value.rounded() } ?? (idx == 1 ? 0 : 1)
                    }
                    if e.matchName == "ADBE Invert", idx == 1 {
                        return ImportedEffectRenderers.invertChannels.firstIndex { Double($0) == value.rounded() } ?? 0
                    }
                    return Int(min(Double(opts.count - 1), max(0, value.rounded() - 1)))
                }
                if let value = v.staticValue.first, value.isFinite { inst.params[pd.id] = .choice(index(value)) }
                applyDiscreteKeys(v, key: pd.id, to: &inst, decode: index)
            }
        }
        return inst
    }

    private static func applyDiscreteKeys(_ value: AEValue, key: String, to effect: inout EffectInstance,
                                          decode: (Double) -> Int) {
        let keys: [EffectStackR4.HoldKey] = value.keys.compactMap { key in
            guard let raw = key.value.first, raw.isFinite else { return nil }
            return .init(time: key.time, value: decode(raw))
        }
        guard let encoded = EffectStackR4.encode(keys) else { return }
        var text = effect.text ?? [:]
        text[EffectStackR4.holdPrefix + key] = encoded
        effect.text = text
    }

    // MARK: Text & shapes (best effort)

    /// Text + font from the text document (`btdk`, COS data). AE terminates the text itself with a CR,
    /// which tells it apart from font names stored in the same blob.
    private static func extractText(_ tree: [AEProp]) -> (text: String?, font: String?, document: AETextDocument?) {
        guard let textProps = tree.first(where: { $0.matchName == "ADBE Text Properties" }) else { return (nil, nil, nil) }
        var blobs: [Data] = []
        func collect(_ props: [AEProp]) {
            for p in props {
                switch p.kind {
                case .other(let c):
                    if let b = c.child("btdk") { blobs.append(b.data) }
                    if c.key == "btdk" { blobs.append(c.data) }
                case .group(let kids): collect(kids)
                default: break
                }
            }
        }
        collect(textProps.children)
        var text: String?, font: String?
        for b in blobs {
            if b.count <= 4_194_304, let doc = AETextDocument.read(Array(b)) {
                return (doc.text, doc.font, doc)
            }
            for raw in utf16Strings(b) {
                let cleaned = raw.replacingOccurrences(of: "\r", with: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
                if text == nil, raw.hasSuffix("\r") {
                    // Skip empty paragraph markers; the real text is non-empty.
                    if !cleaned.isEmpty { text = cleaned }
                } else if font == nil, !raw.contains(" "), !raw.contains("\r"), raw.count > 2 {
                    font = raw
                }
            }
        }
        return (text, font, nil)
    }

    /// Every COS UTF-16BE string `(<FE FF> ...)` in a blob; a ')' that starts a UTF-16 unit closes it.
    static func utf16Strings(_ data: Data) -> [String] {
        let b = [UInt8](data)
        var out: [String] = []
        var i = 0
        while i + 3 < b.count {
            guard b[i] == 0x28, b[i + 1] == 0xFE, b[i + 2] == 0xFF else { i += 1; continue }
            var j = i + 3
            var units: [UInt16] = []
            while j + 1 < b.count {
                var hi = b[j]
                if hi == 0x29 { break }
                if hi == 0x5C, j + 1 < b.count { j += 1; hi = b[j] }
                guard j + 1 < b.count else { break }
                var lo = b[j + 1]
                if lo == 0x5C, j + 2 < b.count { j += 1; lo = b[j + 1] }
                units.append(UInt16(hi) << 8 | UInt16(lo))
                j += 2
            }
            let str = String(decoding: units, as: UTF16.self)
            if !str.isEmpty { out.append(str) }
            i = j + 1
        }
        return out
    }

    static func firstUTF16String(_ data: Data) -> String? { utf16Strings(data).first }

    /// Decodes a static AE bezier path (`om-s` > `omks` > `shap`): `shph` holds the closed flag and a float32 bounding box;
    /// the point list stores float32 (x, y) triplets of vertex, out-tangent, in-tangent, normalized to that box and absolute.
    /// `scale`: masks store their box normalized to the layer size, so pass the layer size for masks.
    static func parseShapePath(_ chunk: RIFXChunk, scale: Vec2? = nil) -> BezierPath? {
        func findShap(_ c: RIFXChunk) -> RIFXChunk? {
            if c.key == "shap" { return c }
            for k in c.children { if let f = findShap(k) { return f } }
            return nil
        }
        guard let shap = findShap(chunk), let shph = shap.child("shph"),
              shph.data.count >= 20, let list = shap.child("list"), let ldat = list.child("ldat"),
              ldat.data.count % 24 == 0 else { return nil }
        let open = (shph.u8(3) & 0x08) != 0
        let x0 = Double(shph.f32(4)), y0 = Double(shph.f32(8)), x1 = Double(shph.f32(12)), y1 = Double(shph.f32(16))
        let w = x1 - x0, h = y1 - y0
        guard w.isFinite, h.isFinite else { return nil }
        let floats = ldat.data.count / 4
        let n = floats / 6
        guard n >= 2, n <= 65536 else { return nil }
        let sx = scale?.x ?? 1, sy = scale?.y ?? 1
        func pt(_ i: Int) -> Vec2 {
            let j = (i + n * 3) % (n * 3)
            return Vec2((x0 + Double(ldat.f32(j * 8)) * w) * sx, (y0 + Double(ldat.f32(j * 8 + 4)) * h) * sy)
        }
        // Per vertex k: [3k] = vertex, [3k+1] = its out-handle, and its in-handle sits just before it at [3k-1]
        // (handles are absolute points; AWIeffect stores them relative to the vertex).
        var verts: [PathVertex] = []
        for k in 0..<n {
            let v = pt(k * 3), outT = pt(k * 3 + 1), inT = pt(k * 3 - 1)
            guard [v, inT, outT].allSatisfy({ $0.x.isFinite && $0.y.isFinite }) else { return nil }
            verts.append(PathVertex(point: v, inTangent: inT - v, outTangent: outT - v))
        }
        return BezierPath(vertices: verts, closed: !open)
    }
}

extension AETextDocument {
    /// Use the same editable IDs as Text Studio. Bind once in linear time,
    /// rather than remigrating the entire string for every source style run.
    func applyCharacterRuns(to data: inout TextData) {
        guard !runs.isEmpty, data.string == text else { return }
        let ids = data.resolvedCharIDs
        var overrides: [UInt32: TextCharStyle] = [:]
        for run in runs {
            var style = TextCharStyle()
            if let name = run.font, name != font { style.fontName = name }
            if let points = run.size, points != data.fontSize, data.fontSize > 0 {
                style.sizePercent = 100 * points / data.fontSize
            }
            if let color = run.fill, color != data.fill.staticValue { style.fill = color }
            if run.strokeWidth != strokeWidth { style.strokeWidth = run.strokeWidth ?? 0 }
            if let paint = run.stroke, paint != stroke { style.strokeColor = paint }
            guard !style.isEmpty, run.range.upperBound <= ids.count else { continue }
            for id in ids[run.range] { overrides[id] = style }
        }
        guard !overrides.isEmpty else { return }
        data.ensureCharIDs()
        data.charStyles = overrides
    }
}
