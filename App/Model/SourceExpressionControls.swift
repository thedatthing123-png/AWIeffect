import Foundation

extension ImportedEffectRenderers {
    static let layerControl = EffectDefinition(
        id: afterEffectsTypeID("ADBE Layer Control"), name: "Layer Control", category: .distort, aeMatchNames: [],
        summary: "Choose a layer for expressions. A link follows that layer when it moves in the stack.",
        params: [], stage: .pixels { $0.input })

    static let point3DControl = EffectDefinition(
        id: afterEffectsTypeID("ADBE Point3D Control"), name: "3D Point Control", category: .distort, aeMatchNames: [],
        summary: "Animate a 3D point for expressions. Z is measured relative to layer height.",
        params: [.point("value", "3D Point", Vec2(0.5, 0.5), ae: 1),
                 .number("depth", "Z", 0, -100000, 100000, unit: "%", scrubTravel: 200)],
        stage: .pixels { $0.input })

    /// AE expression controls own values and occupy a stack position. Their
    /// pixels pass through unchanged even if the expression lives on a null.
    static func control(_ match: String, _ name: String, _ parameter: ParamDef) -> EffectDefinition {
        EffectDefinition(id: afterEffectsTypeID(match), name: name, category: .distort, aeMatchNames: [],
                         summary: "Keyframe this value to drive linked After Effects expressions.",
                         params: [parameter], stage: .pixels { $0.input })
    }
}

extension ExpressionResolver {
    /// Snapshot values before evaluating expressions. No recursive evaluation
    /// when two controls refer to each other. Source names stay data in the JS
    /// bridge and are never inserted into script text.
    static func sourceProperties(_ layer: Layer, time: Double, layers: [Layer] = []) -> [[String: Any]] {
        var rows: [[String: Any]] = []
        for (index, original) in layer.effects.enumerated() {
            guard let record = original.imported, record.format == .afterEffects,
                  record.support != .unavailable,
                  original.typeID == ImportedEffectRenderers.afterEffectsTypeID(record.matchName),
                  let definition = ImportedEffectRenderers.afterEffects(record.matchName) else { continue }
            let e = EffectStackR4.resolved(original, at: time) ?? original
            var fields: [String: Any] = [:]
            if record.matchName == "ADBE Layer Control" {
                let id = original.text?["layer"].flatMap(UUID.init(uuidString:))
                let slot = layers.firstIndex(where: { $0.id == id }).map { $0 + 1 } ?? 0
                for key in ["i:1", "n:Layer", "n:ADBE Layer Control-0001"] {
                    fields[key] = ["layerSlot": slot]
                }
            }
            for p in definition.params {
                guard let field = p.aeIndex else { continue }
                let value = e.params[p.id] ?? p.defaultValue
                let result: Any
                switch value {
                case .point:
                    let point = value.point(at: time), size = layer.size.value(at: time)
                    var coordinates = [point.x * size.x, point.y * size.y]
                    if record.matchName == "ADBE Point3D Control" {
                        coordinates.append(e.number("depth", time) * size.y / 100)
                    }
                    result = coordinates
                case .color:
                    result = value.color(at: time).exprComponents
                case .number, .toggle:
                    result = value.number(at: time)
                case .choice(let n):
                    let menu: [Int]
                    switch (record.matchName, field) {
                    case ("ADBE Invert", 1): menu = ImportedEffectRenderers.invertChannels
                    case ("ADBE Turbulent Displace", 1): menu = ImportedEffectRenderers.turbulenceModes
                    case ("ADBE Turbulent Displace", 12): menu = ImportedEffectRenderers.pinModes
                    case ("ADBE 4ColorGradient", 14): menu = ImportedEffectRenderers.gradientMenu
                    default: menu = []
                    }
                    result = menu.indices.contains(n) ? menu[n] : (n == Int.max ? n : n + 1)
                }
                fields["n:" + p.name] = result
                fields["i:" + String(field)] = result
                fields["n:" + record.matchName + String(format: "-%04d", field)] = result
            }
            guard !fields.isEmpty else { continue }
            rows.append(["index": index + 1, "name": record.displayName, "id": record.matchName, "fields": fields])
        }
        return rows
    }

    /// Native parameters use their actual stored units and zero-based choices.
    /// Snapshot the underlying keyed value, just like the layer transform bridge.
    static func nativeEffectProperties(_ layer: Layer, time: Double) -> [[String: Any]] {
        layer.effects.enumerated().compactMap { index, effect in
            guard effect.imported == nil else { return nil }
            return nativeEffectRow(effect, index: index, time: time)
        }
    }

    private static func nativeEffectRow(_ effect: EffectInstance, index: Int, time: Double) -> [String: Any]? {
        guard let definition = EffectRegistry.definition(effect.typeID) else { return nil }
        var fields: [String: Any] = [:]
        for (index, parameter) in definition.params.enumerated() {
            let value = effect.params[parameter.id] ?? parameter.defaultValue
            let result: Any
            switch value {
            case .point:
                let point = value.point(at: time)
                result = [point.x, point.y]
            case .color:
                result = value.color(at: time).exprComponents
            case .number, .toggle, .choice:
                result = value.number(at: time)
            }
            fields["i:" + String(index + 1)] = result
            fields["n:" + parameter.id] = result
            let label = "n:" + parameter.name
            if fields[label] == nil { fields[label] = result }
        }
        guard !fields.isEmpty else { return nil }
        return ["index": index + 1, "name": definition.name, "id": effect.typeID,
                "instance": effect.id.uuidString.lowercased(), "fields": fields]
    }

}
