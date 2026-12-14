import Foundation
import Metal

extension EffectRegistry {
    static let cinematicEffects = [emberThorn, liquidLens, frameShear, shutterFold, deskCRT]

    private static let emberThorn = EffectDefinition(
        id: "awi.emberThorn", name: "Ember Thorn", category: .transition, aeMatchNames: [],
        summary: "A scorched edge grows branching thorns, leaving hot seams and drifting embers as it reveals the layer below.",
        params: [
            .number("progress", "Progress", 44, 0, 100, unit: "%"),
            .angle("angle", "Burn Direction", 8),
            .number("branches", "Branch Count", 8, 3, 18, step: 1),
            .number("reach", "Thorn Reach", 20, 4, 38, unit: "%"),
            .number("char", "Scorch Width", 60, 0, 100, unit: "%"),
            .number("heat", "Edge Heat", 85, 0, 150, unit: "%"),
            .number("sparks", "Embers", 55, 0, 100, unit: "%"),
            .color("tint", "Ember Color", RGBA(1, 0.29, 0.045)),
            .number("seed", "Seed", 12, 0, 999, step: 1)
        ],
        stage: .pixels { ctx in
            transitionPass("fxEmberThorn", ctx) { p, progress in
                let angle = ctx.num("angle") * .pi / 180
                let tint = ctx.effect.color("tint", ctx.time).simd
                p.b = SIMD4(Float(cos(angle)), Float(sin(angle)), progress, Float(ctx.num("reach") / 100))
                p.c = SIMD4(tint.x, tint.y, tint.z, tint.w * Float(ctx.num("heat") / 100))
                p.d = SIMD4(Float(ctx.num("branches").rounded()), Float(ctx.num("char") / 100), Float(ctx.num("sparks") / 100), Float(ctx.time.truncatingRemainder(dividingBy: 128)))
                p.i.x = UInt32(clamping: Int(ctx.num("seed").rounded()))
            }
        })

    private static let liquidLens = EffectDefinition(
        id: "awi.liquidLens", name: "Liquid Lens Reveal", category: .transition, aeMatchNames: [],
        summary: "A drop opens into a reveal. Its moving curved rim bends the picture and catches glints as it expands.",
        params: [
            .number("progress", "Progress", 38, 0, 100, unit: "%"),
            .point("center", "Drop Origin", Vec2(0.48, 0.51)),
            .number("thickness", "Rim Thickness", 11, 2, 26, unit: "%"),
            .number("refraction", "Refraction", 70, 0, 150, unit: "%"),
            .number("viscosity", "Viscosity", 54, 0, 100, unit: "%"),
            .number("glints", "Glints", 77, 0, 100, unit: "%"),
            .number("dispersion", "Dispersion", 18, 0, 100, unit: "%"),
            .angle("light", "Light Direction", -130),
            .color("tint", "Rim Tint", RGBA(0.65, 0.89, 0.93))
        ],
        stage: .pixels { ctx in
            transitionPass("fxLiquidLensReveal", ctx) { p, progress in
                let center = ctx.effect.point("center", ctx.time)
                let angle = ctx.num("light") * .pi / 180
                p.b = SIMD4(Float(center.x), Float(center.y), progress, Float(ctx.num("thickness") / 100))
                p.c = ctx.effect.color("tint", ctx.time).simd
                p.d = SIMD4(Float(ctx.num("refraction") / 100), Float(ctx.num("viscosity") / 100),
                             Float(ctx.num("glints") / 100), Float(ctx.num("dispersion") / 100))
                p.i.x = Float(cos(angle)).bitPattern
                p.i.y = Float(sin(angle)).bitPattern
            }
        })

    private static let frameShear = EffectDefinition(
        id: "awi.frameShear", name: "Frame Shear Reveal", category: .transition, aeMatchNames: [],
        summary: "Alternating strips of the frame tear loose and slide apart. Stagger the bands and dial in offset color registration.",
        params: [
            .number("progress", "Progress", 39, 0, 100, unit: "%"),
            .angle("angle", "Strip Direction", 0),
            .number("strips", "Strip Count", 8, 2, 24, step: 1),
            .number("spread", "Travel", 130, 100, 220, unit: "%"),
            .number("stagger", "Stagger", 65, 0, 100, unit: "%"),
            .number("stretch", "Stretch", 32, 0, 80, unit: "%"),
            .number("separation", "Color Registration", 25, 0, 100, unit: "%"),
            .number("seed", "Seed", 25, 0, 999, step: 1),
            .toggle("alternate", "Alternate Directions", true)
        ],
        stage: .pixels { ctx in
            transitionPass("fxFrameShearReveal", ctx) { p, progress in
                let angle = ctx.num("angle") * .pi / 180
                p.b = SIMD4(Float(cos(angle)), Float(sin(angle)), progress, Float(ctx.num("strips").rounded()))
                p.c = SIMD4(Float(ctx.num("spread") / 100), Float(ctx.num("stagger") / 100),
                             Float(ctx.num("stretch") / 100), Float(ctx.num("separation") / 100))
                p.i.x = UInt32(clamping: Int(ctx.num("seed").rounded()))
                p.i.y = ctx.effect.bool("alternate") ? 1 : 0
            }
        })

    private static let shutterFold = EffectDefinition(
        id: "awi.shutterFold", name: "Shutter Fold Reveal", category: .transition, aeMatchNames: [],
        summary: "Fold the frame into angled shutter slats with perspective, alternating hinges, and staggered timing.",
        params: [
            .number("progress", "Progress", 37, 0, 100, unit: "%"),
            .choice("orientation", "Orientation", ["Horizontal", "Vertical"], 0),
            .number("slats", "Slats", 7, 2, 24, step: 1),
            .number("stagger", "Stagger", 54, 0, 100, unit: "%"),
            .number("perspective", "Perspective", 47, 0, 100, unit: "%"),
            .number("shade", "Fold Shading", 77, 0, 100, unit: "%"),
            .toggle("reverse", "Reverse Order", false),
            .toggle("alternate", "Alternate Hinges", true)
        ],
        stage: .pixels { ctx in
            transitionPass("fxShutterFoldReveal", ctx) { p, progress in
                p.b = SIMD4(0, 0, progress, Float(ctx.num("slats").rounded()))
                p.c = SIMD4(Float(ctx.num("stagger") / 100), Float(ctx.num("perspective") * 0.008),
                             Float(ctx.num("shade") / 100), 0)
                p.i.x = UInt32(clamping: ctx.effect.choice("orientation"))
                p.i.y = ctx.effect.bool("reverse") ? 1 : 0
                p.i.z = ctx.effect.bool("alternate") ? 1 : 0
            }
        })

    private static let deskCRT = EffectDefinition(
        id: "awi.deskCRT", name: "Desk CRT Scene", category: .generate, aeMatchNames: [],
        summary: "Play the current layer on a curved CRT in a lit desk scene. Keyframe orbit, elevation and distance for a camera move.",
        params: [
            .number("orbit", "Camera Orbit", 24, -135, 135, unit: "°"),
            .number("elevation", "Camera Elevation", 14, 2, 65, unit: "°"),
            .number("distance", "Camera Distance", 4.8, 1.2, 13, step: 0.01),
            .number("fov", "Field of View", 39, 20, 75, unit: "°"),
            .angle("keyAngle", "Key Light Direction", -29),
            .number("key", "Key Intensity", 100, 0, 200, unit: "%"),
            .color("body", "Cabinet Color", RGBA(0.57, 0.54, 0.48)),
            .color("desk", "Desk Color", RGBA(0.32, 0.22, 0.16)),
            .number("screen", "Screen Brightness", 100, 0, 180, unit: "%"),
            .number("scan", "Scanlines", 14, 0, 100, unit: "%"),
            .number("reflection", "Glass Reflection", 30, 0, 100, unit: "%"),
            .number("power", "Screen Power", 100, 0, 100, unit: "%"),
            .choice("fit", "Screen Fit", ["Fit", "Fill"], 0),
            .choice("backdrop", "Backdrop", ["Room", "Transparent"], 0)
        ],
        stage: .pixels { ctx in
            var p = EffectParams()
            p.a = cinematicRect(ctx)
            let orbit = ctx.num("orbit") * .pi / 180
            let elevation = ctx.num("elevation") * .pi / 180
            let fov = ctx.num("fov") * .pi / 360
            p.b = SIMD4(Float(orbit), Float(elevation), Float(ctx.num("distance")), Float(tan(fov)))
            let cabinet = ctx.effect.color("body", ctx.time).simd
            let desk = ctx.effect.color("desk", ctx.time).simd
            p.c = SIMD4(cabinet.x, cabinet.y, cabinet.z, Float(ctx.num("key") / 100))
            p.d = SIMD4(desk.x, desk.y, desk.z, Float(ctx.num("keyAngle") * .pi / 180))
            p.i.x = Float(ctx.num("screen") / 100 * ctx.num("power") / 100).bitPattern
            p.i.y = Float(ctx.num("scan") / 100).bitPattern
            p.i.z = Float(ctx.num("reflection") / 100).bitPattern
            p.i.w = UInt32((ctx.effect.choice("backdrop") == 1 ? 1 : 0) | (ctx.effect.choice("fit") == 1 ? 2 : 0))
            return cinematicPass("fxDeskCRTScene", ctx, p)
        })

    private static func transitionPass(_ kernel: String, _ ctx: EffectContext,
                                       _ configure: (inout EffectParams, Float) -> Void) -> MTLTexture {
        let progress = Float(min(1, max(0, ctx.num("progress") / 100)))
        guard progress > 0 else { return ctx.input }
        var p = EffectParams()
        p.a = cinematicRect(ctx)
        configure(&p, progress)
        return cinematicPass(kernel, ctx, p)
    }

    private static func cinematicRect(_ ctx: EffectContext) -> SIMD4<Float> {
        var rect = layerRect(ctx)
        if let origin = ctx.layerPixelOrigin {
            rect.x = Float(origin.x)
            rect.y = Float(origin.y)
        }
        return rect
    }

    private static func cinematicPass(_ kernel: String, _ ctx: EffectContext, _ params: EffectParams) -> MTLTexture {
        let output = ctx.temp()
        ctx.gpu.run(kernel, ctx.cb, textures: [ctx.input, output], params: params, grid: output)
        return output
    }
}
