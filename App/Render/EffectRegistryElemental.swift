import Foundation
import Metal

extension EffectRegistry {
    static let elementalEffects = [volumetricBacklight, waterlineReveal, leafGustReveal]

    private static let volumetricBacklight = EffectDefinition(
        id: "awi.volumetricBacklight", name: "Volumetric Backlight", category: .generate, aeMatchNames: [],
        summary: "Sweep a light behind a cutout. Its alpha blocks shafts of haze and shapes the lit rim.",
        params: [
            .point("center", "Light Position", Vec2(0.18, 0.27)),
            .color("tint", "Light Color", RGBA(1, 0.83, 0.58)),
            .number("intensity", "Intensity", 90, 0, 250, unit: "%"),
            .number("spread", "Spread", 58, 4, 150, unit: "%"),
            .number("falloff", "Distance Falloff", 2, 0.25, 8, step: 0.05),
            .number("haze", "Haze", 58, 0, 100, unit: "%"),
            .number("rim", "Edge Wrap", 38, 0, 100, unit: "%"),
            .number("occlusion", "Silhouette Blocking", 87, 0, 100, unit: "%"),
            .toggle("extend", "Light in Transparent Space", true),
            .number("bleed", "Air Padding", 96, 0, 512, unit: "px")
        ],
        margin: { effect, time in
            effect.bool("extend") && effect.number("intensity", time) > 0 ? effect.number("bleed", time) : 0
        },
        stage: .pixels { ctx in
            guard ctx.num("intensity") > 0 else { return ctx.input }
            let origin = ctx.effect.point("center", ctx.time)
            let rect = layerRect(ctx)
            let tint = ctx.effect.color("tint", ctx.time)
            var params = EffectParams()
            params.a = rect
            params.b = SIMD4(Float(origin.x), Float(origin.y), Float(ctx.num("spread") / 100), Float(ctx.num("falloff")))
            params.c = SIMD4(Float(tint.r), Float(tint.g), Float(tint.b), Float(tint.a * ctx.num("intensity") / 100))
            params.d = SIMD4(Float(ctx.num("haze") / 100), Float(ctx.num("rim") / 100), Float(ctx.num("occlusion") / 100),
                             ctx.effect.bool("extend") ? 1 : 0)
            return elementalPass("fxBacklightScatter", ctx, params)
        })

    private static let waterlineReveal = EffectDefinition(
        id: "awi.waterlineReveal", name: "Waterline Reveal", category: .transition, aeMatchNames: [],
        summary: "Sweep a refracting waterline across a layer. Animate Progress from 0 to 100 to reveal what is below.",
        params: [
            .number("progress", "Progress", 45, 0, 100, unit: "%"),
            .angle("angle", "Direction", 0),
            .number("width", "Water Band", 12, 2, 32, unit: "%"),
            .number("refraction", "Refraction", 28, 0, 100, unit: "%"),
            .number("chop", "Choppiness", 42, 0, 100, unit: "%"),
            .number("phase", "Ripple Phase", 0, -3600, 3600, unit: "°"),
            .color("tint", "Water Tint", RGBA(0.15, 0.6, 0.65)),
            .number("foam", "Foam", 65, 0, 100, unit: "%"),
            .toggle("surface", "Rolling Surface", true)
        ],
        stage: .pixels { ctx in
            let progress = ctx.num("progress") / 100
            guard progress > 0 else { return ctx.input }
            let angle = ctx.num("angle") * .pi / 180
            let tint = ctx.effect.color("tint", ctx.time)
            var params = EffectParams()
            params.a = layerRect(ctx)
            params.b = SIMD4(Float(cos(angle)), Float(sin(angle)), Float(progress), Float(ctx.num("width") / 100))
            params.c = SIMD4(Float(tint.r), Float(tint.g), Float(tint.b), Float(tint.a))
            params.d = SIMD4(Float(ctx.num("refraction") / 100), Float(ctx.num("chop") / 100),
                             Float(ctx.num("phase") * .pi / 180), Float(ctx.num("foam") / 100))
            params.i.y = ctx.effect.bool("surface") ? 1 : 0
            return elementalPass("fxWaterlineReveal", ctx, params)
        })

    private static let leafGustReveal = EffectDefinition(
        id: "awi.leafGustReveal", name: "Leaf Gust Reveal", category: .transition, aeMatchNames: [],
        summary: "A gust rolls individual veined leaves over the moving reveal. Animate Progress for the gust and Phase for independent flutter.",
        params: [
            .number("progress", "Progress", 45, 0, 100, unit: "%"),
            .angle("angle", "Wind Direction", 12),
            .number("density", "Density", 54, 5, 100, unit: "%"),
            .number("size", "Leaf Size", 65, 20, 100, unit: "%"),
            .number("phase", "Flutter Phase", 0, -3600, 3600, unit: "°"),
            .number("seed", "Seed", 4, 0, 1000, step: 1),
            .color("tint", "Leaf Color", RGBA(0.62, 0.44, 0.15)),
            .color("tips", "Leaf Tips", RGBA(0.88, 0.68, 0.28)),
            .toggle("canopy", "Layered Canopy", true)
        ],
        stage: .pixels { ctx in
            let progress = ctx.num("progress") / 100
            guard progress > 0 else { return ctx.input }
            let angle = ctx.num("angle") * .pi / 180
            let tint = ctx.effect.color("tint", ctx.time), tips = ctx.effect.color("tips", ctx.time)
            var params = EffectParams()
            params.a = layerRect(ctx)
            params.b = SIMD4(Float(cos(angle)), Float(sin(angle)), Float(progress), Float(ctx.num("phase") * .pi / 180))
            params.c = SIMD4(Float(tint.r), Float(tint.g), Float(tint.b), Float(ctx.num("density") / 100))
            params.d = SIMD4(Float(tips.r), Float(tips.g), Float(tips.b), Float(ctx.num("size") / 100))
            params.i.x = UInt32(clamping: Int(ctx.num("seed").rounded()))
            params.i.y = ctx.effect.bool("canopy") ? 1 : 0
            return elementalPass("fxLeafGustReveal", ctx, params)
        })

    private static func elementalPass(_ kernel: String, _ ctx: EffectContext, _ params: EffectParams) -> MTLTexture {
        let output = ctx.temp()
        ctx.gpu.run(kernel, ctx.cb, textures: [ctx.input, output], params: params, grid: output)
        return output
    }
}
