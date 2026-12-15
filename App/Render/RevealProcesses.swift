import Foundation
import Metal

extension EffectRegistry {
    static let revealProcesses = [impactGlass, inkPull, fogBank]

    private static func revealOutput(_ ctx: EffectContext, _ name: String, _ a: SIMD4<Float>, _ b: SIMD4<Float>) -> MTLTexture {
        if ctx.num("progress") <= 0 { return ctx.input }
        var p = EffectParams()
        p.a = a
        p.b = b
        p.c = layerRect(ctx)
        p.d.x = Float(ctx.num("progress") / 100)
        let out = ctx.temp()
        ctx.gpu.run(name, ctx.cb, textures: [ctx.input, out], params: p, grid: out)
        return out
    }

    static func glassControlVisible(_ key: String, in e: EffectInstance) -> Bool {
        if !e.bool("pieces") {
            switch key {
            case "holdGlass", "fork", "tumble", "gravity", "gauge", "lens", "keyAngle", "shine": return false
            default: return true
            }
        }
        return !e.bool("holdGlass") || !["slip", "gravity", "tumble", "gauge"].contains(key)
    }

    static let impactGlass = EffectDefinition(
        id: "awi.impactGlass", name: "Impact Glass", category: .transition, aeMatchNames: [],
        summary: "Crack a pane at the impact point. The cracks race ahead of the opening, then the glass slips outward to uncover the layer below.",
        params: [.number("progress", "Progress", 42, 0, 100, unit: "%"),
                 .point("origin", "Impact Point", Vec2(0.5, 0.5)),
                 .number("spokes", "Primary Cracks", 14, 4, 48, step: 1),
                 .number("rings", "Fracture Bands", 6, 2, 18, step: 1),
                 .number("slip", "Glass Slip", 34, 0, 150, unit: "px"),
                 .number("edge", "Edge Glint", 67, 0, 100, unit: "%"),
                 .number("seed", "Pattern Seed", 17, 0, 999, step: 1),
                 .toggle("pieces", "Individual Shards", true),
                 .toggle("holdGlass", "Crack Only", false),
                 .number("fork", "Branching", 52, 0, 100, unit: "%"),
                 .number("tumble", "Tumble", 118, 0, 360, unit: "°"),
                 .number("gravity", "Drop", 110, -500, 1000, unit: "px"),
                 .number("gauge", "Thickness", 2.8, 0, 24, step: 0.1, unit: "px"),
                 .number("lens", "Facet Refraction", 4, 0, 30, step: 0.1, unit: "px"),
                 .angle("keyAngle", "Light Angle", -54),
                 .color("shine", "Reflection", RGBA(hex: 0xC5E6FF))],
        stage: .pixels { ctx in
            // Preserve the original radial transition in already saved stacks.
            if ctx.effect.bool("pieces"), let out = GlassRenderer.shared.render(ctx) { return out }
            let o = ctx.effect.point("origin", ctx.time)
            return revealOutput(ctx, "fxImpactGlass",
                SIMD4(Float(o.x), Float(o.y), Float(ctx.num("spokes").rounded()), Float(ctx.num("rings").rounded())),
                SIMD4(Float(ctx.num("slip") * ctx.unit), Float(ctx.num("edge") / 100), Float(ctx.num("seed")), 0))
        })

    static let inkPull = EffectDefinition(
        id: "awi.inkPull", name: "Ink Pull", category: .transition, aeMatchNames: [],
        summary: "Pull printed detail into a moving ribbon. Dark ink clings to the leading edge while the paper clears to the layer below.",
        params: [.number("progress", "Progress", 48, 0, 100, unit: "%"),
                 .angle("axis", "Pull Direction", -15),
                 .number("width", "Contact Width", 22, 2, 55, unit: "%"),
                 .number("drag", "Pull Length", 54, 0, 300, unit: "px"),
                 .number("hold", "Dark Ink Hold", 65, 0, 100, unit: "%"),
                 .number("split", "Plate Separation", 4, 0, 30, unit: "px"),
                 .number("release", "Release Curve", 1.6, 0.3, 5, step: 0.05)],
        stage: .pixels { ctx in
            let angle = ctx.num("axis") * .pi / 180
            return revealOutput(ctx, "fxInkPull",
                SIMD4(Float(cos(angle)), Float(sin(angle)), Float(ctx.num("width") / 100), Float(ctx.num("drag") * ctx.unit)),
                SIMD4(Float(ctx.num("hold") / 100), Float(ctx.num("split") * ctx.unit), Float(ctx.num("release")), 0))
        })

    static let fogBank = EffectDefinition(
        id: "awi.fogBank", name: "Fog Bank", category: .transition, aeMatchNames: [],
        summary: "Clear distant areas first through a bank of backlit mist. Choose a depth layer with white near the camera, or use the built-in vertical slope.",
        params: [.number("progress", "Progress", 45, 0, 100, unit: "%"),
                 .toggle("invert", "Reverse Depth", false),
                 .number("bank", "Bank Thickness", 32, 3, 95, unit: "%"),
                 .number("density", "Mist Density", 72, 0, 100, unit: "%"),
                 .color("mist", "Mist", RGBA(hex: 0xAABAD6)),
                 .color("sun", "Backlight", RGBA(hex: 0xFFDEB5)),
                 .angle("angle", "Light Direction", -53),
                 .number("length", "Shadow Reach", 64, 0, 350, unit: "px")],
        stage: .pixels { ctx in
            if ctx.num("progress") <= 0 { return ctx.input }
            var p = EffectParams()
            let angle = ctx.num("angle") * .pi / 180
            p.a = SIMD4(Float(ctx.num("progress") / 100), Float(ctx.num("bank") / 100),
                        Float(ctx.num("density") / 100), Float(ctx.num("length") * ctx.unit))
            p.b = ctx.effect.color("mist", ctx.time).simd
            p.c = ctx.effect.color("sun", ctx.time).simd
            p.d = layerRect(ctx)
            p.i.x = ctx.effect.bool("invert") ? 1 : 0
            p.i.y = ctx.reference == nil ? 0 : 1
            p.i.z = Float(cos(angle)).bitPattern
            p.i.w = Float(sin(angle)).bitPattern
            let out = ctx.temp()
            ctx.gpu.run("fxFogBank", ctx.cb, textures: [ctx.input, out, ctx.reference ?? ctx.input], params: p, grid: out)
            return out
        })
}
