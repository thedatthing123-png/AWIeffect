import Foundation
import Metal

extension EffectRegistry {
    static let signalBench = [fieldRepair, chromaSiting, waveletGate, cableReflection, scanExposure]
    static let signalBenchKernels = ["fxSBField", "fxSBChroma", "fxSBWavelet", "fxSBReflection", "fxSBExposure"]

    private static let signalBenchMix = ParamDef.number("mix", "Mix", 100, 0, 100, unit: "%")

    private static func signalBenchRun(_ ctx: EffectContext, _ name: String, _ settings: EffectParams) -> MTLTexture {
        let mix = ctx.num("mix")
        guard mix > 0 else { return ctx.input }
        var p = settings
        p.c = layerRect(ctx)
        if let origin = ctx.layerPixelOrigin {
            p.c.x = Float(origin.x)
            p.c.y = Float(origin.y)
        }
        guard p.c.x.isFinite, p.c.y.isFinite, p.c.z.isFinite, p.c.w.isFinite else { return ctx.input }
        p.c.z = max(1, p.c.z)
        p.c.w = max(1, p.c.w)
        p.d.w = Float(mix / 100)
        let out = ctx.temp()
        ctx.gpu.run(name, ctx.cb, textures: [ctx.input, out], params: p, grid: out)
        return out
    }

    private static func signalBenchPhase(_ ctx: EffectContext, fallback: Double) -> Double {
        let cycles = EffectRate.phase(ctx.effect, key: "speed", time: ctx.time, range: -2...2, fallback: fallback)
        let setting = ctx.num("phase").truncatingRemainder(dividingBy: 360) / 360
        return ((cycles.isFinite ? cycles : 0) + setting).truncatingRemainder(dividingBy: 1)
    }

    static let fieldRepair = EffectDefinition(
        id: "awi.fieldRepair", name: "Field Repair", category: .glitch, aeMatchNames: [],
        summary: "Keep one field of a woven image. Repair alternating comb teeth using the nearest matching edge direction, or rebuild every missing line from the kept field.",
        params: [.choice("keep", "Keep Field", ["Top (even)", "Bottom (odd)"], 0),
                 .choice("method", "Repair", ["Combs Only", "Rebuild Field"], 0),
                 .number("threshold", "Comb Threshold", 6, 0, 60, unit: "%"),
                 .number("pitch", "Line Height", 1, 1, 5, step: 1, unit: "px"),
                 .toggle("follow", "Follow Diagonals", true), signalBenchMix],
        stage: .pixels { ctx in
            guard ctx.unit.isFinite, ctx.unit > 0 else { return ctx.input }
            var p = EffectParams()
            p.a.x = Float(ctx.num("threshold") / 100)
            p.i.x = ctx.effect.choice("keep") == 1 ? 1 : 0
            p.i.y = ctx.effect.choice("method") == 1 ? 1 : 0
            p.i.z = ctx.effect.bool("follow") ? 1 : 0
            p.i.w = UInt32(min(32, max(1, (ctx.num("pitch") * ctx.unit).rounded())))
            return signalBenchRun(ctx, "fxSBField", p)
        })

    static let chromaSiting = EffectDefinition(
        id: "awi.chromaSiting", name: "Chroma Siting", category: .glitch, aeMatchNames: [],
        summary: "Reconstruct color on a 4:2:0, 4:2:2 or 4:1:1 sampling grid. Move that grid in chroma samples while keeping each pixel's brightness and matte.",
        params: [.choice("layout", "Sampling", ["4:2:0", "4:2:2", "4:1:1"], 0),
                 .choice("siting", "Sample Location", ["Centered", "Left", "Top Left"], 1),
                 .choice("filter", "Reconstruction", ["Linear", "Nearest"], 0),
                 .number("pitch", "Sample Scale", 2, 1, 6, step: 0.1, unit: "x"),
                 .number("shiftX", "Horizontal Shift", 0.5, -2, 2, step: 0.05),
                 .number("shiftY", "Vertical Shift", 0, -2, 2, step: 0.05), signalBenchMix],
        stage: .pixels { ctx in
            guard ctx.unit.isFinite, ctx.unit > 0 else { return ctx.input }
            var p = EffectParams()
            let layout = ctx.effect.choice("layout"), siting = ctx.effect.choice("siting")
            let cell = SIMD2<Float>(layout == 2 ? 4 : 2, layout == 0 ? 2 : 1)
            let step = Float(min(32, max(0.5, ctx.num("pitch") * ctx.unit)))
            p.a = SIMD4(cell.x * step, cell.y * step, Float(ctx.num("shiftX")), Float(ctx.num("shiftY")))
            p.b = SIMD4(siting == 0 ? p.a.x / 2 : step / 2, siting == 2 ? step / 2 : p.a.y / 2, step, 0)
            p.i.x = UInt32(cell.x)
            p.i.y = UInt32(cell.y)
            p.i.z = ctx.effect.choice("filter") == 1 ? 1 : 0
            return signalBenchRun(ctx, "fxSBChroma", p)
        })

    static let waveletGate = EffectDefinition(
        id: "awi.waveletGate", name: "Wavelet Gate", category: .glitch, aeMatchNames: [],
        summary: "Reduce fine and broad Haar detail separately. Favor one edge direction or restrict the filter to color. Use small thresholds for cleanup and larger values for a compressed graphic look.",
        params: [.number("threshold", "Detail Threshold", 34, 0, 100, unit: "%"),
                 .number("coarse", "Broad Detail Loss", 65, 0, 150, unit: "%"),
                 .number("bias", "Horizontal Bias", 18, -100, 100, unit: "%"),
                 .number("pitch", "Sample Spacing", 2, 1, 6, step: 1, unit: "px"),
                 .choice("mode", "Channel", ["RGB", "Luma", "Chroma"], 0), signalBenchMix],
        stage: .pixels { ctx in
            guard ctx.num("threshold") > 0, ctx.unit.isFinite, ctx.unit > 0 else { return ctx.input }
            var p = EffectParams()
            p.a = SIMD4(Float(ctx.num("threshold") / 200), Float(ctx.num("coarse") / 100),
                        Float(ctx.num("bias") / 100), 0)
            p.i.x = UInt32(min(32, max(1, (ctx.num("pitch") * ctx.unit).rounded())))
            p.i.y = UInt32(min(2, max(0, ctx.effect.choice("mode"))))
            return signalBenchRun(ctx, "fxSBWavelet", p)
        })

    static let cableReflection = EffectDefinition(
        id: "awi.cableReflection", name: "Cable Reflection", category: .glitch, aeMatchNames: [],
        summary: "Echo a video edge along the signal path. Reverse the reflection polarity for dark ringing. Raise Return to spread the echo across repeated reflections.",
        params: [.number("delay", "Round Trip", 12, 0, 80, step: 0.1, unit: "px"),
                 .angle("axis", "Signal Path", 0),
                 .number("gain", "Reflection", 42, -85, 85, unit: "%"),
                 .number("return", "Return", 53, 0, 85, unit: "%"),
                 .number("wander", "Delay Drift", 28, 0, 80, unit: "%"),
                 .angle("phase", "Drift Phase", 0),
                 .number("speed", "Drift Cycles / s", 0.45, -2, 2, step: 0.01),
                 .choice("mode", "Channel", ["RGB", "Luma", "Chroma"], 0), signalBenchMix],
        stage: .pixels { ctx in
            guard ctx.num("gain") != 0, ctx.num("delay") > 0,
                  ctx.unit.isFinite, ctx.unit > 0 else { return ctx.input }
            let phase = signalBenchPhase(ctx, fallback: 0.45)
            let drift = 1 + ctx.num("wander") / 100 * sin(2 * .pi * phase)
            let delay = min(1024, ctx.num("delay") * ctx.unit * drift)
            let theta = ctx.num("axis").truncatingRemainder(dividingBy: 360) * .pi / 180
            var p = EffectParams()
            p.a = SIMD4(Float(delay * cos(theta)), Float(delay * sin(theta)),
                        Float(ctx.num("gain") / 100), Float(ctx.num("return") / 100))
            p.i.y = UInt32(min(2, max(0, ctx.effect.choice("mode"))))
            return signalBenchRun(ctx, "fxSBReflection", p)
        })

    static let scanExposure = EffectDefinition(
        id: "awi.scanExposure", name: "Scan Exposure", category: .glitch, aeMatchNames: [],
        summary: "Expose a rolling sensor under a pulsed lamp. Set the lit fraction and shutter duration in lamp cycles. A full-cycle shutter cancels the bands. Zero speed freezes the scan.",
        params: [.number("cycles", "Cycles per Scan", 4.6, 0.5, 16, step: 0.05),
                 .number("duty", "Light Duty", 46, 5, 95, unit: "%"),
                 .number("exposure", "Shutter Cycles", 0.32, 0.05, 2, step: 0.01),
                 .number("depth", "Modulation", 38, 0, 80, unit: "%"),
                 .choice("scan", "Readout", ["Down", "Up", "Right", "Left"], 0),
                 .angle("phase", "Lamp Phase", 0),
                 .number("speed", "Beat Cycles / s", 0.6, -2, 2, step: 0.01), signalBenchMix],
        stage: .pixels { ctx in
            let exposure = ctx.num("exposure")
            guard ctx.num("depth") > 0, abs(exposure - exposure.rounded()) > 1e-7 else { return ctx.input }
            var p = EffectParams()
            p.a = SIMD4(Float(ctx.num("cycles")), Float(ctx.num("duty") / 100),
                        Float(exposure), Float(ctx.num("depth") / 100))
            p.b.x = Float(signalBenchPhase(ctx, fallback: 0.6))
            p.i.x = UInt32(min(3, max(0, ctx.effect.choice("scan"))))
            return signalBenchRun(ctx, "fxSBExposure", p)
        })

    /// Supply combed material on a separate lower layer. The adjustment
    /// keeps its own sweep so browser settings never change applied controls.
    static func signalBenchPreview(_ candidate: EffectInstance) -> Project? {
        guard candidate.typeID == fieldRepair.id else { return nil }
        var p = Project.new(name: "Woven video", width: 360, height: 360, fps: 30, duration: 2)
        var repair = p.makeLayer(name: "Repair", content: .adjustment, size: Vec2(360, 360))
        repair.effects = [candidate]
        var image = p.makeLayer(name: "Plate", content: .image(fileName: "preview", pixelWidth: 720,
                                                               pixelHeight: 720), size: Vec2(720, 720))
        image.transform.scale = Animated(Vec2(50, 50))
        p.layers = [repair, image]
        // Run the field generator after scaling to the browser's pixel grid.
        var weave = p.makeLayer(name: "Woven fields", content: .adjustment, size: Vec2(360, 360))
        var damage = interlace19.makeInstance()
        for (key, value) in ["split": 24.0, "wobble": 0, "scan": 32, "base": 100, "length": 2] {
            damage.params[key] = .number(Animated(value))
        }
        weave.effects = [damage]
        p.layers.insert(weave, at: 1)
        return p
    }
}
