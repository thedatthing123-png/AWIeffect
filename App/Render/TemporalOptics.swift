import Foundation
import Metal

extension EffectRegistry {
    static let temporalOptics = [diffractionGrating, rollingShutter, photoelasticStress, catEyeBokeh]

    // c is the unpadded source rectangle. d.xy is the optical center in the same
    // pixel space, including fractional margins on nested or downscaled layers.
    private static func temporalOpticsPass(_ ctx: EffectContext, _ kernel: String,
                                           _ a: SIMD4<Float>, _ b: SIMD4<Float> = .zero,
                                           pupilSigma: Double? = nil) -> MTLTexture {
        let amount = ctx.num("mix") / 100
        guard amount > 0 else { return ctx.input }
        var p = EffectParams()
        p.a = a
        p.b = b
        p.c = layerRect(ctx)
        if let origin = ctx.layerPixelOrigin {
            p.c.x = Float(origin.x)
            p.c.y = Float(origin.y)
        }
        let pivot = ctx.effect.value("center")?.point(at: ctx.time) ?? Vec2(0.5, 0.5)
        let x = Float(min(100, max(-100, pivot.x)))
        let y = Float(min(100, max(-100, pivot.y)))
        p.d = SIMD4(p.c.x + x * p.c.z, p.c.y + y * p.c.w, 0, Float(amount))
        let out = ctx.temp()
        var textures = [ctx.input, out]
        if let pupilSigma {
            // Filter sub-sample detail before integrating a large pupil. The
            // original texture remains available as the exact coverage matte.
            textures.append(ctx.gpu.gaussian(ctx, input: ctx.input, sigma: pupilSigma, repeatEdges: true))
        }
        ctx.gpu.run(kernel, ctx.cb, textures: textures, params: p, grid: out)
        return out
    }

    static let diffractionGrating = EffectDefinition(
        id: "awi.diffractionGrating", name: "Diffraction Grating", category: .color, aeMatchNames: [],
        summary: "Split bright details into two spectra. Turn the spectral axis and pull the colors apart with the grating density. Use an adjustment over a dark plate for light trails.",
        params: [.number("distance", "Projection Distance", 48, 0, 120, unit: "px"),
                 .number("density", "Grating Density", 850, 250, 1100, step: 1, unit: "lines/mm"),
                 .angle("axis", "Spectral Axis", 0),
                 .number("threshold", "Highlight Threshold", 42, 0, 100, unit: "%"),
                 .number("intensity", "Diffracted Light", 85, 0, 180, unit: "%"),
                 .number("mix", "Mix", 100, 0, 100, unit: "%")],
        stage: .pixels { ctx in
            guard ctx.num("distance") > 0, ctx.num("intensity") > 0 else { return ctx.input }
            let axis = ctx.num("axis") * .pi / 180
            return temporalOpticsPass(ctx, "fxTemporalGrating",
                SIMD4(Float(ctx.num("distance") * ctx.unit), Float(ctx.num("density") * 1e-6),
                      Float(ctx.num("threshold") / 100), Float(ctx.num("intensity") / 100)),
                SIMD4(Float(cos(axis)), Float(sin(axis)), 0, 0))
        })

    static let rollingShutter = EffectDefinition(
        id: "awi.rollingShutter", name: "Rolling Shutter", category: .distort, aeMatchNames: [],
        summary: "Simulate a vibrating camera exposing the current image row by row. Reverse the readout to flip the bend. Set speed to zero and animate phase to pose the distortion.",
        params: [.number("travel", "Horizontal Travel", 14, 0, 140, unit: "px"),
                 .number("roll", "Camera Roll", 5, -35, 35, unit: "°"),
                 .point("center", "Roll Pivot", Vec2(0.5, 0.5)),
                 .number("readout", "Cycles per Scan", 0.78, -3, 3, step: 0.01),
                 .number("exposure", "Exposure per Cycle", 9, 0, 40, unit: "%"),
                 .angle("phase", "Vibration Phase", 0),
                 .number("speed", "Vibration Cycles / s", 1.25, -6, 6, step: 0.01),
                 .number("mix", "Mix", 100, 0, 100, unit: "%")],
        stage: .pixels { ctx in
            guard ctx.num("travel") != 0 || ctx.num("roll") != 0 else { return ctx.input }
            let phase = EffectRate.phase(ctx.effect, key: "speed", time: ctx.time, range: -6...6, fallback: 1.25)
            let cycles = (phase + ctx.num("phase") / 360).truncatingRemainder(dividingBy: 1)
            return temporalOpticsPass(ctx, "fxTemporalShutter",
                SIMD4(Float(ctx.num("travel") * ctx.unit), Float(ctx.num("roll") * .pi / 180),
                      Float(ctx.num("readout")), Float(ctx.num("exposure") / 100)),
                SIMD4(Float(cycles), 0, 0, 0))
        })

    static let photoelasticStress = EffectDefinition(
        id: "awi.photoelasticStress", name: "Photoelastic Stress", category: .stylize, aeMatchNames: [],
        summary: "Press a pair of contacts into backlit artwork under crossed polarizers. Keyframe the load to send interference bands through the material. Turn the polarizer to move the dark lobes.",
        params: [.point("center", "Contact Midpoint", Vec2(0.5, 0.5)),
                 .angle("axis", "Contact Axis", -25),
                 .number("span", "Contact Separation", 62, 5, 160, unit: "%"),
                 .number("load", "Load", 38, 0, 100, unit: "%"),
                 .angle("polarizer", "Polarizer", 15),
                 .number("mix", "Mix", 85, 0, 100, unit: "%")],
        stage: .pixels { ctx in
            guard ctx.num("load") > 0 else { return ctx.input }
            let axis = ctx.num("axis") * .pi / 180
            let analyzer = 2 * ctx.num("polarizer") * .pi / 180
            return temporalOpticsPass(ctx, "fxTemporalStress",
                SIMD4(Float(cos(axis)), Float(sin(axis)), Float(ctx.num("span") / 200), Float(ctx.num("load") / 100)),
                SIMD4(Float(cos(analyzer)), Float(sin(analyzer)), 0, 0))
        })

    static let catEyeBokeh = EffectDefinition(
        id: "awi.catEyeBokeh", name: "Cat-Eye Bokeh", category: .blur, aeMatchNames: [],
        summary: "Defocus a field of lights through a wide lens. Round highlights near the optical center taper into curved slivers at the edges. Move the center to frame a subject.",
        params: [.point("center", "Optical Center", Vec2(0.5, 0.5)),
                 .number("radius", "Defocus Radius", 10, 0, 48, unit: "px"),
                 .number("clip", "Barrel Clipping", 78, 0, 100, unit: "%"),
                 .number("highlights", "Highlight Weight", 75, 0, 200, unit: "%"),
                 .number("mix", "Mix", 100, 0, 100, unit: "%")],
        stage: .pixels { ctx in
            guard ctx.num("radius") > 0 else { return ctx.input }
            let radius = ctx.num("radius") * ctx.unit
            return temporalOpticsPass(ctx, "fxTemporalBokeh",
                SIMD4(Float(radius), Float(ctx.num("clip") / 100), Float(ctx.num("highlights") / 100), 0),
                pupilSigma: min(6, max(0, 0.105 * radius - 0.25)))
        })
}
