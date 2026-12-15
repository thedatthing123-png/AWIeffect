import Foundation

/// AEP stores the drawn curves independently of the placeholder numeric field.
/// The parT descriptor contains a factory ramp, even for a heavily graded shot.
enum SourceCurves {
    static let match = "ADBE CurvesCustom"
    static let names = ["RGB", "Red", "Green", "Blue", "Alpha"]
    static let count = 5 * 256

    static func unpack(_ effect: AEProp) -> [UInt8]? {
        guard let group = effect.sourceChunk?.child("tdgp"),
              group.children("aRbs").count == 1,
              let records = group.child("aRbs")?.children("aRbp"),
              records.count == 1, let record = records.first, record.data.count == 1644,
              record.data.prefix(4).elementsEqual([0, 1, 0, 1]) else { return nil }
        return Array(record.data.dropFirst(4).prefix(count))
    }

    /// Fill every crossed sample in either drag direction. Editing a dense
    /// table shouldn't coarsen the curve on either side of the stroke.
    static func draw(_ values: inout [UInt8], channel: Int, from a: (Int, Int), to b: (Int, Int)) {
        guard values.count == count, names.indices.contains(channel),
              (0...255).contains(a.0), (0...255).contains(b.0),
              (0...255).contains(a.1), (0...255).contains(b.1) else { return }
        let span = abs(b.0 - a.0)
        let base = channel * 256
        if span == 0 { values[base + b.0] = UInt8(b.1); return }
        for i in 0...span {
            let x = a.0 < b.0 ? a.0 + i : a.0 - i
            values[base+x] = UInt8((a.1 * (span-i) + b.1 * i + span/2) / span)
        }
    }

    static let definition = EffectDefinition(
        id: ImportedEffectRenderers.afterEffectsTypeID(match), name: "Curves", category: .color,
        aeMatchNames: [], summary: "Draw on the imported curve. Restore returns just this channel to its original samples.",
        params: [.number("amount", "Amount", 100, 0, 100, unit: "%")],
        stage: .pixels { ctx in
            guard let record = ctx.effect.imported, record.support != .unavailable,
                  let values = record.editedCurves ?? record.sourceCurves, values.count == count else { return ctx.input }
            let amount = Float(ctx.num("amount")) / 100
            guard amount > 0 else { return ctx.input }
            var p = EffectParams()
            p.a.x = min(1, amount)
            // Use the existing constant-buffer encoder. Copy raw bytes, never
            // convert the 1280 samples to float (that exceeds setBytes limits).
            var payload = [SIMD4<Float>](repeating: .zero, count: count / 16)
            payload.withUnsafeMutableBytes { buffer in buffer.copyBytes(from: values) }
            let output = ctx.temp()
            ctx.gpu.run("fxSourceCurves", ctx.cb, textures: [ctx.input, output], params: p,
                        extra: payload, grid: output)
            return output
        })
}
