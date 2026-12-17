import Foundation
import Metal

extension ImportedEffectRenderers {
    static let sourceLinearWipe = EffectDefinition(
        id: afterEffectsTypeID("ADBE Linear Wipe"), name: "Linear Wipe", category: .transition, aeMatchNames: [],
        summary: "Reveal the layer below along a moving line. At 90° it travels from left to right.",
        params: [.number("progress", "Transition Completion", 0, 0, 100, unit: "%", ae: 1),
                 .angle("angle", "Wipe Angle", 90, ae: 2),
                 .number("feather", "Feather", 0, 0, 5000, unit: "px", ae: 3)],
        stage: .pixels { sourceWipe($0, mode: 0) })

    static let sourceRadialWipe = EffectDefinition(
        id: afterEffectsTypeID("ADBE Radial Wipe"), name: "Radial Wipe", category: .transition, aeMatchNames: [],
        summary: "Sweep around the animated center from the start angle. Both opens in two directions.",
        params: [.number("progress", "Transition Completion", 0, 0, 100, unit: "%", ae: 1),
                 .angle("angle", "Start Angle", 0, ae: 2),
                 .point("center", "Wipe Center", Vec2(0.5, 0.5), ae: 3),
                 .choice("direction", "Wipe", ["Clockwise", "Counterclockwise", "Both"], 0, ae: 4),
                 .number("feather", "Feather", 0, 0, 5000, unit: "px", ae: 5)],
        stage: .pixels { sourceWipe($0, mode: 1) })

    static let sourceBlinds = EffectDefinition(
        id: afterEffectsTypeID("ADBE Venetian Blinds"), name: "Venetian Blinds", category: .transition, aeMatchNames: [],
        summary: "Open parallel strips with adjustable spacing, direction and edge softness.",
        params: [.number("progress", "Transition Completion", 0, 0, 100, unit: "%", ae: 1),
                 .angle("angle", "Direction", 0, ae: 2),
                 .number("width", "Width", 40, 1, 5000, unit: "px", ae: 3),
                 .number("feather", "Feather", 0, 0, 5000, unit: "px", ae: 4)],
        stage: .pixels { sourceWipe($0, mode: 2) })

    private static func sourceWipe(_ ctx: EffectContext, mode: UInt32) -> MTLTexture {
        let progress = min(1, max(0, ctx.num("progress") / 100))
        guard progress > 0, ctx.effect.imported?.support != .unavailable else { return ctx.input }
        var p = EffectParams()
        p.c = EffectRegistry.layerRect(ctx)
        if let origin = ctx.layerPixelOrigin { p.c.x = Float(origin.x); p.c.y = Float(origin.y) }
        p.i.x = mode
        let angle = ctx.num("angle").truncatingRemainder(dividingBy: 360) * .pi / 180
        p.a = SIMD4(Float(progress), Float(max(0, ctx.num("feather")) * ctx.unit), Float(sin(angle)), Float(cos(angle)))
        if mode == 1 {
            let center = ctx.effect.point("center", ctx.time)
            p.b.x = Float(center.x) * p.c.z
            p.b.y = Float(center.y) * p.c.w
            p.i.y = UInt32(clamping: ctx.effect.choice("direction"))
        } else if mode == 2 {
            p.b.z = Float(max(1, ctx.num("width")) * ctx.unit)
        }
        let output = ctx.temp()
        ctx.gpu.run("fxSourceWipe", ctx.cb, textures: [ctx.input, output], params: p, grid: output)
        return output
    }

    static let sourceRamp = EffectDefinition(
        id: afterEffectsTypeID("ADBE Ramp"), name: "Gradient Ramp", category: .generate, aeMatchNames: [],
        summary: "Linear or radial color interpolation between two animated source points.",
        params: [.point("from", "Start of Ramp", Vec2(0.5, 0), ae: 1),
                 .color("low", "Start Color", .black, ae: 2),
                 .point("to", "End of Ramp", Vec2(0.5, 1), ae: 3),
                 .color("high", "End Color", .white, ae: 4),
                 .choice("shape", "Ramp Shape", ["Linear Ramp", "Radial Ramp"], 0, ae: 5),
                 .number("scatter", "Ramp Scatter", 0, 0, 512, ae: 6),
                 .number("original", "Blend With Original", 0, 0, 100, unit: "%", ae: 7)],
        stage: .pixels { rampOrBlocks($0, blocks: false) })

    static let sourceBlockDissolve = EffectDefinition(
        id: afterEffectsTypeID("ADBE Block Dissolve"), name: "Block Dissolve", category: .transition, aeMatchNames: [],
        summary: "Remove fixed cells in a stable order. Feather controls how quickly each cell disappears.",
        params: [.number("progress", "Transition Completion", 0, 0, 100, unit: "%", ae: 1),
                 .number("width", "Block Width", 1, 1, 1024, unit: "px", ae: 2),
                 .number("height", "Block Height", 1, 1, 1024, unit: "px", ae: 3),
                 .number("feather", "Feather", 0, 0, 100, unit: "%", ae: 4)],
        stage: .pixels { rampOrBlocks($0, blocks: true) })

    private static func rampOrBlocks(_ ctx: EffectContext, blocks: Bool) -> MTLTexture {
        let e = ctx.effect
        guard e.imported?.support != .unavailable else { return ctx.input }
        var p = EffectParams()
        p.c = EffectRegistry.layerRect(ctx)
        if let origin = ctx.layerPixelOrigin { p.c.x = Float(origin.x); p.c.y = Float(origin.y) }
        if blocks {
            let fraction = min(1, max(0, ctx.num("progress") / 100))
            if fraction == 0 { return ctx.input }
            p.i.x = 1
            p.a = SIMD4(Float(fraction), Float(max(1, ctx.num("width"))), Float(max(1, ctx.num("height"))),
                        Float(min(1, max(0, ctx.num("feather") / 100))))
            p.b.x = Float(ctx.unit)
        } else {
            let blend = min(1, max(0, ctx.num("original") / 100))
            if blend >= 1 { return ctx.input }
            let start = e.point("from", ctx.time), end = e.point("to", ctx.time)
            p.a = SIMD4(Float(start.x), Float(start.y), Float(end.x), Float(end.y))
            p.b = e.color("low", ctx.time).simd
            p.b.w = Float(min(512, max(0, ctx.num("scatter"))) * ctx.unit)
            p.d = e.color("high", ctx.time).simd
            p.d.w = Float(blend)
            p.i.y = e.choice("shape") == 1 ? 1 : 0
        }
        let output = ctx.temp()
        ctx.gpu.run("fxSourceRampAndBlocks", ctx.cb, textures: [ctx.input, output], params: p, grid: output)
        return output
    }

    // These two angle conventions differ by a quarter turn. Keep their
    // separate source IDs and control spaces even when pasted into native work.
    static let sourceDirectionalBlur = EffectDefinition(
        id: afterEffectsTypeID("ADBE Motion Blur"), name: "Directional Blur", category: .blur, aeMatchNames: [],
        summary: "AE direction in degrees from vertical and total streak length in layer pixels.",
        params: [.angle("direction", "Direction", 0, ae: 1),
                 .number("length", "Blur Length", 0, 0, 4000, unit: "px", ae: 2)],
        margin: { e, t in min(2000, max(0, e.number("length", t) * 0.5)) },
        stage: .pixels { streak($0, boris: false) })

    static let sourceBCCDirection = EffectDefinition(
        id: afterEffectsTypeID("BCC3Directional Blur"), name: "BCC Directional Blur", category: .blur, aeMatchNames: [],
        summary: "Compatible streak with a horizontal zero angle. The plug-in’s advanced displacement and compositing are retained as source data.",
        params: [.number("amount", "Blur Amount", 0, 0, 2000, ae: 2, scrubTravel: 100),
                 .angle("angle", "Angle", 0, ae: 3),
                 .number("thin", "Thin", 0, 0, 100, ae: 4),
                 .number("spread", "Spread", 50, 0, 100, ae: 5),
                 .number("threshold", "Blur Threshold", 0, 0, 100, unit: "%", ae: 6),
                 .number("original", "Mix with Original", 0, 0, 100, unit: "%", ae: 13)],
        margin: { e, t in min(2000, max(0, e.number("amount", t))) },
        stage: .pixels { streak($0, boris: true) })

    private static func streak(_ ctx: EffectContext, boris: Bool) -> MTLTexture {
        guard ctx.effect.imported?.support != .unavailable else { return ctx.input }
        let length = boris ? ctx.num("amount") : ctx.num("length") * 0.5
        let radius = min(2000, max(0, length)) * ctx.unit
        let mix = boris ? min(1, max(0, ctx.num("original") / 100)) : 0
        guard radius > 0.01, radius.isFinite, mix < 1 else { return ctx.input }
        let degrees = ctx.num(boris ? "angle" : "direction")
        let angle = (degrees.truncatingRemainder(dividingBy: 360) - (boris ? 0 : 90)) * .pi / 180
        let thin = boris ? min(100, max(0, ctx.num("thin"))) : 0
        let spread = boris ? min(1, max(0, ctx.num("spread") / 100)) : 1
        let threshold = boris ? min(1, max(0, ctx.num("threshold") / 100)) : 0
        var p = EffectParams()
        p.a = SIMD4(Float(cos(angle) * radius), Float(sin(angle) * radius), Float(spread), Float(threshold))
        p.b.x = Float(mix)
        p.i.x = UInt32(max(1, min(128, ceil(radius / (1 + thin * 0.2)))))
        let output = ctx.temp()
        ctx.gpu.run("fxSourceStreak", ctx.cb, textures: [ctx.input, output], params: p, grid: output)
        return output
    }

    static let sourceDeepGlow = EffectDefinition(
        id: afterEffectsTypeID("PEDG"), name: "Deep Glow", category: .color, aeMatchNames: [],
        summary: "Compatible luminance scatter. Exposure multiplies the glow after thresholding. Advanced plug-in controls remain stored only.",
        params: [.number("radius", "Radius", 250, 0, 2000, unit: "px", ae: 1, scrubTravel: 500),
                 .number("exposure", "Exposure", 1, 0, 20, step: 0.01, ae: 2, scrubTravel: 5),
                 .number("threshold", "Threshold", 0, 0, 200, unit: "%", ae: 4),
                 .number("soft", "Threshold Smooth", 50, 0, 100, unit: "%", ae: 5),
                 .toggle("tintOn", "Enable Tint", false, ae: 37),
                 .color("tint", "Tint Color", .white, ae: 38),
                 .number("tintMix", "Tint Mix", 100, 0, 100, unit: "%", ae: 41),
                 .number("original", "Source Opacity", 100, 0, 100, unit: "%", ae: 24)],
        margin: { e, t in min(2000, max(0, e.number("radius", t))) },
        stage: .pixels { scatter($0) })

    private static func scatter(_ ctx: EffectContext) -> MTLTexture {
        guard ctx.effect.imported?.support != .unavailable else { return ctx.input }
        func percent(_ key: String) -> Float { Float(min(1, max(0, ctx.num(key) / 100))) }
        let opacity = percent("original")
        let exposure = Float(min(20, max(0, ctx.num("exposure"))))
        guard exposure > 0 || opacity < 1 else { return ctx.input }
        let radius = min(2000, max(0, ctx.num("radius"))) * ctx.unit
        let mark = ctx.pool.beginEncodingScope()
        let output = ctx.temp()
        defer { ctx.pool.recycleScratch(since: mark, keeping: { $0 === output }) }
        var p = EffectParams()
        p.a = SIMD4(Float(min(2, max(0, ctx.num("threshold") / 100))), percent("soft"), exposure, opacity)
        p.b = ctx.effect.color("tint", ctx.time).simd
        p.b.w = ctx.effect.bool("tintOn") ? percent("tintMix") : 0
        func pass(_ mode: UInt32, _ source: MTLTexture, _ aux: MTLTexture, _ target: MTLTexture) {
            p.i.x = mode
            ctx.gpu.run("fxSourceScatter", ctx.cb, textures: [source, target, aux], params: p, grid: target)
        }
        // Threshold at native resolution first so one-pixel type survives downsampling.
        let emission = ctx.temp()
        pass(0, ctx.input, ctx.input, emission)
        var levels = [emission]
        while let last = levels.last, min(last.width, last.height) > 4, levels.count < 12,
              Double(1 << (levels.count - 1)) < radius {
            let next = ctx.pool.acquire(width: (last.width + 1) / 2, height: (last.height + 1) / 2)
            pass(1, last, last, next)
            levels.append(next)
        }
        var halo = levels.removeLast()
        // Fade in the final octave continuously as animated radii cross powers of two.
        var fraction = min(1, max(0, radius / Double(1 << max(0, levels.count - 1)) - 1))
        while let finer = levels.popLast() {
            let target = ctx.pool.acquire(width: finer.width, height: finer.height)
            p.c.x = Float(0.82 * fraction)
            pass(2, finer, halo, target)
            fraction = 1
            halo = target
        }
        pass(3, ctx.input, halo, output)
        return output
    }
}
