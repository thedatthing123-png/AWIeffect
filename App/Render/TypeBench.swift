import Foundation
import Metal

extension EffectRegistry {
    static let typeBench = [typeEnvelope, broadNib, inlineLettering, counterFill, stencilBridges]
    static let typeBenchKernels = [
        "fxTypeBenchEnvelope", "fxTypeBenchNib", "fxTypeBenchInline",
        "fxTypeBenchExterior", "fxTypeBenchCounters", "fxTypeBenchBridges"
    ]

    private static let typeAmount = ParamDef.number("amount", "Amount", 100, 0, 100, unit: "%")

    private static func typeFrame(_ ctx: EffectContext) -> SIMD4<Float> {
        var rect = layerRect(ctx)
        if let origin = ctx.layerPixelOrigin {
            rect.x = Float(origin.x)
            rect.y = Float(origin.y)
        }
        return rect
    }

    static let typeEnvelope = EffectDefinition(
        id: "awi.typeEnvelope", name: "Type Envelope", category: .text, aeMatchNames: [],
        summary: "Shape the cap line and baseline of a wordmark independently. Bow moves the middle, Flag alternates the shoulders. The end columns stay pinned.",
        params: [
            .number("bow", "Bow", 24, -400, 400, unit: "px"),
            .number("flag", "Flag", 0, -400, 400, unit: "px"),
            .number("cap", "Cap Lift", 12, -400, 400, unit: "px"),
            .number("base", "Baseline Lift", 0, -400, 400, unit: "px"),
            .choice("axis", "Layout", ["Horizontal", "Vertical"], 0),
            typeAmount
        ], margin: { effect, t in
            func reach(_ key: String) -> Double { min(400, abs(effect.number(key, t))) }
            return (reach("bow") + reach("flag") + max(reach("cap"), reach("base"))) *
                   min(1, max(0, effect.number("amount", t) / 100))
        }, stage: .pixels { ctx in
            let strength = ctx.num("amount") * ctx.unit / 100
            let upper = ctx.num("bow") + ctx.num("cap")
            let lower = ctx.num("bow") + ctx.num("base")
            guard strength > 0, upper != 0 || lower != 0 || ctx.num("flag") != 0 else { return ctx.input }
            var p = EffectParams()
            p.c = typeFrame(ctx)
            p.a = SIMD4(Float(upper * strength), Float(lower * strength), Float(ctx.num("flag") * strength), 0)
            p.i.x = ctx.effect.choice("axis") == 1 ? 1 : 0
            let out = ctx.temp()
            ctx.gpu.run("fxTypeBenchEnvelope", ctx.cb, textures: [ctx.input, out], params: p, grid: out)
            return out
        })

    static let broadNib = EffectDefinition(
        id: "awi.broadNib", name: "Broad Nib", category: .text, aeMatchNames: [],
        summary: "Change stroke weight along the angle of a flat pen. Turn the nib to move the thick strokes. Negative Weight cuts them back. Thickness sets the short side of the pen.",
        params: [
            .number("weight", "Weight", 5, -24, 24, step: 0.1, unit: "px"),
            .angle("angle", "Nib Angle", -32),
            .number("thickness", "Thickness", 12, 0, 100, unit: "%"),
            typeAmount
        ], margin: { effect, t in
            let weight = min(24, max(0, effect.number("weight", t)))
            return ceil(1.415 * weight * min(1, max(0, effect.number("amount", t) / 100)))
        }, stage: .pixels { ctx in
            let radius = abs(ctx.num("weight")) * ctx.unit * ctx.num("amount") / 100
            guard radius > 0 else { return ctx.input }
            let angle = ctx.num("angle").truncatingRemainder(dividingBy: 360) * .pi / 180
            let x = Float(cos(angle)), y = Float(sin(angle))
            let short = radius * ctx.num("thickness") / 100
            var p = EffectParams()
            p.i.x = ctx.num("weight") < 0 ? 1 : 0
            p.a = SIMD4(x, y, Float(radius), 0)
            let out = ctx.temp()
            let mark = ctx.pool.beginEncodingScope()
            defer { ctx.pool.recycleScratch(since: mark) { _ in false } }
            let first = short > 0.01 ? ctx.temp() : out
            ctx.gpu.run("fxTypeBenchNib", ctx.cb, textures: [ctx.input, first], params: p, grid: first)
            if first !== out {
                p.a = SIMD4(-y, x, Float(short), 0)
                ctx.gpu.run("fxTypeBenchNib", ctx.cb, textures: [first, out], params: p, grid: out)
            }
            return out
        })

    static let inlineLettering = EffectDefinition(
        id: "awi.inlineLettering", name: "Inline Lettering", category: .text, aeMatchNames: [],
        summary: "Set an inset line inside the outer and inner contours of solid lettering. Cut a transparent channel, inlay a color or isolate the lines. Increase Second Width for a paired rule.",
        params: [
            .number("inset", "Inset", 4, 0, 120, step: 0.1, unit: "px"),
            .number("width", "Line Width", 2.5, 0, 32, step: 0.1, unit: "px"),
            .number("gap", "Rule Gap", 2, 0, 32, step: 0.1, unit: "px"),
            .number("second", "Second Width", 0, 0, 32, step: 0.1, unit: "px"),
            .choice("mode", "Finish", ["Knockout", "Color Inlay", "Lines Only"], 0),
            .color("ink", "Inlay", RGBA(hex: 0xF95832)), typeAmount
        ], stage: .pixels { ctx in
            guard ctx.num("amount") > 0, ctx.num("width") + ctx.num("second") > 0 else { return ctx.input }
            let out = ctx.temp()
            let mark = ctx.pool.beginEncodingScope()
            defer { ctx.pool.recycleScratch(since: mark) { _ in false } }

            // Distance to the nearest alpha boundary, in unscaled texture pixels.
            // The existing contour kernels take relative half-float seed offsets.
            let stride = spatialFieldStride(width: ctx.width, height: ctx.height)
            let w = (ctx.width + stride - 1) / stride, h = (ctx.height + stride - 1) / stride
            var field = ctx.pool.acquire(width: w, height: h, format: .rg16Float)
            var scratch = ctx.pool.acquire(width: w, height: h, format: .rg16Float)
            guard !ctx.pool.allocationFailed else { return ctx.input }
            var p = EffectParams()
            p.i.x = UInt32(stride)
            ctx.gpu.run("fxSpatialContourSeed", ctx.cb, textures: [ctx.input, field], params: p, grid: field)
            let reach = ctx.num("inset") + ctx.num("width") + ctx.num("gap") + ctx.num("second")
            let maxCells = min(max(w, h), Int(ceil(reach * ctx.unit / Double(stride))) + 2)
            var jump = 1
            while jump * 2 < maxCells { jump *= 2 }
            repeat {
                p.i.z = UInt32(jump)
                ctx.gpu.run("fxSpatialContourJump", ctx.cb, textures: [field, scratch], params: p, grid: scratch)
                swap(&field, &scratch)
                jump /= 2
            } while jump > 0
            p.i.z = 1
            ctx.gpu.run("fxSpatialContourJump", ctx.cb, textures: [field, scratch], params: p, grid: scratch)
            p.i.y = UInt32(min(2, max(0, ctx.effect.choice("mode"))))
            p.a = SIMD4(Float(ctx.num("inset") * ctx.unit), Float(ctx.num("width") * ctx.unit),
                        Float(ctx.num("gap") * ctx.unit), Float(ctx.num("second") * ctx.unit))
            p.b = ctx.effect.color("ink", ctx.time).simd
            p.d.w = Float(ctx.num("amount") / 100)
            ctx.gpu.run("fxTypeBenchInline", ctx.cb, textures: [ctx.input, out, scratch], params: p, grid: out)
            return out
        })

    private static let typeThreshold = ParamDef.number("threshold", "Alpha Threshold", 45, 1, 99, unit: "%")
    private static let typeScan = ParamDef.choice("scan", "Open Paths", ["Simple", "Curved", "Complex"], 1)

    static let counterFill = EffectDefinition(
        id: "awi.counterFill", name: "Counter Fill", category: .text, aeMatchNames: [],
        summary: "Color the enclosed spaces of lettering or a cutout. Open paths stay clear. Use Counters Only to build an independent accent layer. Raise Open Paths for winding shapes.",
        params: [
            .color("ink", "Fill Color", RGBA(hex: 0xFD6540)),
            .choice("mode", "Output", ["Behind Artwork", "Counters Only"], 0),
            typeThreshold, typeScan, typeAmount
        ], stage: .pixels { ctx in typeCounterPass(ctx, bridges: false) })

    static let stencilBridges = EffectDefinition(
        id: "awi.stencilBridges", name: "Stencil Bridges", category: .text, aeMatchNames: [],
        summary: "Cut only the strokes between a closed counter and the exterior. Align Position with a hole in the lettering. Use two rows for stacked counters such as B or 8.",
        params: [
            .choice("axis", "Cut Direction", ["Horizontal", "Vertical"], 0),
            .choice("side", "Cut Side", ["Both", "Left / Top", "Right / Bottom"], 0),
            .number("width", "Bridge Width", 7, 0, 80, step: 0.1, unit: "px"),
            .number("position", "Position", 50, 0, 100, unit: "%"),
            .number("rows", "Repeats", 1, 1, 12, step: 1),
            typeThreshold, typeScan, typeAmount
        ], stage: .pixels { ctx in typeCounterPass(ctx, bridges: true) })

    private static func typeCounterPass(_ ctx: EffectContext, bridges: Bool) -> MTLTexture {
        guard ctx.num("amount") > 0, !bridges || ctx.num("width") > 0 else { return ctx.input }
        let out = ctx.temp()
        let mark = ctx.pool.beginEncodingScope()
        defer { ctx.pool.recycleScratch(since: mark) { _ in false } }
        // A scan thread owns one entire row or column, so no atomics or
        // in-place dependencies are needed. Each sweep crosses a full run.
        let grid = ctx.pool.acquire(width: max(ctx.width, ctx.height), height: 1, format: .r8Unorm)
        var field = ctx.pool.acquire(width: ctx.width, height: ctx.height, format: .r8Unorm)
        var scratch = ctx.pool.acquire(width: ctx.width, height: ctx.height, format: .r8Unorm)
        guard !ctx.pool.allocationFailed else { return ctx.input }
        var p = EffectParams()
        p.a.x = Float(ctx.num("threshold") / 100)
        let scans = [4, 8, 16][min(2, max(0, ctx.effect.choice("scan")))]
        for i in 0..<scans {
            p.i.x = UInt32(i % 2)
            p.i.y = UInt32(i)
            let source = i == 0 ? ctx.input : field
            ctx.gpu.run("fxTypeBenchExterior", ctx.cb, textures: [source, scratch], params: p, grid: grid)
            swap(&field, &scratch)
        }
        p.d.w = Float(ctx.num("amount") / 100)
        if bridges {
            p.i.x = ctx.effect.choice("axis") == 1 ? 1 : 0
            p.i.y = UInt32(min(2, max(0, ctx.effect.choice("side"))))
            p.c = typeFrame(ctx)
            p.a.y = Float(ctx.num("position") / 100)
            p.a.z = Float(ctx.num("width") * ctx.unit)
            p.a.w = Float(ctx.num("rows").rounded())
            ctx.gpu.run("fxTypeBenchBridges", ctx.cb, textures: [ctx.input, out, field], params: p, grid: grid)
        } else {
            p.i.x = ctx.effect.choice("mode") == 1 ? 1 : 0
            p.b = ctx.effect.color("ink", ctx.time).simd
            ctx.gpu.run("fxTypeBenchCounters", ctx.cb, textures: [ctx.input, out, field], params: p, grid: out)
        }
        return out
    }

    static func typeBenchPreview(_ input: EffectInstance) -> Project? {
        guard typeBench.contains(where: { $0.id == input.typeID }) else { return nil }
        let word: String, face: String, size: Double, paper: UInt32, ink: UInt32
        var effect = input
        switch input.typeID {
        case typeEnvelope.id:
            (word, face, size, paper, ink) = ("WAVE", "HelveticaNeue-CondensedBlack", 130, 0x173B35, 0xFCE39D)
            effect.params["flag"] = .number(Animated(15))
        case broadNib.id:
            (word, face, size, paper, ink) = ("Aa", "Baskerville", 224, 0xF7DBAB, 0x6A2041)
            effect.params["weight"] = .number(Animated(11))
            effect.params["thickness"] = .number(Animated(4))
        case inlineLettering.id:
            (word, face, size, paper, ink) = ("GO", "HelveticaNeue-CondensedBlack", 240, 0x4A3481, 0xFFF1AF)
            effect.params["width"] = .number(Animated(4))
        case counterFill.id:
            (word, face, size, paper, ink) = ("POP", "HelveticaNeue-CondensedBlack", 184, 0xFFF2CF, 0x35294A)
        default:
            (word, face, size, paper, ink) = ("OO", "HelveticaNeue-CondensedBlack", 232, 0xE96243, 0x201F35)
            effect.params["width"] = .number(Animated(16))
        }
        var p = Project.new(name: "Lettering", width: 360, height: 360, fps: 30, duration: 2,
                            background: RGBA(hex: paper))
        var lettering = p.makeLayer(name: word, content: .text, size: Vec2(352, 316))
        var style = TextData(string: word, fontName: face, fontSize: size)
        style.fill = Animated(RGBA(hex: ink))
        lettering.text = style
        lettering.effects = [effect]
        p.layers = [lettering]
        return p
    }
}
