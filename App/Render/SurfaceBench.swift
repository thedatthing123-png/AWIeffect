import Foundation
import Metal

extension EffectRegistry {
    static let surfaceBench = [jacquardWeave, guilloche, waxDiffusion, rakingShadows, pigmentGlaze]
    static let surfaceBenchKernels = [
        "fxSurfaceBenchWeave", "fxSurfaceBenchGuilloche", "fxSurfaceBenchLinear",
        "fxSurfaceBenchWax", "fxSurfaceBenchRake", "fxSurfaceBenchGlaze"
    ]

    private static let surfaceMix = ParamDef.number("mix", "Mix", 100, 0, 100, unit: "%")

    private static func surfaceParams(_ ctx: EffectContext) -> EffectParams {
        var p = EffectParams()
        p.c = layerRect(ctx)
        if let origin = ctx.layerPixelOrigin {
            p.c.x = Float(origin.x)
            p.c.y = Float(origin.y)
        }
        p.d.w = Float(ctx.num("mix") / 100)
        return p
    }

    private static func surfaceAxis(_ degrees: Double) -> SIMD2<Float> {
        let angle = degrees.truncatingRemainder(dividingBy: 360) * Double.pi / 180
        return SIMD2(Float(cos(angle)), Float(sin(angle)))
    }

    private static func surfacePass(_ ctx: EffectContext, _ kernel: String,
                                    _ p: EffectParams) -> MTLTexture {
        guard p.d.w > 0 else { return ctx.input }
        let out = ctx.temp()
        ctx.gpu.run(kernel, ctx.cb, textures: [ctx.input, out], params: p, grid: out)
        return out
    }

    static let jacquardWeave = EffectDefinition(
        id: "awi.jacquardWeave", name: "Jacquard Weave", category: .stylize, aeMatchNames: [],
        summary: "Weave the image with two thread colors. Bright and dark regions reverse the fabric face. Turn the light to shift the sheen between the crossing yarns.",
        params: [
            .choice("draft", "Weave", ["Plain", "Twill", "Satin"], 2),
            .number("pitch", "Yarn Spacing", 7, 1, 64, step: 0.1, unit: "px"),
            .angle("axis", "Fabric Angle", 7),
            .color("warp", "Warp", RGBA(hex: 0xFFE3AB)),
            .color("weft", "Weft", RGBA(hex: 0x4662A3)),
            .number("source", "Source Color", 42, 0, 100, unit: "%"),
            .angle("light", "Light Angle", 32),
            .number("sheen", "Sheen", 60, 0, 100, unit: "%"), surfaceMix
        ], stage: .pixels { ctx in
            guard ctx.num("mix") > 0 else { return ctx.input }
            var p = surfaceParams(ctx)
            let axis = surfaceAxis(ctx.num("axis"))
            let light = surfaceAxis(ctx.num("light").truncatingRemainder(dividingBy: 360)
                                  - ctx.num("axis").truncatingRemainder(dividingBy: 360))
            p.a = SIMD4(axis.x, axis.y, Float(max(0.1, ctx.num("pitch") * ctx.unit)), Float(ctx.num("source") / 100))
            p.b = SIMD4(light.x, light.y, Float(ctx.num("sheen") / 100), 0)
            p.i.x = UInt32(min(2, max(0, ctx.effect.choice("draft"))))
            let dyes = [ctx.effect.color("warp", ctx.time).simd, ctx.effect.color("weft", ctx.time).simd]
            let out = ctx.temp()
            ctx.gpu.run("fxSurfaceBenchWeave", ctx.cb, textures: [ctx.input, out], params: p, extra: dyes, grid: out)
            return out
        })

    static let guilloche = EffectDefinition(
        id: "awi.guilloche", name: "Guilloché", category: .stylize, aeMatchNames: [],
        summary: "Engrave a rose-engine pattern into the image. Set the spindle center and lobe count, then rotate the light across the grooves. Twist winds the rosette outward.",
        params: [
            .point("center", "Spindle", Vec2(0.5, 0.5)),
            .number("pitch", "Groove Spacing", 10, 1, 80, step: 0.1, unit: "px"),
            .number("lobes", "Lobes", 9, 1, 36, step: 1),
            .number("swing", "Rosette Swing", 76, 0, 200, unit: "%"),
            .number("twist", "Twist", 0.6, -4, 4, step: 0.01, unit: "turns"),
            .angle("azimuth", "Light Angle", -36),
            .number("cut", "Cut Depth", 75, 0, 100, unit: "%"), surfaceMix
        ], stage: .pixels { ctx in
            guard ctx.num("cut") > 0 else { return ctx.input }
            var p = surfaceParams(ctx)
            let center = ctx.effect.point("center", ctx.time)
            func safe(_ x: Double) -> Float { x.isFinite ? Float(min(8, max(-8, x))) : 0.5 }
            let light = surfaceAxis(ctx.num("azimuth"))
            p.a = SIMD4(p.c.x + safe(center.x) * p.c.z, p.c.y + safe(center.y) * p.c.w,
                        Float(max(0.1, ctx.num("pitch") * ctx.unit)), Float(ctx.num("lobes").rounded()))
            p.b = SIMD4(Float(ctx.num("swing") / 100),
                        Float(4 * Double.pi * ctx.num("twist")) / max(1, min(p.c.z, p.c.w)), light.x, light.y)
            p.d.x = Float(ctx.num("cut") / 100)
            return surfacePass(ctx, "fxSurfaceBenchGuilloche", p)
        })

    // Bound the diffusion working set and keep the original full-resolution
    // coverage for the resolve. A partial last cell is divided by its own area.
    static func surfaceDiffusionStride(_ width: Int, _ height: Int) -> Int {
        var scale = 1
        while scale < 8 {
            let w = (width + scale - 1) / scale, h = (height + scale - 1) / scale
            if w * h <= 2_250_000 { break }
            scale *= 2
        }
        return scale
    }

    static let waxDiffusion = EffectDefinition(
        id: "awi.waxDiffusion", name: "Wax Diffusion", category: .stylize, aeMatchNames: [],
        summary: "Scatter light through a translucent surface. Warmth sends red farther than blue. Detail restores the unscattered image. The silhouette stays sharp.",
        params: [
            .number("radius", "Scatter Radius", 16, 0, 120, step: 0.1, unit: "px"),
            .number("warmth", "Warmth", 85, 0, 100, unit: "%"),
            .number("detail", "Detail", 12, 0, 100, unit: "%"), surfaceMix
        ], stage: .pixels { ctx in
            let sigma = ctx.num("radius") * ctx.unit
            guard sigma > 0.05, ctx.num("mix") > 0, ctx.num("detail") < 100 else { return ctx.input }
            var p = surfaceParams(ctx)
            let stride = surfaceDiffusionStride(ctx.width, ctx.height)
            let w = (ctx.width + stride - 1) / stride, h = (ctx.height + stride - 1) / stride
            let sigmaCells = sigma / Double(stride)
            p.i.x = UInt32(stride)
            p.a.x = Float(ctx.num("warmth") / 100)
            p.d.w *= Float(1 - ctx.num("detail") / 100)
            if stride > 1 { p.d.w *= Float(min(1, sigmaCells)) }
            let out = ctx.temp()
            let mark = ctx.pool.beginEncodingScope()
            defer { ctx.pool.recycleScratch(since: mark) { _ in false } }
            let linear = ctx.pool.acquire(width: w, height: h)
            guard !ctx.pool.allocationFailed else { return ctx.input }
            ctx.gpu.run("fxSurfaceBenchLinear", ctx.cb, textures: [ctx.input, linear], params: p, grid: linear)
            let near = ctx.gpu.gaussian(ctx, input: linear, sigma: sigmaCells * 0.22)
            ctx.pool.recycleScratch(since: mark) { $0 === linear || $0 === near }
            let far = ctx.gpu.gaussian(ctx, input: linear, sigma: sigmaCells)
            guard !ctx.pool.allocationFailed else { return ctx.input }
            ctx.gpu.run("fxSurfaceBenchWax", ctx.cb, textures: [ctx.input, out, near, far], params: p, grid: out)
            return out
        })

    static let rakingShadows = EffectDefinition(
        id: "awi.rakingShadows", name: "Raking Shadows", category: .stylize, aeMatchNames: [],
        summary: "Treat the source as raised relief and cast shadows across neighboring pixels. Lower Elevation to lengthen shadows. Raise Light Size to soften the horizon.",
        params: [
            .choice("height", "Raised Areas", ["Light", "Dark", "Alpha"], 0),
            .angle("angle", "Light Angle", -38),
            .number("elevation", "Elevation", 24, 5, 85, step: 0.1, unit: "°"),
            .number("relief", "Relief Height", 14, 0, 96, step: 0.1, unit: "px"),
            .number("size", "Light Size", 6, 0.1, 25, step: 0.1, unit: "°"),
            .number("density", "Shadow Density", 72, 0, 100, unit: "%"),
            .choice("quality", "Sampling", ["Standard", "Fine"], 0), surfaceMix
        ], stage: .pixels { ctx in
            guard ctx.num("relief") > 0, ctx.num("density") > 0 else { return ctx.input }
            var p = surfaceParams(ctx)
            let light = surfaceAxis(ctx.num("angle"))
            let altitude = ctx.num("elevation")
            let halfAngle = min(ctx.num("size") * 0.5, altitude * 0.9, (90 - altitude) * 0.9)
            let low = tan((altitude - halfAngle) * .pi / 180)
            let high = tan((altitude + halfAngle) * .pi / 180)
            let relief = ctx.num("relief") * ctx.unit
            p.a = SIMD4(light.x, light.y, Float(relief), Float(min(256, relief / low)))
            p.b = SIMD4(Float(low), Float(high), Float(ctx.num("density") / 100), 0)
            p.i.x = UInt32(min(2, max(0, ctx.effect.choice("height"))))
            p.i.y = ctx.effect.choice("quality") == 1 ? 64 : 28
            return surfacePass(ctx, "fxSurfaceBenchRake", p)
        })

    // Treat the two chosen swatches as opaque reflectance, with a shared
    // scattering coefficient. Convert to absorption / scattering per channel.
    static func surfacePigmentRatio(_ component: Double) -> Float {
        let x = component.isFinite ? min(1, max(0, component)) : 0
        let r = max(0.003, x <= 0.04045 ? x / 12.92 : pow((x + 0.055) / 1.055, 2.4))
        return Float((1 - r) * (1 - r) / (2 * r))
    }

    static let pigmentGlaze = EffectDefinition(
        id: "awi.pigmentGlaze", name: "Pigment Glaze", category: .color, aeMatchNames: [],
        summary: "Lay translucent pigment over the original image. Source brightness selects the pigment mixture. Thickness changes how much light reaches the surface below.",
        params: [
            .color("dark", "Shadow Pigment", RGBA(hex: 0x344F97)),
            .color("light", "Light Pigment", RGBA(hex: 0xFFD492)),
            .number("balance", "Pigment Balance", 0, -100, 100, unit: "%"),
            .number("thickness", "Thickness", 62, 0, 300, step: 0.1, unit: "%"),
            .choice("mask", "Deposit", ["Even", "Shadows", "Highlights"], 0), surfaceMix
        ], stage: .pixels { ctx in
            guard ctx.num("thickness") > 0 else { return ctx.input }
            func pigment(_ key: String) -> SIMD4<Float> {
                let c = ctx.effect.color(key, ctx.time)
                return SIMD4(surfacePigmentRatio(c.r), surfacePigmentRatio(c.g),
                             surfacePigmentRatio(c.b), Float(c.a))
            }
            var p = surfaceParams(ctx)
            p.a = pigment("dark")
            p.b = pigment("light")
            p.d.x = Float(ctx.num("balance") / 100)
            p.d.y = Float(ctx.num("thickness") / 100)
            p.i.x = UInt32(min(2, max(0, ctx.effect.choice("mask"))))
            return surfacePass(ctx, "fxSurfaceBenchGlaze", p)
        })

    static func surfaceBenchPreview(_ input: EffectInstance) -> Project? {
        guard surfaceBench.contains(where: { $0.id == input.typeID }) else { return nil }
        var p = Project.new(name: "Surface", width: 360, height: 360, fps: 30, duration: 2,
                            background: RGBA(hex: 0x101B2C))
        var fx = input
        var shot: Layer
        switch input.typeID {
        case guilloche.id:
            shot = p.makeLayer(name: "Dial", content: .shape(.ellipse), size: Vec2(322, 322))
            shot.fill = Animated(RGBA(hex: 0x327F87))
            fx.params["pitch"] = .number(Animated(16))
        case rakingShadows.id:
            var relief = Project.new(name: "Raised type", width: 360, height: 360, fps: 30, duration: 2)
            var stock = relief.makeLayer(name: "Stock", content: .solid, size: Vec2(360, 360))
            stock.fill = Animated(RGBA(hex: 0xB18055))
            relief.layers = [stock]
            for (word, y) in [("HIGH", 124.0), ("RISE", 236.0)] {
                var layer = relief.makeLayer(name: word, content: .text, size: Vec2(354, 168))
                layer.transform.position = Animated(Vec2(180, y))
                var face = TextData(string: word, fontName: "HelveticaNeue-CondensedBlack", fontSize: 128)
                face.fill = Animated(RGBA(hex: 0xFFF0B7))
                layer.text = face
                relief.layers.insert(layer, at: 0)
            }
            p.precomps = [relief]
            shot = p.makeLayer(name: "Letterpress", content: .precomp(id: relief.id), size: Vec2(360, 360))
            fx.params["relief"] = .number(Animated(26))
        default:
            shot = p.makeLayer(name: "Portrait", content: .image(fileName: "preview", pixelWidth: 720,
                                                                  pixelHeight: 720), size: Vec2(720, 720))
            shot.transform.scale = Animated(Vec2(50, 50))
            if input.typeID == jacquardWeave.id {
                fx.params["pitch"] = .number(Animated(21))
                fx.params["sheen"] = .number(Animated(92))
            }
        }
        shot.effects = [fx]
        p.layers = [shot]
        return p
    }
}
