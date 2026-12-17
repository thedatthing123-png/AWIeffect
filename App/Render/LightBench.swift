import Foundation
import Metal

extension EffectRegistry {
    static let lightBench = [shadowPlane, surroundSpill, bracketFusion, illuminationSplit, darkChannel, radiancePanel]
    static let lightBenchReferenceIDs: Set<String> = [surroundSpill.id, bracketFusion.id, radiancePanel.id]
    static let lightBenchKernels = [
        "fxLightBenchShadow", "fxLightBenchOutside", "fxLightBenchSpill", "fxLightBenchWeights",
        "fxLightBenchFusion", "fxLightBenchLog", "fxLightBenchSplit", "fxLightBenchMinimum",
        "fxLightBenchHaze", "fxLightBenchPanel"
    ]
    private static let lightBenchMix = ParamDef.number("mix", "Mix", 100, 0, 100, unit: "%")

    private static func lightParams(_ ctx: EffectContext) -> EffectParams {
        var p = EffectParams()
        p.c = layerRect(ctx)
        if let origin = ctx.layerPixelOrigin {
            p.c.x = Float(origin.x)
            p.c.y = Float(origin.y)
        }
        p.d.w = Float(ctx.num("mix") / 100)
        return p
    }

    private static func lightPlate(_ ctx: EffectContext) -> MTLTexture? {
        guard ctx.num("mix") > 0, let ref = ctx.reference,
              ref.width == ctx.width, ref.height == ctx.height else { return nil }
        return ref
    }

    private static let shadowSamples: [SIMD4<Float>] = (0..<24).map { i in
        let theta = Double(i) * 2.399963229728653
        let r = sqrt((Double(i) + 0.5) / 24)
        return SIMD4(Float(cos(theta) * r), Float(sin(theta) * r),
                     Float((Double(i) + 0.5) / 24 - 0.5), 0)
    }

    static let shadowPlane = EffectDefinition(
        id: "awi.shadowPlane", name: "Shadow Plane", category: .stylize, aeMatchNames: [],
        summary: "Set Contact at the foot of a cutout. Project its alpha onto a floor with a softening penumbra. Lean moves the shadow tip while the foot stays fixed.",
        params: [
            .number("ground", "Contact", 95, 1, 100, step: 0.1, unit: "%"),
            .number("lean", "Lean", 34, -120, 120, unit: "%"),
            .number("length", "Length", 35, 5, 120, unit: "%"),
            .number("softness", "Tip Softness", 14, 0, 80, step: 0.1, unit: "px"),
            .number("fade", "Distance Fade", 46, 0, 100, unit: "%"),
            .number("density", "Density", 72, 0, 100, unit: "%"),
            .color("ink", "Shadow", RGBA(hex: 0x13112D)),
            .choice("mode", "Output", ["Behind Artwork", "Shadow Only"], 0), lightBenchMix
        ], expandedMargin: { e, t, size in
            guard e.number("mix", t) > 0 else { return 0 }
            let foot = min(1, max(0.01, e.number("ground", t) / 100))
            let shift = min(1.2, abs(e.number("lean", t)) / 100) * foot
            let reach = max(0, foot * (1 + min(1.2, e.number("length", t) / 100)) - 1)
            return ceil(max(shift, reach) * size.y + min(80, max(0, e.number("softness", t))) + 2)
        }, stage: .pixels { ctx in
            guard ctx.num("mix") > 0 else { return ctx.input }
            var p = lightParams(ctx)
            p.a = SIMD4(Float(ctx.num("ground") / 100), Float(ctx.num("lean") / 100),
                        Float(ctx.num("length") / 100), Float(ctx.num("softness") * ctx.unit))
            p.b = ctx.effect.color("ink", ctx.time).simd
            p.d.x = Float(ctx.num("fade") / 100)
            p.d.y = Float(ctx.num("density") / 100)
            p.i.x = ctx.effect.choice("mode") == 1 ? 1 : 0
            let out = ctx.temp()
            ctx.gpu.run("fxLightBenchShadow", ctx.cb, textures: [ctx.input, out], params: p,
                        extra: shadowSamples, grid: out)
            return out
        })

    static let surroundSpill = EffectDefinition(
        id: "awi.surroundSpill", name: "Surround Spill", category: .stylize, aeMatchNames: [],
        summary: "Link the background behind a cutout. Only light from outside the matte can spill onto the foreground. Width controls the reach without changing the cutout alpha.",
        params: [
            .number("width", "Width", 16, 0, 120, step: 0.1, unit: "px"),
            .number("energy", "Spill", 95, 0, 250, unit: "%"),
            .choice("mode", "Transfer", ["Lighten", "Match Color", "Inspect Reach"], 0), lightBenchMix
        ], margin: { e, t in
            guard e.number("mix", t) > 0, e.text?["layer"] != nil else { return 0 }
            return ceil(2.5 * min(120, max(0, e.number("width", t))))
        }, stage: .pixels { ctx in
            guard let ref = lightPlate(ctx), ctx.num("width") > 0, ctx.num("energy") > 0 else { return ctx.input }
            var p = lightParams(ctx)
            p.a.x = Float(ctx.num("energy") / 100)
            p.i.x = UInt32(min(2, max(0, ctx.effect.choice("mode"))))
            let out = ctx.temp()
            let mark = ctx.pool.beginEncodingScope()
            defer { ctx.pool.recycleScratch(since: mark) { _ in false } }
            let outside = ctx.temp()
            ctx.gpu.run("fxLightBenchOutside", ctx.cb, textures: [ctx.input, outside, ref], params: p, grid: outside)
            let spill = ctx.gpu.gaussian(ctx, input: outside, sigma: ctx.num("width") * ctx.unit)
            ctx.gpu.run("fxLightBenchSpill", ctx.cb, textures: [ctx.input, out, spill], params: p, grid: out)
            return out
        })

    static let bracketFusion = EffectDefinition(
        id: "awi.bracketFusion", name: "Bracket Fusion", category: .color, aeMatchNames: [],
        summary: "Link another aligned exposure. Favor usable tones and detailed edges at two scales. Increase Bias to favor the linked frame. Inspect Weight shows where that frame contributes.",
        params: [
            .number("bias", "Bias", 0, -8, 8, step: 0.1, unit: "EV"),
            .number("latitude", "Latitude", 21, 5, 60, step: 0.1, unit: "%"),
            .number("detail", "Edge Preference", 50, 0, 100, unit: "%"),
            .number("radius", "Blend Radius", 10, 0, 80, step: 0.1, unit: "px"),
            .choice("mode", "Output", ["Fused", "Inspect Weight"], 0), lightBenchMix
        ], stage: .pixels { ctx in
            guard let ref = lightPlate(ctx) else { return ctx.input }
            var p = lightParams(ctx)
            let latitude = ctx.num("latitude") / 100
            p.a = SIMD4(Float(ctx.num("bias")), Float(1 / (6 * latitude * latitude)),
                        Float(ctx.num("detail") / 100), 0)
            p.i.x = ctx.effect.choice("mode") == 1 ? 1 : 0
            let out = ctx.temp()
            let mark = ctx.pool.beginEncodingScope()
            defer { ctx.pool.recycleScratch(since: mark) { _ in false } }
            let detail = ctx.temp()
            ctx.gpu.run("fxLightBenchWeights", ctx.cb, textures: [ctx.input, detail, ref], params: p, grid: detail)
            let sigma = p.i.x == 1 ? 0 : ctx.num("radius") * ctx.unit
            let low = ctx.gpu.gaussian(ctx, input: detail, sigma: sigma, repeatEdges: sigma <= 6)
            ctx.gpu.run("fxLightBenchFusion", ctx.cb, textures: [ctx.input, out, ref, detail, low], params: p, grid: out)
            return out
        })

    static let illuminationSplit = EffectDefinition(
        id: "awi.illuminationSplit", name: "Illumination Split", category: .color, aeMatchNames: [],
        summary: "Separate broad changes in lighting from fine reflectance detail. Reduce Light Contrast to even out a shot, then adjust Detail independently. Inspect each estimate before grading.",
        params: [
            .number("radius", "Surround Radius", 40, 2, 240, step: 0.5, unit: "px"),
            .number("contrast", "Light Contrast", 48, 0, 160, unit: "%"),
            .number("detail", "Detail", 100, 0, 180, unit: "%"),
            .number("pivot", "Middle Gray", 18, 2, 75, step: 0.5, unit: "%"),
            .choice("mode", "Output", ["Grade", "Illumination", "Reflectance"], 0), lightBenchMix
        ], stage: .pixels { ctx in
            guard ctx.num("mix") > 0 else { return ctx.input }
            var p = lightParams(ctx)
            p.i.x = UInt32(min(2, max(0, ctx.effect.choice("mode"))))
            guard p.i.x != 0 || ctx.num("contrast") != 100 || ctx.num("detail") != 100 else { return ctx.input }
            p.a = SIMD4(Float(ctx.num("contrast") / 100), Float(ctx.num("detail") / 100),
                        Float(log2(ctx.num("pivot") / 100)), 0)
            let out = ctx.temp()
            let mark = ctx.pool.beginEncodingScope()
            defer { ctx.pool.recycleScratch(since: mark) { _ in false } }
            // Both channels are signed or normalized fields, not display RGB.
            let logY = ctx.pool.acquire(width: ctx.width, height: ctx.height, format: .rg16Float)
            ctx.gpu.run("fxLightBenchLog", ctx.cb, textures: [ctx.input, logY], params: p, grid: logY)
            let low = ctx.gpu.gaussian(ctx, input: logY, sigma: ctx.num("radius") * ctx.unit)
            ctx.gpu.run("fxLightBenchSplit", ctx.cb, textures: [ctx.input, out, low], params: p, grid: out)
            return out
        })

    static let darkChannel = EffectDefinition(
        id: "awi.darkChannel", name: "Dark Channel Dehaze", category: .color, aeMatchNames: [],
        summary: "Sample a distant patch of haze as Airlight. Estimate local transmission from the darkest normalized channel. Protect bright objects and sky with Minimum Transmission.",
        params: [
            .color("air", "Airlight", RGBA(0.90, 0.94, 1)),
            .number("radius", "Patch Radius", 6, 1, 24, step: 0.5, unit: "px"),
            .number("strength", "Strength", 65, 0, 100, unit: "%"),
            .number("floor", "Minimum Transmission", 28, 8, 100, unit: "%"),
            .number("smooth", "Edge Refinement", 3, 0, 12, step: 0.1, unit: "px"),
            .choice("mode", "Output", ["Restore", "Transmission"], 0), lightBenchMix
        ], stage: .pixels { ctx in
            guard ctx.num("mix") > 0 else { return ctx.input }
            var p = lightParams(ctx)
            p.i.y = ctx.effect.choice("mode") == 1 ? 1 : 0
            guard p.i.y != 0 || (ctx.num("strength") > 0 && ctx.num("floor") < 100) else { return ctx.input }
            p.a = ctx.effect.color("air", ctx.time).simd
            p.a.w = Float(min(32, max(1, (ctx.num("radius") * ctx.unit).rounded())))
            p.b = SIMD4(Float(ctx.num("strength") / 100), Float(ctx.num("floor") / 100),
                        Float(ctx.num("smooth") * ctx.unit), 0)
            let out = ctx.temp()
            let mark = ctx.pool.beginEncodingScope()
            defer { ctx.pool.recycleScratch(since: mark) { _ in false } }
            let rows = ctx.pool.acquire(width: ctx.width, height: ctx.height, format: .r16Float)
            let field = ctx.pool.acquire(width: ctx.width, height: ctx.height, format: .r16Float)
            guard !ctx.pool.allocationFailed else { return ctx.input }
            ctx.gpu.run("fxLightBenchMinimum", ctx.cb, textures: [ctx.input, rows], params: p, grid: rows)
            p.i.x = 1
            ctx.gpu.run("fxLightBenchMinimum", ctx.cb, textures: [rows, field], params: p, grid: field)
            ctx.gpu.run("fxLightBenchHaze", ctx.cb, textures: [ctx.input, out, field], params: p, grid: out)
            return out
        })

    static let radiancePanel = EffectDefinition(
        id: "awi.radiancePanel", name: "Radiance Panel", category: .stylize, aeMatchNames: [],
        summary: "Light the artwork with a linked image acting as a diffuse emitter. Slide the panel across the subject. Distance changes both its reach and intensity.",
        params: [
            .number("slide", "Slide", 0, -100, 100, unit: "%"),
            .number("lift", "Lift", 0, -100, 100, unit: "%"),
            .number("distance", "Panel Distance", 24, 12, 120, unit: "%"),
            .number("power", "Radiance", 180, 0, 500, unit: "%"),
            .number("ambient", "Ambient", 60, 0, 100, unit: "%"),
            .choice("mode", "Output", ["Light Artwork", "Illumination"], 0), lightBenchMix
        ], stage: .pixels { ctx in
            guard let ref = lightPlate(ctx) else { return ctx.input }
            var p = lightParams(ctx)
            p.a = SIMD4(Float(ctx.num("slide") / 100), Float(ctx.num("lift") / 100),
                        Float(ctx.num("distance") / 100), Float(ctx.num("power") / 100))
            p.b.x = Float(ctx.num("ambient") / 100)
            p.i.w = 1
            p.i.x = ctx.effect.choice("mode") == 1 ? 1 : 0
            let out = ctx.temp()
            let mark = ctx.pool.beginEncodingScope()
            defer { ctx.pool.recycleScratch(since: mark) { _ in false } }
            // The panel varies slowly across a receiving plane. Integrate on
            // a bounded field and resolve against the original sharp pixels.
            let scale = min(1, 224.0 / Double(max(ctx.width, ctx.height)))
            let w = max(1, Int(ceil(Double(ctx.width) * scale)))
            let h = max(1, Int(ceil(Double(ctx.height) * scale)))
            let tiles = ctx.pool.acquire(width: 12, height: 12)
            let field = ctx.pool.acquire(width: w, height: h)
            p.d.x = Float(ctx.width)
            p.d.y = Float(ctx.height)
            ctx.gpu.run("fxLightBenchOutside", ctx.cb, textures: [ctx.input, tiles, ref], params: p, grid: tiles)
            ctx.gpu.run("fxLightBenchPanel", ctx.cb, textures: [tiles, field], params: p, grid: field)
            ctx.gpu.run("fxLightBenchSpill", ctx.cb, textures: [ctx.input, out, field], params: p, grid: out)
            return out
        })
}

extension EffectRegistry {
    static func lightBenchPreview(_ input: EffectInstance) -> Project? {
        guard lightBench.contains(where: { $0.id == input.typeID }) else { return nil }
        let size = Vec2(360, 360)
        func canvas(_ name: String) -> Project {
            Project.new(name: name, width: 360, height: 360, fps: 30, duration: 2,
                        background: RGBA(hex: 0xF2C995))
        }
        func photo(_ name: String, exposureEV: Double = 0, haze: Bool = false) -> Project {
            var art = canvas(name)
            var layer = art.makeLayer(name: "Portrait", content: .image(fileName: "preview", pixelWidth: 720,
                                                                         pixelHeight: 720), size: Vec2(720, 720))
            layer.transform.scale = Animated(Vec2(50, 50))
            if exposureEV != 0 {
                var e = exposure.makeInstance()
                e.params["exposure"] = .number(Animated(exposureEV))
                layer.effects = [e]
            }
            art.layers = [layer]
            if haze {
                var veil = art.makeLayer(name: "Haze", content: .solid, size: size)
                veil.fill = Animated(RGBA(0.90, 0.94, 1))
                veil.transform.opacity = Animated(46.0)
                art.layers.insert(veil, at: 0)
            }
            return art
        }
        var p = canvas("Light study")
        var shot: Layer
        var fx = input
        let id = input.typeID
        if id == shadowPlane.id || id == surroundSpill.id {
            let floor = id == shadowPlane.id
            let title = floor ? "TALL" : "SUN"
            shot = p.makeLayer(name: title, content: .text, size: Vec2(354, 196))
            shot.transform.position = Animated(Vec2(180, floor ? 145 : 180))
            var face = TextData(string: title, fontName: "HelveticaNeue-CondensedBlack", fontSize: floor ? 144 : 162)
            face.fill = Animated(RGBA(hex: 0x142038))
            shot.text = face
            if floor {
                fx.params["ground"] = .number(Animated(77))
                fx.params["length"] = .number(Animated(66))
                fx.params["softness"] = .number(Animated(12))
            }
        } else {
            let art = photo("Artwork", exposureEV: id == bracketFusion.id ? -1.2 : 0, haze: id == darkChannel.id)
            p.precomps = [art]
            shot = p.makeLayer(name: art.name, content: .precomp(id: art.id), size: size)
        }
        if lightBenchReferenceIDs.contains(id) {
            var ref: Layer
            if id == bracketFusion.id {
                let art = photo("Second Exposure", exposureEV: 1.2)
                p.precomps.append(art)
                ref = p.makeLayer(name: art.name, content: .precomp(id: art.id), size: size)
            } else {
                let spill = id == surroundSpill.id
                ref = p.makeLayer(name: spill ? "Background Plate" : "Emission Plate", content: .solid, size: size)
                var ramp = gradientRamp.makeInstance()
                ramp.params["start"] = .point(Animated(Vec2(0.22, 0.32)))
                ramp.params["end"] = .point(Animated(Vec2(0.78, 0.68)))
                ramp.params["startColor"] = .color(Animated(RGBA(hex: 0xFFAB48)))
                ramp.params["endColor"] = .color(Animated(RGBA(hex: 0x367CFF)))
                ref.effects = [ramp]
                if !spill {
                    fx.params["power"] = .number(Animated(330))
                    fx.params["ambient"] = .number(Animated(30))
                }
            }
            ref.isVisible = id == surroundSpill.id
            fx.text = ["layer": ref.id.uuidString]
            p.layers = [ref]
        }
        shot.effects = [fx]
        p.layers.insert(shot, at: 0)
        return p
    }
}
