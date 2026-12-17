import Foundation
import Metal

extension EffectRegistry {
    static let signalLab = [predictorDrift, bayerPhase, scanInterleave, bandStop, bitplaneSlip]
    static let signalLabKernels = ["fxSignalPredictor", "fxSignalBayer", "fxSignalInterleave",
                                   "fxSignalBandStop", "fxSignalBitplane"]

    private static let signalMix = ParamDef.number("mix", "Mix", 100, 0, 100, unit: "%")
    private static let signalClock: [ParamDef] = [
        .number("speed", "Patterns / s", 6, -30, 30, step: 0.1),
        .number("seed", "Seed", 17, 0, 65535, step: 1)
    ]

    private static func signalPass(_ ctx: EffectContext, _ kernel: String, _ a: SIMD4<Float>,
                                   _ flags: SIMD4<UInt32> = .zero, clock: Bool = false,
                                   taps: [SIMD4<Float>]? = nil) -> MTLTexture {
        guard ctx.num("mix") > 0 else { return ctx.input }
        var p = EffectParams()
        p.a = a
        p.i = flags
        p.c = layerRect(ctx)
        if let origin = ctx.layerPixelOrigin {
            p.c.x = Float(origin.x)
            p.c.y = Float(origin.y)
        }
        p.d.w = Float(ctx.num("mix") / 100)
        if clock {
            let phase = EffectRate.phase(ctx.effect, key: "speed", time: ctx.time, range: -30...30, fallback: 6)
            let frame = phase.isFinite ? floor(phase).truncatingRemainder(dividingBy: 4294967296) : 0
            p.i.z = UInt32(truncatingIfNeeded: Int64(frame))
            p.i.w = UInt32(ctx.num("seed").rounded())
        }
        let output = ctx.temp()
        if let taps {
            ctx.gpu.run(kernel, ctx.cb, textures: [ctx.input, output], params: p, extra: taps, grid: output)
        } else {
            ctx.gpu.run(kernel, ctx.cb, textures: [ctx.input, output], params: p, grid: output)
        }
        return output
    }

    static let predictorDrift = EffectDefinition(
        id: "awi.predictorDrift", name: "Predictor Drift", category: .glitch, aeMatchNames: [],
        summary: "Encode the change from one pixel to the next. Lower the slope for stair-stepped edges or lose packets to leave bands of incorrect color until the next reset.",
        params: [.number("slope", "Max Change / Pixel", 7, 1, 100, step: 0.5, unit: "%"),
                 .number("levels", "Steps per Direction", 5, 1, 64, step: 1),
                 .number("reset", "Reset Interval", 48, 8, 128, step: 1, unit: "px"),
                 .number("loss", "Packet Loss", 22, 0, 100, unit: "%"),
                 .number("rows", "Packet Height", 5, 1, 64, step: 1, unit: "px")] + signalClock + [signalMix],
        stage: .pixels { ctx in
            let slope = ctx.num("slope") / (100 * max(0.01, ctx.unit))
            let interval = min(128, max(4, (ctx.num("reset") * ctx.unit).rounded()))
            let rows = max(1, (ctx.num("rows") * ctx.unit).rounded())
            return signalPass(ctx, "fxSignalPredictor",
                              SIMD4(Float(slope), Float(ctx.num("levels").rounded()),
                                    Float(ctx.num("loss") / 100), Float(rows)),
                              SIMD4(UInt32(interval), 0, 0, 0), clock: true)
        })

    static let bayerPhase = EffectDefinition(
        id: "awi.bayerPhase", name: "Bayer Phase", category: .glitch, aeMatchNames: [],
        summary: "Sample a virtual RGGB sensor. Raise pitch for colored moiré on fine detail. Change the decoder pattern to deliberately read the wrong color sites.",
        params: [.number("pitch", "Photosite Pitch", 3, 1, 40, step: 0.1, unit: "px"),
                 .choice("decoder", "Decoder Pattern", ["RGGB", "GRBG", "GBRG", "BGGR"], 0),
                 .number("shiftX", "Grid Phase X", 0, -100, 100, unit: "%"),
                 .number("shiftY", "Grid Phase Y", 0, -100, 100, unit: "%"),
                 .number("chroma", "Chroma Recovery", 120, 0, 200, unit: "%"), signalMix],
        stage: .pixels { ctx in
            let pattern = UInt32(min(3, max(0, ctx.effect.choice("decoder"))))
            return signalPass(ctx, "fxSignalBayer",
                              SIMD4(Float(max(1, ctx.num("pitch") * ctx.unit)), Float(ctx.num("chroma") / 100),
                                    Float(ctx.num("shiftX") / 50), Float(ctx.num("shiftY") / 50)),
                              SIMD4(pattern & 1, pattern >> 1, 0, 0))
        })

    static let scanInterleave = EffectDefinition(
        id: "awi.scanInterleave", name: "Scan Interleaver", category: .glitch, aeMatchNames: [],
        summary: "Rewire scan lines in groups by reversing their binary addresses. Stack an inverse copy with matching settings to restore opaque footage. Set speed to zero to freeze the pattern.",
        params: [.choice("lanes", "Lines per Packet", ["4", "8", "16", "32", "64"], 2),
                 .number("height", "Line Height", 3, 1, 24, step: 1, unit: "px"),
                 .number("density", "Affected Packets", 65, 0, 100, unit: "%"),
                 .choice("direction", "Scan Direction", ["Rows", "Columns"], 0),
                 .toggle("inverse", "Inverse", false)] + signalClock + [signalMix],
        stage: .pixels { ctx in
            guard ctx.num("density") > 0 else { return ctx.input }
            let bits = UInt32(2 + min(4, max(0, ctx.effect.choice("lanes"))))
            let columns = ctx.effect.choice("direction") == 1
            let height = max(1, (ctx.num("height") * ctx.unit).rounded())
            return signalPass(ctx, "fxSignalInterleave",
                              SIMD4(Float(height), Float(ctx.num("density") / 100), columns ? 1 : 0, 0),
                              SIMD4(bits, ctx.effect.bool("inverse") ? 1 : 0, 0, 0), clock: true)
        })

    static let bandStop = EffectDefinition(
        id: "awi.bandStop", name: "Band Stop", category: .glitch, aeMatchNames: [],
        summary: "Target repetitive detail by stripe spacing. Point the axis across the stripes. Negative gain suppresses the band and positive gain exaggerates its ringing.",
        params: [.number("period", "Stripe Period", 6, 2, 14, step: 0.1, unit: "px"),
                 .number("width", "Bandwidth", 60, 15, 120, unit: "%"),
                 .angle("axis", "Filter Axis", 0),
                 .number("gain", "Band Gain", -100, -100, 200, unit: "%"),
                 .choice("channel", "Channel", ["RGB", "Luma", "Chroma"], 0), signalMix],
        stage: .pixels { ctx in
            guard ctx.num("gain") != 0, ctx.num("mix") > 0 else { return ctx.input }
            let axis = ctx.num("axis") * .pi / 180
            let stride = max(1, ctx.unit)
            let period = ctx.num("period") * ctx.unit / stride
            // A preview below Nyquist cannot represent the target. Fade the band
            // out over the last half pixel instead of attacking an aliased period.
            let visibility = min(1, max(0, (period - 1.5) * 2))
            guard visibility > 0 else { return ctx.input }
            let weights = signalBandWeights(period: max(2, period), width: ctx.num("width") / 100)
            let channel = UInt32(min(2, max(0, ctx.effect.choice("channel"))))
            return signalPass(ctx, "fxSignalBandStop",
                              SIMD4(Float(cos(axis) * stride), Float(sin(axis) * stride),
                                    Float(ctx.num("gain") / 100 * visibility), 0),
                              SIMD4(UInt32(weights.count), channel, 0, 0), taps: weights)
        })

    // Blackman-windowed difference of two ideal low-pass filters. Project
    // out DC, then normalize the symmetric FIR at the requested frequency.
    // The center weight is implicit in the shader's paired differences.
    static func signalBandWeights(period: Double, width: Double) -> [SIMD4<Float>] {
        let f = 1 / min(14, max(2, period))
        let halfWidth = f * min(1.2, max(0.15, width)) / 2
        let lo = f - halfWidth, hi = min(0.5, f + halfWidth)
        let radius = 12
        var window = [Double](), taps = [Double]()
        for i in 1..<radius {
            let x = Double(i) * .pi
            let w = 0.42 + 0.5 * cos(x / 12) + 0.08 * cos(x / 6)
            window.append(w)
            taps.append(w * (sin(2 * hi * x) - sin(2 * lo * x)) / x)
        }
        let dc = (2 * (hi - lo) + 2 * taps.reduce(0, +)) / (1 + 2 * window.reduce(0, +))
        var gain = 0.0
        for i in taps.indices {
            taps[i] -= dc * window[i]
            gain += 2 * taps[i] * (cos(2 * .pi * f * Double(i + 1)) - 1)
        }
        return taps.map { SIMD4(Float($0 / max(1e-8, gain)), 0, 0, 0) }
    }

    static let bitplaneSlip = EffectDefinition(
        id: "awi.bitplaneSlip", name: "Bitplane Slip", category: .glitch, aeMatchNames: [],
        summary: "Borrow a range of bits from a displaced copy of the image. Move the high bits for bold silhouettes or the low bits for granular breakup.",
        params: [.number("bit", "Highest Bit", 7, 0, 7, step: 1),
                 .number("count", "Planes Below and Including", 2, 1, 8, step: 1),
                 .choice("channel", "Channel", ["RGB", "Red", "Green", "Blue"], 0),
                 .number("distance", "Displacement", 18, -256, 256, step: 0.1, unit: "px"),
                 .angle("axis", "Slip Axis", 0), signalMix],
        stage: .pixels { ctx in
            guard ctx.num("distance") != 0 else { return ctx.input }
            let high = Int(ctx.num("bit").rounded())
            let low = max(0, high + 1 - Int(ctx.num("count").rounded()))
            let mask = UInt32((1 << (high + 1)) - (1 << low))
            let channel = UInt32(min(3, max(0, ctx.effect.choice("channel"))))
            let axis = ctx.num("axis") * .pi / 180
            let offset = ctx.num("distance") * ctx.unit
            return signalPass(ctx, "fxSignalBitplane",
                              SIMD4(Float(cos(axis) * offset), Float(sin(axis) * offset), 0, 0),
                              SIMD4(mask, channel, 0, 0))
        })
}
