import Foundation
import Metal

extension EffectRegistry {
    static let matteBench = [coverageBoolean, trimapResolve, screenPeel, coverageSplit, alphaRegister, matteDistance]
    static let matteBenchReferenceIDs: Set<String> = [coverageBoolean.id, trimapResolve.id, screenPeel.id]
    static let matteBenchKernels = [
        "fxMatteBenchBoolean", "fxMatteBenchTrimap", "fxMatteBenchPeel", "fxMatteBenchSplit",
        "fxMatteBenchRegister", "fxMatteBenchSeeds", "fxMatteBenchDistance"
    ]

    private static let matteBenchAmount = ParamDef.number("amount", "Amount", 100, 0, 100, unit: "%")

    private static func matteBenchPass(_ ctx: EffectContext, _ kernel: String, _ parameters: EffectParams) -> MTLTexture {
        guard ctx.num("amount") > 0, ctx.unit.isFinite, ctx.unit > 0 else { return ctx.input }
        var p = parameters
        p.d.w = Float(ctx.num("amount") / 100)
        var guide: MTLTexture?
        if matteBenchReferenceIDs.contains(ctx.effect.typeID) {
            guard let reference = ctx.reference, reference.width == ctx.width, reference.height == ctx.height
            else { return ctx.input }
            guide = reference
        }
        let output = ctx.temp()
        var textures = [ctx.input, output]
        if let guide { textures.append(guide) }
        ctx.gpu.run(kernel, ctx.cb, textures: textures, params: p, grid: output)
        return output
    }

    static let coverageBoolean = EffectDefinition(
        id: "awi.coverageBoolean", name: "Matte Boolean", category: .keying, aeMatchNames: [],
        summary: "Combine two cutouts. Use Independent for unrelated edges, Nested for matching contours or Adjacent for complementary pieces. Union and Exclusive retain color from the linked artwork.",
        params: [.choice("operation", "Operation", ["Subtract", "Intersect", "Union", "Exclusive"], 0),
                 .choice("overlap", "Pixel Coverage", ["Independent", "Nested", "Adjacent"], 0),
                 .choice("channel", "Linked Matte", ["Alpha", "Luma"], 0),
                 .toggle("inspect", "View Matte", false), matteBenchAmount],
        stage: .pixels { ctx in
            var p = EffectParams()
            p.i.x = UInt32(max(0, min(3, ctx.effect.choice("operation"))))
            p.i.y = UInt32(max(0, min(2, ctx.effect.choice("overlap"))))
            p.i.z = ctx.effect.choice("channel") == 1 ? 1 : 0
            p.i.w = ctx.effect.bool("inspect") ? 1 : 0
            return matteBenchPass(ctx, "fxMatteBenchBoolean", p)
        })

    static let trimapResolve = EffectDefinition(
        id: "awi.trimapResolve", name: "Trimap Resolve", category: .keying, aeMatchNames: [],
        summary: "Link a grayscale guide. Paint white inside the subject, black outside and middle gray across fine edges. The image supplies foreground and background colors. Check confidence where they look alike.",
        params: [.number("radius", "Sampling Reach", 18, 2, 64, step: 0.5, unit: "px"),
                 .number("tolerance", "Known Endpoints", 8, 1, 35, unit: "%"),
                 .number("restore", "Restore Edge Color", 90, 0, 100, unit: "%"),
                 .choice("mode", "Output", ["Cutout", "Matte", "Confidence"], 0), matteBenchAmount],
        stage: .pixels { ctx in
            var p = EffectParams()
            p.a = SIMD4(Float(min(128, ctx.num("radius") * ctx.unit)), Float(ctx.num("tolerance") / 100),
                        Float(ctx.num("restore") / 100), 0)
            p.i.x = UInt32(min(2, max(0, ctx.effect.choice("mode"))))
            return matteBenchPass(ctx, "fxMatteBenchTrimap", p)
        })

    static let screenPeel = EffectDefinition(
        id: "awi.screenPeel", name: "Recover Light Pass", category: .keying, aeMatchNames: [],
        summary: "Link the original plate beneath a Screen or Add composite. Extract the added light on transparency. Increase Minimum Headroom to tame noise near white. Clipped highlights cannot be restored.",
        params: [.choice("blend", "Original Blend", ["Screen", "Add"], 0),
                 .number("floor", "Minimum Headroom", 5, 0.1, 50, step: 0.1, unit: "%"),
                 .number("noise", "Ignore Change Below", 0, 0, 25, step: 0.1, unit: "%"),
                 .choice("mode", "Output", ["Transparency", "Black Plate", "Headroom"], 0), matteBenchAmount],
        stage: .pixels { ctx in
            var p = EffectParams()
            p.a.x = Float(ctx.num("floor") / 100)
            p.a.y = Float(ctx.num("noise") / 100)
            p.i.x = ctx.effect.choice("blend") == 1 ? 1 : 0
            p.i.y = UInt32(min(2, max(0, ctx.effect.choice("mode"))))
            return matteBenchPass(ctx, "fxMatteBenchPeel", p)
        })

    static let coverageSplit = EffectDefinition(
        id: "awi.coverageSplit", name: "Core and Fringe", category: .keying, aeMatchNames: [],
        summary: "Split a cutout into a solid interior and a separate fringe. Duplicate the layer, set the lower copy to Core and the upper copy to Fringe. Match both controls to reconstruct the original under Normal blending.",
        params: [.choice("mode", "Output", ["Fringe", "Core", "Fringe Matte", "Core Matte"], 0),
                 .number("width", "Fringe Width", 5, 0, 32, step: 0.1, unit: "px"),
                 .number("solid", "Core Starts At", 60, 0, 99, unit: "%"), matteBenchAmount],
        stage: .pixels { ctx in
            var p = EffectParams()
            p.i.x = UInt32(min(3, max(0, ctx.effect.choice("mode"))))
            p.a.x = Float(min(64, ctx.num("width") * ctx.unit))
            p.a.y = Float(ctx.num("solid") / 100)
            return matteBenchPass(ctx, "fxMatteBenchSplit", p)
        })

    static let alphaRegister = EffectDefinition(
        id: "awi.alphaRegister", name: "Alpha Registration", category: .keying, aeMatchNames: [],
        summary: "Offset a misaligned alpha channel without moving the picture. Choose a sharper filter for type. Inspect lost coverage in red and new coverage in green. Empty pixels borrow the displaced edge color.",
        params: [.number("x", "Move Alpha X", 2, -64, 64, step: 0.05, unit: "px"),
                 .number("y", "Move Alpha Y", 0, -64, 64, step: 0.05, unit: "px"),
                 .choice("filter", "Sampling", ["Linear", "Cubic"], 0),
                 .toggle("inspect", "Inspect Changes", false), matteBenchAmount],
        margin: { e, t in e.number("amount", t) > 0 ? min(64, max(abs(e.number("x", t)), abs(e.number("y", t)))) : 0 },
        stage: .pixels { ctx in
            guard ctx.num("x") != 0 || ctx.num("y") != 0 || ctx.effect.bool("inspect") else { return ctx.input }
            var p = EffectParams()
            p.a = SIMD4(Float(ctx.num("x") * ctx.unit), Float(ctx.num("y") * ctx.unit), 0, 0)
            p.i.x = ctx.effect.choice("filter") == 1 ? 1 : 0
            p.i.y = ctx.effect.bool("inspect") ? 1 : 0
            return matteBenchPass(ctx, "fxMatteBenchRegister", p)
        })

    static let matteDistance = EffectDefinition(
        id: "awi.matteDistance", name: "Matte Distance Field", category: .keying, aeMatchNames: [],
        summary: "Convert a silhouette to a reusable distance map. Middle gray marks the contour, white faces inward. Link the result as a displacement or reveal map. Use a padded precomp for an outer field.",
        params: [.number("range", "Distance Range", 18, 1, 96, step: 0.5, unit: "px"),
                 .number("threshold", "Contour Alpha", 50, 1, 99, unit: "%"),
                 .choice("mode", "Field", ["Signed", "Interior", "Exterior"], 0), matteBenchAmount],
        stage: .pixels { ctx in
            guard ctx.num("amount") > 0, ctx.unit.isFinite, ctx.unit > 0 else { return ctx.input }
            var p = EffectParams()
            let radius = max(0.5, min(192, ctx.num("range") * ctx.unit))
            p.a.x = Float(radius)
            p.a.y = Float(ctx.num("threshold") / 100)
            p.i.x = 1 // Full-resolution cells for the shared spatial propagation kernel.
            p.i.y = UInt32(min(2, max(0, ctx.effect.choice("mode"))))
            p.d.w = Float(ctx.num("amount") / 100)
            let output = ctx.temp()
            let mark = ctx.pool.beginEncodingScope()
            defer { ctx.pool.recycleScratch(since: mark) { _ in false } }
            var front = ctx.pool.acquire(width: ctx.width, height: ctx.height, format: .rg16Float)
            var back = ctx.pool.acquire(width: ctx.width, height: ctx.height, format: .rg16Float)
            guard !ctx.pool.allocationFailed else { return ctx.input }
            ctx.gpu.run("fxMatteBenchSeeds", ctx.cb, textures: [ctx.input, front], params: p, grid: front)
            var jump: UInt32 = 1
            while Double(jump) < radius { jump *= 2 }
            // JFA+1. Keep coordinates relative to each texel to preserve
            // subpixel precision with half-float intermediates on a 4K canvas.
            repeat {
                jump = max(1, jump / 2)
                p.i.z = jump
                ctx.gpu.run("fxSpatialContourJump", ctx.cb, textures: [front, back], params: p, grid: back)
                swap(&front, &back)
            } while jump > 1
            ctx.gpu.run("fxSpatialContourJump", ctx.cb, textures: [front, back], params: p, grid: back)
            ctx.gpu.run("fxMatteBenchDistance", ctx.cb, textures: [ctx.input, output, back], params: p, grid: output)
            return output
        })
}

extension EffectRegistry {
    /// Keep guides and example settings on the disposable browser project.
    static func matteBenchPreview(_ candidate: EffectInstance) -> Project? {
        guard matteBench.contains(where: { $0.id == candidate.typeID }) else { return nil }
        func canvas(_ name: String) -> Project {
            Project.new(name: name, width: 360, height: 360, fps: 30, duration: 2, background: RGBA(0, 0, 0, 0))
        }
        let size = Vec2(360, 360)
        var project = canvas("Matte studies"), art = canvas("Artwork"), guide = canvas("Linked matte")
        project.background = RGBA(hex: 0x191831)
        func solid(_ color: RGBA, in p: inout Project) {
            var layer = p.makeLayer(name: "Backing", content: .solid, size: size)
            layer.fill = Animated(color)
            p.layers.append(layer)
        }
        func disc(_ diameter: Double, _ tint: RGBA, in p: inout Project, opacity: Double = 100) {
            var layer = p.makeLayer(name: "Disc", content: .shape(.ellipse), size: Vec2(diameter, diameter))
            layer.fill = Animated(tint)
            layer.transform.opacity = Animated(opacity)
            p.layers.insert(layer, at: 0)
        }
        func title(_ word: String, _ color: RGBA, _ y: Double, in p: inout Project) {
            var layer = p.makeLayer(name: word, content: .text, size: Vec2(350, 172))
            var face = TextData(string: word, fontName: "HelveticaNeue-CondensedBlack", fontSize: 142)
            face.fill = Animated(color)
            layer.text = face
            layer.transform.position = Animated(Vec2(180, y))
            p.layers.insert(layer, at: 0)
        }
        let coral = RGBA(hex: 0xFF7151), cream = RGBA(hex: 0xFFE699)
        var fx = candidate
        switch candidate.typeID {
        case trimapResolve.id:
            guide.name = "Black · Unknown · White"
            solid(.black, in: &guide)
            disc(262, RGBA(0.5, 0.5, 0.5), in: &guide)
            disc(232, .white, in: &guide)
            solid(RGBA(hex: 0x237578), in: &art)
            disc(256, coral, in: &art, opacity: 25)
            disc(248, coral, in: &art, opacity: 50)
            disc(240, coral, in: &art)
            title("O", cream, 180, in: &art)
        case screenPeel.id:
            guide.name = "Clean backing"
            for useGuide in [true, false] {
                var field = canvas(useGuide ? guide.name : "Screen composite")
                solid(RGBA(hex: 0x2F307E), in: &field)
                disc(256, RGBA(hex: 0x934038), in: &field)
                if useGuide { guide = field } else { art = field }
            }
            title("LUX", cream, 180, in: &art)
            art.layers[0].blendMode = .screen
        case coverageBoolean.id:
            guide.name = "Punch out lettering"
            disc(300, coral, in: &art)
            title("CUT", cream, 180, in: &guide)
        default:
            title("TYPE", coral, 126, in: &art)
            title("SET", cream, 236, in: &art)
            if candidate.typeID == alphaRegister.id {
                fx.params["x"] = .number(Animated(14))
                fx.params["inspect"] = .toggle(true)
            }
        }
        if matteBenchReferenceIDs.contains(candidate.typeID) {
            var ref = project.makeLayer(name: guide.name, content: .precomp(id: guide.id), size: size)
            ref.isVisible = false
            fx.text = ["layer": ref.id.uuidString]
            project.precomps.append(guide)
            project.layers.append(ref)
        }
        var shot = project.makeLayer(name: art.name, content: .precomp(id: art.id), size: size)
        shot.effects = [fx]
        project.precomps.append(art)
        project.layers.insert(shot, at: 0)
        return project
    }
}
