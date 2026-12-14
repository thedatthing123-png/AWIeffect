import Foundation
import Metal

extension EffectRegistry {
    static let deskCRT = EffectDefinition(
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
            p.a = layerRect(ctx)
            if let origin = ctx.layerPixelOrigin {
                p.a.x = Float(origin.x)
                p.a.y = Float(origin.y)
            }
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
            let output = ctx.temp()
            ctx.gpu.run("fxDeskCRTScene", ctx.cb, textures: [ctx.input, output], params: p, grid: output)
            return output
        })
}
