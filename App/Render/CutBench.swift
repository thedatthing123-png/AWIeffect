import Foundation
import Metal

extension EffectRegistry {
    static let cutBench = [textureDissolve, paletteRelay, nodalPan, rasterCollapse, printFlash]
    static let cutBenchKernels = ["fxCutDetail", "fxCutPalette", "fxCutPan", "fxCutRaster", "fxCutFlash"]

    private static func cutEffect(_ id: String, _ name: String, _ summary: String, _ controls: [ParamDef],
                                  _ encode: @escaping (EffectContext, EffectParams, MTLTexture) -> Void) -> EffectDefinition {
        let timing: [ParamDef] = [
            .number("progress", "Progress", 50, 0, 100, unit: "%"),
            .choice("direction", "Direction", ["Exit", "Enter"], 0),
            .choice("ease", "Easing", ["Linear", "Ease In", "Ease Out", "Ease In-Out"], 0)
        ]
        return EffectDefinition(id: id, name: name, category: .transition, aeMatchNames: [],
                                summary: summary, params: timing + controls, stage: .pixels { ctx in
            let phase = ease28(ctx.num("progress") / 100, ctx.effect.choice("ease"))
            let t = ctx.effect.choice("direction") == 1 ? 1 - phase : phase
            guard t > 0 else { return ctx.input }
            if t >= 1 {
                let clear = ctx.temp()
                ctx.gpu.run("fxClear", ctx.cb, textures: [clear], grid: clear)
                return clear
            }
            var p = EffectParams()
            p.a.x = Float(t)
            p.c = layerRect(ctx)
            if let origin = ctx.layerPixelOrigin {
                p.c.x = Float(origin.x)
                p.c.y = Float(origin.y)
            }
            guard ctx.unit.isFinite, ctx.unit > 0, p.c.x.isFinite, p.c.y.isFinite,
                  p.c.z.isFinite, p.c.w.isFinite else { return ctx.input }
            p.c.z = max(1, p.c.z)
            p.c.w = max(1, p.c.w)
            let out = ctx.temp()
            let mark = ctx.pool.beginEncodingScope()
            defer { ctx.pool.recycleScratch(since: mark) { _ in false } }
            encode(ctx, p, out)
            return out
        })
    }

    static let textureDissolve = cutEffect(
        "awi.textureDissolve", "Texture Dissolve",
        "Time fine texture and broad fields separately. Positive Separation keeps hair, lettering and contours visible as flat areas give way. Reverse it to release detail first.",
        [.number("radius", "Detail Scale", 7, 1, 64, step: 0.5, unit: "px"),
         .number("sensitivity", "Detail Sensitivity", 6, 1, 20, step: 0.1),
         .number("split", "Separation", 1.8, -3, 3, step: 0.05)]
    ) { ctx, input, out in
        var p = input
        let split = Float(ctx.num("split"))
        let early = pow(1 - p.a.x, 1 + abs(split))
        let late = 1 - pow(p.a.x, 1 + abs(split))
        p.a.y = split >= 0 ? early : late
        p.a.z = split >= 0 ? late : early
        p.a.w = Float(ctx.num("sensitivity"))
        let sigma = min(64, ctx.num("radius") * ctx.unit)
        let soft = ctx.gpu.gaussian(ctx, input: ctx.input, sigma: sigma, repeatEdges: sigma <= 6)
        ctx.gpu.run("fxCutDetail", ctx.cb, textures: [ctx.input, out, soft], params: p, grid: out)
    }

    static let paletteRelay = cutEffect(
        "awi.paletteRelay", "Palette Relay",
        "Release the chosen hue first, its complement last. Stagger separates their timing. Place gray and near-white areas independently with Neutral Timing.",
        [.angle("hue", "First Hue", 18),
         .number("falloff", "Hue Falloff", 1, 0.3, 3, step: 0.05),
         .number("neutral", "Neutral Timing", 42, 0, 100, unit: "%"),
         .number("stagger", "Stagger", 70, 0, 100, unit: "%")]
    ) { ctx, input, out in
        var p = input
        let angle = ctx.num("hue").truncatingRemainder(dividingBy: 360) * .pi / 180
        p.a.y = Float(ctx.num("falloff"))
        p.a.z = Float(ctx.num("neutral") / 100)
        p.a.w = Float(ctx.num("stagger") * 0.08)
        p.b = SIMD4(Float(cos(angle)), Float(sin(angle)), 0, 0)
        ctx.gpu.run("fxCutPalette", ctx.cb, textures: [ctx.input, out], params: p, grid: out)
    }

    static let nodalPan = cutEffect(
        "awi.nodalPan", "Nodal Pan",
        "Rotate a virtual camera across a rectilinear shot. Choose the lens field of view along the travel axis. Shutter adds exposure blur and Readout skews fast motion.",
        [.angle("axis", "Camera Direction", 0),
         .number("fov", "Field of View", 79, 26, 124, step: 0.5, unit: "\u{00B0}"),
         .number("shutter", "Shutter", 9, 0, 26, step: 0.5, unit: "%"),
         .number("readout", "Sensor Readout", 7, -30, 30, step: 0.5, unit: "%")]
    ) { ctx, input, out in
        var p = input
        let angle = ctx.num("axis").truncatingRemainder(dividingBy: 360) * .pi / 180
        let axis = SIMD2<Float>(Float(cos(angle)), Float(sin(angle)))
        let span = abs(axis.x) * p.c.z + abs(axis.y) * p.c.w
        let normalSpan = abs(axis.y) * p.c.z + abs(axis.x) * p.c.w
        let fov = ctx.num("fov") * .pi / 180
        let focal = Double(span) / (2 * tan(fov / 2))
        let bell = 4 * Double(p.a.x) * (1 - Double(p.a.x))
        let shutter = ctx.num("shutter") / 100 * bell
        p.a.y = Float(fov)
        p.a.z = Float(focal)
        p.a.w = Float(ctx.num("readout") / 100 * bell) / max(1, normalSpan)
        p.b = SIMD4(axis.x, axis.y, p.c.x + 0.5 * p.c.z, p.c.y + 0.5 * p.c.w)
        // Consecutive shutter poses differ by the same angle everywhere.
        // A single complex rotation steps through them without per-tap trig.
        let count = shutter > 0 ? 17 : 1
        let step = fov * shutter / Double(count)
        p.d = SIMD4(Float(cos(step)), Float(sin(step)), Float(0.5 * Double(count - 1) * step), 0)
        p.i.x = UInt32(count)
        let sigma = min(8, max(0, 0.38 * focal * step - 0.25))
        let plate = ctx.gpu.gaussian(ctx, input: ctx.input, sigma: sigma)
        ctx.gpu.run("fxCutPan", ctx.cb, textures: [plate, out], params: p, grid: out)
    }

    /// Half-resolution planes along only the contracting axis. Blend neighboring
    /// levels at fractional reductions to avoid a hard texture jump on a keyframe.
    private static func cutLevels(_ ctx: EffectContext, _ plane: MTLTexture, scale: Double,
                                  horizontal: Bool) -> (MTLTexture, MTLTexture, Float) {
        var near = plane
        var level = max(0, -log2(max(scale, 1.0 / 65536)))
        while level > 0 && (horizontal ? near.width : near.height) > 1 {
            let next = ctx.pool.acquire(width: horizontal ? max(1, near.width / 2) : near.width,
                                        height: horizontal ? near.height : max(1, near.height / 2))
            ctx.gpu.run("fxResample", ctx.cb, textures: [near, next], grid: next)
            if level <= 1 { return (near, next, Float(level)) }
            near = next
            level -= 1
        }
        return (near, near, 0)
    }

    static let rasterCollapse = cutEffect(
        "awi.rasterCollapse", "Raster Collapse",
        "Collapse a picture into a luminous line, then squeeze that line into a vanishing spot. The beam carries the image colors. Move the anchor to choose where it lands.",
        [.point("center", "Anchor", Vec2(0.5, 0.5)),
         .choice("first", "First Collapse", ["Vertical", "Horizontal"], 0),
         .number("handoff", "Line Time", 64, 35, 85, unit: "%"),
         .number("width", "Beam Width", 3, 0.75, 12, step: 0.25, unit: "px"),
         .number("gain", "Phosphor Gain", 65, 0, 100, unit: "%")]
    ) { ctx, input, out in
        var p = input
        let t = Double(p.a.x), handoff = ctx.num("handoff") / 100
        let xFirst = ctx.effect.choice("first") == 1
        let beam = max(1, ctx.num("width") * ctx.unit)
        func contract(_ u: Double, size: Float) -> Double {
            let s = min(1, max(0, u))
            return 1 - s * s * (3 - 2 * s) * (1 - min(1, beam / Double(size)))
        }
        let first = contract(t / handoff, size: xFirst ? p.c.z : p.c.w)
        let second = contract((t - handoff) / (1 - handoff), size: xFirst ? p.c.w : p.c.z)
        let anchor = ctx.effect.point("center", ctx.time)
        func pin(_ x: Double) -> Float { Float(x.isFinite ? min(1, max(0, x)) : 0.5) }
        p.b = SIMD4(Float(xFirst ? first : second), Float(xFirst ? second : first),
                    p.c.x + p.c.z * pin(anchor.x), p.c.y + p.c.w * pin(anchor.y))
        p.a.y = Float(ctx.num("gain") / 100 * (1 - first * second))
        let a = cutLevels(ctx, ctx.input, scale: first, horizontal: xFirst)
        let b = cutLevels(ctx, a.0, scale: second, horizontal: !xFirst)
        let c = a.0 === a.1 ? b : cutLevels(ctx, a.1, scale: second, horizontal: !xFirst)
        p.d.x = a.2
        p.d.y = b.2
        ctx.gpu.run("fxCutRaster", ctx.cb, textures: [b.0, out, b.1, c.0, c.1], params: p, grid: out)
    }

    static let printFlash = cutEffect(
        "awi.printFlash", "Print Flash",
        "Drive a flash from bright areas of the shot. Diffuse the exposure into neighboring colors, choose the peak frame and let the lower shot come through on the tail.",
        [.number("peak", "Peak Time", 38, 18, 72, unit: "%"),
         .number("width", "Pulse Width", 34, 10, 72, unit: "%"),
         .number("strength", "Flash Exposure", 3.2, 0, 6, step: 0.1, unit: "EV"),
         .number("diffusion", "Diffusion", 14, 1, 64, step: 0.5, unit: "px"),
         .color("tint", "Flash Color", RGBA(1, 0.94, 0.80))]
    ) { ctx, input, out in
        var p = input
        let peak = ctx.num("peak") / 100
        let u = (Double(p.a.x) - peak) / (ctx.num("width") / 100)
        let attack = min(1, Double(p.a.x) / peak)
        let pulse = exp(-2 * u * u) * attack * (2 - attack)
        p.a.y = Float(pulse * ctx.num("strength"))
        p.a.z = Float(peak)
        p.b = ctx.effect.color("tint", ctx.time).simd
        let soft = ctx.gpu.gaussian(ctx, input: ctx.input, sigma: min(64, ctx.num("diffusion") * ctx.unit))
        ctx.gpu.run("fxCutFlash", ctx.cb, textures: [ctx.input, out, soft], params: p, grid: out)
    }

    /// The two shots use the same local preview asset with different framing
    /// and grading. The normal progress sweep targets only the outgoing plate.
    static func cutBenchPreview(_ candidate: EffectInstance) -> Project? {
        guard cutBench.contains(where: { $0.id == candidate.typeID }) else { return nil }
        var p = Project.new(name: "Two shots", width: 360, height: 360, fps: 30, duration: 2)
        let image = LayerContent.image(fileName: "preview", pixelWidth: 720, pixelHeight: 720)
        var first = p.makeLayer(name: "Outgoing", content: image, size: Vec2(720, 720))
        first.transform.scale = Animated(Vec2(50, 50))
        first.effects = [candidate]
        var next = p.makeLayer(name: "Incoming", content: image, size: Vec2(720, 720))
        next.transform.scale = Animated(Vec2(81, 81))
        next.transform.position = Animated(Vec2(242, 133))
        var tone = tint.makeInstance()
        tone.params["black"] = .color(Animated(RGBA(hex: 0x141040)))
        tone.params["white"] = .color(Animated(RGBA(hex: 0x82f0cc)))
        next.effects = [tone]
        p.layers = [first, next]
        return p
    }
}
