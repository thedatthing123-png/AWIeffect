import Foundation

/// Project files carry effect IDs and settings. Look up their installed
/// implementations within the source format, independently of browser names.
enum ImportedEffectRenderers {
    // Only these slots consume the composited pixels below the layer.
    // A displacement source, matte or LUT needs a different reference.
    static let backdropSources: Set<String> = [
        "com.alightcreative.effects.lift",
        "com.alightcreative.effects.softglow"
    ]
    static let backdropTypes = Set(backdropSources.map { alightMotionTypeID($0) })

    static let xmlFragments: [String: ReferenceFragmentDefinition] = Dictionary(
        uniqueKeysWithValues: ReferenceFragmentCatalog.all
            .filter { reference in
                !reference.sourceID.isEmpty &&
                (!reference.sourceID.hasPrefix("com.alightcreative.internal.") ||
                    reference.sourceID == "com.alightcreative.internal.smoothbevel") &&
                !reference.sourceID.hasPrefix("com.alightcreative.blend.") &&
                (reference.referenceBinding == nil || backdropSources.contains(reference.sourceID))
            }
            .map { ($0.sourceID, $0) }
    )

    static let importOnlyDefinitions: [EffectDefinition] = {
        let browserIDs = Set(ReferenceFragmentCatalog.promoted.map(\.id))
        return xmlFragments.values.filter { !browserIDs.contains($0.id) }.map(\.definition)
    }()

    static let importOnlyByID = Dictionary(uniqueKeysWithValues: importOnlyDefinitions.map { ($0.id, $0) })

    static let tilesSourceID = "com.alightcreative.effects.tile"
    static let sourceTiles: EffectDefinition? = xmlFragments[tilesSourceID].map { fragment in
        var definition = fragment.definition
        // The source Tiles definition declares overdraw up to half the layer extent.
        definition.expandedMargin = { _, _, size in max(size.x, size.y) * 0.5 }
        return EffectStackR4.wrap(definition)
    }

    private static let alightMotionPrefix = "source.am.v1."
    private static let alightMotionAdapterPrefix = "source.am-adapter.v1."

    static func alightMotionTypeID(_ sourceID: String, adapterID: String? = nil) -> String {
        if let adapterID { return alightMotionAdapterPrefix + adapterID + "|" + sourceID }
        return alightMotionPrefix + sourceID
    }

    static func alightMotionRendererID(forTypeID id: String) -> String? {
        if id == "source.am.v2.com.alightcreative.effects.randomdisplace" { return EffectRegistry.xmlDisplace.id }
        if id.hasPrefix(alightMotionPrefix) {
            let sourceID = String(id.dropFirst(alightMotionPrefix.count))
            if sourceID == "com.alightcreative.effects.shake2" { return EffectRegistry.xmlShake.id }
            if sourceID == "com.alightcreative.effects.scaleassist" { return EffectRegistry.xmlScale.id }
            if sourceID == "com.alightcreative.effects.oscillate3" { return EffectRegistry.importedOscillate.id }
            if sourceID == "com.alightcreative.effects.randomdisplace" { return EffectRegistry.importedRandomDisplacement.id }
            return xmlFragments[sourceID]?.id
        }
        guard id.hasPrefix(alightMotionAdapterPrefix),
              let separator = id.firstIndex(of: "|") else { return nil }
        return String(id[id.index(id.startIndex, offsetBy: alightMotionAdapterPrefix.count)..<separator])
    }

    private static let afterEffectsPrefix = "source.ae.v2."
    private static let legacyAfterEffectsPrefix = "source.ae.v1."

    static func afterEffectsTypeID(_ matchName: String) -> String {
        afterEffectsPrefix + matchName
    }

    static func adapter(forTypeID id: String) -> EffectDefinition? {
        if id.hasPrefix(afterEffectsPrefix) {
            return afterEffects(String(id.dropFirst(afterEffectsPrefix.count)))
        }
        // Previously saved projects keep the renderer that authored their editable values.
        guard id.hasPrefix(legacyAfterEffectsPrefix) else { return nil }
        let match = String(id.dropFirst(legacyAfterEffectsPrefix.count))
        guard match.hasPrefix("ADBE ") || match.hasPrefix("CC ") else { return nil }
        return EffectRegistry.definition(aeMatchName: match)
    }

    static func afterEffects(_ matchName: String) -> EffectDefinition? {
        aeDefinitions[matchName]
    }

    static func renderedAfterEffects(_ typeID: String) -> EffectDefinition? {
        guard typeID.hasPrefix(afterEffectsPrefix) else { return nil }
        return renderedAEDefinitions[String(typeID.dropFirst(afterEffectsPrefix.count))]
    }

    private static let renderedAEDefinitions = aeDefinitions.mapValues { EffectStackR4.wrap($0) }

    // Entries are exact source IDs, with source defaults and units. Shared GPU
    // primitives are independent of the AWI effect browser and its defaults.
    private static let aeDefinitions: [String: EffectDefinition] = [
        "ADBE Ramp": sourceRamp,
        "ADBE Linear Wipe": sourceLinearWipe,
        "ADBE Radial Wipe": sourceRadialWipe,
        "ADBE Venetian Blinds": sourceBlinds,
        "ADBE Block Dissolve": sourceBlockDissolve,
        "ADBE Set Matte3": sourceSetMatte,
        "ADBE Motion Blur": sourceDirectionalBlur,
        "Universe_Utilities_Unmult_Premi": sourceUnmult,
        "Universe_Generators_Gradient_Ra": sourceColorRamp,
        "CC Sphere": sourceSphere,
        "CC Jaws": sourceJaws,
        "CC Toner": sourceToner,
        "S_DropShadow": sourceShadow,
        "S_Vignette": sourceVignette,
        "S_EdgeDetect": sourceEdges,
        "S_Invert": sourceNegative,
        "S_BlurMoCurves": sourceMotionCurves,
        "BCC Fast Lens Blur": sourceBCCFastLensBlur,
        "BCC3Directional Blur": sourceBCCDirection,
        "PEDG": sourceDeepGlow,
        "Keylight 906": sourceScreenKey,
        "Videocopilot Twitch": sourceTwitch,
        "ADBE Slider Control": control("ADBE Slider Control", "Slider Control", .number("value", "Slider", 0, -1000000, 1000000, ae: 1, scrubTravel: 200)),
        "ADBE Angle Control": control("ADBE Angle Control", "Angle Control", .angle("value", "Angle", 0, ae: 1)),
        "ADBE Point3D Control": point3DControl,
        "ADBE Layer Control": layerControl,
        "ADBE Point Control": control("ADBE Point Control", "Point Control", .point("value", "Point", Vec2(0.5, 0.5), ae: 1)),
        "ADBE Checkbox Control": control("ADBE Checkbox Control", "Checkbox Control", .toggle("value", "Checkbox", false, ae: 1)),
        "ADBE Color Control": control("ADBE Color Control", "Color Control", .color("value", "Color", RGBA(1,0,0,1), ae: 1)),
        "ADBE Aud BT": sourceTone,
        "ADBE Aud Reverb": sourceRoom,
        "ADBE Upscale": aeUpscale,
        "ADBE WRPMESH": aeWarp,
        "ADBE Lumetri": aeLumetri,
        "ADBE Lens Flare": aeLensFlare,
        "ADBE 4ColorGradient": aeFourColor,
        "ADBE Minimax": aeMinimax,
        "ADBE Linear Color Key2": aeLinearKey,
        "ADBE Color Balance (HLS)": aeBalanceHLS,
        "ADBE Bevel Alpha": aeBevelAlpha,
        "ADBE CurvesCustom": SourceCurves.definition,
        "ADBE HUE SATURATION": SourceHueRanges.definition,
        "ADBE Tile": aeTile,
        "ADBE Geometry2": aeGeometry,
        "ADBE Turbulent Displace": aeTurbulence,
        "ADBE CM WigglePosition": aePositionControl,
        "ADBE Tint": aeTint,
        "ADBE Fill": aeFill,
        "ADBE Simple Choker": aeChoker,
        "ADBE Exposure2": aeExposure,
        "ADBE Invert": aeInvert,
        "ADBE Brightness & Contrast 2": aeBrightness,
        "ADBE Drop Shadow": aeShadow,
        "ADBE Unsharp Mask2": aeUnsharp,
        "ADBE Optics Compensation": aeOptics,
        "ADBE Gaussian Blur": aeGaussian("ADBE Gaussian Blur"),
        "ADBE Gaussian Blur 2": aeGaussian("ADBE Gaussian Blur 2"),
        "ADBE Tritone": EffectDefinition(
            id: afterEffectsTypeID("ADBE Tritone"), name: "Tritone", category: .color, aeMatchNames: [],
            summary: "After Effects Tritone color mapping.",
            params: [
                .color("high", "Highlights", .white, ae: 1),
                .color("mid", "Midtones", RGBA(0.5, 0.35, 0.2), ae: 2),
                .color("shadow", "Shadows", .black, ae: 3),
                .number("blend", "Blend With Original", 0, 0, 100, unit: "%", ae: 4)
            ],
            stage: .pixels { ctx in
                let output = ctx.temp()
                var p = EffectParams()
                p.i.x = 4
                p.a.w = Float(min(100, max(0, ctx.effect.number("blend", ctx.time))) / 100)
                p.b = ctx.effect.color("high", ctx.time).simd
                p.c = ctx.effect.color("mid", ctx.time).simd
                p.d = ctx.effect.color("shadow", ctx.time).simd
                ctx.gpu.run("fxColor3", ctx.cb, textures: [ctx.input, output], params: p, grid: output)
                return output
            })
    ]

    private static func aeGaussian(_ match: String) -> EffectDefinition {
        EffectDefinition(
        id: afterEffectsTypeID(match), name: "Gaussian Blur", category: .blur, aeMatchNames: [],
        summary: "After Effects blur controls with a local Gaussian renderer.",
        params: [
            .number("blurriness", "Blurriness", 0, 0, 1000, unit: " px", ae: 1),
            .choice("dimensions", "Blur Dimensions", ["Horizontal and Vertical", "Horizontal", "Vertical"], 0, ae: 2),
            .toggle("repeatEdges", "Repeat Edge Pixels", false, ae: 3)
        ],
        margin: { e, t in e.bool("repeatEdges") ? 0 : min(1000, max(0, e.number("blurriness", t))) * 1.5 },
        stage: .pixels { ctx in
            let sigma = min(1000, max(0, ctx.effect.number("blurriness", ctx.time))) * ctx.unit / 2
            let dimension = ctx.effect.choice("dimensions")
            return ctx.gpu.gaussian(ctx, input: ctx.input, sigma: sigma, horizontal: dimension != 2,
                                    vertical: dimension != 1, repeatEdges: ctx.effect.bool("repeatEdges"))
        })
    }
}

extension EffectRegistry {
    static let importedRandomDisplacement = EffectDefinition(
        id: "source.am.random-displacement.v1", name: "Random Displacement", category: .motion, aeMatchNames: [],
        summary: "Smooth displacement sampled at the animated source Evolution value.",
        params: [
            .number("evolution", "Evolution", 0, -1000, 1000),
            .number("magnitude", "Magnitude", 30, 0, 4000, unit: " px"),
            .number("scatter", "Scatter", 0.5, 0, 1)
        ],
        stage: .transform { effect, time in
            let phase = effect.number("evolution", time)
            guard phase.isFinite else { return (0, 0, 0, 1) }
            let base = phase.rounded(.down)
            let fraction = phase - base
            let ease = fraction * fraction * (3 - 2 * fraction)
            func sample(_ i: Double, salt: Double) -> Double {
                let hash = sin(i * 127.1 + salt) * 43758.5453
                return 2 * (hash - hash.rounded(.down)) - 1
            }
            func axis(_ salt: Double) -> Double {
                let a = sample(base, salt: salt)
                return a + (sample(base + 1, salt: salt) - a) * ease
            }
            let strength = effect.number("magnitude", time)
            let scatter = effect.number("scatter", time)
            return (axis(78.233) * strength, axis(39.346) * strength * scatter, 0, 1)
        })

    /// Documented Alight Motion Oscillate (v3). The layer clock starts at the
    /// source in-point and advances through the integrated frequency track.
    static let importedOscillate = EffectDefinition(
        id: "source.am.oscillate.v1", name: "Oscillate", category: .motion, aeMatchNames: [],
        summary: "Alight Motion oscillation with cumulative frequency and its own source clock.",
        params: [
            .angle("direction", "Angle", 45),
            .number("frequency", "Frequency", 2, 0, 16, unit: " Hz"),
            .number("distance", "Magnitude", 25, 0, 4000, unit: " px"),
            .choice("wave", "Wave", ["Sine", "Triangle"], 0),
            .number("phase", "Phase", 0, 0, 1000)
        ],
        stage: .transform { effect, time in
            let origin = effect.imported?.phaseOrigin ?? 0
            let speed = effect.imported?.rateScale ?? 1
            let cycles = EffectRate.phase(effect, key: "frequency", time: time, range: 0...16, fallback: 2, origin: origin)
                * speed + effect.number("phase", time)
            let fraction = cycles - cycles.rounded(.down)
            let wave = effect.choice("wave") == 1
                ? 1 - 4 * abs((fraction + 0.25 - (fraction + 0.25).rounded(.down)) - 0.5)
                : sin(fraction * 2 * .pi)
            let angle = effect.number("direction", time) * .pi / 180
            let distance = max(0, min(4000, effect.number("distance", time))) * wave
            return (distance * cos(angle), distance * sin(angle), 0, 1)
        })
}
