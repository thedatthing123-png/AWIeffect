import Foundation
import Metal

extension EffectRegistry {
    static let contourRedraw = EffectDefinition(
        id: "awi.contourRedraw", name: "Hand Drawn", category: .distort, aeMatchNames: [],
        summary: "Redraw the silhouette and fine strokes independently. Choose continuous motion or hold each drawing. Set speed to zero for a still.",
        params: [.number("amount", "Contour Travel", 8, 0, 80, unit: "px"),
                 .number("size", "Contour Size", 50, 8, 500, unit: "px"),
                 .number("rough", "Rough Edges", 30, 0, 200, unit: "%"),
                 .number("grain", "Stroke Size", 5, 1, 40, unit: "px"),
                 .number("speed", "Evolution / s", 8, -30, 30, step: 0.01),
                 .number("phase", "Evolution Offset", 0, -100, 100, step: 0.01),
                 .choice("cadence", "Redraw", ["Continuous", "6 fps", "8 fps", "12 fps", "15 fps", "24 fps"], 3),
                 .number("seed", "Seed", 11, 0, 999, step: 1),
                 .toggle("pin", "Pin Borders", true)],
        stage: .pixels { ctx in
            let travel = min(80, max(0, ctx.num("amount"))) * ctx.unit
            let fine = min(200, max(0, ctx.num("rough"))) / 100
            guard travel > 0 || fine > 0 else { return ctx.input }
            let hz = [0.0, 6, 8, 12, 15, 24][min(5, max(0, ctx.effect.choice("cadence")))]
            let t = hz > 0 ? floor(ctx.time * hz + 1e-7) / hz : ctx.time
            let phase = EffectRate.phase(ctx.effect, key: "speed", time: t, range: -30...30, fallback: 8)
            var p = EffectParams()
            p.a = SIMD4(Float(travel), Float(max(1, ctx.num("size") * ctx.unit)),
                        Float(fine), Float(max(1, ctx.num("grain") * ctx.unit)))
            p.b = SIMD4(Float(phase + ctx.num("phase")), Float(ctx.num("seed").rounded()),
                        ctx.effect.bool("pin") ? 1 : 0, 0)
            p.c = layerRect(ctx)
            let out = ctx.temp()
            ctx.gpu.run("fxContourRedraw", ctx.cb, textures: [ctx.input, out], params: p, grid: out)
            return out
        })
}
