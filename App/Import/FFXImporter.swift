import Foundation

/// Imports After Effects animation presets (.ffx). Presets are RIFX files holding property groups;
/// Effects use the same source identities, controls and renderer lookup as imported AEP projects.
enum FFXImporter {
    struct Result {
        var effects: [EffectInstance]
        /// Text animators in the preset (AE text animation presets).
        var textAnimators: [TextAnimator] = []
        var report: ImportReport
    }

    static func load(url: URL, layerSize: Vec2) throws -> Result {
        try importData(Data(contentsOf: url), name: url.deletingPathExtension().lastPathComponent, layerSize: layerSize)
    }

    static func importData(_ data: Data, name: String, layerSize: Vec2) throws -> Result {
        let root = try RIFXParser.parse(data, form: nil)
        var report = ImportReport()
        report.compName = name
        var effects: [EffectInstance] = []
        // Presets store values with keyframe times relative to the layer; 24576 units/s is AE's 24 fps default timebase.
        func visit(_ chunk: RIFXChunk) {
            if chunk.key == "tdgp" {
                for prop in AEPImporter.walkGroup(chunk) { collect(prop) }
                return
            }
            for c in chunk.children { visit(c) }
        }
        func collect(_ prop: AEProp) {
            if prop.matchName == "ADBE Effect Parade" {
                for e in prop.children { addEffect(e) }
                return
            }
            if case .effect = prop.kind {
                addEffect(prop)
                return
            }
            if prop.sourceChunk != nil || (ImportedEffectRenderers.afterEffects(prop.matchName) != nil && !prop.children.isEmpty) {
                addEffect(prop)
                return
            }
            for c in prop.children { collect(c) }
        }
        func addEffect(_ e: AEProp) {
            report.effectUsage[e.matchName, default: 0] += 1
            effects.append(AEPImporter.importEffect(e, timebase: 24576, layerStart: 0, layer: name, report: &report))
        }
        visit(root)
        var anims: [TextAnimator] = []
        func findTdgp(_ c: RIFXChunk) {
            if c.key == "tdgp" { anims += TextAnimatorImport.animators(in: AEPImporter.walkGroup(c), timebase: 24576, layerStart: 0); return }
            for k in c.children { findTdgp(k) }
        }
        findTdgp(root)
        if !anims.isEmpty { report.add(name, "Text animation", .native, "\(anims.count) text animator(s)") }
        return Result(effects: effects, textAnimators: anims, report: report)
    }
}
