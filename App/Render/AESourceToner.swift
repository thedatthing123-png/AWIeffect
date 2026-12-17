import Foundation
import Metal

extension ImportedEffectRenderers {
    static let sourceToner = EffectDefinition(
        id: afterEffectsTypeID("CC Toner"), name: "CC Toner", category: .color, aeMatchNames: [],
        summary: "Map source luminance to two, three or five inks. Solid uses the middle ink. Blend keeps the original alpha.",
        params: [.choice("tones", "Tones", ["Duotone", "Tritone", "Pentone", "Solid"], 1, ae: 5),
                 .color("high", "Highlights", .white, ae: 1),
                 .color("bright", "Brights", RGBA(hex: 0xc0aa78), ae: 6),
                 .color("mid", "Midtones", RGBA(hex: 0x806446), ae: 2),
                 .color("dark", "Darktones", RGBA(hex: 0x40320a), ae: 7),
                 .color("low", "Shadows", .black, ae: 3),
                 .number("blend", "Blend w. Original", 0, 0, 100, unit: "%", ae: 4)],
        stage: .pixels { ctx in
            let e = ctx.effect
            let original = min(1, max(0, ctx.num("blend") / 100))
            guard original < 1, e.imported?.support != .unavailable else { return ctx.input }
            var p = EffectParams()
            p.i.x = UInt32(clamping: e.choice("tones"))
            p.a.x = Float(original)
            let stops = ["low", "dark", "mid", "bright", "high"].map { e.color($0, ctx.time).simd }
            let output = ctx.temp()
            ctx.gpu.run("fxSourceToner", ctx.cb, textures: [ctx.input, output], params: p, extra: stops, grid: output)
            return output
        })

    static let sourceJaws = EffectDefinition(
        id: afterEffectsTypeID("CC Jaws"), name: "CC Jaws", category: .transition, aeMatchNames: [],
        summary: "Split artwork across an animated seam. Set Height to zero for a straight opening, or shape interlocking teeth around the pivot.",
        params: [.number("progress", "Completion", 0, 0, 100, unit: "%", ae: 1),
                 .point("center", "Center", Vec2(0.5, 0.5), ae: 2),
                 .angle("angle", "Direction", 0, ae: 3),
                 .number("height", "Height", 10, 0, 100, unit: "%", ae: 4),
                 .number("width", "Width", 10, 0.01, 100, step: 0.01, ae: 5),
                 .choice("shape", "Shape", ["Spikes", "Robo Jaw", "Block", "Wave"], 0, ae: 6)],
        stage: .pixels { ctx in
            let progress = min(1, max(0, ctx.num("progress") / 100))
            guard progress > 0, ctx.effect.imported?.support != .unavailable else { return ctx.input }
            var p = EffectParams()
            p.a = EffectRegistry.layerRect(ctx)
            if let origin = ctx.layerPixelOrigin { p.a.x = Float(origin.x); p.a.y = Float(origin.y) }
            let center = ctx.effect.point("center", ctx.time)
            let angle = ctx.num("angle").truncatingRemainder(dividingBy: 360) * .pi / 180
            p.b = SIMD4(Float(center.x), Float(center.y), Float(cos(angle)), Float(sin(angle)))
            p.c = SIMD4(Float(progress), Float(ctx.num("height") / 100), Float(ctx.num("width") / 100), 0)
            p.i.x = UInt32(clamping: ctx.effect.choice("shape"))
            let output = ctx.temp()
            ctx.gpu.run("fxSourceJaws", ctx.cb, textures: [ctx.input, output], params: p, grid: output)
            return output
        })
}
