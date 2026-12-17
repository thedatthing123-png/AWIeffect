import Foundation
import Metal

extension EffectRegistry {
    static let mapBench = [coordinateRemap, channelSplice, frequencyGraft, blendRanges]
    static let mapBenchReferenceIDs = Set(mapBench.map(\.id))
    static let mapBenchKernels = [
        "fxMapBenchCoordinates", "fxMapBenchSplice", "fxMapBenchGraft", "fxMapBenchRanges"
    ]

    private static let mapBenchAmount = ParamDef.number("amount", "Amount", 100, 0, 100, unit: "%")

    private static func mapBenchPass(_ ctx: EffectContext, _ kernel: String,
                                     _ settings: EffectParams, sigma: Double? = nil) -> MTLTexture {
        guard ctx.num("amount") > 0, let ref = ctx.reference,
              ref.width == ctx.width, ref.height == ctx.height else { return ctx.input }
        var p = settings
        p.d.w = Float(ctx.num("amount") / 100)
        let out = ctx.temp()
        var textures = [ctx.input, out, ref]
        let mark = ctx.pool.beginEncodingScope()
        defer { ctx.pool.recycleScratch(since: mark) { _ in false } }
        if let sigma {
            let donor = ctx.gpu.gaussian(ctx, input: ref, sigma: sigma)
            // Reuse the horizontal scratch for the next blur. The final
            // donor low pass stays live until both bands have been combined.
            ctx.pool.recycleScratch(since: mark) { $0 === donor }
            let host = p.a.y > 0 ? ctx.gpu.gaussian(ctx, input: ctx.input, sigma: sigma) : ctx.input
            textures.append(contentsOf: [donor, host])
        }
        ctx.gpu.run(kernel, ctx.cb, textures: textures, params: p, grid: out)
        return out
    }

    static let coordinateRemap = EffectDefinition(
        id: "awi.coordinateRemap", name: "Coordinate Map", category: .distort, aeMatchNames: [],
        summary: "Link an RG coordinate plate. Red and green specify an absolute source position. Choose the map’s origin and pixel convention. Warp interpolates positions, Amount dissolves between images.",
        params: [
            .choice("origin", "Origin", ["Bottom Left", "Top Left"], 0),
            .choice("extent", "UV Endpoints", ["Image Edges", "Pixel Centers"], 0),
            .choice("edge", "Outside Source", ["Clamp", "Transparent"], 0),
            .choice("filter", "Filtering", ["Linear", "Adaptive", "Fine"], 1),
            .number("warp", "Warp", 100, 0, 100, unit: "%"), mapBenchAmount
        ], stage: .pixels { ctx in
            guard ctx.num("warp") > 0 else { return ctx.input }
            var p = EffectParams()
            p.c = layerRect(ctx)
            if let origin = ctx.layerPixelOrigin {
                p.c.x = Float(origin.x)
                p.c.y = Float(origin.y)
            }
            p.a.x = Float(ctx.num("warp") / 100)
            p.i.x = ctx.effect.choice("origin") == 1 ? 1 : 0
            p.i.y = ctx.effect.choice("extent") == 1 ? 1 : 0
            p.i.z = ctx.effect.choice("edge") == 1 ? 1 : 0
            p.i.w = UInt32(min(2, max(0, ctx.effect.choice("filter"))))
            return mapBenchPass(ctx, "fxMapBenchCoordinates", p)
        })

    private static let spliceOptions = [
        "Original", "Donor Red", "Donor Green", "Donor Blue", "Donor Luma", "Donor Alpha",
        "Source Red", "Source Green", "Source Blue", "Source Luma", "Source Alpha", "Black", "White"
    ]

    static let channelSplice = EffectDefinition(
        id: "awi.channelSplice", name: "Channel Splice", category: .color, aeMatchNames: [],
        summary: "Assemble RGB channels from two layers while keeping source alpha. Use Raw Channels to copy a matte into one channel without applying its coverage twice.",
        params: [
            .choice("red", "Red Output", spliceOptions, 1),
            .choice("green", "Green Output", spliceOptions, 0),
            .choice("blue", "Blue Output", spliceOptions, 0),
            .choice("coverage", "Donor Coverage", ["Fade by Alpha", "Raw Channels"], 0),
            mapBenchAmount
        ], stage: .pixels { ctx in
            func route(_ key: String) -> UInt32 {
                let value = ctx.effect.choice(key)
                return spliceOptions.indices.contains(value) ? UInt32(value) : 0
            }
            var p = EffectParams()
            p.i = SIMD4(route("red"), route("green"), route("blue"), ctx.effect.choice("coverage") == 1 ? 1 : 0)
            return mapBenchPass(ctx, "fxMapBenchSplice", p)
        })

    static let frequencyGraft = EffectDefinition(
        id: "awi.frequencyGraft", name: "Frequency Graft", category: .color, aeMatchNames: [],
        summary: "Borrow fine detail from an aligned plate while preserving broad color and lighting. Replace Detail removes the same band from the source. Use Luma to avoid importing the plate’s tint.",
        params: [
            .choice("band", "Detail Band", ["Luma", "RGB", "Chroma"], 0),
            .number("radius", "Separation Radius", 3, 0.2, 32, step: 0.1, unit: "px"),
            .number("gain", "Donor Detail", 100, -200, 300, unit: "%"),
            .number("replace", "Replace Detail", 0, 0, 100, unit: "%"),
            .number("limit", "Maximum Change", 35, 0, 100, step: 0.1, unit: "%"), mapBenchAmount
        ], stage: .pixels { ctx in
            guard ctx.num("limit") > 0, ctx.num("gain") != 0 || ctx.num("replace") > 0 else { return ctx.input }
            var p = EffectParams()
            p.i.x = UInt32(min(2, max(0, ctx.effect.choice("band"))))
            p.a.x = Float(ctx.num("gain") / 100)
            p.a.y = Float(ctx.num("replace") / 100)
            p.a.z = Float(ctx.num("limit") / 100)
            return mapBenchPass(ctx, "fxMapBenchGraft", p, sigma: ctx.num("radius") * ctx.unit)
        })

    private static let mapBenchChannels = ["Luma", "Red", "Green", "Blue"]

    static let blendRanges = EffectDefinition(
        id: "awi.blendRanges", name: "Blend Ranges", category: .keying, aeMatchNames: [],
        summary: "Link the layer beneath the artwork. Split the low and high cutoffs on either plate for gradual fades. Inspect Matte shows the overlap of both ranges.",
        params: [
            .choice("source", "Source Channel", mapBenchChannels, 0),
            .number("sLow", "Source Black", 0, 0, 100, unit: "%"),
            .number("sIn", "Source Fade In", 0, 0, 100, unit: "%"),
            .number("sOut", "Source Fade Out", 100, 0, 100, unit: "%"),
            .number("sHigh", "Source White", 100, 0, 100, unit: "%"),
            .choice("under", "Underlying Channel", mapBenchChannels, 0),
            .number("uLow", "Underlying Black", 15, 0, 100, unit: "%"),
            .number("uIn", "Underlying Fade In", 55, 0, 100, unit: "%"),
            .number("uOut", "Underlying Fade Out", 100, 0, 100, unit: "%"),
            .number("uHigh", "Underlying White", 100, 0, 100, unit: "%"),
            .choice("mode", "Output", ["Keep", "Hold Out", "Inspect Matte"], 0), mapBenchAmount
        ], stage: .pixels { ctx in
            func splits(_ prefix: String) -> SIMD4<Float> {
                let low = Float(ctx.num(prefix + "Low") / 100)
                let start = Float(ctx.num(prefix + "In") / 100)
                let end = Float(ctx.num(prefix + "Out") / 100)
                let high = Float(ctx.num(prefix + "High") / 100)
                return SIMD4(min(low, start), max(low, start), min(end, high), max(end, high))
            }
            var p = EffectParams()
            p.a = splits("s")
            p.b = splits("u")
            p.i.x = UInt32(min(3, max(0, ctx.effect.choice("source"))))
            p.i.y = UInt32(min(3, max(0, ctx.effect.choice("under"))))
            p.i.z = UInt32(min(2, max(0, ctx.effect.choice("mode"))))
            return mapBenchPass(ctx, "fxMapBenchRanges", p)
        })
}

extension EffectRegistry {
    /// Self-contained studies for the browser. Hidden guides remain editable
    /// precomps and the caller's effect never acquires a preview layer ID.
    static func mapBenchPreview(_ input: EffectInstance) -> Project? {
        guard mapBenchReferenceIDs.contains(input.typeID) else { return nil }
        func canvas(_ name: String) -> Project {
            Project.new(name: name, width: 360, height: 360, fps: 30, duration: 2, background: RGBA(0, 0, 0, 0))
        }
        let size = Vec2(360, 360)
        var p = canvas("Map study"), art = canvas("Artwork"), guide = canvas("Guide")
        var photo = art.makeLayer(name: "Portrait", content: .image(fileName: "preview", pixelWidth: 720,
                                                                    pixelHeight: 720), size: Vec2(720, 720))
        photo.transform.scale = Animated(Vec2(50, 50))
        art.layers = [photo]
        func title(_ text: String, y: Double, in project: inout Project) {
            var layer = project.makeLayer(name: text, content: .text, size: Vec2(352, 180))
            var face = TextData(string: text, fontName: "HelveticaNeue-CondensedBlack", fontSize: 122)
            face.fill = Animated(RGBA(hex: 0xFFE984))
            layer.text = face
            layer.transform.position = Animated(Vec2(180, y))
            project.layers.insert(layer, at: 0)
        }
        switch input.typeID {
        case coordinateRemap.id:
            guide.name = "Coordinate Map"
            for vertical in [false, true] {
                var layer = guide.makeLayer(name: vertical ? "V" : "U", content: .solid, size: size)
                var ramp = gradientRamp.makeInstance()
                ramp.params["start"] = .point(Animated(vertical ? Vec2(0.5, 0) : Vec2(0, 0.5)))
                ramp.params["end"] = .point(Animated(vertical ? Vec2(0.5, 1) : Vec2(1, 0.5)))
                ramp.params["startColor"] = .color(Animated(vertical ? RGBA(0, 1, 0) : RGBA(1, 0, 0)))
                ramp.params["endColor"] = .color(Animated(RGBA.black))
                layer.effects = [ramp]
                if vertical { layer.blendMode = .add }
                guide.layers.insert(layer, at: 0)
            }
        case channelSplice.id:
            guide.name = "Channel Donor"
            var donor = guide.makeLayer(name: "Color field", content: .solid, size: size)
            var ramp = gradientRamp.makeInstance()
            ramp.params["start"] = .point(Animated(Vec2(0.1, 0.2)))
            ramp.params["end"] = .point(Animated(Vec2(0.9, 0.8)))
            ramp.params["startColor"] = .color(Animated(RGBA(1, 0, 0)))
            ramp.params["endColor"] = .color(Animated(RGBA.black))
            donor.effects = [ramp]
            guide.layers = [donor]
        case frequencyGraft.id:
            guide.name = "Detail Plate"
            var paper = guide.makeLayer(name: "Paper", content: .solid, size: size)
            paper.fill = Animated(RGBA(hex: 0x2A2C36))
            guide.layers = [paper]
            for y in [72.0, 180, 288] { title("TYPE", y: y, in: &guide) }
        default:
            guide.name = "Underlying Plate"
            guide.layers = [photo]
            art.layers = []
            title("HIGH", y: 126, in: &art)
            title("TIDE", y: 234, in: &art)
        }
        var ref = p.makeLayer(name: guide.name, content: .precomp(id: guide.id), size: size)
        ref.isVisible = input.typeID == blendRanges.id
        if input.typeID == coordinateRemap.id {
            var wave = waveWarp.makeInstance()
            wave.params["height"] = .number(Animated(28))
            wave.params["width"] = .number(Animated(240))
            wave.params["speed"] = .number(Animated(0))
            wave.params["pinning"] = .choice(1)
            ref.effects = [wave]
        }
        var effect = input
        effect.text = ["layer": ref.id.uuidString]
        var shot = p.makeLayer(name: art.name, content: .precomp(id: art.id), size: size)
        shot.effects = [effect]
        p.precomps = [art, guide]
        p.layers = [shot, ref]
        return p
    }
}
