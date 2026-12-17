import Foundation
import Metal

extension EffectRegistry {
    static let spatialTransitions = [contourRetreat, standingWaveRelease, mobiusFlow]

    private static func spatialFrame(_ context: EffectContext) -> SIMD4<Float> {
        var frame = layerRect(context)
        if let origin = context.layerPixelOrigin {
            frame.x = Float(origin.x)
            frame.y = Float(origin.y)
        }
        frame.z = max(1, frame.z)
        frame.w = max(1, frame.w)
        return frame
    }

    private static func spatialPoint(_ context: EffectContext, _ key: String, in rect: SIMD4<Float>) -> SIMD2<Float> {
        let v = context.effect.point(key, context.time)
        let x = v.x.isFinite ? min(8, max(-8, v.x)) : 0.5
        let y = v.y.isFinite ? min(8, max(-8, v.y)) : 0.5
        return SIMD2(rect.x + Float(x) * rect.z, rect.y + Float(y) * rect.w)
    }

    private static func spatialEndpoint(_ context: EffectContext, progress: Double) -> MTLTexture? {
        guard progress > 0 else { return context.input }
        guard progress >= 100 else { return nil }
        let out = context.temp()
        context.gpu.run("fxClear", context.cb, textures: [out], grid: out)
        return out
    }

    // At most two 1536² RG16F scratch fields. Each cell keeps a seed in
    // original pixel units. Final coverage always uses the full source matte.
    static func spatialFieldStride(width: Int, height: Int) -> Int {
        var factor = 1
        while max(width, height) > 1536 * factor && factor < 8 { factor *= 2 }
        return factor
    }

    static let contourRetreat = EffectDefinition(
        id: "awi.contourRetreat", name: "Contour Retreat", category: .transition, aeMatchNames: [],
        summary: "Eat into lettering, cutouts and interior lines from their contours. At zero Center Bias, Halfway Distance sets how far the edge recedes at 50% progress. Turn off Detail Edges to follow only the silhouette.",
        params: [.number("progress", "Progress", 36, 0, 100, unit: "%"),
                 .number("reach", "Halfway Distance", 16, 0.5, 600, step: 0.5, unit: "px"),
                 .toggle("detail", "Detail Edges", true),
                 .number("contrast", "Edge Contrast", 24, 1, 100, unit: "%"),
                 .point("center", "Timing Center", Vec2(0.5, 0.5)),
                 .number("bias", "Center Bias", 18, -90, 90, unit: "%"),
                 .number("softness", "Softness", 3, 0, 30, unit: "%")],
        stage: .pixels { context in
            let progress = context.num("progress")
            if let out = spatialEndpoint(context, progress: progress) { return out }
            var p = EffectParams()
            p.c = spatialFrame(context)
            let center = spatialPoint(context, "center", in: p.c)
            let dx = abs(center.x - p.c.x - 0.5 * p.c.z) + 0.5 * p.c.z
            let dy = abs(center.y - p.c.y - 0.5 * p.c.w) + 0.5 * p.c.w
            p.a = SIMD4(Float(progress / 100), max(0.25, Float(context.num("reach") * context.unit)),
                        Float(context.num("contrast") / 100), Float(context.num("softness") / 100))
            p.d = SIMD4(center.x, center.y, Float(context.num("bias") / 100), 1 / hypot(dx, dy))
            let stride = spatialFieldStride(width: context.width, height: context.height)
            let width = (context.width + stride - 1) / stride
            let height = (context.height + stride - 1) / stride
            p.i.x = UInt32(stride)
            p.i.y = context.effect.bool("detail") ? 1 : 0
            let output = context.temp()
            let mark = context.pool.beginEncodingScope()
            defer { context.pool.recycleScratch(since: mark) { _ in false } }
            var field = context.pool.acquire(width: width, height: height, format: .rg16Float)
            var scratch = context.pool.acquire(width: width, height: height, format: .rg16Float)
            guard !context.pool.allocationFailed else { return context.input }
            context.gpu.run("fxSpatialContourSeed", context.cb, textures: [context.input, field], params: p, grid: field)
            // JFA+1 runs a final local refinement after the power-of-two jumps.
            var jump = 1
            while jump * 2 < max(width, height) { jump *= 2 }
            repeat {
                p.i.z = UInt32(max(1, jump))
                context.gpu.run("fxSpatialContourJump", context.cb, textures: [field, scratch], params: p, grid: scratch)
                swap(&field, &scratch)
                jump /= 2
            } while jump > 0
            context.gpu.run("fxSpatialContourJump", context.cb, textures: [field, scratch], params: p, grid: scratch)
            context.gpu.run("fxSpatialContourRetreat", context.cb, textures: [context.input, output, scratch],
                            params: p, grid: output)
            return output
        })

    static let standingWaveRelease = EffectDefinition(
        id: "awi.standingWaveRelease", name: "Standing Wave Release", category: .transition, aeMatchNames: [],
        summary: "Gather the image toward the still lines of a vibrating membrane. Mode and spacing set the pattern. Sweep the balance between the two vibration directions as Progress reveals the layer below.",
        params: [.number("progress", "Progress", 46, 0, 100, unit: "%"),
                 .point("center", "Plate Center", Vec2(0.5, 0.5)),
                 .angle("angle", "Plate Angle", 0),
                 .number("size", "Plate Size", 125, 40, 400, unit: "%"),
                 .number("mode", "Mode", 3, 1, 10, step: 1),
                 .number("spacing", "Mode Spacing", 4, 1, 9, step: 1),
                 .number("balance", "Mode Balance", -80, -100, 100, unit: "%"),
                 .number("gather", "Gather", 72, 0, 100, unit: "%"),
                 .number("softness", "Softness", 4, 0, 30, unit: "%")],
        stage: .pixels { context in
            let progress = context.num("progress")
            if let out = spatialEndpoint(context, progress: progress) { return out }
            var p = EffectParams()
            p.c = spatialFrame(context)
            let center = spatialPoint(context, "center", in: p.c)
            let theta = context.num("angle").truncatingRemainder(dividingBy: 360) * .pi / 180
            let mode = Float(context.num("mode").rounded())
            let span = max(1, min(p.c.z, p.c.w) * Float(context.num("size") / 100))
            p.a = SIMD4(Float(progress / 100), mode, mode + Float(context.num("spacing").rounded()),
                        Float(context.num("balance") / 100))
            p.b = SIMD4(Float(cos(theta)), Float(sin(theta)), Float.pi / span, Float(context.num("gather") / 100))
            p.d = SIMD4(center.x, center.y, Float(context.num("softness") / 100), 0)
            let output = context.temp()
            context.gpu.run("fxSpatialStandingWave", context.cb, textures: [context.input, output], params: p, grid: output)
            return output
        })

    static let mobiusFlow = EffectDefinition(
        id: "awi.mobiusFlow", name: "Möbius Flow", category: .distort, aeMatchNames: [],
        summary: "Pin two points and sweep the picture between them. Positive travel draws artwork to the attractor. Negative travel reverses the flow. Orbit bends straight lines into circular arcs while keeping both pins fixed.",
        params: [.point("center", "Attractor", Vec2(0.32, 0.5)),
                 .point("repeller", "Repeller", Vec2(0.68, 0.5)),
                 .number("travel", "Travel", 0.65, -4, 4, step: 0.01, unit: "stops"),
                 .angle("orbit", "Orbit", 16),
                 .choice("filter", "Minification", ["Fast", "Adaptive", "Fine"], 1)],
        stage: .pixels { context in
            let travel = context.num("travel")
            let degrees = context.num("orbit").truncatingRemainder(dividingBy: 360)
            guard travel.isFinite, degrees.isFinite, travel != 0 || degrees != 0 else { return context.input }
            var p = EffectParams()
            p.c = spatialFrame(context)
            let a = spatialPoint(context, "center", in: p.c)
            let b = spatialPoint(context, "repeller", in: p.c)
            let separation = hypot(a.x - b.x, a.y - b.y)
            guard separation > 0.001 else { return context.input }
            let angle = -degrees * .pi / 180
            let scale = exp2(travel)
            p.a = SIMD4(a.x, a.y, b.x, b.y)
            p.b = SIMD4(Float(scale * cos(angle)), Float(scale * sin(angle)), Float(scale), 1 / separation)
            p.i.x = UInt32(min(2, max(0, context.effect.choice("filter"))))
            let output = context.temp()
            context.gpu.run("fxSpatialMobius", context.cb, textures: [context.input, output], params: p, grid: output)
            return output
        })
}
