import Foundation
import Metal

extension EffectRegistry {
    static let matteProcesses = [cleanPlateKey, shadowExtract, fringeRebuild, matteRepair]

    // The plate arrives in the same local coordinates as the artwork. Apply
    // residual alignment in layer pixels, even on proxies and padded buffers.
    private static let plateAlignment: [ParamDef] = [
        .number("offsetX", "Plate X", 0, -512, 512, step: 0.1, unit: "px"),
        .number("offsetY", "Plate Y", 0, -512, 512, step: 0.1, unit: "px"),
        .number("exposure", "Plate Exposure", 0, -3, 3, step: 0.01, unit: " stops")
    ]

    private static func mattePass(_ ctx: EffectContext, _ kernel: String, _ controls: SIMD4<Float>,
                                  plate: Bool = false, tint: SIMD4<Float> = .zero) -> MTLTexture {
        let amount = ctx.num("amount") * 0.01
        guard amount > 0 else { return ctx.input }
        var p = EffectParams()
        p.a.w = Float(amount)
        p.b = controls
        p.c = tint
        var reference: MTLTexture?
        if plate {
            guard let image = ctx.reference, image.width == ctx.width, image.height == ctx.height else {
                return ctx.input
            }
            reference = image
            p.a.x = Float(ctx.num("offsetX") * ctx.unit)
            p.a.y = Float(ctx.num("offsetY") * ctx.unit)
            p.a.z = Float(exp2(ctx.num("exposure")))
            p.i.y = ctx.effect.bool("inspect") ? 1 : 0
        }
        p.i.x = UInt32(min(2, max(0, ctx.effect.choice("mode"))))
        let output = ctx.temp()
        var textures = [ctx.input, output]
        if let reference { textures.append(reference) }
        ctx.gpu.run(kernel, ctx.cb, textures: textures, params: p, grid: output)
        return output
    }

    static let cleanPlateKey = EffectDefinition(
        id: "awi.cleanPlateKey", name: "Clean Plate Key", category: .keying, aeMatchNames: [],
        summary: "Choose a hidden shot of the empty background. Align it to the footage, then remove matching regions. Increase Noise Radius for grain and lower Brightness Weight for slight lighting changes.",
        params: plateAlignment + [
            .number("tolerance", "Match Tolerance", 4, 0, 100, step: 0.1, unit: "%"),
            .number("softness", "Transition Width", 12, 0, 100, step: 0.1, unit: "%"),
            .number("luma", "Brightness Weight", 100, 0, 100, unit: "%"),
            .number("noise", "Noise Radius", 0, 0, 4, step: 0.1, unit: "px"),
            .number("recover", "Remove Background Color", 80, 0, 100, unit: "%"),
            .toggle("inspect", "Inspect Matte", false),
            .number("amount", "Amount", 100, 0, 100, unit: "%")
        ],
        stage: .pixels { ctx in
            let settings = SIMD4(Float(ctx.num("tolerance") / 100), Float(ctx.num("softness") / 100),
                                 Float(ctx.num("luma") / 100), Float(ctx.num("noise") * ctx.unit))
            return mattePass(ctx, "fxCleanPlateKey", settings, plate: true,
                             tint: SIMD4(Float(ctx.num("recover") / 100), 0, 0, 0))
        })

    static let shadowExtract = EffectDefinition(
        id: "awi.shadowExtract", name: "Shadow Extract", category: .keying, aeMatchNames: [],
        summary: "Choose a hidden, shadow-free view of the same surface. Keep the light loss as a tintable shadow on transparency. Mask out dark objects that share the surface color.",
        params: plateAlignment + [
            .number("floor", "Ignore Light Loss Below", 3, 0, 60, step: 0.1, unit: "%"),
            .number("tolerance", "Allow Color Change", 12, 0, 100, step: 0.1, unit: "%"),
            .number("density", "Shadow Density", 100, 0, 250, unit: "%"),
            .color("tint", "Shadow Color", .black),
            .toggle("inspect", "Inspect Shadow Matte", false),
            .number("amount", "Amount", 100, 0, 100, unit: "%")
        ],
        stage: .pixels { ctx in
            let settings = SIMD4(Float(ctx.num("floor") / 100), Float(ctx.num("tolerance") / 100),
                                 Float(ctx.num("density") / 100), 0)
            return mattePass(ctx, "fxShadowExtract", settings, plate: true,
                             tint: ctx.effect.color("tint", ctx.time).simd)
        })

    static let fringeRebuild = EffectDefinition(
        id: "awi.fringeRebuild", name: "Fringe Rebuild", category: .keying, aeMatchNames: [],
        summary: "After keying, replace contaminated fringe colors with nearby solid foreground. Keep the existing alpha and use Retain Brightness to preserve edge shading.",
        params: [.number("reach", "Search Distance", 8, 0, 32, step: 0.1, unit: "px"),
                 .number("core", "Solid Foreground", 90, 35, 100, unit: "%"),
                 .number("detail", "Retain Brightness", 30, 0, 100, unit: "%"),
                 .number("amount", "Amount", 100, 0, 100, unit: "%")],
        stage: .pixels { ctx in
            guard ctx.num("reach") > 0 else { return ctx.input }
            return mattePass(ctx, "fxFringeRebuild",
                SIMD4(Float(ctx.num("reach") * ctx.unit), Float(ctx.num("core") / 100),
                      Float(ctx.num("detail") / 100), 0))
        })

    static let matteRepair = EffectDefinition(
        id: "awi.matteRepair", name: "Matte Spot Repair", category: .keying, aeMatchNames: [],
        summary: "Fill enclosed pinholes and remove stray specks without choking the whole matte. Set the radius just larger than the blemish. Fine isolated dots can also be affected.",
        params: [.choice("mode", "Repair", ["Holes and Specks", "Holes Only", "Specks Only"], 0),
                 .number("radius", "Search Radius", 4, 0, 10, step: 0.1, unit: "px"),
                 .number("amount", "Amount", 100, 0, 100, unit: "%")],
        stage: .pixels { ctx in
            guard ctx.num("radius") > 0 else { return ctx.input }
            return mattePass(ctx, "fxMatteRepair", SIMD4(Float(ctx.num("radius") * ctx.unit), 0, 0, 0))
        })
}

extension EffectRegistry {
    /// Only for the browser. A generic opaque photo has neither a registered
    /// clean plate nor damaged transparency. Keep all sample keys and links on
    /// this local copy, independent of what the editor applies to a real shot.
    static func matteProcessPreview(_ candidate: EffectInstance) -> Project? {
        guard matteProcesses.contains(where: { $0.id == candidate.typeID }) else { return nil }
        var preview = candidate
        var amount = Animated(100.0)
        amount.keyframes = [Keyframe(time: 0.1, value: 0, interpolation: .linear),
                            Keyframe(time: 0.36, value: 100),
                            Keyframe(time: 0.9, value: 100, interpolation: .linear),
                            Keyframe(time: 0.1 + 13.0 / 12, value: 0)]
        preview.params["amount"] = .number(amount)
        let key = candidate.typeID == cleanPlateKey.id
        let shadow = candidate.typeID == shadowExtract.id
        let fringe = candidate.typeID == fringeRebuild.id
        var p = Project.new(name: "Matte preview", width: 360, height: 360, fps: 30, duration: 2,
                            background: shadow ? RGBA(hex: 0xE1DCF9) : RGBA(hex: 0x231E39))
        var art = Project.new(name: "Artwork", width: 360, height: 360, fps: 30, duration: 2,
                              background: RGBA(0, 0, 0, 0))
        func shape(_ name: String, _ x: Double, _ y: Double, _ w: Double, _ h: Double,
                   _ color: RGBA, _ opacity: Double = 100, angle: Double = 0, rectangle: Bool = false) {
            var l = art.makeLayer(name: name, content: .shape(rectangle ? .rectangle : .ellipse), size: Vec2(w, h))
            l.transform.position = Animated(Vec2(x, y))
            l.transform.rotation = Animated(angle)
            l.transform.opacity = Animated(opacity)
            l.fill = Animated(color)
            art.layers.insert(l, at: 0)
        }
        var reference: Layer?
        if key || shadow {
            shape("Screen", 180, 180, 360, 360, RGBA(hex: 0x228C85), rectangle: true)
            shape("Light", 265, 100, 236, 400, RGBA(hex: 0x77CDBF), angle: 31, rectangle: true)
            var plate = art
            plate.id = UUID()
            for i in plate.layers.indices { plate.layers[i].id = UUID() }
            plate.name = "Empty screen"
            p.precomps = [plate]
            var hidden = p.makeLayer(name: plate.name, content: .precomp(id: plate.id), size: Vec2(360, 360))
            hidden.isVisible = false
            preview.text = ["layer": hidden.id.uuidString]
            reference = hidden
        }
        if shadow {
            shape("Penumbra", 180, 196, 266, 114, .black, 24, angle: -23)
            shape("Contact", 184, 197, 213, 80, .black, 47, angle: -23)
            shape("Umbra", 191, 193, 150, 47, .black, 58, angle: -23)
        } else {
            if fringe {
                shape("Spill", 180, 180, 234, 234, RGBA(hex: 0x44FD74), 62)
                preview.params["reach"] = .number(Animated(22))
            }
            shape("Planet", 180, 180, 208, 208, RGBA(hex: 0xFB7255))
            shape("Cloud", 150, 139, 116, 60, RGBA(hex: 0xFFB475), angle: -34)
            shape("Orbit", 180, 180, 286, 16, RGBA(hex: 0xFFEFBB), angle: -24)
            shape("Moon", 271, 84, 31, 31, RGBA(hex: 0xFFF2CE))
            if !fringe && !key {
                preview.params["radius"] = .number(Animated(10))
                for i in 0..<18 {
                    let angle = Double(i) * .pi / 9
                    shape("Dust", 180 + 153 * cos(angle), 180 + 153 * sin(angle), 7, 7, .white)
                }
            }
        }
        p.precomps.append(art)
        var source = p.makeLayer(name: art.name, content: .precomp(id: art.id), size: Vec2(360, 360))
        source.effects = [preview]
        p.layers = [source]
        if let reference { p.layers.append(reference) }
        return p
    }
}
