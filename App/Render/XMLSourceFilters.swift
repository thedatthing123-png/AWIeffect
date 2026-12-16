import Foundation
import Metal

extension ImportedEffectRenderers {
    // These sources animate opacity on the host or switch shaders while sampling a color.
    // The selected render route belongs to the XML ID, independent of browser names.
    static let xmlPrograms: [String: EffectDefinition] = [
        "com.customfx.effects.blackbars": sourceBlackBars,
        "com.alightcreative.effects.blink2": sourceBlink,
        "com.alightcreative.effects.fade": sourceFade,
        "com.alightcreative.effects.chromakey": sourceChroma,
        "com.alightcreative.replacecolor": sourceReplace
    ]
    static let xmlProgramRenders = Dictionary(uniqueKeysWithValues:
        xmlPrograms.values.map { ($0.id, EffectStackR4.wrap($0)) })

    private static func renderXML(_ ctx: EffectContext, _ p: EffectParams) -> MTLTexture {
        let result = ctx.temp()
        guard result.width == ctx.width && result.height == ctx.height else { return ctx.input }
        ctx.gpu.run("fxSourceXML", ctx.cb, textures: [ctx.input, result], params: p, grid: result)
        return result
    }

    private static func opacity(_ ctx: EffectContext, _ amount: Double) -> MTLTexture {
        guard amount < 1 else { return ctx.input }
        var params = EffectParams()
        params.a.x = Float(max(0,amount))
        return renderXML(ctx, params)
    }

    // The XML stores a single animated size and places this pass before Chroma Key.
    // Interpret size as percent per side. Keep the adapter marked approximate.
    static let sourceBlackBars = EffectDefinition(
        id: alightMotionTypeID("com.customfx.effects.blackbars"), name: "Black Bars", category: .color, aeMatchNames: [],
        summary: "Black letterbox inside the source alpha. Size measures each edge as a percentage of layer height.",
        params: [.number("size", "Size", 0, 0, 50, step: 0.01, unit: "%")],
        stage: .pixels { ctx in
            let fraction = min(0.5, max(0, ctx.num("size") / 100))
            guard fraction > 0 else { return ctx.input }
            var p = EffectParams()
            p.i.x = 3
            p.c = EffectRegistry.layerRect(ctx)
            p.a.x = p.c.w * Float(fraction)
            return renderXML(ctx, p)
        })

    static let sourceBlink = EffectDefinition(
        id: alightMotionTypeID("com.alightcreative.effects.blink2"), name: "Blink", category: .color, aeMatchNames: [],
        summary: "Switch visibility every half cycle. Frequency follows the source keyframes.",
        params: [.number("freq", "Frequency", 2, 0.1, 16, step: 0.01, unit: "Hz")],
        stage: .pixels { ctx in
            let origin = ctx.effect.imported?.phaseOrigin ?? 0
            let cycles = EffectRate.phase(ctx.effect, key: "freq", time: ctx.time, range: 0.1...16,
                                          fallback: 2, origin: origin) * (ctx.effect.imported?.rateScale ?? 1)
            return opacity(ctx, cycles - floor(cycles) > 0.5 ? 0 : 1)
        })

    static let sourceFade = EffectDefinition(
        id: alightMotionTypeID("com.alightcreative.effects.fade"), name: "Fade In/Out", category: .color, aeMatchNames: [],
        summary: "Ease opacity at either end of the source clip. Overlapping fades multiply.",
        params: [.number("inTime", "In", 0.5, 0, 10, step: 0.01, unit: "s"),
                 .number("outTime", "Out", 0.5, 0, 10, step: 0.01, unit: "s")],
        stage: .pixels { ctx in
            guard let source = ctx.effect.imported, let duration = source.sourceDuration else { return ctx.input }
            let elapsed = (ctx.time - (source.phaseOrigin ?? 0)) * (source.rateScale ?? 1)
            func ramp(_ delta: Double, _ duration: Double) -> Double {
                guard duration > 0 else { return 1 }
                let u = min(1,max(0,delta / min(10,duration)))
                return u < 0.5 ? 2*u*u : 1 - 2*(1-u)*(1-u)
            }
            return opacity(ctx, ramp(elapsed, ctx.num("inTime")) * ramp(duration-elapsed, ctx.num("outTime")))
        })

    static let sourceChroma = EffectDefinition(
        id: alightMotionTypeID("com.alightcreative.effects.chromakey"), name: "Chroma Key", category: .keying, aeMatchNames: [],
        summary: "Key by chroma with reduced luminance sensitivity. Defringe suppresses the screen color at the edge.",
        params: [.color("keyColor", "Key Color", RGBA(0,1,0)),
                 .number("threshold", "Threshold", 0.10, 0, 1, step: 0.0002),
                 .number("feather", "Feather", 0.05, 0.01, 0.75, step: 0.001),
                 .toggle("defringe", "Defringe", false), .toggle("invert", "Invert", false)],
        stage: .pixels { ctx in
            var p = EffectParams()
            p.i.x = 1
            p.a = ctx.effect.color("keyColor", ctx.time).simd
            p.b = SIMD4(Float(min(1,max(0,ctx.num("threshold")))), Float(min(0.75,max(0.01,ctx.num("feather")))),
                        ctx.effect.bool("defringe") ? 1 : 0, ctx.effect.bool("invert") ? 1 : 0)
            p.c = EffectRegistry.layerRect(ctx)
            return renderXML(ctx, p)
        })

    static let sourceReplace = EffectDefinition(
        id: alightMotionTypeID("com.alightcreative.replacecolor"), name: "Replace Color", category: .color, aeMatchNames: [],
        summary: "Shift a color range with separate feather and intensity. Lock luminance to keep source shading.",
        params: [.color("oldcolor", "Source Color", RGBA(1,0,0)), .color("newcolor", "New Color", RGBA(0,0,1)),
                 .number("threshold", "Threshold", 25, 0, 400, step: 1, unit: "%"),
                 .number("feather", "Feather", 25, 0, 200, step: 1, unit: "%"),
                 .number("alpha", "Alpha", 100, 0, 100, step: 1, unit: "%"),
                 .toggle("lockLuminance", "Lock Luminance", false)],
        stage: .pixels { ctx in
            guard ctx.num("alpha") > 0 else { return ctx.input }
            var p = EffectParams()
            p.i.x = 2
            p.a = ctx.effect.color("oldcolor", ctx.time).simd
            p.b = ctx.effect.color("newcolor", ctx.time).simd
            p.c = SIMD4(Float(min(4,max(0,ctx.num("threshold") / 100))),
                        Float(min(2,max(0.0005,ctx.num("feather") / 100))),
                        Float(min(1,max(0,ctx.num("alpha") / 100))),ctx.effect.bool("lockLuminance") ? 1 : 0)
            return renderXML(ctx, p)
        })
}
