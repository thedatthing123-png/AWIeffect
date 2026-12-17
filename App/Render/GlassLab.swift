import Foundation
import Metal

extension EffectRegistry {
    static let glassLab = [glassFissure, dovePrism, calciteDisplacer, axiconHalo, lensComa]
    static let glassLabKernels = ["fxGlassLabFissure", "fxGlassLabDove", "fxGlassLabCalcite",
                                  "fxGlassLabEmitters", "fxGlassLabAxicon", "fxGlassLabComa"]

    private static func glassPoint(_ ctx: EffectContext, _ key: String, rect: SIMD4<Float>) -> SIMD2<Float> {
        let v = ctx.effect.point(key, ctx.time)
        func coordinate(_ value: Double) -> Float { value.isFinite ? Float(min(100, max(-100, value))) : 0.5 }
        return SIMD2(rect.x + coordinate(v.x) * rect.z, rect.y + coordinate(v.y) * rect.w)
    }

    // c = unpadded layer rectangle, d.xy = optical center, d.w = original matte mix.
    private static func glassParams(_ ctx: EffectContext, centered: Bool = false) -> EffectParams? {
        let mix = ctx.num("mix")
        guard mix.isFinite, mix > 0 else { return nil }
        var p = EffectParams()
        p.c = layerRect(ctx)
        if let origin = ctx.layerPixelOrigin {
            p.c.x = Float(origin.x)
            p.c.y = Float(origin.y)
        }
        if centered {
            let center = glassPoint(ctx, "center", rect: p.c)
            p.d.x = center.x
            p.d.y = center.y
        }
        p.d.w = Float(min(1, mix / 100))
        return p
    }

    private static func glassOutput(_ ctx: EffectContext, _ name: String, _ params: EffectParams,
                                    filtered: MTLTexture? = nil) -> MTLTexture {
        let out = ctx.temp()
        var textures = [ctx.input, out]
        if let filtered { textures.append(filtered) }
        ctx.gpu.run(name, ctx.cb, textures: textures, params: params, grid: out)
        return out
    }

    static let glassFissure = EffectDefinition(
        id: "awi.glassFissure", name: "Glass Fissure", category: .distort, aeMatchNames: [],
        summary: "Draw a fault between two points. Bend the seam, slide the two faces past each other and grow the fracture along its path. The artwork stays intact.",
        params: [.point("start", "Start", Vec2(0.13, 0.07)),
                 .point("end", "End", Vec2(0.85, 0.94)),
                 .number("progress", "Growth", 100, 0, 100, unit: "%"),
                 .number("bend", "Bend", 12, -45, 45, unit: "%"),
                 .number("width", "Stress Band", 21, 1, 160, unit: "px"),
                 .number("spread", "Refraction", 9, -60, 60, unit: "px"),
                 .number("slip", "Face Slip", 7, -100, 100, unit: "px"),
                 .number("glint", "Edge Light", 65, 0, 100, unit: "%"),
                 .number("mix", "Mix", 100, 0, 100, unit: "%")],
        stage: .pixels { ctx in
            guard var p = glassParams(ctx), ctx.num("progress") > 0 else { return ctx.input }
            let start = glassPoint(ctx, "start", rect: p.c)
            let end = glassPoint(ctx, "end", rect: p.c)
            let delta = end - start
            let length = hypot(delta.x, delta.y)
            guard length > 0.001 else { return ctx.input }
            p.a = SIMD4(start.x, start.y, delta.x / length, delta.y / length)
            p.b = SIMD4(length, Float(ctx.num("bend") / 100), Float(ctx.num("progress") / 100),
                        Float(ctx.num("width") * ctx.unit))
            p.d.x = Float(ctx.num("spread") * ctx.unit)
            p.d.y = Float(ctx.num("slip") * ctx.unit)
            p.d.z = Float(ctx.num("glint") / 100)
            return glassOutput(ctx, "fxGlassLabFissure", p)
        })

    static let dovePrism = EffectDefinition(
        id: "awi.dovePrism", name: "Dove Prism", category: .distort, aeMatchNames: [],
        summary: "Turn an inverted image inside a cut prism. Rotate the prism by a quarter turn to rotate its image by half a turn. Feather the aperture for a seamless inset.",
        params: [.point("center", "Prism Center", Vec2(0.5, 0.5)),
                 .angle("angle", "Prism Angle", 22),
                 .number("length", "Aperture Length", 103, 8, 240, unit: "%"),
                 .number("width", "Aperture Width", 51, 4, 180, unit: "%"),
                 .number("cut", "Corner Cut", 34, 0, 95, unit: "%"),
                 .number("feather", "Edge Feather", 1.5, 0, 42, unit: "px"),
                 .number("mix", "Mix", 100, 0, 100, unit: "%")],
        stage: .pixels { ctx in
            guard var p = glassParams(ctx, centered: true) else { return ctx.input }
            let angle = ctx.num("angle").remainder(dividingBy: 180) * .pi / 180
            let unit = min(p.c.z, p.c.w) / 200
            p.a = SIMD4(Float(cos(angle)), Float(sin(angle)), Float(ctx.num("length")) * unit,
                        Float(ctx.num("width")) * unit)
            p.b = SIMD4(Float(ctx.num("cut") / 100), Float(ctx.num("feather") * ctx.unit), 0, 0)
            return glassOutput(ctx, "fxGlassLabDove", p)
        })

    static let calciteDisplacer = EffectDefinition(
        id: "awi.calciteDisplacer", name: "Calcite Displacer", category: .distort, aeMatchNames: [],
        summary: "Separate a crystal's two polarized images. Turn the analyzer to trade brightness between them. Add optical delay to separate their colors.",
        params: [.number("distance", "Beam Separation", 16, 0, 140, unit: "px"),
                 .angle("axis", "Walk-Off Direction", -15),
                 .angle("analyzer", "Analyzer Angle", 30),
                 .number("delay", "Optical Delay", 175, 0, 1200, unit: "nm"),
                 .number("mix", "Mix", 100, 0, 100, unit: "%")],
        stage: .pixels { ctx in
            guard var p = glassParams(ctx), ctx.num("distance") > 0 else { return ctx.input }
            let axis = ctx.num("axis").remainder(dividingBy: 360) * .pi / 180
            let separation = ctx.num("distance") * ctx.unit
            p.a = SIMD4(Float(cos(axis) * separation), Float(sin(axis) * separation), 0, 0)
            // Orthogonal linear inputs through a 45-degree retarder and a shared analyzer.
            let analyzer = cos(ctx.num("analyzer").remainder(dividingBy: 180) * .pi / 90)
            let phase = 2 * Double.pi * ctx.num("delay")
            func weight(_ nm: Double) -> Float { Float(0.5 * (1 - analyzer * cos(phase / nm))) }
            p.b = SIMD4(weight(630), weight(540), weight(460), 0)
            if p.b == .zero { return ctx.input }
            return glassOutput(ctx, "fxGlassLabCalcite", p)
        })

    static let axiconHalo = EffectDefinition(
        id: "awi.axiconHalo", name: "Axicon Halo", category: .stylize, aeMatchNames: [],
        summary: "Project a ring from every bright detail. Set the cone angle, then animate the screen distance to grow the rings. A low threshold lets broad light sources overlap.",
        params: [.number("angle", "Cone Base Angle", 14, 0, 24, unit: "\u{00B0}"),
                 .number("distance", "Screen Distance", 96, 0, 200, unit: "px"),
                 .number("width", "Ring Softness", 1.2, 0, 8, step: 0.1, unit: "px"),
                 .number("threshold", "Light Threshold", 46, 0, 100, unit: "%"),
                 .number("energy", "Ring Light", 180, 0, 500, unit: "%"),
                 .number("mix", "Mix", 100, 0, 100, unit: "%")],
        stage: .pixels { ctx in
            guard var p = glassParams(ctx), ctx.num("energy") > 0 else { return ctx.input }
            let cone = ctx.num("angle") * .pi / 180
            let deviation = asin(1.52 * sin(cone)) - cone
            let radius = ctx.num("distance") * ctx.unit * tan(deviation)
            guard radius.isFinite, radius > 0 else { return ctx.input }
            // Keep the circumference sampled densely enough for point emitters.
            // Threshold before the prefilter, otherwise small lamps disappear.
            let shrink = min(4, max(1, radius / 18))
            let w = max(1, Int(ceil(Double(ctx.width) / shrink)))
            let h = max(1, Int(ceil(Double(ctx.height) / shrink)))
            let light = ctx.pool.acquire(width: w, height: h)
            p.a = SIMD4(Float(radius), Float(ctx.num("threshold") / 100), Float(ctx.num("energy") / 100),
                        Float(min(1, radius)))
            p.b = SIMD4(Float(w) / Float(ctx.width), Float(h) / Float(ctx.height), 0, 0)
            ctx.gpu.run("fxGlassLabEmitters", ctx.cb, textures: [ctx.input, light], params: p, grid: light)
            let sigma = hypot(ctx.num("width") * ctx.unit, radius * 0.105) / shrink
            let filtered = ctx.gpu.gaussian(ctx, input: light, sigma: min(6, sigma), repeatEdges: true)
            return glassOutput(ctx, "fxGlassLabAxicon", p, filtered: filtered)
        })

    static let lensComa = EffectDefinition(
        id: "awi.lensComa", name: "Lens Coma", category: .blur, aeMatchNames: [],
        summary: "Pull off-axis detail into comet tails while the optical center stays sharp. Reverse the amount for inward tails. Stop down the pupil to shorten them.",
        params: [.point("center", "Optical Center", Vec2(0.5, 0.5)),
                 .number("amount", "Corner Tail", 23, -48, 48, unit: "px"),
                 .number("aperture", "Pupil Diameter", 94, 0, 100, unit: "%"),
                 .number("mix", "Mix", 100, 0, 100, unit: "%")],
        stage: .pixels { ctx in
            guard var p = glassParams(ctx, centered: true) else { return ctx.input }
            let pupil = ctx.num("aperture") / 100
            let tail = ctx.num("amount") * ctx.unit * pupil * pupil
            guard tail.isFinite, tail != 0 else { return ctx.input }
            p.a.x = Float(tail)
            let smooth = ctx.gpu.gaussian(ctx, input: ctx.input, sigma: min(4, max(0, abs(tail) * 0.058 - 0.3)),
                                          repeatEdges: true)
            return glassOutput(ctx, "fxGlassLabComa", p, filtered: smooth)
        })
}
