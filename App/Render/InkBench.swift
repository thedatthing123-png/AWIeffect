import Foundation
import Metal

extension EffectRegistry {
    static let inkBench = [inkSeparate, inkAdaptive, inkDescreen, inkBridge]
    static let inkBenchKernels = ["fxInkBenchSeparate", "fxInkBenchMoments", "fxInkBenchAdaptive",
                                  "fxInkBenchDescreen", "fxInkBenchBridge"]
    private static let inkBenchMix = ParamDef.number("mix", "Mix", 100, 0, 100, unit: "%")

    private static func inkBenchPass(_ ctx: EffectContext, _ kernel: String,
                                     _ controls: EffectParams, moments: Bool = false) -> MTLTexture {
        guard ctx.num("mix") > 0 else { return ctx.input }
        var p = controls
        p.d.w = Float(ctx.num("mix") / 100)
        let output = ctx.temp()
        var textures = [ctx.input, output]
        if moments {
            let stats = ctx.temp()
            ctx.gpu.run("fxInkBenchMoments", ctx.cb, textures: [ctx.input, stats], params: p, grid: stats)
            textures.append(stats)
        }
        ctx.gpu.run(kernel, ctx.cb, textures: textures, params: p, grid: output)
        return output
    }

    static let inkSeparate = EffectDefinition(
        id: "awi.inkSeparate", name: "Ink Separation", category: .keying, aeMatchNames: [],
        summary: "Sample bare paper, finished ink and a draft stroke separately. Recover either pigment on transparency, even where the strokes overlap. Use distinct ink colors.",
        params: [
            .color("paper", "Paper Sample", .white),
            .color("ink", "Ink Sample", RGBA(0.10, 0.10, 0.10)),
            .color("draft", "Draft Sample", RGBA(0.40, 0.75, 0.96)),
            .choice("plate", "Output", ["Ink Only", "Draft Only", "Ink on Paper"], 0),
            .number("density", "Density", 100, 25, 250, step: 0.5, unit: "%"),
            .number("floor", "Ignore Faint Marks", 2, 0, 45, step: 0.1, unit: "%"),
            inkBenchMix
        ], stage: .pixels { ctx in
            var p = EffectParams()
            let paper = ctx.effect.color("paper", ctx.time).simd
            let ink = ctx.effect.color("ink", ctx.time).simd
            let draft = ctx.effect.color("draft", ctx.time).simd
            let mode = min(2, max(0, ctx.effect.choice("plate")))
            // Compute the dual vector once per frame. Its dot product with
            // the wanted pigment's optical density is 1 and with the other 0.
            guard let axis = inkBenchAxis(paper: paper, wanted: mode == 1 ? draft : ink,
                                          other: mode == 1 ? ink : draft) else { return ctx.input }
            p.a = paper
            p.b = mode == 1 ? draft : ink
            p.c = SIMD4(axis.x, axis.y, axis.z, 0)
            p.d.x = Float(ctx.num("density") / 100)
            p.d.y = Float(ctx.num("floor") / 100)
            p.i.x = UInt32(mode)
            return inkBenchPass(ctx, "fxInkBenchSeparate", p)
        })

    static func inkBenchAxis(paper: SIMD4<Float>, wanted: SIMD4<Float>, other: SIMD4<Float>) -> SIMD3<Float>? {
        func density(_ swatch: SIMD4<Float>) -> SIMD3<Double> {
            var result = SIMD3<Double>.zero
            for i in 0..<3 {
                let white = max(1.0 / 1024, Double(paper[i]))
                result[i] = max(0, log(white / max(1.0 / 1024, Double(swatch[i]))))
            }
            return result
        }
        let a = density(wanted), b = density(other)
        let aa = (a * a).sum(), bb = (b * b).sum(), ab = (a * b).sum()
        let determinant = aa * bb - ab * ab
        guard aa > 1e-5, bb > 1e-5, determinant > aa * bb * 0.001 else { return nil }
        let axis = (a * bb - b * ab) / determinant
        return SIMD3(Float(axis.x), Float(axis.y), Float(axis.z))
    }

    static let inkAdaptive = EffectDefinition(
        id: "awi.inkAdaptive", name: "Adaptive Ink", category: .stylize, aeMatchNames: [],
        summary: "Recover ink from shaded scans with a local paper threshold. Increase Radius for broad strokes. Raise Paper Rejection to suppress faint patches. Choose transparent ink for coloring.",
        params: [
            .number("radius", "Radius", 8, 1, 32, step: 0.5, unit: "px"),
            .number("reject", "Paper Rejection", 20, 1, 65, step: 0.5, unit: "%"),
            .number("softness", "Edge Softness", 2, 0, 25, step: 0.1, unit: "%"),
            .choice("output", "Output", ["Ink on Paper", "Transparent Ink", "Inspect Threshold"], 0),
            .color("ink", "Ink", .black), .color("paper", "Paper", .white),
            inkBenchMix
        ], stage: .pixels { ctx in
            var p = EffectParams()
            p.a = SIMD4(Float(ctx.num("radius") * ctx.unit / 4), Float(ctx.num("reject") / 100),
                        Float(ctx.num("softness") / 100), 0)
            p.b = ctx.effect.color("ink", ctx.time).simd
            p.c = ctx.effect.color("paper", ctx.time).simd
            p.i.x = UInt32(min(2, max(0, ctx.effect.choice("output"))))
            return inkBenchPass(ctx, "fxInkBenchAdaptive", p, moments: true)
        })

    static let inkDescreen = EffectDefinition(
        id: "awi.inkDescreen", name: "Screen Removal", category: .stylize, aeMatchNames: [],
        summary: "Average one printed dot cell into continuous tone. Match the spacing and angle of the dot grid, then increase Edge Protection to keep nearby lettering sharp.",
        params: [
            .number("period", "Dot Spacing", 8, 3, 24, step: 0.1, unit: "px"),
            .angle("angle", "Grid Angle", 0),
            .number("protect", "Edge Protection", 65, 0, 100, unit: "%"),
            inkBenchMix
        ], stage: .pixels { ctx in
            let angle = ctx.num("angle") * .pi / 180
            let period = ctx.num("period") * ctx.unit
            guard period >= 2 else { return ctx.input }
            var p = EffectParams()
            p.a = SIMD4(Float(cos(angle) * period), Float(sin(angle) * period),
                        Float(ctx.num("protect") / 100), 0)
            p.i.x = UInt32(min(8, max(2, ceil(period * 0.5))))
            return inkBenchPass(ctx, "fxInkBenchDescreen", p)
        })

    static let inkBridge = EffectDefinition(
        id: "awi.inkBridge", name: "Ink Gap Repair", category: .stylize, aeMatchNames: [],
        summary: "Reconnect short breaks in fine dark lines on light paper. Match Stroke Width to the pen. Mark Repairs highlights the joins so you can check intentional openings.",
        params: [
            .number("gap", "Maximum Gap", 5, 1, 8, step: 0.5, unit: "px"),
            .number("width", "Stroke Width", 4, 1, 10, step: 0.5, unit: "px"),
            .number("threshold", "Dark Ink Below", 55, 10, 90, step: 0.5, unit: "%"),
            .toggle("inspect", "Mark Repairs", false),
            inkBenchMix
        ], stage: .pixels { ctx in
            var p = EffectParams()
            let stride = max(1, ctx.unit)
            p.a = SIMD4(Float(ctx.num("gap") * ctx.unit / stride),
                        Float(max(1, ctx.num("width") * ctx.unit)), Float(ctx.num("threshold") / 100),
                        Float(stride))
            p.i.x = ctx.effect.bool("inspect") ? 1 : 0
            return inkBenchPass(ctx, "fxInkBenchBridge", p)
        })
}

extension EffectRegistry {
    /// Editable studies with real input defects. Preserve all the caller's
    /// settings and example animation on the outer layer.
    static func inkBenchPreview(_ input: EffectInstance) -> Project? {
        guard inkBench.contains(where: { $0.id == input.typeID }) else { return nil }
        var art = Project.new(name: "Print", width: 192, height: 192, fps: 30, duration: 2,
                              background: RGBA(0, 0, 0, 0))
        func bar(_ name: String, _ x: Double, _ y: Double, _ w: Double, _ h: Double,
                 _ color: RGBA, angle: Double = 0) {
            var l = art.makeLayer(name: name, content: .solid, size: Vec2(w, h))
            l.fill = Animated(color)
            l.transform.position = Animated(Vec2(x, y))
            l.transform.rotation = Animated(angle)
            art.layers.insert(l, at: 0)
        }
        func title(_ y: Double, _ size: Double, _ color: RGBA, shift: Double = 0) {
            var l = art.makeLayer(name: "Ink", content: .text, size: Vec2(186, size * 1.35))
            var face = TextData(string: "INK", fontName: "HelveticaNeue-CondensedBlack", fontSize: size)
            face.fill = Animated(color)
            l.text = face
            l.transform.position = Animated(Vec2(96 + shift, y))
            art.layers.insert(l, at: 0)
        }
        let black = RGBA(0.1, 0.1, 0.1), blue = RGBA(0.4, 0.75, 0.96)
        bar("Stock", 96, 96, 192, 192, .white)
        switch input.typeID {
        case inkSeparate.id:
            title(91, 104, blue, shift: -7)
            for y in [38.0, 73.0, 134.0, 149.0] { bar("Draft", 96, y, 190, 2, blue, angle: -4) }
            title(100, 104, black)
            bar("Light ink", 96, 160, 142, 5, RGBA(0.46, 0.46, 0.46))
        case inkAdaptive.id:
            bar("Scan shadow", 38, 96, 120, 260, RGBA(0.53, 0.48, 0.42), angle: 12)
            title(86, 109, RGBA(0.16, 0.12, 0.10))
            for i in 0..<4 {
                let level = 0.29 + 0.11 * Double(i)
                bar("Faded line", 96, 140 + Double(i) * 8, 152, 4, RGBA(level, level, level))
            }
        case inkDescreen.id:
            bar("Tone", 96, 96, 192, 192, RGBA(0.6, 0.6, 0.6))
            var screen = mangaScreentone16.makeInstance()
            screen.params["size"] = .number(Animated(8.0))
            screen.params["angle"] = .number(Animated(0.0))
            screen.params["tone"] = .number(Animated(0.0))
            art.layers[0].effects = [screen]
            title(96, 106, .black)
            bar("Rule", 96, 147, 146, 3, .black)
        default:
            title(49, 74, black)
            for i in 0..<9 {
                let v = 0.12 + 0.04 * Double(i)
                bar("Ruling", 96, 92 + 9 * Double(i), 152, i % 2 == 0 ? 3 : 4, RGBA(v, v, v))
            }
            for i in 0..<7 {
                let w = Double(2 + i % 4)
                bar("Scratch", 36 + 20 * Double(i) + w / 2, 128, w, 80, .white)
            }
        }
        var p = Project.new(name: "Ink study", width: 192, height: 192, fps: 30, duration: 2,
                            background: RGBA(hex: 0xFFE69D))
        p.precomps = [art]
        var layer = p.makeLayer(name: "Print", content: .precomp(id: art.id), size: Vec2(192, 192))
        layer.effects = [input]
        p.layers = [layer]
        return p
    }
}
