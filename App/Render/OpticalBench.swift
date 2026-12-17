import Foundation
import Metal

extension EffectRegistry {
    static let opticalBench = [paniniProjection, stereoAnaglyph, fieldAstigmatism, focusBreathing]
    static let opticalBenchKernels = ["fxOpticalBenchPanini", "fxOpticalBenchStereo",
                                      "fxOpticalBenchAstigmatism", "fxOpticalBenchBreathing"]

    // c = unpadded source rectangle in texture pixels. d.xy = optical axis.
    // Effects applied after a glow can have a fractional source origin.
    private static func benchSetup(_ ctx: EffectContext, useAxis: Bool = false) -> EffectParams? {
        let mix = ctx.num("mix")
        guard mix > 0, ctx.unit.isFinite, ctx.unit > 0 else { return nil }
        var p = EffectParams()
        p.c = layerRect(ctx)
        if let origin = ctx.layerPixelOrigin {
            p.c.x = Float(origin.x)
            p.c.y = Float(origin.y)
        }
        guard p.c.x.isFinite, p.c.y.isFinite, p.c.z.isFinite, p.c.w.isFinite,
              p.c.z >= 1, p.c.w >= 1 else { return nil }
        let center = useAxis ? ctx.effect.point("center", ctx.time) : Vec2(0.5, 0.5)
        func bounded(_ x: Double) -> Float { x.isFinite ? Float(min(10, max(-10, x))) : 0.5 }
        p.d = SIMD4(p.c.x + bounded(center.x) * p.c.z, p.c.y + bounded(center.y) * p.c.w, 0, Float(mix / 100))
        return p
    }

    private static func benchRender(_ ctx: EffectContext, _ name: String, _ p: EffectParams,
                                    filtered: MTLTexture? = nil) -> MTLTexture {
        let output = ctx.temp()
        var bindings = [ctx.input, output]
        if let filtered { bindings.append(filtered) }
        ctx.gpu.run(name, ctx.cb, textures: bindings, params: p, grid: output)
        return output
    }

    static let paniniProjection = EffectDefinition(
        id: "awi.paniniProjection", name: "Panini Projection", category: .distort, aeMatchNames: [],
        summary: "Reduce wide-angle stretch at the sides while keeping vertical lines straight. Set the original horizontal field of view and place the horizon before compressing.",
        params: [.number("fov", "Horizontal FOV", 108, 30, 145, unit: "\u{00B0}"),
                 .number("compression", "Compression", 100, 0, 200, unit: "%"),
                 .number("straighten", "Straighten Horizontals", 28, 0, 100, unit: "%"),
                 .number("horizon", "Horizon Height", 50, 0, 100, unit: "%"),
                 .number("mix", "Mix", 100, 0, 100, unit: "%")],
        stage: .pixels { ctx in
            guard var p = benchSetup(ctx), ctx.num("compression") > 0 else { return ctx.input }
            let d = ctx.num("compression") / 100
            let u = tan(ctx.num("fov") * .pi / 360)
            let fit = (1 + d) / (1 + d * hypot(1, u))
            p.a = SIMD4(Float(d), Float(fit), Float(2 * u) / p.c.z, Float(ctx.num("straighten") / 100))
            p.d.y = p.c.y + p.c.w * Float(ctx.num("horizon") / 100)
            return benchRender(ctx, "fxOpticalBenchPanini", p)
        })

    static let stereoAnaglyph = EffectDefinition(
        id: "awi.stereoAnaglyph", name: "Stereo Anaglyph", category: .color, aeMatchNames: [],
        summary: "Decode a half-width or half-height stereo pair for red and cyan glasses. Register the eyes vertically, then set convergence to put a subject on the screen plane.",
        params: [.choice("layout", "Packed Views", ["Side by Side", "Over Under"], 0),
                 .toggle("swap", "Swap Eyes", false),
                 .number("convergence", "Convergence", 5, -64, 64, unit: "px"),
                 .number("vertical", "Vertical Alignment", 0, -24, 24, unit: "px"),
                 .number("balance", "Red Eye Balance", 65, 0, 100, unit: "%"),
                 .number("mix", "Mix", 100, 0, 100, unit: "%")],
        stage: .pixels { ctx in
            guard var p = benchSetup(ctx) else { return ctx.input }
            let stacked = ctx.effect.choice("layout") == 1
            guard (stacked ? p.c.w : p.c.z) >= 2 else { return ctx.input }
            let unit = ctx.unit * 0.5
            p.a = SIMD4(Float(ctx.num("convergence") * unit), Float(ctx.num("vertical") * unit),
                        Float(ctx.num("balance") / 100), 0)
            p.i.x = stacked ? 1 : 0
            p.i.y = ctx.effect.bool("swap") ? 1 : 0
            return benchRender(ctx, "fxOpticalBenchStereo", p)
        })

    static let fieldAstigmatism = EffectDefinition(
        id: "awi.fieldAstigmatism", name: "Field Astigmatism", category: .blur, aeMatchNames: [],
        summary: "Pull the edges of the frame between radial and tangential line focus. The center remains sharp. Stop midway for round spots at the edges.",
        params: [.point("center", "Optical Center", Vec2(0.5, 0.5)),
                 .number("radius", "Corner Radius", 21, 0, 36, unit: "px"),
                 .number("focus", "Line Focus", -78, -100, 100, unit: "%"),
                 .number("mix", "Mix", 100, 0, 100, unit: "%")],
        stage: .pixels { ctx in
            guard var p = benchSetup(ctx, useAxis: true), ctx.num("radius") > 0 else { return ctx.input }
            let radius = min(48, ctx.num("radius") * ctx.unit)
            let focus = ctx.num("focus") / 100
            let radial = radius * (1 - focus) * 0.5
            let tangent = radius * (1 + focus) * 0.5
            let sigma = min(3, max(0, max(radial, tangent) * 0.08 - 0.8))
            let smooth = ctx.gpu.gaussian(ctx, input: ctx.input, sigma: sigma, repeatEdges: true)
            p.a = SIMD4(Float(radial), Float(tangent), 4 / (p.c.z * p.c.z + p.c.w * p.c.w), Float(sigma))
            return benchRender(ctx, "fxOpticalBenchAstigmatism", p, filtered: smooth)
        })

    static let focusBreathing = EffectDefinition(
        id: "awi.focusBreathing", name: "Focus Breathing", category: .blur, aeMatchNames: [],
        summary: "Rack a thin lens past the distance of a flat subject. Focus changes both framing and softness. Raise framing compensation to keep the shot steady.",
        params: [.point("center", "Optical Center", Vec2(0.5, 0.5)),
                 .number("focus", "Focus Distance", 0.46, 0.2, 8, step: 0.01, unit: " m"),
                 .number("subject", "Subject Distance", 1.2, 0.2, 8, step: 0.01, unit: " m"),
                 .number("lens", "Focal Length", 70, 16, 135, unit: " mm"),
                 .number("stop", "F-Number", 2.8, 1.2, 22, step: 0.1),
                 .number("compensate", "Framing Compensation", 0, 0, 100, unit: "%"),
                 .number("mix", "Mix", 100, 0, 100, unit: "%")],
        stage: .pixels { ctx in
            guard var p = benchSetup(ctx, useAxis: true) else { return ctx.input }
            let f = ctx.num("lens")
            let focus = ctx.num("focus") * 1000, subject = ctx.num("subject") * 1000
            guard focus != subject, min(focus, subject) > f else { return ctx.input }
            // Thin lens image distance v = f*u/(u-f). Ratio to the sharp
            // reference plane determines the change of scale and the blur disk.
            let ratio = (1 - f / subject) / (1 - f / focus)
            let zoom = 1 + (ratio - 1) * (1 - ctx.num("compensate") / 100)
            let diameter = f / ctx.num("stop") * abs(1 - ratio) * Double(p.c.z) / 36
            // A uniform disk of radius R has per-axis standard deviation R/2.
            // Prefilter in source space before the final magnification.
            let sigma = min(24 * ctx.unit, 36, diameter / (4 * zoom))
            let filtered = ctx.gpu.gaussian(ctx, input: ctx.input, sigma: sigma, repeatEdges: true)
            p.a.x = Float(1 / zoom)
            return benchRender(ctx, "fxOpticalBenchBreathing", p, filtered: filtered)
        })

    /// The regular thumbnail image is a single view. Pack two copies to
    /// demonstrate registration without inventing parallax or requiring media.
    static func opticalBenchPreview(_ candidate: EffectInstance) -> Project? {
        guard candidate.typeID == stereoAnaglyph.id else { return nil }
        var p = Project.new(name: "Stereo alignment", width: 360, height: 360, fps: 30, duration: 2)
        var adjustment = p.makeLayer(name: "Anaglyph", content: .adjustment, size: Vec2(360, 360))
        adjustment.effects = [candidate]
        p.layers = [adjustment]
        let stacked = candidate.choice("layout") == 1
        for i in [0, 1] {
            var eye = p.makeLayer(name: i == 0 ? "Left" : "Right",
                                  content: .image(fileName: "preview", pixelWidth: 720, pixelHeight: 720),
                                  size: Vec2(720, 720))
            let center = Double(i) * 180 + 90
            eye.transform.position = Animated(stacked ? Vec2(180, center) : Vec2(center, 180))
            eye.transform.scale = Animated(stacked ? Vec2(50, 25) : Vec2(25, 50))
            p.layers.append(eye)
        }
        return p
    }
}
