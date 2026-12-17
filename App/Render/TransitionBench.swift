import Foundation
import Metal

extension EffectRegistry {
    static let transitionBench = [focusHandoff, filmPulldown, dyeWashout, vortexWake]
    static let transitionBenchKernels = ["fxBenchFocusHandoff", "fxBenchFilmPulldown",
                                         "fxBenchDyeWashout", "fxBenchVortexWake"]

    private static let benchTiming: [ParamDef] = [
        .number("progress", "Progress", 50, 0, 100, unit: "%"),
        .choice("direction", "Direction", ["Exit", "Enter"], 0),
        .choice("ease", "Easing", ["Linear", "Ease In", "Ease Out", "Ease In-Out"], 0)
    ]

    /// All motion is a function of the evaluated progress. No previous frame
    /// or wall clock is read, so a reversed track retraces the same movement.
    private static func benchTransition(_ id: String, _ name: String, _ summary: String,
                                        _ controls: [ParamDef],
                                        encode: @escaping (EffectContext, EffectParams) -> MTLTexture) -> EffectDefinition {
        EffectDefinition(id: id, name: name, category: .transition, aeMatchNames: [],
                         summary: summary, params: benchTiming + controls, stage: .pixels { ctx in
            let phase = ease28(ctx.num("progress") / 100, ctx.effect.choice("ease"))
            let t = ctx.effect.choice("direction") == 1 ? 1 - phase : phase
            guard t > 0 else { return ctx.input }
            if t >= 1 {
                let out = ctx.temp()
                ctx.gpu.run("fxClear", ctx.cb, textures: [out], grid: out)
                return out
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
            let pivot = ctx.effect.value("center")?.point(at: ctx.time) ?? Vec2(0.5, 0.5)
            p.d.x = p.c.x + Float(min(4, max(-4, pivot.x))) * p.c.z
            p.d.y = p.c.y + Float(min(4, max(-4, pivot.y))) * p.c.w
            let angle = ctx.num("axis").truncatingRemainder(dividingBy: 360) * .pi / 180
            p.b.x = Float(cos(angle))
            p.b.y = Float(sin(angle))
            p.b.z = max(1, abs(p.b.x) * p.c.z + abs(p.b.y) * p.c.w)
            return encode(ctx, p)
        })
    }

    static let focusHandoff = benchTransition(
        "awi.focusHandoff", "Focus Handoff",
        "Pull a tilted plane out of focus and hand the shot to the layer below. Tilt delays one side. Breathing changes framing around the lens center.",
        [.point("center", "Lens Center", Vec2(0.5, 0.5)),
         .angle("axis", "Focus Axis", -22),
         .number("tilt", "Plane Tilt", 74, -100, 100, unit: "%"),
         .number("overlap", "Focus Overlap", 56, 15, 100, unit: "%"),
         .number("radius", "Defocus Radius", 20, 0, 56, unit: "px"),
         .number("breathing", "Lens Breathing", 7, -25, 40, unit: "%"),
         .number("squeeze", "Aperture Squeeze", 1.35, 0.5, 2.5, step: 0.05)]
    ) { ctx, input in
        var p = input
        p.a.y = Float(ctx.num("tilt") / 100)
        p.a.z = Float(ctx.num("overlap") / 100)
        p.a.w = Float(min(90, ctx.num("radius") * ctx.unit))
        p.b.w = Float(ctx.num("breathing") / 100)
        p.d.z = Float(ctx.num("squeeze"))
        p.d.w = max(0, (p.a.w - 4) / 10)
        let out = ctx.temp()
        let mark = ctx.pool.beginEncodingScope()
        defer { ctx.pool.recycleScratch(since: mark) { _ in false } }
        // A bounded optical low pass fills the spaces between pupil samples.
        // The original texture stays available to pixels still in focus.
        let soft = p.d.w > 0.05 ? ctx.gpu.gaussian(ctx, input: ctx.input, sigma: Double(p.d.w)) : ctx.input
        ctx.gpu.run("fxBenchFocusHandoff", ctx.cb, textures: [ctx.input, out, soft], params: p, grid: out)
        return out
    }

    /// Normalized driven wheel position over the engagement arc of a four-slot
    /// external Geneva mechanism. Both ends have zero instantaneous speed.
    static func benchGateTravel(_ phase: Double) -> Double {
        let theta = (min(1, max(0, phase)) - 0.5) * .pi / 2
        let ratio = sqrt(0.5)
        return 0.5 + 2 / .pi * atan2(ratio * sin(theta), 1 - ratio * cos(theta))
    }

    static let filmPulldown = benchTransition(
        "awi.filmPulldown", "Film Pulldown",
        "Advance a print through the gate with an intermittent sprocket. Open the shutter for vertical streaks or close it for a sharp registration jump.",
        [.angle("axis", "Transport Direction", 90),
         .number("shutter", "Exposure During Pull", 14, 0, 40, unit: "%"),
         .number("weave", "Side Play", 2, -40, 40, unit: "px"),
         .number("rock", "Gate Rock", -1.2, -12, 12, step: 0.1, unit: "°"),
         .number("dwell", "Registration Hold", 8, 0, 35, unit: "%")]
    ) { ctx, input in
        var p = input
        let dwell = ctx.num("dwell") / 100
        let phase = (Double(p.a.x) - dwell) / (1 - dwell)
        guard phase > 0 else { return ctx.input }
        let shutter = ctx.num("shutter") / 100 * (4 * phase * (1 - phase))
        let count = shutter > 0 ? 21 : 1
        let span = Double(p.b.z)
        let arc = ctx.num("rock") * .pi / 180
        let play = ctx.num("weave") * ctx.unit
        var taps: [SIMD4<Float>] = []
        for i in 0..<count {
            let exposure = phase + ((Double(i) + 0.5) / Double(count) - 0.5) * shutter
            let travel = benchGateTravel(exposure)
            let bell = 4 * travel * (1 - travel)
            let rock = arc * bell
            let side = play * bell * cos(.pi * travel)
            let length = Float(travel * span)
            taps.append(SIMD4(p.b.x * length - p.b.y * Float(side),
                              p.b.y * length + p.b.x * Float(side), Float(cos(rock)), Float(sin(rock))))
        }
        let trail = benchGateTravel(phase + shutter / 2) - benchGateTravel(phase - shutter / 2)
        p.a.y = Float(phase)
        p.a.z = Float(span * trail / Double(count))
        p.i.x = UInt32(count)
        let out = ctx.temp()
        let mark = ctx.pool.beginEncodingScope()
        defer { ctx.pool.recycleScratch(since: mark) { _ in false } }
        var source = ctx.input
        if p.a.z > 1 {
            // Integrate the gap between adjacent exposure samples along the
            // transport axis only. Avoid separate outlines on high-contrast type.
            let prefiltered = ctx.temp()
            p.i.y = 1
            ctx.gpu.run("fxBenchFilmPulldown", ctx.cb, textures: [source, prefiltered],
                        params: p, extra: taps, grid: prefiltered)
            source = prefiltered
            p.i.y = 0
        }
        ctx.gpu.run("fxBenchFilmPulldown", ctx.cb, textures: [source, out], params: p, extra: taps, grid: out)
        return out
    }

    static let dyeWashout = benchTransition(
        "awi.dyeWashout", "Dye Washout",
        "Fade a color print by depleting cyan, magenta and yellow dyes independently. Raise Density Hold to keep dark details after the clear areas have gone.",
        [.number("cyan", "Cyan Fade Rate", 2.2, 0.25, 5, step: 0.05),
         .number("magenta", "Magenta Fade Rate", 0.65, 0.25, 5, step: 0.05),
         .number("yellow", "Yellow Fade Rate", 1.65, 0.25, 5, step: 0.05),
         .number("hold", "Density Hold", 74, 0, 100, unit: "%"),
         .number("base", "Film Base Fade", 1.25, 0.25, 4, step: 0.05)]
    ) { ctx, input in
        var p = input
        let carrier = max(0, 1 - Double(p.a.x))
        p.a.y = Float(pow(carrier, ctx.num("cyan")))
        p.a.z = Float(pow(carrier, ctx.num("magenta")))
        p.a.w = Float(pow(carrier, ctx.num("yellow")))
        p.b.x = Float(pow(carrier, ctx.num("base")))
        p.b.y = Float(ctx.num("hold") / 100)
        let out = ctx.temp()
        ctx.gpu.run("fxBenchDyeWashout", ctx.cb, textures: [ctx.input, out], params: p, grid: out)
        return out
    }

    static let vortexWake = benchTransition(
        "awi.vortexWake", "Vortex Wake",
        "Drive a pair of opposing eddies through the picture. Circulation bends the reveal. Image Carry chooses how much artwork travels with the fluid.",
        [.point("center", "Wake Midpoint", Vec2(0.5, 0.5)),
         .angle("axis", "Flow Direction", -12),
         .number("span", "Eddy Separation", 38, 8, 90, unit: "%"),
         .number("curl", "Circulation", 2.8, -4, 4, step: 0.05),
         .number("carry", "Image Carry", 78, 0, 100, unit: "%"),
         .number("softness", "Softness", 4, 0, 35, unit: "%")]
    ) { ctx, input in
        var p = input
        p.a.y = max(1, min(p.c.z, p.c.w) * Float(ctx.num("span") / 200))
        p.a.z = Float(ctx.num("curl"))
        p.a.w = Float(ctx.num("carry") / 100)
        p.b.w = max(0.8, p.b.z * Float(ctx.num("softness") / 100))
        let out = ctx.temp()
        ctx.gpu.run("fxBenchVortexWake", ctx.cb, textures: [ctx.input, out], params: p, grid: out)
        return out
    }
}
