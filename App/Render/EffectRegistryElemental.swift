import Foundation
import Metal

extension EffectRegistry {
    static let elementalEffects = [volumetricBacklight, waterlineReveal, leafGustReveal, projectedLight, ignition]

    static let ignition = EffectDefinition(
        id: "awi.ignition", name: "Ignition", category: .generate, aeMatchNames: [],
        summary: "Feed moving flame from bright areas or cutout edges. Choose Edge for dark lettering, then lower the wind for a standing flame.",
        params: [
            .choice("fuel", "Ignite", ["Highlights", "Edge", "Alpha"], 0),
            .number("threshold", "Ignition Point", 55, 0, 100, unit: "%"),
            .number("protectSource", "Preserve Highlights", 82, 0, 100, unit: "%"),
            .angle("direction", "Rise", -90),
            .number("height", "Flame Height", 95, 1, 480, unit: "px"),
            .number("wind", "Crosswind", 12, -100, 100, unit: "%"),
            .number("roll", "Turbulence", 62, 0, 150, unit: "%"),
            .number("speed", "Flow Speed", 0.85, -3, 3, step: 0.01),
            .number("heat", "Heat", 90, 0, 200, unit: "%"),
            .color("tip", "Cooling Edge", RGBA(hex: 0xF42E08)),
            .color("core", "Hot Core", RGBA(hex: 0xFFF3BD)),
            .number("glow", "Light Spill", 65, 0, 200, unit: "%"),
            .toggle("behind", "Behind Artwork", false),
            .number("mix", "Mix", 100, 0, 100, unit: "%")
        ],
        margin: { e,t in
            e.number("mix",t) > 0 && e.number("heat",t) > 0 ? min(700,1.4*e.number("height",t)+4) : 0
        },
        stage: .pixels { ctx in
            guard ctx.num("mix") > 0, ctx.num("heat") > 0 else { return ctx.input }
            let height = max(1, ctx.num("height")*ctx.unit)
            let angle = ctx.num("direction") * .pi / 180
            let time = EffectRate.phase(ctx.effect,key:"speed",time:ctx.time,range: -3...3,fallback:0.85)
            var p = EffectParams()
            p.a = SIMD4(Float(cos(angle)), Float(sin(angle)), Float(height), Float(time))
            p.b = SIMD4(Float(ctx.num("threshold")/100),Float(ctx.num("wind")/100),
                        Float(ctx.num("roll")/100),Float(ctx.num("heat")/100))
            p.c = ctx.effect.color("tip",ctx.time).simd
            p.d = ctx.effect.color("core",ctx.time).simd
            p.i.x = UInt32(clamping:ctx.effect.choice("fuel"))
            let preserve = ctx.effect.value("protectSource") == nil ? 0 : ctx.num("protectSource")
            p.i.y = (UInt32(clamping:Int((preserve*10).rounded())) << 1) | (ctx.effect.bool("behind") ? 1 : 0)
            p.i.z = Float(ctx.num("glow")/100).bitPattern
            p.i.w = Float(ctx.num("mix")/100).bitPattern
            let factor = max(1, (max(ctx.width,ctx.height)+959)/960)
            let heat = ctx.pool.acquire(width:max(1,ctx.width/factor),height:max(1,ctx.height/factor))
            ctx.gpu.run("fxIgnitionHeat",ctx.cb,textures:[ctx.input,heat],params:p,grid:heat)
            let light = ctx.num("glow") > 0 ? ctx.gpu.gaussian(ctx,input:heat,sigma:height*0.085/Double(factor)) : heat
            let output = ctx.temp()
            ctx.gpu.run("fxIgnitionPrint",ctx.cb,textures:[ctx.input,output,heat,light],params:p,grid:output)
            return output
        })

    static let projectedLight = EffectDefinition(
        id: "awi.projectedLight", name: "Projected Light", category: .stylize, aeMatchNames: [],
        summary: "Cast light through blinds or the brightness of a second layer. Animate the focus or angle to rake a pattern across the subject.",
        params: [
            .point("center", "Beam Center", Vec2(0.42, 0.37)),
            .angle("angle", "Rotation", -24),
            .number("zoom", "Projection Scale", 100, 15, 400, unit: "%"),
            .number("perspective", "Keystone", 42, -95, 95, unit: "%"),
            .number("focus", "Defocus", 9, 0, 90, unit: "px"),
            .number("spread", "Beam Radius", 67, 4, 200, unit: "%"),
            .number("light", "Light Gain", 1.35, 0, 5, step: 0.01, unit: " stops"),
            .number("shadow", "Shadow Loss", 0.75, 0, 4, step: 0.01, unit: " stops"),
            .color("color", "Gel", RGBA(hex: 0xFFD595)),
            .toggle("invert", "Invert Pattern", false),
            .number("mix", "Mix", 100, 0, 100, unit: "%")
        ], stage: .pixels { ctx in
            guard ctx.num("mix") > 0 else { return ctx.input }
            let angle = ctx.num("angle") * .pi / 180
            let center = ctx.effect.point("center",ctx.time)
            var p = EffectParams()
            p.a = layerRect(ctx)
            p.b = SIMD4(Float(center.x), Float(center.y), Float(cos(angle)), Float(sin(angle)))
            p.c = SIMD4(Float(ctx.num("zoom")/100), Float(ctx.num("perspective")/100),
                        Float(ctx.num("focus")*ctx.unit), Float(ctx.num("spread")/100))
            p.d = ctx.effect.color("color",ctx.time).simd
            p.d.w *= Float(ctx.num("mix")/100)
            p.i.x = ctx.reference == nil ? 0 : 1
            p.i.y = ctx.effect.bool("invert") ? 1 : 0
            p.i.z = Float(ctx.num("light")).bitPattern
            p.i.w = Float(ctx.num("shadow")).bitPattern
            let out = ctx.temp()
            ctx.gpu.run("fxProjectedLight",ctx.cb,textures:[ctx.input,out,ctx.reference ?? ctx.input],params:p,grid:out)
            return out
        })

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
            var visibility = ctx.input
            if params.d.z > 0, params.d.x > 0 {
                let scale = min(0.5,960.0/Double(max(1,max(ctx.width,ctx.height))))
                let w = max(1,Int(ceil(Double(ctx.width)*scale)))
                let h = max(1,Int(ceil(Double(ctx.height)*scale)))
                let field = ctx.pool.acquire(width:w,height:h,format:.r16Float)
                if field.width == w, field.height == h {
                    ctx.gpu.run("fxBacklightDensity",ctx.cb,textures:[ctx.input,field],params:params,grid:field)
                    visibility = field
                } else { params.d.z = 0 }
            }
            let out = ctx.temp()
            ctx.gpu.run("fxBacklightScatter",ctx.cb,textures:[ctx.input,out,visibility],params:params,grid:out)
            return out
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
