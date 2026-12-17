import Foundation
import Metal

extension ImportedEffectRenderers {
    // The parT descriptors in yuta_edit.aep use persistent, non-sequential
    // match suffixes. Most default controls are absent from the tdgp stream.
    // The fixture's menu has Fast before Normal, and item 5 is a six-blade iris.
    // https://borisfx.com/documentation/continuum/bcc-fast-lens-blur/
    static let sourceBCCFastLensBlur = EffectDefinition(
        id: afterEffectsTypeID("BCC Fast Lens Blur"), name: "BCC Fast Lens Blur", category: .blur, aeMatchNames: [],
        summary: "Approximate iris defocus with adjustable blade shape and highlight gamma. Depth maps, noise, Mocha, advanced highlights and post modes remain in the source data.",
        params: [
            .choice("quality", "Quality", ["Fast", "Normal", "Sharp", "Sharper"], 0, ae: 9961847),
            .number("iris", "Iris Scale", 15, 0, 1000, ae: 9961714, scrubTravel: 100),
            .number("scaleX", "Scale X", 100, 1, 10000, unit: "%", ae: 9961717, scrubTravel: 250),
            .number("scaleY", "Scale Y", 100, 1, 10000, unit: "%", ae: 9961718, scrubTravel: 250),
            .toggle("alpha", "Blur Alpha", true, ae: 9962072),
            .number("gamma", "Gamma", 220, 10, 1000, ae: 9961786, scrubTravel: 250),
            .choice("shape", "Iris Shape", ["Circle"] + (3...16).map { "\($0) Sides" }, 4, ae: 9961839),
            .number("curvature", "Iris Curvature", 0, -10000, 10000, ae: 6029344, scrubTravel: 200),
            .angle("rotation", "Iris Rotation", 0, ae: 6029348),
            .number("shading", "Bokeh Shading", 20, -100, 100, ae: 9961833),
            .number("original", "Mix with Original", 0, 0, 100, unit: "%", ae: 116)
        ],
        margin: { effect, time in
            let e = EffectStackR4.resolved(effect, at: time) ?? effect
            guard e.bool("alpha"), let lens = AESourceLens(e, time: time, unit: 1) else { return 0 }
            return ceil(lens.radius.max() * 1.35)
        },
        stage: .pixels { ctx in
            guard let lens = AESourceLens(ctx.effect, time: ctx.time, unit: ctx.unit) else { return ctx.input }
            return lens.render(ctx)
        })
}

/// Gather in premultiplied light. The radius conversion and transfer curve
/// are estimates. The editable values remain in the plug-in's control units.
struct AESourceLens {
    let radius: SIMD2<Double>
    let blades: Int
    let rotation: Double
    let curvature: Double
    let shading: Double
    let gamma: Double
    let original: Double
    let blurAlpha: Bool
    let stride: Int
    let coarseMix: Double

    init?(_ effect: EffectInstance, time: Double, unit: Double) {
        guard effect.imported?.support != .unavailable, unit.isFinite, unit > 0 else { return nil }
        func value(_ key: String, _ range: ClosedRange<Double>) -> Double {
            let raw = effect.number(key, time)
            return raw.isFinite ? min(range.upperBound, max(range.lowerBound, raw)) : range.lowerBound
        }
        original = value("original", 0...100) / 100
        let scale = value("iris", 0...1000)
        guard original < 1, scale > 0 else { return nil }
        func extent(_ key: String) -> Double {
            min(4096, min(1000, scale * value(key, 1...10000) / 100) * unit)
        }
        radius = SIMD2(extent("scaleX"), extent("scaleY"))
        guard radius.max() > 0.001 else { return nil }
        let shape = min(14, max(0, effect.choice("shape")))
        blades = shape == 0 ? 0 : shape + 2
        let angle = effect.number("rotation", time)
        rotation = angle.isFinite ? angle.truncatingRemainder(dividingBy: 360) * .pi / 180 : 0
        curvature = value("curvature", -100...100) / 100
        shading = value("shading", -100...100) / 100
        gamma = value("gamma", 10...1000) / 100
        blurAlpha = effect.bool("alpha")

        // Keep the convolution compact as focus pulls widen. Blend adjacent
        // resolutions at the crossover so a slow ramp has no octave jump.
        let target = Double(3 + min(3, max(0, effect.choice("quality"))))
        var step = 1
        while radius.max() >= 2 * target * Double(step) { step *= 2 }
        stride = step
        let u = max(0, radius.max() / (target * Double(step)) - 1)
        coarseMix = u * u * (3 - 2 * u)
    }

    /// Integrate the iris on the CPU once per pass. Splat equal-area radial
    /// samples onto the texel lattice, then fold each 2×2 block into a linear
    /// sample at its centroid. The singleton center axes keep the kernel
    /// mirror symmetric. At most 13×13 float4s fit in the inline Metal buffer.
    func taps(coarse: Bool) -> [SIMD4<Float>] {
        let r = radius / Double(stride * (coarse ? 2 : 1))
        let limit = min(12, Int(ceil(r.max())))
        let width = 2 * limit + 1
        var cells = [Double](repeating: 0, count: width * width)
        let rays = blades == 0 ? 96 : blades * (96 / blades)
        let sector = 2 * Double.pi / Double(max(1, blades))
        let edge = cos(sector / 2)
        for i in 0..<rays {
            let phi = Double(i) * 2 * Double.pi / Double(rays)
            let faceAngle = phi.remainder(dividingBy: sector)
            let flat = blades == 0 ? 1 : edge / cos(faceAngle)
            let rim = curvature >= 0 ? flat + (1 - flat) * curvature : flat * (1 - curvature * (flat - 1))
            let angle = blades == 0 ? phi : phi + rotation
            let direction = SIMD2(cos(angle), sin(angle)) * r * rim
            for j in 0..<16 {
                let area = (Double(j) + 0.5) / 16
                let offset = direction * sqrt(area)
                let x = offset.x + Double(limit), y = offset.y + Double(limit)
                let ix = min(width - 2, max(0, Int(x))), iy = min(width - 2, max(0, Int(y)))
                let dx = min(1, max(0, x - Double(ix))), dy = min(1, max(0, y - Double(iy)))
                let weight = rim * rim * (1 + shading * (2 * area - 1))
                let k = iy * width + ix
                cells[k] += weight * (1 - dx) * (1 - dy)
                cells[k + 1] += weight * dx * (1 - dy)
                cells[k + width] += weight * (1 - dx) * dy
                cells[k + width + 1] += weight * dx * dy
            }
        }
        let total = cells.reduce(0, +)
        var groups = [0...0]
        for lo in Swift.stride(from: 1, through: limit, by: 2) {
            let hi = min(lo + 1, limit)
            groups.append(lo...hi)
            groups.append((-hi)...(-lo))
        }
        var taps: [SIMD4<Float>] = []
        for ys in groups {
            for xs in groups {
                var weight = 0.0, dx = 0.0, dy = 0.0
                for y in ys {
                    for x in xs {
                        let w = cells[(y + limit) * width + x + limit]
                        weight += w
                        dx += Double(x) * w
                        dy += Double(y) * w
                    }
                }
                if weight > 0 { taps.append(SIMD4(Float(dx / weight), Float(dy / weight), Float(weight / total), 0)) }
            }
        }
        return taps
    }

    func render(_ ctx: EffectContext) -> MTLTexture {
        let mark = ctx.pool.beginEncodingScope()
        let output = ctx.temp()
        defer { ctx.pool.recycleScratch(since: mark, keeping: { $0 === output }) }
        var p = EffectParams()
        p.a = SIMD4(Float(gamma), Float(original), 1 / Float(stride), Float(coarseMix))
        p.b.x = Float(min(32, pow(60000, 1 / gamma)))
        p.b.y = Float(min(60000, pow(32, gamma)))
        p.i.z = blurAlpha ? 1 : 0
        func pass(_ mode: UInt32, _ input: MTLTexture, _ dst: MTLTexture,
                  coarse: MTLTexture? = nil, weights: [SIMD4<Float>] = []) {
            p.i.x = mode
            p.i.y = UInt32(weights.count)
            ctx.gpu.run("fxSourceBCCFastLensBlur", ctx.cb, textures: [input, dst, ctx.input, coarse ?? input],
                        params: p, extra: weights, grid: dst)
        }
        func reduce(_ source: MTLTexture, encode: Bool) -> MTLTexture {
            let next = ctx.pool.acquire(width: (source.width + 1) / 2, height: (source.height + 1) / 2)
            pass(encode ? 1 : 2, source, next)
            return next
        }
        var light = ctx.input
        if stride == 1 {
            light = ctx.temp()
            pass(0, ctx.input, light)
        } else {
            var step = 1
            while step < stride {
                light = reduce(light, encode: step == 1)
                step *= 2
            }
        }
        var coarse: MTLTexture?
        if coarseMix > 0 {
            let small = reduce(light, encode: false)
            let blurred = ctx.pool.acquire(width: small.width, height: small.height)
            pass(3, small, blurred, weights: taps(coarse: true))
            coarse = blurred
        }
        if stride == 1 {
            // Fuse the native-size gather and resolve to avoid a full-frame temporary.
            pass(4, light, output, coarse: coarse, weights: taps(coarse: false))
        } else {
            let fine = ctx.pool.acquire(width: light.width, height: light.height)
            pass(3, light, fine, weights: taps(coarse: false))
            pass(5, fine, output, coarse: coarse)
        }
        return output
    }
}
