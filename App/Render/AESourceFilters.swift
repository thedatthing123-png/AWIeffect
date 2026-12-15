import Foundation
import Metal

extension ImportedEffectRenderers {
    // Keep controls in source space. AE popup values include separators.
    // Resolve sparse source channel IDs during import, never in editor UI.
    static let invertChannels = [1, 2, 3, 4, 6, 7, 8, 9, 11, 12, 13, 14, 16]

    private static func sourcePass(_ ctx: EffectContext, _ operation: UInt32,
                                   _ a: SIMD4<Float>, _ b: SIMD4<Float> = .zero,
                                   auxiliary: MTLTexture? = nil) -> MTLTexture {
        guard ctx.effect.imported?.support != .unavailable else { return ctx.input }
        let output = ctx.temp()
        var p = EffectParams()
        p.i.x = operation
        p.a = a
        p.b = b
        p.c = EffectRegistry.layerRect(ctx)
        if operation == 5, let origin = ctx.layerPixelOrigin {
            p.c.x = Float(origin.x)
            p.c.y = Float(origin.y)
        }
        ctx.gpu.run("fxSourceAE", ctx.cb, textures: [ctx.input, output, auxiliary ?? ctx.input], params: p, grid: output)
        return output
    }


    // AEP uses its own field numbers and scaling. These definitions are resolved
    // only by source.ae.v2 IDs, including when the effect is pasted into an AWI project.
    static let aeTile = EffectDefinition(
        id: afterEffectsTypeID("ADBE Tile"), name: "Motion Tile", category: .distort, aeMatchNames: [],
        summary: "Repeat a layer around Tile Center. Output size sets the bounds, even during a shake.",
        params: [.point("center", "Tile Center", Vec2(0.5, 0.5), ae: 1),
                 .number("tileW", "Tile Width", 100, 1, 100, unit: "%", ae: 2),
                 .number("tileH", "Tile Height", 100, 1, 100, unit: "%", ae: 3),
                 .number("outW", "Output Width", 100, 0, 1000, unit: "%", ae: 4),
                 .number("outH", "Output Height", 100, 0, 1000, unit: "%", ae: 5),
                 .toggle("mirror", "Mirror Edges", false, ae: 6),
                 .angle("phase", "Phase", 0, ae: 7),
                 .toggle("horizontal", "Horizontal Phase Shift", false, ae: 8)],
        expandedMargin: { e, t, size in
            guard e.imported?.support != .unavailable else { return 0 }
            let dx = size.x * (min(1000, e.number("outW", t)) * 0.01 - 1)
            let dy = size.y * (min(1000, e.number("outH", t)) * 0.01 - 1)
            return max(0, dx, dy) * 0.5
        },
        stage: .pixels { ctx in
            let point = ctx.effect.point("center", ctx.time)
            let tw = Float(min(100, max(1, ctx.num("tileW"))) / 100)
            let th = Float(min(100, max(1, ctx.num("tileH"))) / 100)
            let ow = Float(min(1000, max(0, ctx.num("outW"))) / 100)
            let oh = Float(min(1000, max(0, ctx.num("outH"))) / 100)
            let phase = Float(ctx.num("phase").truncatingRemainder(dividingBy: 360) / 360)
            let flags: Float = (ctx.effect.bool("mirror") ? 1 : 0) + (ctx.effect.bool("horizontal") ? 2 : 0)
            return sourcePass(ctx, 5, SIMD4(Float(point.x), Float(point.y), tw, th), SIMD4(ow, oh, phase, flags))
        })

    static let aeTint = EffectDefinition(
        id: afterEffectsTypeID("ADBE Tint"), name: "Tint", category: .color, aeMatchNames: [],
        summary: "Map luminance between two source colors and keep the matte.",
        params: [.color("black", "Map Black To", .black, ae: 1),
                 .color("white", "Map White To", .white, ae: 2),
                 .number("amount", "Amount to Tint", 100, 0, 100, unit: "%", ae: 3)],
        stage: .pixels { ctx in
            let amount = Float(min(100, max(0, ctx.num("amount"))) / 100)
            guard amount > 0 else { return ctx.input }
            var low = ctx.effect.color("black", ctx.time).simd
            low.w = amount
            return sourcePass(ctx, 6, low, ctx.effect.color("white", ctx.time).simd)
        })

    static let aeFill = EffectDefinition(
        id: afterEffectsTypeID("ADBE Fill"), name: "Fill", category: .color, aeMatchNames: [],
        summary: "Recolor the existing alpha. Separate effect mask links are retained as source data.",
        params: [.color("color", "Color", RGBA(1, 0, 0), ae: 2),
                 .number("opacity", "Opacity", 100, 0, 100, unit: "%", ae: 5)],
        stage: .pixels { ctx in
            let strength = Float(min(100, max(0, ctx.num("opacity"))) / 100)
            guard strength > 0 else { return ctx.input }
            var color = ctx.effect.color("color", ctx.time).simd
            color.w = strength
            return sourcePass(ctx, 7, color)
        })

    static let aeExposure = EffectDefinition(
        id: afterEffectsTypeID("ADBE Exposure2"), name: "Exposure", category: .color, aeMatchNames: [],
        summary: "Adjust master exposure in stops, then offset and gamma. Per-channel overrides are retained as source data.",
        params: [.number("stops", "Exposure", 0, -20, 20, step: 0.01, ae: 3),
                 .number("offset", "Offset", 0, -0.5, 0.5, step: 0.001, ae: 4),
                 .number("gamma", "Gamma Correction", 1, 0.01, 10, step: 0.01, ae: 5)],
        stage: .pixels { ctx in
            let stops = Float(max(-20, min(20, ctx.num("stops"))))
            let offset = Float(max(-0.5, min(0.5, ctx.num("offset"))))
            let gamma = Float(max(0.01, min(10, ctx.num("gamma"))))
            guard stops != 0 || offset != 0 || gamma != 1 else { return ctx.input }
            return sourcePass(ctx, 8, SIMD4(stops, offset, gamma, 0))
        })

    static let aeChoker = EffectDefinition(
        id: afterEffectsTypeID("ADBE Simple Choker"), name: "Simple Choker", category: .keying, aeMatchNames: [],
        summary: "Positive values tighten the matte. Negative values expand it and extend edge colors.",
        params: [.choice("view", "View", ["Final Output", "Matte"], 0, ae: 1),
                 .number("choke", "Choke Matte", 0, -20, 20, step: 0.1, unit: "px", ae: 2)],
        margin: { e, t in e.imported?.support == .unavailable ? 0 : min(20, max(0, -e.number("choke", t))) },
        stage: .pixels { ctx in
            let radius = Float(min(20, max(-20, ctx.num("choke"))) * ctx.unit)
            let matte: Float = ctx.effect.choice("view") == 1 ? 1 : 0
            if radius == 0 && matte == 0 { return ctx.input }
            let vertical = EffectContext(gpu: ctx.gpu, cb: ctx.cb, input: sourcePass(ctx, 9, SIMD4(radius, 1, 0, 0)),
                                     effect: ctx.effect, time: ctx.time, unit: ctx.unit, pool: ctx.pool,
                                     layerPixels: ctx.layerPixels, layerPixelOrigin: ctx.layerPixelOrigin)
            return sourcePass(vertical, 9, SIMD4(radius, 0, 1, matte))
        })

    static let aeInvert = EffectDefinition(
        id: afterEffectsTypeID("ADBE Invert"), name: "Invert", category: .color, aeMatchNames: [],
        summary: "Invert a source color component or the layer alpha.",
        params: [.choice("channel", "Channel", ["RGB", "Red", "Green", "Blue", "HLS", "Hue", "Lightness", "Saturation",
                                                 "YIQ", "Luminance", "In Phase Chrominance", "Quadrature Chrominance", "Alpha"], 0, ae: 1),
                 .number("blend", "Blend With Original", 0, 0, 100, unit: "%", ae: 2)],
        stage: .pixels { ctx in
            let blend = min(100, max(0, ctx.num("blend")))
            if blend == 100 { return ctx.input }
            return sourcePass(ctx, 0, SIMD4(Float(ctx.effect.choice("channel")), Float(blend / 100), 0, 0))
        })

    static let aeBrightness = EffectDefinition(
        id: afterEffectsTypeID("ADBE Brightness & Contrast 2"), name: "Brightness & Contrast", category: .color, aeMatchNames: [],
        summary: "Source brightness and contrast with a separate legacy linear response.",
        params: [.number("brightness", "Brightness", 0, -150, 150, ae: 1),
                 .number("contrast", "Contrast", 0, -100, 100, ae: 2),
                 .toggle("legacy", "Use Legacy", false, ae: 3)],
        stage: .pixels { ctx in
            let exposure = min(150, max(-150, ctx.num("brightness")))
            let contrast = min(100, max(-100, ctx.num("contrast")))
            if exposure == 0 && contrast == 0 { return ctx.input }
            return sourcePass(ctx, 1, SIMD4(Float(exposure), Float(contrast), ctx.effect.bool("legacy") ? 1 : 0, 0))
        })

    static let aeShadow = EffectDefinition(
        id: afterEffectsTypeID("ADBE Drop Shadow"), name: "Drop Shadow", category: .stylize, aeMatchNames: [],
        summary: "Offset and soften the original alpha, with optional shadow-only output.",
        params: [.color("color", "Shadow Color", .black, ae: 1),
                 .number("opacity", "Opacity", 50, 0, 100, unit: "%", ae: 2),
                 .angle("direction", "Direction", 135, ae: 3),
                 .number("distance", "Distance", 5, 0, 2000, unit: "px", ae: 4),
                 .number("softness", "Softness", 0, 0, 1000, unit: "px", ae: 5),
                 .toggle("only", "Shadow Only", false, ae: 6)],
        margin: { e, t in min(2000, max(0, e.number("distance", t))) + 1.5 * min(1000, max(0, e.number("softness", t))) },
        stage: .pixels { ctx in
            guard ctx.effect.imported?.support != .unavailable else { return ctx.input }
            let direction = ctx.num("direction").truncatingRemainder(dividingBy: 360) * .pi / 180
            let distance = min(2000, max(0, ctx.num("distance"))) * ctx.unit
            let radius = min(1000, max(0, ctx.num("softness"))) * ctx.unit * 0.5
            let softened = ctx.gpu.gaussian(ctx, input: ctx.input, sigma: radius)
            let offset = SIMD4<Float>(Float(sin(direction) * distance), Float(-cos(direction) * distance),
                                      Float(min(100, max(0, ctx.num("opacity"))) / 100), ctx.effect.bool("only") ? 1 : 0)
            return sourcePass(ctx, 2, offset, ctx.effect.color("color", ctx.time).simd, auxiliary: softened)
        })

    static let aeUnsharp = EffectDefinition(
        id: afterEffectsTypeID("ADBE Unsharp Mask2"), name: "Unsharp Mask", category: .blur, aeMatchNames: [],
        summary: "Restore contrast around edges above the source threshold.",
        params: [.number("amount", "Amount", 50, 0, 500, unit: "%", ae: 1),
                 .number("radius", "Radius", 1, 0, 250, unit: "px", ae: 2),
                 .number("threshold", "Threshold", 0, 0, 255, ae: 3),
                 .toggle("color", "Color Mode", false, ae: 4)],
        stage: .pixels { ctx in
            let amount = min(500, max(0, ctx.num("amount"))) / 100
            let radius = min(250, max(0, ctx.num("radius"))) * ctx.unit
            guard amount > 0, radius > 0 else { return ctx.input }
            let softened = ctx.gpu.gaussian(ctx, input: ctx.input, sigma: radius)
            return sourcePass(ctx, 3, SIMD4(Float(amount), Float(ctx.num("threshold") / 255),
                                           ctx.effect.bool("color") ? 1 : 0, 0), auxiliary: softened)
        })

    static let aeOptics = EffectDefinition(
        id: afterEffectsTypeID("ADBE Optics Compensation"), name: "Optics Compensation", category: .distort, aeMatchNames: [],
        summary: "Bend the source around its view center. Resize fits within the existing composition.",
        params: [.number("fov", "Field of View", 0, 0, 180, unit: "deg", ae: 1),
                 .toggle("reverse", "Reverse Lens Distortion", false, ae: 2),
                 .choice("orientation", "FOV Orientation", ["Horizontal", "Vertical", "Diagonal"], 0, ae: 3),
                 .point("center", "View Center", Vec2(0.5, 0.5), ae: 4),
                 .toggle("optimal", "Optimal Pixels", false, ae: 5),
                 .choice("resize", "Resize", ["Off", "Max 2X", "Max 4X", "Unlimited"], 0, ae: 6)],
        stage: .pixels { ctx in
            let half = min(179.8, max(0, ctx.num("fov"))) * Double.pi / 360
            guard half > 0.00001 else { return ctx.input }
            let center = ctx.effect.point("center", ctx.time)
            let shape = SIMD4<Float>(Float(half), Float(ctx.effect.choice("orientation")),
                                     ctx.effect.bool("reverse") ? 1 : 0, ctx.effect.bool("optimal") ? 1 : 0)
            return sourcePass(ctx, 4, shape, SIMD4(Float(center.x), Float(center.y), Float(ctx.effect.choice("resize")), 0))
        })
}
