import Foundation

/// AEP stores a packed, signed channel range record alongside the property
/// list. A property with the same display name contains only a placeholder.
enum SourceHueRanges {
    static let match = "ADBE HUE SATURATION"
    static let names = ["Master", "Reds", "Yellows", "Greens", "Cyans", "Blues", "Magentas"]
    private static let fields = ["start", "low", "high", "end", "hue", "sat", "light"]

    static func key(_ index: Int, _ field: String) -> String { "band\(index).\(field)" }

    static func unpack(_ effect: AEProp) -> [String: ParamValue]? {
        guard let group = effect.sourceChunk?.child("tdgp"),
              group.children("aRbs").count == 1,
              let records = group.child("aRbs")?.children("aRbp"),
              records.count == 1, let data = records.first, data.data.count == 180 else { return nil }
        var values: [String: ParamValue] = [:]
        var offset = 0
        for band in names.indices {
            for field in fields.dropFirst(band == 0 ? 4 : 0) {
                let n = Double(data.s32(offset))
                if field == "sat" || field == "light" {
                    guard abs(n) <= 100 else { return nil }
                } else if abs(n) > 360000 { return nil }
                values[key(band,field)] = .number(Animated(n))
                offset += 4
            }
        }
        return values
    }

    static func parameters() -> [ParamDef] {
        var result: [ParamDef] = [.choice("channel", "Channel", names, 0)]
        for band in names.indices {
            let name = names[band]
            result.append(.angle(key(band,"hue"), name + " Hue", 0))
            result.append(.number(key(band,"sat"), name + " Saturation", 0, -100, 100))
            result.append(.number(key(band,"light"), name + " Lightness", 0, -100, 100))
            if band == 0 { continue }
            for (i, label) in ["Fade In", "Full From", "Full To", "Fade Out"].enumerated() {
                let degrees = ((band-1)*60 + 315 + 30*i) % 360
                result.append(.angle(key(band, fields[i]), label, Double(degrees)))
            }
        }
        return result
    }

    static let definition = EffectDefinition(
        id: ImportedEffectRenderers.afterEffectsTypeID(match), name: "Hue/Saturation", category: .color,
        aeMatchNames: [], summary: "Adjust the master or a color range. The four angle handles set its two fades and full-strength interval.",
        params: parameters(),
        stage: .pixels { ctx in
            guard ctx.effect.imported?.support != .unavailable else { return ctx.input }
            func adjustment(_ index: Int) -> SIMD4<Float> {
                let hue = ctx.num(key(index,"hue")).truncatingRemainder(dividingBy: 360)
                return SIMD4(Float(hue / 360), Float(ctx.num(key(index,"sat")) * 0.01),
                             Float(ctx.num(key(index,"light")) * 0.01), 0)
            }
            var params = EffectParams()
            params.a = adjustment(0)
            var ranges: [SIMD4<Float>] = []
            for i in 1...6 {
                let change = adjustment(i)
                guard change != .zero else { continue }
                var edge = SIMD4<Float>(repeating: 0)
                for j in 0..<4 {
                    let angle = ctx.num(key(i,fields[j])).truncatingRemainder(dividingBy: 360)
                    edge[j] = Float(angle < 0 ? angle + 360 : angle)
                    if j > 0 && edge[j] < edge[j-1] { edge[j] += 360 }
                }
                // The user may cross two handles at any keyframe. Collapse
                // the crossed ramp there instead of flipping a hue selection.
                for j in 1..<4 { edge[j] = min(edge[0]+360, max(edge[j-1], edge[j])) }
                ranges.append(edge)
                ranges.append(change)
            }
            guard !ranges.isEmpty || params.a != .zero else { return ctx.input }
            params.i.x = UInt32(ranges.count / 2)
            let output = ctx.temp()
            ctx.gpu.run("fxSourceHueRanges", ctx.cb, textures: [ctx.input, output], params: params,
                        extra: ranges, grid: output)
            return output
        })
}
