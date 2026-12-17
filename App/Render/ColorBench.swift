import Foundation
import Metal

extension EffectRegistry {
    static let colorBench = [photographicTone, bradfordBalance, hueHarmony, gamutShoulder,
                             negativePrint, exposureZone, chromaRepair]
    static let colorBenchKernels = ["fxColorBenchTone", "fxColorBenchAdapt", "fxColorBenchHarmony",
                                    "fxColorBenchGamut", "fxColorBenchNegative", "fxColorBenchZone",
                                    "fxColorBenchChroma"]

    private static let benchRGB = ParamDef.choice("input", "Input RGB", ["sRGB", "Linear"], 0)
    private static let benchAmount = ParamDef.number("amount", "Amount", 100, 0, 100, unit: "%")

    private static func gradeBench(_ ctx: EffectContext, _ name: String, _ settings: EffectParams) -> MTLTexture {
        let amount = ctx.num("amount")
        guard amount > 0 else { return ctx.input }
        var p = settings
        p.d.w = Float(amount / 100)
        p.i.x = ctx.effect.choice("input") == 1 ? 1 : 0
        let output = ctx.temp()
        ctx.gpu.run(name, ctx.cb, textures: [ctx.input, output], params: p, grid: output)
        return output
    }

    // Picker swatches are always sRGB even when the texture holds linear values.
    private static func benchSwatch(_ c: RGBA) -> SIMD3<Double> {
        func linear(_ v: Double) -> Double {
            let x = v.isFinite ? min(1, max(0, v)) : 0
            return x <= 0.04045 ? x / 12.92 : pow((x + 0.055) / 1.055, 2.4)
        }
        return SIMD3(linear(c.r), linear(c.g), linear(c.b))
    }

    static let photographicTone = EffectDefinition(
        id: "awi.photographicTone", name: "Photographic Tone Map", category: .color, aeMatchNames: [],
        summary: "Map scene highlights into a print range. Set exposure first, then choose the linear white point. Link colors to keep RGB ratios through the shoulder.",
        params: [benchRGB, .number("key", "Exposure", 0, -4, 4, step: 0.05, unit: "EV"),
                 .number("white", "White Point", 3, 1, 8, step: 0.05),
                 .number("link", "Color Linking", 65, 0, 100, unit: "%"), benchAmount],
        stage: .pixels { ctx in
            let white = ctx.num("white"), key = ctx.num("key")
            guard white != 1 || key != 0 else { return ctx.input }
            var p = EffectParams()
            p.a = SIMD4(Float(exp2(key)), Float(1 / (white * white)), Float(ctx.num("link") / 100), 0)
            return gradeBench(ctx, "fxColorBenchTone", p)
        })

    // Linear sRGB to XYZ D65 followed by Bradford. Normalize both whites to Y = 1.
    private static func benchCones(_ c: RGBA) -> SIMD3<Double>? {
        let rgb = benchSwatch(c)
        let y = 0.212639006 * rgb.x + 0.715168679 * rgb.y + 0.072192315 * rgb.z
        guard y > 1e-6 else { return nil }
        let l = 0.422658041 * rgb.x + 0.491356640 * rgb.y + 0.027364497 * rgb.z
        let m = 0.055690800 * rgb.x + 0.961556209 * rgb.y + 0.023189375 * rgb.z
        let s = 0.021379241 * rgb.x + 0.087643922 * rgb.y + 0.980743433 * rgb.z
        return SIMD3(l, m, s) / y
    }

    static let bradfordBalance = EffectDefinition(
        id: "awi.bradfordBalance", name: "Bradford White Balance", category: .color, aeMatchNames: [],
        summary: "Sample a surface that should be neutral under the original light. Adapt its color toward the target white. Use Preserve Luminance to protect exposure.",
        params: [benchRGB, .color("source", "Source Neutral", RGBA(0.94, 0.78, 0.60)),
                 .color("target", "Target Neutral", RGBA(0.8, 0.8, 0.8)),
                 .number("adapt", "Adaptation", 100, 0, 150, unit: "%"),
                 .toggle("preserve", "Preserve Luminance", true), benchAmount],
        stage: .pixels { ctx in
            let adapt = ctx.num("adapt") / 100
            guard adapt > 0, let src = benchCones(ctx.effect.color("source", ctx.time)),
                  let dst = benchCones(ctx.effect.color("target", ctx.time)), src != dst else { return ctx.input }
            let ratio = dst / src
            var p = EffectParams()
            p.a = SIMD4(Float(pow(ratio.x, adapt)), Float(pow(ratio.y, adapt)),
                        Float(pow(ratio.z, adapt)), ctx.effect.bool("preserve") ? 1 : 0)
            return gradeBench(ctx, "fxColorBenchAdapt", p)
        })

    static let hueHarmony = EffectDefinition(
        id: "awi.hueHarmony", name: "Perceptual Hue Harmony", category: .color, aeMatchNames: [],
        summary: "Draw hues toward a rotating palette in OKLab. Keep neutral tones stable and roll saturated colors back inside the available RGB range.",
        params: [benchRGB, .choice("order", "Harmony", ["Complementary", "Triad", "Square"], 1),
                 .angle("axis", "Palette Axis", 22), .number("pull", "Attraction", 90, 0, 100, unit: "%"),
                 .number("chroma", "Chroma", 90, 0, 160, unit: "%"), benchAmount],
        stage: .pixels { ctx in
            let pull = ctx.num("pull"), chroma = ctx.num("chroma")
            guard pull > 0 || chroma != 100 else { return ctx.input }
            var p = EffectParams()
            let order = min(2, max(0, ctx.effect.choice("order"))) + 2
            p.a = SIMD4(Float(ctx.num("axis") * .pi / 180), Float(order), Float(pull / 100), Float(chroma / 100))
            return gradeBench(ctx, "fxColorBenchHarmony", p)
        })

    static let gamutShoulder = EffectDefinition(
        id: "awi.gamutShoulder", name: "Gamut Shoulder", category: .color, aeMatchNames: [],
        summary: "Compress the most saturated RGB excursions, including negative channels. Set the maximum spread as a fraction of peak RGB and choose where compression begins.",
        params: [benchRGB, .number("ceiling", "Maximum Spread", 98, 40, 100, unit: "%"),
                 .number("threshold", "Knee Start", 62, 0, 98, unit: "%"),
                 .toggle("preserve", "Preserve Luminance", true), benchAmount],
        stage: .pixels { ctx in
            let limit = ctx.num("ceiling") / 100
            var p = EffectParams()
            p.a = SIMD4(Float(limit), Float(limit * ctx.num("threshold") / 100),
                        ctx.effect.bool("preserve") ? 1 : 0, 0)
            return gradeBench(ctx, "fxColorBenchGamut", p)
        })

    static let negativePrint = EffectDefinition(
        id: "awi.negativePrint", name: "Negative Print", category: .color, aeMatchNames: [],
        summary: "Develop a scanned negative using an unexposed film border as the base color. Set black density, then adjust the density range and print contrast.",
        params: [benchRGB, .choice("direction", "Process", ["Scan to Print", "Print to Scan"], 0),
                 .color("base", "Film Base", RGBA(0.95, 0.68, 0.42)),
                 .number("fog", "Black Density", 0.02, -0.1, 0.25, step: 0.005),
                 .number("density", "Density Range", 1.6, 0.3, 3, step: 0.01),
                 .number("gamma", "Print Gamma", 1.35, 0.5, 2.8, step: 0.01), benchAmount],
        stage: .pixels { ctx in
            let base = benchSwatch(ctx.effect.color("base", ctx.time))
            var p = EffectParams()
            p.a = SIMD4(Float(max(0.0001, base.x)), Float(max(0.0001, base.y)), Float(max(0.0001, base.z)), 0)
            p.b = SIMD4(Float(ctx.num("fog")), Float(ctx.num("density")), Float(ctx.num("gamma")), 0)
            p.i.y = ctx.effect.choice("direction") == 1 ? 1 : 0
            return gradeBench(ctx, "fxColorBenchNegative", p)
        })

    static let exposureZone = EffectDefinition(
        id: "awi.exposureZone", name: "Exposure Zone", category: .color, aeMatchNames: [],
        summary: "Isolate a soft band of exposure around 18% gray. Inspect the selection, then lift or darken it in stops while retaining color ratios.",
        params: [benchRGB, .number("center", "Zone Center", 0, -7, 4, step: 0.05, unit: "EV"),
                 .number("width", "Zone Half Width", 2.5, 0.5, 6, step: 0.05, unit: "EV"),
                 .number("adjust", "Exposure", 1, -2, 2, step: 0.05, unit: "EV"),
                 .choice("mode", "Output", ["Grade", "Inspect Weight"], 0), benchAmount],
        stage: .pixels { ctx in
            let inspect = ctx.effect.choice("mode") == 1
            guard inspect || ctx.num("adjust") != 0 else { return ctx.input }
            var p = EffectParams()
            p.a = SIMD4(Float(ctx.num("center")), Float(ctx.num("width")), Float(ctx.num("adjust")), inspect ? 1 : 0)
            return gradeBench(ctx, "fxColorBenchZone", p)
        })

    static let chromaRepair = EffectDefinition(
        id: "awi.chromaRepair", name: "Chroma Repair", category: .color, aeMatchNames: [],
        summary: "Smooth color speckles while keeping each pixel's original luminance and alpha. Reduce Luma Tolerance to stop color crossing a strong brightness edge.",
        params: [benchRGB, .number("radius", "Radius", 3, 1, 8, step: 0.1, unit: "px"),
                 .number("tolerance", "Luma Tolerance", 35, 5, 100, unit: "%"), benchAmount],
        stage: .pixels { ctx in
            guard ctx.unit.isFinite, ctx.unit > 0 else { return ctx.input }
            var p = EffectParams()
            p.a = SIMD4(Float(min(32, ctx.num("radius") * ctx.unit)), Float(ctx.num("tolerance") / 100), 0, 0)
            return gradeBench(ctx, "fxColorBenchChroma", p)
        })

    static func colorBenchPreview(_ candidate: EffectInstance) -> Project? {
        let negative = candidate.typeID == negativePrint.id
        guard negative || candidate.typeID == chromaRepair.id else { return nil }
        var project = Project.new(name: "Color bench", width: 360, height: 360, fps: 30, duration: 2)
        var grade = project.makeLayer(name: "Grade", content: .adjustment, size: Vec2(360, 360))
        grade.effects = [candidate]
        var plate = project.makeLayer(name: "Plate", content: .image(fileName: "preview", pixelWidth: 720,
                                                                    pixelHeight: 720), size: Vec2(720, 720))
        plate.transform.scale = Animated(Vec2(50, 50))
        if negative {
            var scan = negativePrint.makeInstance()
            scan.params["direction"] = .choice(1)
            plate.effects = [scan]
        } else {
            var noise = grain.makeInstance()
            noise.params["amount"] = .number(Animated(60))
            noise.params["color"] = .toggle(true)
            noise.params["size"] = .number(Animated(2.0))
            plate.effects = [noise]
        }
        project.layers = [grade, plate]
        return project
    }
}
