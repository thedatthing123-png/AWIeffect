import Foundation
import Metal

extension EffectRegistry {
    static let opticalProcesses = [compositeCrosstalk, lenticularPrint, splitDiopter]

    private static func opticalOutput(_ ctx: EffectContext, _ mode: UInt32, _ values: SIMD4<Float>,
                                      angle: Double = 0, rate: Double = 0) -> MTLTexture {
        let mix = Float(min(100, max(0, ctx.num("mix"))) / 100)
        guard mix > 0 else { return ctx.input }
        var p = EffectParams()
        p.i.x = mode
        p.a = values
        let radians = angle * .pi / 180
        let phase = rate == 0 ? 0 : EffectRate.phase(ctx.effect, key: "speed", time: ctx.time,
                                                     range: -6...6, fallback: rate)
        p.b = SIMD4(Float(cos(radians)), Float(sin(radians)),
                    Float(phase.truncatingRemainder(dividingBy: 1)), mix)
        p.c = layerRect(ctx)
        let out = ctx.temp()
        ctx.gpu.run("fxOpticalProcess", ctx.cb, textures: [ctx.input, out], params: p, grid: out)
        return out
    }

    static let compositeCrosstalk = EffectDefinition(
        id: "awi.compositeCrosstalk", name: "Composite Crosstalk", category: .glitch, aeMatchNames: [],
        summary: "Bleed color behind sharp details and crawl alternating dots along saturated edges. Set speed to zero to freeze the carrier.",
        params: [.number("bleed", "Chroma Spread", 5, 0, 36, unit: "px"),
                 .number("delay", "Chroma Delay", 3, -24, 24, unit: "px"),
                 .number("crawl", "Dot Crawl", 60, 0, 150, unit: "%"),
                 .number("cross", "False Color", 35, 0, 100, unit: "%"),
                 .number("speed", "Carrier Cycles / s", 2.5, -6, 6, step: 0.01),
                 .number("mix", "Mix", 100, 0, 100, unit: "%")],
        stage: .pixels { ctx in
            opticalOutput(ctx, 0, SIMD4(Float(ctx.num("bleed") * ctx.unit), Float(ctx.num("delay") * ctx.unit),
                                        Float(ctx.num("crawl") / 100), Float(ctx.num("cross") / 100)), rate: 2.5)
        })

    static let lenticularPrint = EffectDefinition(
        id: "awi.lenticularPrint", name: "Lenticular Print", category: .stylize, aeMatchNames: [],
        summary: "Rock a ribbed print between offset views. Pitch controls the spacing of the lenses. Animate Tilt manually with speed at zero.",
        params: [.number("pitch", "Lens Pitch", 13, 2, 90, unit: "px"),
                 .number("parallax", "View Separation", 19, -100, 100, unit: "px"),
                 .angle("axis", "Lens Angle", 8),
                 .number("tilt", "Tilt", 12, -100, 100, unit: "%"),
                 .number("sheen", "Ridge Sheen", 30, 0, 100, unit: "%"),
                 .number("speed", "Rock Cycles / s", 0.55, -6, 6, step: 0.01),
                 .number("mix", "Mix", 100, 0, 100, unit: "%")],
        stage: .pixels { ctx in
            opticalOutput(ctx, 1, SIMD4(Float(ctx.num("pitch") * ctx.unit), Float(ctx.num("parallax") * ctx.unit),
                                        Float(ctx.num("tilt") / 100), Float(ctx.num("sheen") / 100)),
                          angle: ctx.num("axis"), rate: 0.55)
        })

    static let splitDiopter = EffectDefinition(
        id: "awi.splitDiopter", name: "Split Diopter", category: .blur, aeMatchNames: [],
        summary: "Keep detail on both sides of a soft lens join. Move the join between subjects and pull the near side into alignment.",
        params: [.number("position", "Join Position", 46, 0, 100, unit: "%"),
                 .angle("axis", "Join Angle", 12),
                 .number("width", "Soft Zone", 26, 1, 100, unit: "%"),
                 .number("radius", "Defocus", 12, 0, 80, unit: "px"),
                 .number("shift", "Near Shift", 4, -60, 60, unit: "px"),
                 .number("mix", "Mix", 100, 0, 100, unit: "%")],
        stage: .pixels { ctx in
            opticalOutput(ctx, 2, SIMD4(Float(ctx.num("position") / 100), Float(ctx.num("width") / 100),
                                        Float(ctx.num("radius") * ctx.unit), Float(ctx.num("shift") * ctx.unit)),
                          angle: ctx.num("axis"))
        })
}
