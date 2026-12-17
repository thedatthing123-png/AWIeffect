import Foundation
import Metal

extension EffectRegistry {
    static let printBench = [processProof, colorTrap, whiteUnderbase, inkCenterline, reliefPlot, flowBrush, spotPalette]
    static let printBenchKernels = ["fxPBProcess", "fxPBTrap", "fxPBUnderbase", "fxPBCenterline",
                                    "fxPBProfile", "fxPBTensor", "fxPBFlow", "fxPBSpot"]
    private static let printBenchMix = ParamDef.number("mix", "Mix", 100, 0, 100, unit: "%")

    private static func printSetup(_ ctx: EffectContext) -> EffectParams? {
        guard ctx.num("mix") > 0, ctx.unit.isFinite, ctx.unit > 0 else { return nil }
        var p = EffectParams()
        p.c = layerRect(ctx)
        if let origin = ctx.layerPixelOrigin {
            p.c.x = Float(origin.x)
            p.c.y = Float(origin.y)
        }
        guard p.c.x.isFinite, p.c.y.isFinite, p.c.z.isFinite, p.c.w.isFinite else { return nil }
        p.d.w = Float(ctx.num("mix") / 100)
        return p
    }

    private static func printRun(_ ctx: EffectContext, _ kernel: String, _ p: EffectParams,
                                 inks: [SIMD4<Float>]? = nil) -> MTLTexture {
        let out = ctx.temp()
        if let inks {
            ctx.gpu.run(kernel, ctx.cb, textures: [ctx.input, out], params: p, extra: inks, grid: out)
        } else {
            ctx.gpu.run(kernel, ctx.cb, textures: [ctx.input, out], params: p, grid: out)
        }
        return out
    }

    static let processProof = EffectDefinition(
        id: "awi.processProof", name: "Process Proof", category: .stylize, aeMatchNames: [],
        summary: "Model four process inks with a total ink limit. Adjust black generation and midtone dot gain. Inspect the individual separations or mark areas over the chosen limit.",
        params: [.number("black", "Black Generation", 55, 0, 100, unit: "%"),
                 .number("limit", "Total Ink Limit", 205, 100, 350, unit: "%"),
                 .number("gain", "Midtone Dot Gain", 14, 0, 24, step: 0.5, unit: "%"),
                 .choice("output", "Output", ["Proof", "Cyan", "Magenta", "Yellow", "Black", "Ink Load", "Over Limit"], 0),
                 printBenchMix],
        stage: .pixels { ctx in
            guard var p = printSetup(ctx) else { return ctx.input }
            p.a = SIMD4(Float(ctx.num("black") / 100), Float(ctx.num("limit") / 100), Float(ctx.num("gain") / 100), 0)
            p.i.x = UInt32(min(6, max(0, ctx.effect.choice("output"))))
            return printRun(ctx, "fxPBProcess", p)
        })

    static let colorTrap = EffectDefinition(
        id: "awi.colorTrap", name: "Color Trap", category: .stylize, aeMatchNames: [],
        summary: "Spread lighter neighboring inks into the darker side of a color seam. Inspect the trap plate to check edges that need protection against misregistration.",
        params: [.number("width", "Trap Width", 3, 0, 10, step: 0.1, unit: "px"),
                 .number("threshold", "Minimum Color Step", 12, 0, 65, unit: "%"),
                 .number("strength", "Overprint", 82, 0, 100, unit: "%"),
                 .toggle("inspect", "Inspect Trap Plate", false), printBenchMix],
        stage: .pixels { ctx in
            guard var p = printSetup(ctx), ctx.num("width") > 0, ctx.num("strength") > 0 else { return ctx.input }
            p.a = SIMD4(Float(min(20, ctx.num("width") * ctx.unit)), Float(ctx.num("threshold") / 100),
                        Float(ctx.num("strength") / 100), 0)
            p.i.x = ctx.effect.bool("inspect") ? 1 : 0
            return printRun(ctx, "fxPBTrap", p)
        })

    static let whiteUnderbase = EffectDefinition(
        id: "awi.whiteUnderbase", name: "White Underbase", category: .stylize, aeMatchNames: [],
        summary: "Proof transparent inks on a dark stock. Choke the white backing inside the artwork and reduce it under dark ink. Choose White Plate to isolate the backing on transparency.",
        params: [.color("stock", "Stock", RGBA(hex: 0x252039)), .color("white", "Backing Ink", RGBA(hex: 0xFFFAED)),
                 .number("strength", "White Ink", 82, 0, 100, unit: "%"),
                 .number("choke", "Choke", 1.5, 0, 8, step: 0.1, unit: "px"),
                 .number("select", "Protect Dark Ink", 62, 0, 100, unit: "%"),
                 .choice("output", "Output", ["Stock Proof", "White Plate", "Inspect Coverage"], 0), printBenchMix],
        stage: .pixels { ctx in
            guard var p = printSetup(ctx) else { return ctx.input }
            p.a = SIMD4(Float(ctx.num("strength") / 100), Float(min(16, ctx.num("choke") * ctx.unit)),
                        Float(ctx.num("select") / 100), 0)
            p.b = ctx.effect.color("stock", ctx.time).simd
            p.c = ctx.effect.color("white", ctx.time).simd
            p.i.x = UInt32(min(2, max(0, ctx.effect.choice("output"))))
            return printRun(ctx, "fxPBUnderbase", p)
        })

    static let inkCenterline = EffectDefinition(
        id: "awi.inkCenterline", name: "Ink Centerline", category: .stylize, aeMatchNames: [],
        summary: "Redraw the center of a dark stroke by finding its two paper boundaries. Match Search Radius to the widest half stroke. Ink Only gives a separate line layer.",
        params: [.number("radius", "Search Radius", 10, 2, 24, step: 0.5, unit: "px"),
                 .number("threshold", "Ink Below", 54, 15, 90, unit: "%"),
                 .number("weight", "Line Weight", 1.6, 0.5, 6, step: 0.1, unit: "px"),
                 .color("ink", "Ink", RGBA(hex: 0x242038)), .color("paper", "Paper", RGBA(hex: 0xFFF4DC)),
                 .toggle("only", "Ink Only", false), printBenchMix],
        stage: .pixels { ctx in
            guard var p = printSetup(ctx) else { return ctx.input }
            p.a = SIMD4(Float(min(36, max(1, ctx.num("radius") * ctx.unit))), Float(ctx.num("threshold") / 100),
                        Float(min(12, max(0.25, ctx.num("weight") * ctx.unit))), 0)
            p.b = ctx.effect.color("ink", ctx.time).simd
            p.c = ctx.effect.color("paper", ctx.time).simd
            p.i.x = ctx.effect.bool("only") ? 1 : 0
            return printRun(ctx, "fxPBCenterline", p)
        })

    static let reliefPlot = EffectDefinition(
        id: "awi.reliefPlot", name: "Relief Plot", category: .stylize, aeMatchNames: [],
        summary: "Plot stacked profiles of the image. Highlights lift each trace. Hide lines behind nearer peaks or keep all traces visible. Animate Phase to scan across the source.",
        params: [.number("pitch", "Row Spacing", 12, 4, 48, step: 0.25, unit: "px"),
                 .number("lift", "Peak Height in Rows", 2.4, 0, 4, step: 0.05),
                 .number("weight", "Line Weight", 1.4, 0.5, 6, step: 0.1, unit: "px"),
                 .angle("axis", "Row Angle", -9), .angle("phase", "Phase", 0),
                 .toggle("hidden", "Hide Back Lines", true),
                 .color("ink", "Trace", RGBA(hex: 0xC5FAE0)), .color("paper", "Ground", RGBA(hex: 0x171839)),
                 printBenchMix],
        stage: .pixels { ctx in
            guard var p = printSetup(ctx) else { return ctx.input }
            let axis = ctx.num("axis").truncatingRemainder(dividingBy: 360) * .pi / 180
            p.a = SIMD4(Float(max(2, min(192, ctx.num("pitch") * ctx.unit))), Float(ctx.num("lift")),
                        Float(min(24, ctx.num("weight") * ctx.unit)), Float(ctx.num("phase").truncatingRemainder(dividingBy: 360) / 360))
            p.b = SIMD4(Float(cos(axis)), Float(sin(axis)), p.c.x + p.c.z * 0.5, p.c.y + p.c.w * 0.5)
            p.i.x = ctx.effect.bool("hidden") ? 1 : 0
            let inks = [ctx.effect.color("ink", ctx.time).simd, ctx.effect.color("paper", ctx.time).simd]
            return printRun(ctx, "fxPBProfile", p, inks: inks)
        })

    static let flowBrush = EffectDefinition(
        id: "awi.flowBrush", name: "Flow Brush", category: .stylize, aeMatchNames: [],
        summary: "Pull color along the image's local edge direction. Set a base angle for flat areas, raise Edge Following to bend the brush around contours, and bias one end of the stroke.",
        params: [.angle("axis", "Base Angle", -24),
                 .number("length", "Stroke Length", 12, 0, 32, step: 0.25, unit: "px"),
                 .number("follow", "Edge Following", 74, 0, 100, unit: "%"),
                 .number("bias", "Brush Bias", 36, -100, 100, unit: "%"), printBenchMix],
        stage: .pixels { ctx in
            guard var p = printSetup(ctx), ctx.num("length") > 0 else { return ctx.input }
            let angle = ctx.num("axis").truncatingRemainder(dividingBy: 360) * .pi / 180
            p.a = SIMD4(Float(cos(angle)), Float(sin(angle)), Float(min(48, ctx.num("length") * ctx.unit) / 8),
                        Float(ctx.num("follow") / 100))
            p.b.x = Float(ctx.num("bias") / 100)
            let out = ctx.temp()
            let mark = ctx.pool.beginEncodingScope()
            defer { ctx.pool.recycleScratch(since: mark) { _ in false } }
            let tensor = ctx.temp()
            guard !ctx.pool.allocationFailed else { return ctx.input }
            ctx.gpu.run("fxPBTensor", ctx.cb, textures: [ctx.input, tensor], params: p, grid: tensor)
            ctx.gpu.run("fxPBFlow", ctx.cb, textures: [ctx.input, out, tensor], params: p, grid: out)
            return out
        })

    static let spotPalette = EffectDefinition(
        id: "awi.spotPalette", name: "Overprint Palette", category: .stylize, aeMatchNames: [],
        summary: "Reduce the image to three spot inks, their overprints and the paper. Soften color boundaries or separate one of the inks as a transparent plate.",
        params: [.color("first", "Ink A", RGBA(hex: 0x1EA9D0)),
                 .color("second", "Ink B", RGBA(hex: 0xEE3A70)),
                 .color("third", "Ink C", RGBA(hex: 0xFFD344)), .color("paper", "Paper", RGBA(hex: 0xFFF1D8)),
                 .number("density", "Ink Density", 94, 20, 100, unit: "%"),
                 .number("softness", "Color Softness", 28, 0, 100, unit: "%"),
                 .choice("output", "Output", ["Overprint", "Ink A", "Ink B", "Ink C"], 0), printBenchMix],
        stage: .pixels { ctx in
            guard var p = printSetup(ctx) else { return ctx.input }
            let inks = ["first", "second", "third"].map { ctx.effect.color($0, ctx.time).simd }
            let paper = ctx.effect.color("paper", ctx.time).simd
            let density = Float(ctx.num("density") / 100)
            let one = SIMD4<Float>(repeating: 1)
            var palette = [SIMD4<Float>]()
            for mask in 0..<8 {
                var color = paper
                for i in 0..<3 where (mask & (1 << i)) != 0 {
                    color *= one + (inks[i] - one) * density
                }
                palette.append(color)
            }
            let output = min(3, max(0, ctx.effect.choice("output")))
            p.i.x = UInt32(output)
            p.b = inks[max(0, output - 1)]
            p.a.x = Float(ctx.num("softness") / 100)
            return printRun(ctx, "fxPBSpot", p, inks: palette)
        })

    static func printBenchPreview(_ candidate: EffectInstance) -> Project? {
        let id = candidate.typeID
        guard [colorTrap.id, whiteUnderbase.id, inkCenterline.id].contains(id) else { return nil }
        let size = Vec2(240, 240)
        var art = Project.new(name: "Artwork", width: 240, height: 240, fps: 30, duration: 2,
                              background: RGBA(0, 0, 0, 0))
        func panel(_ y: Double, _ height: Double, _ color: RGBA) {
            var layer = art.makeLayer(name: "Ink", content: .solid, size: Vec2(240, height))
            layer.fill = Animated(color)
            layer.transform.position = Animated(Vec2(120, y))
            art.layers.insert(layer, at: 0)
        }
        func word(_ text: String, y: Double, color: RGBA, light: Bool) {
            var layer = art.makeLayer(name: text, content: .text, size: Vec2(234, 114))
            let font = light ? "HelveticaNeue-Light" : "HelveticaNeue-CondensedBlack"
            var face = TextData(string: text, fontName: font, fontSize: light ? 77 : 95)
            face.fill = Animated(color)
            layer.text = face
            layer.transform.position = Animated(Vec2(120, y))
            art.layers.insert(layer, at: 0)
        }
        let ink = RGBA(hex: 0x283283), coral = RGBA(hex: 0xFA513E), yellow = RGBA(hex: 0xFFCE42)
        if id == inkCenterline.id {
            panel(120, 240, .white)
            word("LINE", y: 80, color: .black, light: true)
            word("ART", y: 163, color: .black, light: true)
            for y in [27.0, 122, 216] { panel(y, 6, .black) }
        } else {
            if id == colorTrap.id {
                panel(60, 120, yellow)
                panel(180, 120, RGBA(hex: 0x5ACBC3))
            }
            word("INK", y: 70, color: id == colorTrap.id ? ink : yellow, light: false)
            word("JET", y: 165, color: coral, light: false)
        }
        var demo = Project.new(name: "Print proof", width: 240, height: 240, fps: 30, duration: 2,
                               background: RGBA(hex: 0x252039))
        demo.precomps = [art]
        var proof = demo.makeLayer(name: "Proof", content: .precomp(id: art.id), size: size)
        proof.effects = [candidate]
        demo.layers = [proof]
        return demo
    }
}
