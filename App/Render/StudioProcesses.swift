import Foundation
import Metal
import simd

extension EffectRegistry {
    /// Each process operates on the current plate, without an external texture or time history.
    static let studioProcesses: [EffectDefinition] = [
        surfaceProcess("awi.inkTrap","Ink Trap",.stylize,0,
                       "Pull dense ink into paper corners while keeping fine strokes and transparent edges.",
                       .number("extent","Ink reach",2,0.25,12,unit:"px"),
                       .number("select","Paper threshold",55,0,100,unit:"%")),
        surfaceProcess("awi.celRim","Cel Rim",.color,1,
                       "Directional inner light along alpha and dark ink boundaries. Sweep the light angle across a drawing.",
                       .number("extent","Band width",5,0.5,40,unit:"px"),
                       .number("select","Contrast gate",18,0,100,unit:"%")),
        surfaceProcess("awi.waterCaustic","Caustic Net",.color,2,
                       "Refracted pools of light drift across midtones. Blacks, coverage and type edges stay intact.",
                       .number("extent","Cell size",86,8,480,unit:"px"),
                       .number("select","Focus",64,0,100,unit:"%")),
        surfaceProcess("awi.lineSync","Line Sync Drift",.glitch,3,
                       "A rolling tape sync error bends scan lines and delays chroma through a traveling band.",
                       .number("extent","Travel",16,0,120,unit:"px"),
                       .number("select","Band height",22,1,100,unit:"%"))
    ]

    private static func surfaceProcess(_ id: String, _ name: String, _ category: EffectCategory, _ mode: UInt32,
                                       _ description: String, _ extent: ParamDef, _ select: ParamDef) -> EffectDefinition {
        var parameters: [ParamDef] = [.number("amount","Amount",mode == 2 ? 38 : 72,0,100,unit:"%"), extent, select]
        if mode == 1 || mode == 2 {
            parameters.append(.color("tint","Light color",mode == 1 ? RGBA(1,0.83,0.55) : RGBA(0.5,0.9,1)))
        }
        if mode == 1 { parameters.append(.number("angle","Light angle",-55,-360,360,unit:"°")) }
        if mode >= 2 {
            parameters.append(.number("speed","Speed",mode == 2 ? 0.45 : 0.24,-5,5))
            // Start the rolling band on the artwork. Existing clips retain their authored phase.
            parameters.append(.number("phase","Phase",mode == 3 ? 135 : 0,-360,360,unit:"°"))
        }
        return EffectDefinition(id:id,name:name,category:category,aeMatchNames:[],summary:description,
                                params:parameters,stage:.pixels { ctx in
            let mix = Float(ctx.num("amount") / 100)
            guard mix > 0 else { return ctx.input }
            var p = EffectParams()
            p.i.x = mode
            p.a = SIMD4(mix,Float(ctx.num("extent") * ctx.unit),Float(ctx.num("select") / 100),
                        mode == 1 ? Float(ctx.num("angle") * .pi / 180) : 0)
            if mode == 1 || mode == 2 { p.b = ctx.effect.color("tint",ctx.time).simd }
            if mode >= 2 {
                let phase = EffectRate.phase(ctx.effect, key: "speed", time: ctx.time, range: -5...5)
                p.d.x = Float(phase + ctx.num("phase") / 360)
            }
            let out = ctx.temp()
            ctx.gpu.run("fxStudioPlate",ctx.cb,textures:[ctx.input,out],params:p,grid:out)
            return out
        })
    }
}
