import Foundation
import Metal

enum LandmarkMorph {
    static let id = "awi.landmarkMorph"
    static let initial = [
        Vec2(0.36, 0.40), Vec2(0.64, 0.40), Vec2(0.5, 0.65), Vec2(0.5, 0.26),
        Vec2(0.25, 0.55), Vec2(0.75, 0.55), Vec2(0.36, 0.79), Vec2(0.64, 0.79)
    ]

    static func count(_ e: EffectInstance) -> Int { 1 + min(initial.count - 1, max(0, e.choice("pairs"))) }

    static func usesText(_ effect: EffectInstance, source: Layer, project: Project, time: Double) -> Bool {
        guard let target = destination(effect, source: source, project: project, time: time) else { return false }
        return source.text != nil || target.text != nil
    }

    // The editor and the GPU must see the same endpoint even in a partial
    // project that omitted a control or has a key beyond the usable margin.
    static func endpoint(_ e: EffectInstance, index: Int, target: Bool, time: Double) -> Vec2 {
        guard initial.indices.contains(index) else { return .zero }
        let key = (target ? "to" : "from") + String(index)
        let uv = e.params[key]?.point(at: time) ?? initial[index]
        return Vec2(min(2, max(-1, uv.x)), min(2, max(-1, uv.y)))
    }

    static func destination(_ e: EffectInstance, source: Layer, project: Project, time: Double) -> Layer? {
        guard let raw = e.text?["layer"], let id = UUID(uuidString: raw), id != source.id,
              let target = project.layers.first(where: { $0.id == id }),
              time >= target.inPoint, time < target.outPoint, !target.isAudioOnly,
              target.content != .camera, target.content != .light, target.content != .adjustment,
              !target.isNull else { return nil }
        // Never nest a morph through an ancestor or a reference chain back to the source.
        var pending = [target.id]
        var seen = Set<UUID>()
        while let next = pending.popLast() {
            if next == source.id { return nil }
            guard seen.insert(next).inserted, let l = project.layers.first(where: { $0.id == next }) else { continue }
            if l.isGroup {
                pending += project.layers.filter { $0.groupID == next }.map(\.id)
            }
            for fx in l.effects where fx.isEnabled {
                if let ref = fx.text?["layer"].flatMap(UUID.init(uuidString:)) { pending.append(ref) }
            }
        }
        return target
    }

    /// Move the halfway point while keeping both endpoints and monotone travel.
    /// A positive lead brings a feature forward, a negative one delays it.
    static func localProgress(_ t: Double, lead: Double) -> Double {
        let u = min(1, max(0, t))
        guard lead.isFinite, lead != 0 else { return u }
        return u / (u + (1 - u) * exp2(-0.03 * min(100, max(-100, lead))))
    }

    static func isPairControl(_ key: String) -> Bool {
        ["from", "to", "lead", "radius"].contains { key.hasPrefix($0) }
    }

    private static func parameters() -> [ParamDef] {
        var p: [ParamDef] = [
            .choice("surfaceMode", "Surface", ["Image", "Contour"], 0),
            .number("body", "Contour Body", 6, -20, 40, unit: "px"),
            .number("feather", "Edge Softness", 0, 0, 24, unit: "px"),
            .number("progress", "Progress", 50, 0, 100, unit: "%"),
            .choice("pairs", "Landmarks", (1...initial.count).map { String($0) }, 2),
            .number("bend", "Arc", 0, -100, 100, unit: "%"),
            .number("influence", "Reach", 38, 2, 150, unit: "%"),
            .number("fit", "Follow Turn & Scale", 90, 0, 100, unit: "%"),
            .number("pinEdges", "Hold Edges", 65, 0, 100, unit: "%"),
            .number("blend", "Blend Span", 80, 1, 100, unit: "%"),
            .number("bias", "Blend Center", 50, 1, 99, unit: "%"),
            .choice("extend", "Outside", ["Clear", "Extend"], 0)
        ]
        for (i, uv) in initial.enumerated() {
            p.append(.point("from\(i)", "From \(i+1)", uv))
            p.append(.point("to\(i)", "To \(i+1)", uv))
            p.append(.number("lead\(i)", "Lead \(i+1)", 0, -100, 100, unit: "%"))
            p.append(.number("radius\(i)", "Radius \(i+1)", 0, 0, 150, unit: "%"))
        }
        return p
    }

    static let definition = EffectDefinition(
        id: id, name: "Morph Studio", category: .transition, aeMatchNames: [],
        summary: "Match landmarks between text, artwork, shapes or images. Reshape outlines or warp photographic detail.",
        params: parameters(), stage: .pixels { ctx in
            let t = ctx.num("progress") * 0.01
            guard t > 0, let ref = ctx.reference, ref.width == ctx.width, ref.height == ctx.height else { return ctx.input }
            if t >= 1 { return ref }
            let size = ctx.layerPixels ?? SIMD2(Double(ctx.width), Double(ctx.height))
            let origin = ctx.layerPixelOrigin ?? (SIMD2(Double(ctx.width), Double(ctx.height)) - size) * 0.5
            let n = count(ctx.effect)
            func point(_ i: Int, target: Bool) -> SIMD2<Float> {
                let uv = endpoint(ctx.effect, index: i, target: target, time: ctx.time)
                return SIMD2<Float>(Float(origin.x + size.x * uv.x), Float(origin.y + size.y * uv.y))
            }
            var pins: [SIMD4<Float>] = []
            for i in 0..<n {
                let a = point(i, target: false), b = point(i, target: true)
                pins.append(SIMD4(a.x, a.y, b.x, b.y))
            }
            // Keep the existing pair layout for untimed projects. Timed
            // pairs use a second block in the same small Metal constant buffer.
            if (0..<n).contains(where: { ctx.effect.number("lead" + String($0), ctx.time) != 0 }) {
                for i in 0..<n {
                    let local = localProgress(t, lead: ctx.num("lead" + String(i)))
                    let radius = ctx.num("radius" + String(i))
                    let span = radius > 0 ? radius : ctx.num("influence")
                    let pixels = max(1, min(size.x, size.y) * span * 0.01)
                    pins.append(SIMD4(Float(local), Float(1 / (pixels * pixels)), 0, 0))
                }
            }
            let center = ctx.num("bias") * 0.01
            let half = ctx.num("blend") * 0.005
            let start = max(0, center - half), end = min(1, center + half)
            let v = min(1, max(0, (t - start) / max(0.001, end - start)))
            var p = EffectParams()
            p.a = SIMD4(Float(t), Float(v * v * (3 - 2 * v)), Float(ctx.num("bend") * 0.01), Float(ctx.num("pinEdges") * 0.01))
            p.b = SIMD4(Float(origin.x), Float(origin.y), Float(size.x), Float(size.y))
            p.c.x = Float(max(1, min(size.x, size.y) * ctx.num("influence") * 0.01))
            p.c.y = Float(ctx.num("fit") * 0.01)
            p.c.z = Float(start)
            p.c.w = Float(1 / max(0.001, end - start))
            p.i.z = pins.count > n ? 1 : 0
            p.i.x = UInt32(n)
            p.i.y = ctx.effect.choice("extend") == 1 ? 1 : 0
            // The clean text shortcut samples both inputs at the same coordinate.
            // Only use it when no authored pair or local timing needs to move.
            if ctx.cleanMorphText && pins.count == n && pins.allSatisfy({ $0.x == $0.z && $0.y == $0.w }) {
                p.i.w = 2
            }
            let out = ctx.temp()
            // Two packed nearest-edge fields share one bounded ping-pong pair.
            var field = ctx.input
            if ctx.effect.choice("surfaceMode") == 1 {
                let ratio = min(1.0, 1536.0 / Double(max(ctx.width, ctx.height)))
                let w = max(1, Int(ceil(Double(ctx.width) * ratio)))
                let h = max(1, Int(ceil(Double(ctx.height) * ratio)))
                var seeds = ctx.pool.acquire(width: w, height: h)
                var next = ctx.pool.acquire(width: w, height: h)
                p.d = SIMD4(Float(ctx.num("body") * ctx.unit), Float(ctx.num("feather") * ctx.unit),
                            Float(ctx.width) / Float(w), Float(ctx.height) / Float(h))
                ctx.gpu.run("fxMorphSeeds", ctx.cb, textures: [ctx.input, seeds, ref], params: p, grid: seeds)
                var step = 1
                while step * 2 < max(w, h) { step *= 2 }
                while step > 0 {
                    p.i.w = UInt32(step)
                    ctx.gpu.run("fxMorphJump", ctx.cb, textures: [seeds, next], params: p, grid: next)
                    swap(&seeds, &next)
                    step /= 2
                }
                // The jump step shares this slot with the final surface mode.
                p.i.w = 1
                field = seeds
            }
            ctx.gpu.run("fxLandmarkMorph", ctx.cb, textures: [ctx.input, out, ref, field], params: p, extra: pins, grid: out)
            return out
        })
}
