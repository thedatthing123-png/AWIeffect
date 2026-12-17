import Foundation
import Metal

extension ImportedEffectRenderers {
    // These are the complete match names in the RIFX file, even where
    // the display name has more characters.
    static let sourceUnmult = EffectDefinition(
        id: afterEffectsTypeID("Universe_Utilities_Unmult_Premi"), name: "uni.Unmult",
        category: .color, aeMatchNames: [],
        summary: "Recover transparency from black. Invert removes a white plate. Tolerance clears near-background pixels.",
        params: [.toggle("active", "Unmult", true, ae: 1),
                 .toggle("invert", "Invert", false, ae: 2),
                 .number("tolerance", "Tolerance", 0, 0, 100, unit: "%", ae: 3)],
        stage: .pixels { ctx in
            guard ctx.effect.imported?.support != .unavailable, ctx.effect.bool("active") else { return ctx.input }
            var p = EffectParams()
            p.a.x = Float(min(1, max(0, ctx.num("tolerance") / 100)))
            p.i.x = ctx.effect.bool("invert") ? 1 : 0
            let output = ctx.temp()
            ctx.gpu.run("fxSourceUnmult", ctx.cb, textures: [ctx.input, output], params: p, grid: output)
            return output
        })

    static let sourceColorRamp = EffectDefinition(
        id: afterEffectsTypeID("Universe_Generators_Gradient_Ra"), name: "uni.Gradient Ramp",
        category: .generate, aeMatchNames: [],
        summary: "Grade a silhouette with two or three colors. Drag either endpoint beyond the layer. Only the normal composite is rendered.",
        params: [
            .point("from", "Start Point", Vec2(0.5, 0), ae: 1),
            .color("start", "Start Color", .white, ae: 2),
            .color("middle", "Middle Color", RGBA(hex: 0x0033bf), ae: 3),
            .point("to", "End Point", Vec2(0.5, 1), ae: 4),
            .color("end", "End Color", .black, ae: 5),
            .choice("colors", "Ramp Color", ["Two Color", "Three Color"], 0, ae: 7),
            .choice("shape", "Ramp Shape", ["Linear", "Radial"], 0, ae: 8),
            .choice("interp", "Interpolation", ["Linear", "Smooth"], 1, ae: 9),
            .number("startAlpha", "Start Alpha", 100, 0, 100, unit: "%", ae: 11),
            .number("middleAlpha", "Middle Alpha", 100, 0, 100, unit: "%", ae: 12),
            .number("endAlpha", "End Alpha", 100, 0, 100, unit: "%", ae: 13),
            .number("falloff", "Falloff", 0.5, 0, 1, step: 0.001, ae: 15),
            .number("spread", "Radial Spread", 1, 0, 1, step: 0.001, ae: 16),
            .number("noise", "Noise", 50, 0, 100, unit: "%", ae: 17),
            .toggle("preserve", "Preserve Alpha", true, ae: 19)
        ], stage: .pixels { colorRamp($0) })

    private static func colorRamp(_ ctx: EffectContext) -> MTLTexture {
        let e = ctx.effect
        guard e.imported?.support != .unavailable else { return ctx.input }
        var p = EffectParams()
        p.a = EffectRegistry.layerRect(ctx)
        if let origin = ctx.layerPixelOrigin { p.a.x = Float(origin.x); p.a.y = Float(origin.y) }
        let a = e.point("from", ctx.time), b = e.point("to", ctx.time)
        p.b = SIMD4(Float(a.x), Float(a.y), Float(b.x), Float(b.y))
        p.c = SIMD4(Float(ctx.num("falloff")), Float(ctx.num("spread")),
                    Float(ctx.num("noise") / 100), Float(ctx.unit))
        p.i = SIMD4(e.choice("colors") == 1 ? 1 : 0, e.choice("shape") == 1 ? 1 : 0,
                    e.choice("interp") == 1 ? 1 : 0, e.bool("preserve") ? 1 : 0)
        let stops: [SIMD4<Float>] = ["start", "middle", "end"].map { key in
            var stop = e.color(key, ctx.time).simd
            stop.w = Float(ctx.num(key + "Alpha") / 100)
            return stop
        }
        let output = ctx.temp()
        ctx.gpu.run("fxSourceColorRamp", ctx.cb, textures: [ctx.input, output], params: p, extra: stops, grid: output)
        return output
    }
}
