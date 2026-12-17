import Foundation
import Metal

extension ImportedEffectRenderers {
    static let sourceMotionCurves = EffectDefinition(
        id: afterEffectsTypeID("S_BlurMoCurves"), name: "S_BlurMoCurves",
        category: .blur, aeMatchNames: [],
        summary: "Transform the image and expose motion along its keyed curves. Blur Only leaves the current pose in place. Mask, crop and plug-in quality options are stored only.",
        params: [
            .choice("mode", "Mode", ["Transform and Blur", "Blur Only"], 0, ae: 1),
            .point("center", "Center", Vec2(0.5, 0.5), ae: 50),
            .number("z", "Z Dist", 1, 0.001, 100, step: 0.001, ae: 51, scrubTravel: 2),
            .angle("rotation", "Rotate", 0, ae: 52),
            .number("x", "Shift X", 0, -32768, 32768, unit: " px", ae: 53, scrubTravel: 500),
            .number("y", "Shift Y", 0, -32768, 32768, unit: " px", ae: 54, scrubTravel: 500),
            .number("shutter", "Shutter Duration", 1, 0, 16, step: 0.01, unit: " frames", ae: 55, scrubTravel: 2),
            .number("offset", "Shutter Shift", 0, -16, 16, step: 0.01, unit: " frames", ae: 56, scrubTravel: 2),
            .number("bias", "Exposure Bias", 0.5, 0, 1, step: 0.01, ae: 57),
            .number("brightness", "Brightness", 1, 0, 20, step: 0.01, ae: 58, scrubTravel: 3),
            .choice("wrapX", "Wrap X", ["No", "Tile", "Reflect"], 0, ae: 59),
            .choice("wrapY", "Wrap Y", ["No", "Tile", "Reflect"], 0, ae: 60)
        ], stage: .pixels { renderMotionCurves($0) })

    /// Store each inverse similarity as (real, imaginary, tx, ty) so each
    /// subframe can have its own pivot, rotation, zoom and eased XY shift.
    static func motionCurveTaps(_ e: EffectInstance, time: Double, size: SIMD2<Double>,
                                origin: SIMD2<Double>, unit: Double) -> [SIMD4<Float>] {
        typealias V = SIMD2<Double>
        func product(_ a: V, _ b: V) -> V { V(a.x*b.x - a.y*b.y, a.x*b.y + a.y*b.x) }
        func pose(_ t: Double) -> (scale: V, offset: V) {
            let anchor = e.point("center", t)
            let center = origin + size * V(anchor.x, anchor.y)
            let shift = V(e.number("x", t), e.number("y", t)) * unit
            let radians = -e.number("rotation", t).truncatingRemainder(dividingBy: 360) * .pi / 180
            let scale = V(cos(radians), sin(radians)) * min(100, max(0.001, e.number("z", t)))
            return (scale, center - product(scale, center + shift))
        }
        let base = pose(time)
        let denom = base.scale.x * base.scale.x + base.scale.y * base.scale.y
        let undo = V(base.scale.x, -base.scale.y) / denom
        let relative = e.choice("mode") == 1
        func tap(_ t: Double) -> SIMD4<Float> {
            let value = pose(t)
            let s = relative ? product(undo, value.scale) : value.scale
            let a = relative ? product(undo, value.offset - base.offset) : value.offset
            let data = SIMD4(Float(s.x), Float(s.y), Float(a.x), Float(a.y))
            guard data.x.isFinite, data.y.isFinite, data.z.isFinite, data.w.isFinite else { return SIMD4(1,0,0,0) }
            return data
        }
        let rate = min(240, max(1, Double(e.text?["ae.sourceFPS"] ?? "") ?? 30))
        let duration = min(16, max(0, e.number("shutter", time))) / rate
        guard duration > 0 else { return [tap(time)] }
        let start = time + min(16, max(-16, e.number("offset", time))) / rate - duration * 0.5
        let middle = tap(start + duration * 0.5)
        // Bound sampling by the largest corner displacement, including a reversal
        // inside the exposure. Also check interior keys for short impact pulses.
        let reach = Float(hypot(size.x + abs(origin.x), size.y + abs(origin.y)))
        func distance(_ a: SIMD4<Float>, _ b: SIMD4<Float>) -> Float {
            let d = b - a
            return hypotf(d.x, d.y) * reach + hypotf(d.z, d.w)
        }
        let first = tap(start), last = tap(start + duration)
        var travel = distance(first, middle) + distance(middle, last)
        func inspect<T: Interpolatable>(_ track: Animated<T>) {
            let keys = track.keyframes
            var low = 0, high = keys.count
            while low < high {
                let mid = (low + high) / 2
                if keys[mid].time <= start { low = mid + 1 } else { high = mid }
            }
            while low < keys.count && keys[low].time < start + duration && travel < 48 {
                let pivot = tap(keys[low].time)
                travel = max(travel, distance(first, pivot) + distance(pivot, last))
                low += 1
            }
        }
        for id in ["center","rotation","x","y","z"] where travel < 48 {
            switch e.params[id] {
            case .point(let track)?: inspect(track)
            case .number(let track)?: inspect(track)
            default: break
            }
        }
        if travel < 0.01 { return [middle] }
        let n = Int(min(48, max(4, ceilf(travel))))
        return (0..<n).map { i in
            let fraction = (Double(i) + 0.5) / Double(n)
            return tap(start + duration * fraction)
        }
    }

    private static func renderMotionCurves(_ ctx: EffectContext) -> MTLTexture {
        let e = ctx.effect
        guard e.imported?.support != .unavailable else { return ctx.input }
        let buffer = SIMD2(Double(ctx.width), Double(ctx.height))
        let size = ctx.layerPixels ?? buffer
        let origin = ctx.layerPixelOrigin ?? ((buffer - size) * 0.5)
        let taps = motionCurveTaps(e, time: ctx.time, size: size, origin: origin, unit: ctx.unit)
        let brightness = Float(ctx.num("brightness"))
        if taps.count == 1 && taps[0] == SIMD4(1,0,0,0) && brightness == 1 { return ctx.input }
        var p = EffectParams()
        p.a = SIMD4(Float(origin.x), Float(origin.y), Float(size.x), Float(size.y))
        p.b = SIMD4(Float(ctx.num("bias")), brightness, 0, 0)
        p.i = SIMD4(UInt32(taps.count), UInt32(clamping: e.choice("wrapX")), UInt32(clamping: e.choice("wrapY")), 0)
        let output = ctx.temp()
        ctx.gpu.run("fxSourceMotionCurves", ctx.cb, textures: [ctx.input,output], params: p, extra: taps, grid: output)
        return output
    }
}
