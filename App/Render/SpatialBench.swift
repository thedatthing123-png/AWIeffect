import Foundation
import Metal

extension EffectRegistry {
    static let spatialBench = [depthHoldout, depthDefocus, reliefParallax, normalSelector, velocityBlur]
    static let spatialBenchReferenceIDs = Set(spatialBench.map(\.id))
    static let spatialBenchKernels = ["fxSpatialBenchHoldout", "fxSpatialBenchDefocus", "fxSpatialBenchParallax",
                                      "fxSpatialBenchNormals", "fxSpatialBenchVelocity"]

    private static let spatialAmount = ParamDef.number("amount", "Amount", 100, 0, 100, unit: "%")
    private static let spatialInvert = ParamDef.toggle("invert", "Black Is Near", false)

    private static func spatialPass(_ ctx: EffectContext, _ name: String, _ settings: EffectParams,
                                    separable: Bool = false) -> MTLTexture {
        guard ctx.num("amount") > 0, ctx.unit.isFinite, ctx.unit > 0,
              let guide = ctx.reference, guide.width == ctx.width, guide.height == ctx.height else { return ctx.input }
        var p = settings
        p.d.w = Float(ctx.num("amount") / 100)
        p.i.x = ctx.effect.bool("invert") ? 1 : 0
        let output = ctx.temp()
        if separable {
            // Keep the original for the final blend. The horizontal pass
            // must not apply Amount a second time or soften guide edges.
            let scratch = ctx.temp()
            ctx.gpu.run(name, ctx.cb, textures: [ctx.input, scratch, guide, ctx.input], params: p, grid: scratch)
            p.i.z = 1
            ctx.gpu.run(name, ctx.cb, textures: [scratch, output, guide, ctx.input], params: p, grid: output)
        } else {
            ctx.gpu.run(name, ctx.cb, textures: [ctx.input, output, guide], params: p, grid: output)
        }
        return output
    }

    static let depthHoldout = EffectDefinition(
        id: "awi.depthHoldout", name: "Depth Holdout", category: .keying, aeMatchNames: [],
        summary: "Place artwork between objects in a linked depth map. White is near. Move the insert forward or tilt its plane so it passes behind only part of the scene.",
        params: [.number("plane", "Insert Depth", 52, 0, 100, unit: "%"),
                 .number("slopeX", "Depth Across", 0, -100, 100, unit: "%"),
                 .number("slopeY", "Depth Down", 0, -100, 100, unit: "%"),
                 .number("feather", "Depth Feather", 4, 0, 40, step: 0.1, unit: "%"),
                 spatialInvert, .choice("mode", "Output", ["Insert", "Inspect Occlusion"], 0), spatialAmount],
        stage: .pixels { ctx in
            var p = EffectParams()
            p.c = layerRect(ctx)
            if let origin = ctx.layerPixelOrigin { p.c.x = Float(origin.x); p.c.y = Float(origin.y) }
            p.a = SIMD4(Float(ctx.num("plane") / 100), Float(ctx.num("slopeX") / 100),
                        Float(ctx.num("slopeY") / 100), Float(max(0.0001, ctx.num("feather") / 200)))
            p.i.y = ctx.effect.choice("mode") == 1 ? 1 : 0
            return spatialPass(ctx, "fxSpatialBenchHoldout", p)
        })

    static let depthDefocus = EffectDefinition(
        id: "awi.depthDefocus", name: "Depth Defocus", category: .blur, aeMatchNames: [],
        summary: "Rack focus through a grayscale depth map. Adjust the width of the sharp region and lower Edge Tolerance to stop nearby colors from bleeding across depth boundaries.",
        params: [.number("focus", "Focus Depth", 50, 0, 100, step: 0.1, unit: "%"),
                 .number("band", "Sharp Half-Width", 4, 0, 40, step: 0.1, unit: "%"),
                 .number("radius", "Maximum Radius", 16, 0, 24, step: 0.1, unit: " px"),
                 .number("tolerance", "Edge Tolerance", 15, 1, 100, unit: "%"),
                 spatialInvert, spatialAmount],
        stage: .pixels { ctx in
            guard ctx.num("radius") > 0 else { return ctx.input }
            var p = EffectParams()
            p.a = SIMD4(Float(ctx.num("focus") / 100), Float(ctx.num("band") / 100),
                        Float(min(16, ctx.num("radius") * ctx.unit)), Float(ctx.num("tolerance") / 100))
            return spatialPass(ctx, "fxSpatialBenchDefocus", p, separable: true)
        })

    static let reliefParallax = EffectDefinition(
        id: "awi.reliefParallax", name: "Relief Parallax", category: .distort, aeMatchNames: [],
        summary: "Slide a view across an aligned height map. The nearest surface wins where depths overlap. Set Fixed Depth to anchor a subject, then keyframe Travel for a short camera move.",
        params: [.number("travel", "Travel", 18, -64, 64, step: 0.1, unit: " px"),
                 .angle("angle", "Travel Direction", 0),
                 .number("pin", "Fixed Depth", 50, 0, 100, unit: "%"),
                 spatialInvert, spatialAmount],
        stage: .pixels { ctx in
            guard ctx.num("travel") != 0 else { return ctx.input }
            let angle = ctx.num("angle").remainder(dividingBy: 360) * .pi / 180
            let shift = max(-64, min(64, ctx.num("travel") * ctx.unit))
            var p = EffectParams()
            p.a = SIMD4(Float(cos(angle) * shift), Float(sin(angle) * shift), Float(ctx.num("pin") / 100), 0)
            return spatialPass(ctx, "fxSpatialBenchParallax", p)
        })

    static let normalSelector = EffectDefinition(
        id: "awi.normalSelector", name: "Normal Selector", category: .keying, aeMatchNames: [],
        summary: "Link an RGB normal pass to isolate faces pointing in a chosen direction. Set Tilt from the viewing axis, then sweep Azimuth to pick the exposed side for grading.",
        params: [.angle("azimuth", "Azimuth", 24),
                 .number("tilt", "Tilt", 44, 0, 180, unit: "\u{00B0}"),
                 .number("cone", "Cone Half-Angle", 46, 1, 160, unit: "\u{00B0}"),
                 .number("softness", "Angular Feather", 18, 0, 60, unit: "\u{00B0}"),
                 .toggle("flipY", "Invert Green", false),
                 .choice("mode", "Output", ["Keep Faces", "Hold Out", "Inspect Matte"], 0), spatialAmount],
        stage: .pixels { ctx in
            let azimuth = ctx.num("azimuth").remainder(dividingBy: 360) * .pi / 180
            let tilt = ctx.num("tilt") * .pi / 180
            let cone = ctx.num("cone"), half = max(0.1, ctx.num("softness") / 2)
            var p = EffectParams()
            p.a = SIMD4(Float(sin(tilt) * cos(azimuth)), Float(sin(tilt) * sin(azimuth)), Float(cos(tilt)), 0)
            p.b = SIMD4(Float(cos(min(180, cone + half) * .pi / 180)),
                        Float(cos(max(0, cone - half) * .pi / 180)), ctx.effect.bool("flipY") ? -1 : 1, 0)
            p.i.y = UInt32(min(2, max(0, ctx.effect.choice("mode"))))
            return spatialPass(ctx, "fxSpatialBenchNormals", p)
        })

    static let velocityBlur = EffectDefinition(
        id: "awi.velocityBlur", name: "Velocity Pass Blur", category: .blur, aeMatchNames: [],
        summary: "Integrate motion from a linked RG velocity pass. Mid-gray is still. Set pixels per frame at full red or green. Motion Isolation keeps crossing objects separate.",
        params: [.number("speed", "Pixels per Frame", 32, 0, 96, step: 0.1, unit: " px"),
                 .number("shutter", "Shutter Angle", 180, 0, 360, unit: "\u{00B0}"),
                 .number("phase", "Exposure Offset", 0, -50, 50, unit: "%"),
                 .number("isolation", "Motion Isolation", 90, 0, 100, unit: "%"),
                 .toggle("flipY", "Invert Green", false), spatialAmount],
        stage: .pixels { ctx in
            guard ctx.num("shutter") > 0, ctx.num("speed") > 0 else { return ctx.input }
            var p = EffectParams()
            p.a = SIMD4(Float(ctx.num("speed") * ctx.unit * ctx.num("shutter") / 360),
                        Float(ctx.num("phase") / 100), Float(ctx.num("isolation") / 100),
                        ctx.effect.bool("flipY") ? -1 : 1)
            return spatialPass(ctx, "fxSpatialBenchVelocity", p)
        })

    /// Three independently encoded rows make sharpness, velocity and
    /// occlusion visible in the browser without bundling any external passes.
    static func spatialBenchPreview(_ candidate: EffectInstance) -> Project? {
        let id = candidate.typeID
        guard spatialBenchReferenceIDs.contains(id) else { return nil }
        let size = Vec2(360, 360)
        func canvas(_ name: String) -> Project {
            Project.new(name: name, width: 360, height: 360, fps: 30, duration: 2, background: RGBA(0, 0, 0, 0))
        }
        var p = canvas("Spatial study"), art = canvas("Type"), map = canvas("Guide")
        p.background = RGBA(hex: 0x202242)
        var backing = art.makeLayer(name: "Paper", content: .solid, size: size)
        backing.fill = Animated(RGBA(hex: 0x0C1424))
        art.layers = [backing]
        for i in 0..<3 {
            let y = Double(i) * 120 + 60
            let word = ["NEAR", "AND", "FAR"][i]
            var letter = art.makeLayer(name: word, content: .text, size: Vec2(350, 160))
            var type = TextData(string: word, fontName: "HelveticaNeue-CondensedBlack", fontSize: 112)
            type.fill = Animated([RGBA(hex: 0xFF805C), RGBA(hex: 0xFFE6B3), RGBA(hex: 0x63E1D1)][i])
            letter.text = type
            letter.transform.position = Animated(Vec2(180, y))
            art.layers.insert(letter, at: 0)
            var band = map.makeLayer(name: word, content: .solid, size: Vec2(360, 120))
            band.transform.position = Animated(Vec2(180, y))
            let depth = [0.88, 0.5, 0.12][i]
            band.fill = Animated(RGBA(depth, depth, depth))
            if id == velocityBlur.id {
                band.fill = Animated([RGBA(1, 0.5, 0), RGBA(0.5, 0.5, 0), RGBA(0.14, 0.82, 0)][i])
            } else if id == normalSelector.id || id == depthHoldout.id {
                let normal = id == normalSelector.id
                let g = [0.85, 0.5, 0.15][i]
                var gradient = gradientRamp.makeInstance()
                gradient.params["start"] = .point(Animated(Vec2(0, 0.5)))
                gradient.params["end"] = .point(Animated(Vec2(1, 0.5)))
                gradient.params["startColor"] = .color(Animated(normal ? RGBA(0.05, g, 0.82) : .black))
                gradient.params["endColor"] = .color(Animated(normal ? RGBA(0.95, g, 0.82) : .white))
                band.effects = [gradient]
            }
            map.layers.append(band)
        }
        p.precomps = [art, map]
        var source = p.makeLayer(name: "Title", content: .precomp(id: art.id), size: size)
        var guide = p.makeLayer(name: "Pass", content: .precomp(id: map.id), size: size)
        guide.isVisible = false
        var demo = candidate
        demo.text = ["layer": guide.id.uuidString]
        if id == depthHoldout.id { demo.params["slopeY"] = .number(Animated(-38)) }
        if id == normalSelector.id { demo.params["cone"] = .number(Animated(58)) }
        if id == velocityBlur.id { demo.params["phase"] = .number(Animated(-35)) }
        source.effects = [demo]
        p.layers = [source, guide]
        return p
    }
}
