import Foundation
import Metal

extension EffectRegistry {
    static let warpBench = [quadraticLattice, compactGrab, squareDisc, nineSlice, lensDecenter, spiralTypeset, sineFlow]
    static let warpBenchKernels = ["fxWarpBenchLattice", "fxWarpBenchGrab", "fxWarpBenchDisc",
                                   "fxWarpBenchSlices", "fxWarpBenchDecenter", "fxWarpBenchSpiral", "fxWarpBenchFlow"]

    private static let wbMix = ParamDef.number("mix", "Mix", 100, 0, 100, unit: "%")
    private static let wbQuality = ParamDef.choice("quality", "Sampling", ["Single", "Four Samples", "Nine Samples"], 1)
    private static let wbEdges = ParamDef.choice("edges", "Edges", ["Transparent", "Extend", "Mirror"], 0)

    private static func wbPoint(_ ctx: EffectContext, _ name: String) -> SIMD2<Float> {
        let v = ctx.effect.point(name, ctx.time)
        func bounded(_ x: Double) -> Float { x.isFinite ? Float(min(2, max(-1, x))) : 0.5 }
        return SIMD2(bounded(v.x), bounded(v.y))
    }

    private static func wbPass(_ ctx: EffectContext, _ kernel: String,
                               _ configure: (inout EffectParams) -> Bool) -> MTLTexture {
        guard ctx.num("mix") > 0, ctx.unit.isFinite, ctx.unit > 0 else { return ctx.input }
        var p = EffectParams()
        p.c = layerRect(ctx)
        if let origin = ctx.layerPixelOrigin {
            p.c.x = Float(origin.x)
            p.c.y = Float(origin.y)
        }
        guard p.c.x.isFinite, p.c.y.isFinite, p.c.z.isFinite, p.c.w.isFinite,
              p.c.z >= 1, p.c.w >= 1 else { return ctx.input }
        p.d.w = Float(ctx.num("mix") / 100)
        p.i.x = UInt32(min(2, max(0, ctx.effect.choice("edges"))))
        p.i.y = UInt32(min(2, max(0, ctx.effect.choice("quality")))) + 1
        guard configure(&p) else { return ctx.input }
        let dst = ctx.temp()
        ctx.gpu.run(kernel, ctx.cb, textures: [ctx.input, dst], params: p, grid: dst)
        return dst
    }

    static let quadraticLattice = EffectDefinition(
        id: "awi.quadraticLattice", name: "Quadratic Lattice", category: .distort, aeMatchNames: [],
        summary: "Shape the image with five smooth pulls while keeping its corners fixed. The handles influence a quadratic surface. Reduce Strength if neighboring rows cross.",
        params: [.point("top", "Top Pull", Vec2(0.59, 0.14)), .point("bottom", "Bottom Pull", Vec2(0.38, 0.88)),
                 .point("left", "Left Pull", Vec2(0.10, 0.33)), .point("right", "Right Pull", Vec2(0.89, 0.64)),
                 .point("center", "Center Pull", Vec2(0.72, 0.29)),
                 .number("strength", "Strength", 100, -150, 150, unit: "%"), wbEdges, wbQuality, wbMix],
        stage: .pixels { ctx in
            wbPass(ctx, "fxWarpBenchLattice") { p in
                let t = wbPoint(ctx, "top") - SIMD2<Float>(0.5, 0)
                let b = wbPoint(ctx, "bottom") - SIMD2<Float>(0.5, 1)
                let l = wbPoint(ctx, "left") - SIMD2<Float>(0, 0.5)
                let r = wbPoint(ctx, "right") - SIMD2<Float>(1, 0.5)
                let c = wbPoint(ctx, "center") - SIMD2<Float>(0.5, 0.5)
                p.a = SIMD4(t.x, t.y, b.x, b.y)
                p.b = SIMD4(l.x, l.y, r.x, r.y)
                p.d.x = c.x
                p.d.y = c.y
                p.d.z = Float(ctx.num("strength") / 100)
                return p.d.z != 0 && (p.a != .zero || p.b != .zero || c != .zero)
            }
        })

    static let compactGrab = EffectDefinition(
        id: "awi.compactGrab", name: "Elastic Grab", category: .distort, aeMatchNames: [],
        summary: "Pull a feature in one direction inside a circular brush. Travel is a fraction of the radius. The pull fades smoothly to zero at the rim and leaves everything beyond it fixed.",
        params: [.point("center", "Grab Point", Vec2(0.5, 0.5)),
                 .number("radius", "Radius", 130, 1, 2000, step: 0.1, unit: "px"),
                 .number("travel", "Travel", 35, -45, 45, step: 0.1, unit: "%"),
                 .angle("angle", "Direction", -30), wbEdges, wbQuality, wbMix],
        stage: .pixels { ctx in
            wbPass(ctx, "fxWarpBenchGrab") { p in
                let c = wbPoint(ctx, "center")
                let t = ctx.num("angle").truncatingRemainder(dividingBy: 360) * .pi / 180
                let d = ctx.num("travel") / 100
                p.a = SIMD4(c.x * p.c.z, c.y * p.c.w, Float(max(0.5, ctx.num("radius") * ctx.unit)), 0)
                p.b = SIMD4(Float(d * cos(t)), Float(d * sin(t)), 0, 0)
                return d != 0
            }
        })

    static let squareDisc = EffectDefinition(
        id: "awi.squareDisc", name: "Square to Disc", category: .distort, aeMatchNames: [],
        summary: "Fit a rectangular image into a badge with a continuous elliptical grid. Reverse the mapping to flatten a round design. Fit Circle uses the shorter side for a true circle.",
        params: [.choice("direction", "Map", ["Rectangle to Disc", "Disc to Rectangle"], 0),
                 .number("strength", "Roundness", 100, 0, 100, unit: "%"),
                 .toggle("circle", "Fit Circle", true), wbQuality, wbMix],
        stage: .pixels { ctx in
            wbPass(ctx, "fxWarpBenchDisc") { p in
                let k = Float(ctx.num("strength") / 100)
                let fit = ctx.effect.bool("circle") ? k : 0
                let side = min(p.c.z, p.c.w)
                p.a = SIMD4(p.c.z + (side - p.c.z)*fit, p.c.w + (side - p.c.w)*fit, k/2, 0)
                p.i.z = ctx.effect.choice("direction") == 1 ? 1 : 0
                return k > 0
            }
        })

    static let nineSlice = EffectDefinition(
        id: "awi.nineSlice", name: "Nine-Slice Resize", category: .distort, aeMatchNames: [],
        summary: "Resize a panel or frame around its center while preserving all four corners. Set each protected inset as a percentage of the original dimension. Keep lettering on a separate layer.",
        params: [.number("width", "Output Width", 72, 10, 200, step: 0.1, unit: "%"),
                 .number("height", "Output Height", 100, 10, 200, step: 0.1, unit: "%"),
                 .number("left", "Left Inset", 20, 0, 45, step: 0.1, unit: "%"),
                 .number("right", "Right Inset", 20, 0, 45, step: 0.1, unit: "%"),
                 .number("top", "Top Inset", 20, 0, 45, step: 0.1, unit: "%"),
                 .number("bottom", "Bottom Inset", 20, 0, 45, step: 0.1, unit: "%"), wbQuality, wbMix],
        expandedMargin: { e, t, size in
            guard e.number("mix", t) > 0 else { return 0 }
            return max(0, size.x * (min(200, e.number("width", t)) - 100) / 200,
                       size.y * (min(200, e.number("height", t)) - 100) / 200)
        }, stage: .pixels { ctx in
            wbPass(ctx, "fxWarpBenchSlices") { p in
                func ratio(_ id: String) -> Float { Float(ctx.num(id) / 100) }
                p.a = SIMD4(ratio("left"), ratio("right"), ratio("top"), ratio("bottom"))
                p.b.x = max(1, p.c.z * ratio("width"))
                p.b.y = max(1, p.c.w * ratio("height"))
                return p.b.x != p.c.z || p.b.y != p.c.w
            }
        })

    static let lensDecenter = EffectDefinition(
        id: "awi.lensDecenter", name: "Lens Decenter", category: .distort, aeMatchNames: [],
        summary: "Correct asymmetric tangential lens distortion with camera calibration coefficients. Set the principal point and focal lengths first. Use Reapply to match a corrected element back to a plate.",
        params: [.choice("direction", "Direction", ["Correct", "Reapply"], 0),
                 .point("center", "Principal Point", Vec2(0.5, 0.5)),
                 .number("fx", "Focal X / Width", 1, 0.3, 5, step: 0.01),
                 .number("fy", "Focal Y / Height", 1, 0.3, 5, step: 0.01),
                 .number("p1", "Tangential P1", -0.025, -0.12, 0.12, step: 0.0001),
                 .number("p2", "Tangential P2", 0.06, -0.12, 0.12, step: 0.0001), wbEdges, wbQuality, wbMix],
        stage: .pixels { ctx in
            wbPass(ctx, "fxWarpBenchDecenter") { p in
                let c = wbPoint(ctx, "center")
                p.a = SIMD4(c.x*p.c.z, c.y*p.c.w, Float(ctx.num("fx"))*p.c.z, Float(ctx.num("fy"))*p.c.w)
                p.b.x = Float(ctx.num("p2"))
                p.b.y = Float(ctx.num("p1"))
                p.i.z = ctx.effect.choice("direction") == 1 ? 1 : 0
                return p.b.x != 0 || p.b.y != 0
            }
        })

    static let spiralTypeset = EffectDefinition(
        id: "awi.spiralTypeset", name: "Spiral Typeset", category: .distort, aeMatchNames: [],
        summary: "Wind one horizontal strip of lettering outward into a coil. Arc Length keeps spacing even along the centerline. Adjust ribbon width and the open center independently.",
        params: [.number("turns", "Turns", 1.15, 0.25, 4, step: 0.01),
                 .number("hole", "Open Center", 9, 0, 70, unit: "%"),
                 .number("band", "Ribbon Width", 92, 5, 100, unit: "%"),
                 .angle("rotation", "Start Angle", -90),
                 .choice("spacing", "Spacing", ["Arc Length", "Angle"], 0), wbQuality, wbMix],
        stage: .pixels { ctx in
            wbPass(ctx, "fxWarpBenchSpiral") { p in
                let turns = ctx.num("turns"), hole = ctx.num("hole") / 100, fill = ctx.num("band") / 100
                let pitch = (1 - hole) / (turns + fill), band = fill * pitch
                let start = hole + 0.5 * band, end = start + turns * pitch
                let rise = pitch / (2 * .pi)
                func integral(_ r: Double) -> Double {
                    r * hypot(r, rise) + rise * rise * asinh(r / rise)
                }
                let angle = ctx.num("rotation").truncatingRemainder(dividingBy: 360)
                p.a = SIMD4(Float(start), Float(pitch), Float(band), Float(turns))
                p.b = SIMD4(Float(rise), Float(integral(start)), Float(1 / (integral(end) - integral(start))), Float(angle / 360))
                p.i.z = ctx.effect.choice("spacing") == 1 ? 1 : 0
                return true
            }
        })

    static let sineFlow = EffectDefinition(
        id: "awi.sineFlow", name: "Sine Flow", category: .distort, aeMatchNames: [],
        summary: "Stir an image with alternating horizontal and vertical shears. The map preserves area before cropping. Animate Phase for continuous motion or reverse the shear sequence to unwind it.",
        params: [.number("amplitude", "Travel", 20, 0, 240, step: 0.1, unit: "px"),
                 .number("period", "Wavelength", 260, 8, 2000, step: 0.1, unit: "px"),
                 .angle("phase", "Phase", 30), .number("passes", "Cycles", 2, 1, 4, step: 1),
                 .toggle("reverse", "Unwind", false), wbEdges, wbQuality, wbMix],
        stage: .pixels { ctx in
            wbPass(ctx, "fxWarpBenchFlow") { p in
                let angle = ctx.num("phase").truncatingRemainder(dividingBy: 360)
                p.a = SIMD4(Float(ctx.num("amplitude") * ctx.unit),
                            Float(2 * .pi / max(1, ctx.num("period") * ctx.unit)), Float(angle * .pi / 180), 0)
                p.i.z = UInt32(min(4, max(1, Int(ctx.num("passes").rounded()))))
                p.i.w = ctx.effect.bool("reverse") ? 1 : 0
                return p.a.x > 0
            }
        })
}

extension EffectRegistry {
    /// No external media or preview-only kernels. Each study is a normal
    /// nested composition that can be changed, animated and saved.
    static func warpBenchPreview(_ input: EffectInstance) -> Project? {
        guard warpBench.contains(where: { $0.id == input.typeID }) else { return nil }
        let size = Vec2(360, 360)
        var scene = Project.new(name: "Warp studies", width: 360, height: 360, fps: 30, duration: 2,
                                background: RGBA(hex: 0x141A30))
        var design = Project.new(name: "Poster art", width: 360, height: 360, fps: 30, duration: 2,
                                 background: RGBA(0, 0, 0, 0))
        let ink = RGBA(hex: 0x18203B), mint = RGBA(hex: 0x74E1BE)
        let paper = RGBA(hex: 0xFFEDBC), hot = RGBA(hex: 0xFE613C)
        func shape(_ name: String, _ x: Double, _ y: Double, _ w: Double, _ h: Double,
                   _ color: RGBA, disc: Bool = false) {
            var layer = design.makeLayer(name: name, content: .shape(disc ? .ellipse : .rectangle), size: Vec2(w, h))
            layer.transform.position = Animated(Vec2(x, y))
            layer.fill = Animated(color)
            design.layers.insert(layer, at: 0)
        }
        func title(_ word: String, _ y: Double, _ font: Double, _ color: RGBA) {
            var layer = design.makeLayer(name: word, content: .text, size: Vec2(358, 186))
            var text = TextData(string: word, fontName: "HelveticaNeue-CondensedBlack", fontSize: font)
            text.fill = Animated(color)
            layer.text = text
            layer.transform.position = Animated(Vec2(180, y))
            design.layers.insert(layer, at: 0)
        }
        switch input.typeID {
        case nineSlice.id:
            design.name = "Panel and rivets"
            shape("Frame", 180, 180, 324, 220, paper)
            shape("Inset", 180, 180, 310, 206, hot)
            for x in [49.0, 311] {
                for y in [100.0, 260] {
                    shape("Rivet", x, y, 32, 32, ink, disc: true)
                    shape("Cap", x, y, 12, 12, paper, disc: true)
                }
            }
            for y in [158.0, 180, 202] { shape("Vent", 180, y, 270, 7, ink) }
        case spiralTypeset.id:
            design.name = "Lettering strip"
            shape("Ribbon", 180, 180, 358, 306, mint)
            for y in [80.0, 280] { shape("Rule", 180, y, 348, 7, ink) }
            title("ORBIT", 180, 137, ink)
        case squareDisc.id:
            shape("Field", 180, 180, 360, 360, mint)
            for i in 0..<6 { shape("Stripe", 180, 15 + 60 * Double(i), 360, 30, paper) }
            shape("Seal", 180, 180, 276, 180, ink)
            title("POP", 180, 132, hot)
        case lensDecenter.id:
            shape("Frame", 180, 180, 342, 342, paper)
            for i in 0...6 {
                let x = 21 + 53 * Double(i)
                shape("Grid", x, 180, 5, 322, ink)
                shape("Grid", 180, x, 322, 5, ink)
            }
            shape("Badge", 180, 180, 204, 204, hot, disc: true)
            title("35", 180, 156, ink)
        default:
            let grab = input.typeID == compactGrab.id
            let flow = input.typeID == sineFlow.id
            shape("Field", 180, 180, 316, 286, flow ? hot : mint)
            title(grab ? "MOVE" : (flow ? "TIDE" : "TYPE"), 123, 119, ink)
            title(grab ? "ME" : (flow ? "POOL" : "SET"), 235, 120, ink)
            for y in [56.0, 297] { shape("Rule", 180, y, 274, 7, paper) }
        }
        var poster = scene.makeLayer(name: design.name, content: .precomp(id: design.id), size: size)
        poster.effects = [input]
        scene.layers = [poster]
        scene.precomps = [design]
        return scene
    }
}
