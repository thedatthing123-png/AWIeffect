import Foundation
import Metal

extension ImportedEffectRenderers {
    static let setMatteID = afterEffectsTypeID("ADBE Set Matte3")
    static let sourceSetMatte = EffectDefinition(
        id: setMatteID, name: "Set Matte", category: .keying, aeMatchNames: [],
        summary: "Take transparency from another layer’s source. The source is centered or stretched before its layer transform.",
        params: [.choice("channel", "Use For Matte", ["Red", "Green", "Blue", "Alpha", "Luminance", "Hue",
                                                     "Lightness", "Saturation", "Full", "Off"], 3, ae: 2),
                 .toggle("invert", "Invert Matte", false, ae: 3),
                 .toggle("stretch", "Stretch Matte To Fit", true, ae: 4),
                 .toggle("composite", "Composite Matte With Original", true, ae: 5),
                 .toggle("premultiply", "Premultiply Matte Layer", true, ae: 6)],
        stage: .pixels { ctx in
            guard ctx.effect.imported?.support != .unavailable, let source = ctx.reference else { return ctx.input }
            let output = ctx.temp()
            var p = EffectParams()
            p.i.x = UInt32(max(0, min(9, ctx.effect.choice("channel"))))
            p.i.y = ctx.effect.bool("invert") ? 1 : 0
            p.i.z = ctx.effect.bool("composite") ? 1 : 0
            p.i.w = ctx.effect.bool("premultiply") ? 1 : 0
            let size = ctx.layerPixels ?? SIMD2(Double(ctx.width), Double(ctx.height))
            let origin = ctx.layerPixelOrigin ?? (SIMD2(Double(ctx.width), Double(ctx.height)) - size) * 0.5
            p.a = SIMD4(Float(origin.x), Float(origin.y), Float(size.x), Float(size.y))
            ctx.gpu.run("fxSourceSetMatte", ctx.cb, textures: [ctx.input, output, source], params: p, grid: output)
            return output
        })

    static let sourceScreenKey = EffectDefinition(
        id: afterEffectsTypeID("Keylight 906"), name: "Keylight", category: .keying, aeMatchNames: [],
        summary: "Screen dominance matte with edge despill. Advanced bias, masks and correction groups are retained in the project.",
        params: [
            .color("screen", "Screen Colour", .black, ae: 4),
            .number("gain", "Screen Gain", 100, 0, 500, unit: "%", ae: 5),
            .number("balance", "Screen Balance", 50, 0, 100, unit: "%", ae: 6),
            .number("pre", "Screen Pre-blur", 0, 0, 50, unit: "px", ae: 10),
            .number("black", "Clip Black", 0, 0, 100, unit: "%", ae: 12),
            .number("white", "Clip White", 100, 0, 100, unit: "%", ae: 13),
            .number("softness", "Screen Softness", 0, 0, 100, unit: "px", ae: 16),
            .toggle("matte", "Inspect Matte", false)
        ], stage: .pixels { screenKey($0) })

    private static func screenKey(_ ctx: EffectContext) -> MTLTexture {
        guard ctx.effect.imported?.support != .unavailable else { return ctx.input }
        var p = EffectParams()
        p.a = ctx.effect.color("screen", ctx.time).simd
        let high = max(p.a.x, max(p.a.y, p.a.z))
        let low = min(p.a.x, min(p.a.y, p.a.z))
        guard high - low > 0.0001 else { return ctx.input }
        p.i.x = high == p.a.y ? 1 : (high == p.a.z ? 2 : 0)
        func percent(_ id: String) -> Float { min(1, max(0, Float(ctx.num(id) * 0.01))) }
        p.b = SIMD4(min(5, max(0, Float(ctx.num("gain") * 0.01))), percent("balance"),
                    percent("black"), percent("white"))
        p.i.y = ctx.effect.bool("matte") ? 1 : 0
        let mark = ctx.pool.beginEncodingScope()
        let output = ctx.temp()
        defer { ctx.pool.recycleScratch(since: mark, keeping: { $0 === output }) }
        let plate = ctx.gpu.gaussian(ctx, input: ctx.input, sigma: min(50, ctx.num("pre")) * ctx.unit * 0.5)
        let sigma = min(100, ctx.num("softness")) * ctx.unit * 0.5
        func pass(_ mode: UInt32, _ source: MTLTexture, _ target: MTLTexture) {
            p.i.z = mode
            ctx.gpu.run("fxSourceScreenKey", ctx.cb, textures: [ctx.input, target, source], params: p, grid: target)
        }
        if sigma > 0.05 {
            let matte = ctx.temp()
            pass(1, plate, matte)
            let softened = ctx.gpu.gaussian(ctx, input: matte, sigma: sigma, repeatEdges: true)
            pass(2, softened, output)
        } else {
            pass(0, plate, output)
        }
        return output
    }

    static let sourceTwitch = EffectDefinition(
        id: afterEffectsTypeID("Videocopilot Twitch"), name: "Twitch", category: .distort, aeMatchNames: [],
        summary: "Seeded bursts with synchronized operators. This approximation preserves amount keys. Temporal jumps and advanced operator settings are stored only.",
        params: [
            .number("amount", "Amount", 0, 0, 1000, ae: 2, scrubTravel: 200),
            .number("speed", "Speed", 50, 0, 200, ae: 1),
            .number("seed", "Seed", 0, -32768, 32767, step: 1, ae: 16, scrubTravel: 100),
            .toggle("slide", "Slide", false, ae: 8),
            .number("distance", "Slide Amount", 50, 0, 1000, ae: 45, scrubTravel: 200),
            .angle("direction", "Slide Direction", 0, ae: 49),
            .number("spread", "Slide Spread", 1, 0, 1, step: 0.01, ae: 61),
            .number("smear", "Slide Motion Blur", 100, 0, 100, unit: "%", ae: 14),
            .number("split", "Slide RGB Split", 0, 0, 100, ae: 77),
            .toggle("blur", "Blur", false, ae: 7),
            .number("radius", "Blur Amount", 50, 0, 500, ae: 34),
            .toggle("light", "Light", false, ae: 5),
            .number("lightAmount", "Light Amount", 50, 0, 500, ae: 24),
            .toggle("scale", "Scale", false, ae: 6),
            .number("scaleAmount", "Scale Amount", 50, 0, 500, ae: 29),
            .toggle("color", "Color", false, ae: 4),
            .number("colorAmount", "Color Amount", 50, 0, 500, ae: 18)
        ], stage: .pixels { twitch($0) })

    // Deterministic per interval. Evaluate in source time so backward seeks and
    // a retimed paste produce the same phase without retaining prior frames.
    static func twitchParameters(_ e: EffectInstance, _ time: Double, unit: Double) -> EffectParams {
        func positive(_ key: String) -> Double { min(1000, max(0, e.number(key, time))) }
        let cycles = EffectRate.phase(e, key: "speed", time: time, range: 0...200,
                                     fallback: 50, origin: e.imported?.phaseOrigin ?? 0)
        let tick = floor(cycles * (e.imported?.rateScale ?? 1) * 0.2)
        let seed = min(32767, max(-32768, e.number("seed", time).rounded()))
        func sample(_ index: Double) -> Double {
            let h = sin(tick * 41.347 + seed * 15.97 + index * 77.33) * 21619.329
            return h - floor(h)
        }
        let strength = positive("amount") * 0.01 * (0.2 + 0.8 * sample(1))
        let axis = e.number("direction", time) / 180 + (sample(2) - 0.5) * min(1, positive("spread"))
        let distance = e.bool("slide") ? positive("distance") * strength * unit * (sample(3) < 0.5 ? -1 : 1) : 0
        let dx = distance * cos(axis * .pi), dy = distance * sin(axis * .pi)
        let smear = min(1, positive("smear") * 0.01)
        var p = EffectParams()
        p.a = SIMD4(Float(dx), Float(dy), Float(smear), Float(min(1, positive("split") * 0.01)))
        p.i.x = UInt32(min(32, max(1, ceil(abs(distance) * smear))))
        let zoom = e.bool("scale") ? 1 + strength * positive("scaleAmount") * 0.01 : 1
        let stops = e.bool("light") ? min(4, strength * positive("lightAmount") * 0.02) : 0
        let hue = e.bool("color") ? strength * positive("colorAmount") * 0.01 * (sample(4) - 0.5) : 0
        let blur = e.bool("blur") ? min(128, strength * positive("radius") * unit * 0.1) : 0
        p.b = SIMD4(Float(1 / zoom), Float(exp2(stops)), Float(hue * 2 * .pi), Float(blur))
        return p
    }

    private static func twitch(_ ctx: EffectContext) -> MTLTexture {
        guard ctx.effect.imported?.support != .unavailable, ctx.num("amount") > 0 else { return ctx.input }
        let p = twitchParameters(ctx.effect, ctx.time, unit: ctx.unit)
        let transform = p.a.x != 0 || p.a.y != 0 || p.b.x != 1 || p.b.y != 1 || p.b.z != 0
        guard transform || p.b.w > 0.05 else { return ctx.input }
        let mark = ctx.pool.beginEncodingScope()
        let filtered = ctx.gpu.gaussian(ctx, input: ctx.input, sigma: Double(p.b.w), repeatEdges: true)
        let result = transform ? ctx.temp() : filtered
        if transform {
            ctx.gpu.run("fxSourceTwitch", ctx.cb, textures: [filtered, result], params: p, grid: result)
        }
        ctx.pool.recycleScratch(since: mark, keeping: { $0 === result })
        return result
    }
}
