import Foundation
import Metal

extension ImportedEffectRenderers {
    // Keep controls in source space. AE popup values include separators.
    // Resolve sparse source channel IDs during import, never in editor UI.
    static let invertChannels = [1, 2, 3, 4, 6, 7, 8, 9, 11, 12, 13, 14, 16]

    private static func sourcePass(_ ctx: EffectContext, _ operation: UInt32,
                                   _ a: SIMD4<Float>, _ b: SIMD4<Float> = .zero,
                                   auxiliary: MTLTexture? = nil) -> MTLTexture {
        guard ctx.effect.imported?.support != .unavailable else { return ctx.input }
        let output = ctx.temp()
        var p = EffectParams()
        p.i.x = operation
        p.a = a
        p.b = b
        p.c = EffectRegistry.layerRect(ctx)
        if (operation == 5 || operation == 10 || operation == 15 || operation == 16 || operation == 19), let origin = ctx.layerPixelOrigin {
            p.c.x = Float(origin.x)
            p.c.y = Float(origin.y)
        }
        ctx.gpu.run("fxSourceAE", ctx.cb, textures: [ctx.input, output, auxiliary ?? ctx.input], params: p, grid: output)
        return output
    }


    // AEP uses its own field numbers and scaling. These definitions are resolved
    // only by source.ae.v2 IDs, including when the effect is pasted into an AWI project.
    // The animation preset stores controls in one slot and a position expression
    // in a second slot. Moving or disabling the control must never paint pixels.
    static let aePositionControl = EffectDefinition(
        id: afterEffectsTypeID("ADBE CM WigglePosition"), name: "Wiggle - position", category: .distort, aeMatchNames: [],
        summary: "Drives a linked Transform position. Copy both source effects to keep the motion.",
        params: [.number("speed", "Wiggle Speed", 1, 0, 1000, unit: "Hz", ae: 1),
                 .number("amount", "Wiggle Amount", 0, 0, 100000, unit: "px", ae: 2)],
        stage: .pixels { $0.input })

    static let aeUpscale = EffectDefinition(
        id: afterEffectsTypeID("ADBE Upscale"), name: "Detail-preserving Upscale", category: .distort, aeMatchNames: [],
        summary: "Enlarge around the layer center. Smooth noise and restore contrast while keeping a separate alpha filter.",
        params: [.number("scale", "Scale", 100, 100, 500, step: 0.1, unit: "%", ae: 1),
                 .number("noise", "Reduce Noise", 0, 0, 100, step: 0.1, unit: "%", ae: 2),
                 .number("detail", "Detail", 50, 0, 100, step: 0.1, unit: "%", ae: 7),
                 .choice("alpha", "Alpha", ["Detail-preserving", "Bicubic"], 1, ae: 5)],
        expandedMargin: { e, t, size in
            guard e.imported?.support != .unavailable else { return 0 }
            return 0.5 * max(size.x, size.y) * (min(500, max(100, e.number("scale", t))) / 100 - 1)
        }, stage: .pixels { ctx in
            let scale = Float(min(500, max(100, ctx.num("scale"))) / 100)
            let noise = Float(min(100, max(0, ctx.num("noise"))) / 100)
            guard scale > 1 || noise > 0 else { return ctx.input }
            let detail = Float(min(100, max(0, ctx.num("detail"))) / 100)
            let alpha: Float = ctx.effect.choice("alpha") == 0 ? 0 : 1
            return sourcePass(ctx, 16, SIMD4(scale, noise, detail, alpha))
        })

    // The AEP pard/pdnm descriptors enumerate these menus in source order.
    // Keep the original popups and signed percentages on the imported instance.
    static let warpSourceID = afterEffectsTypeID("ADBE WRPMESH")

    // A neutral warp must bypass the local raster pass too. Drawing a shape to
    // a texture and resampling it can change edge coverage even at zero bend.
    // Animated controls stay in the stack for shutter and expression sampling.
    static func isNeutralWarp(_ effect: EffectInstance) -> Bool {
        guard effect.typeID == warpSourceID else { return false }
        func zero(_ key: String) -> Bool {
            guard case .number(let track)? = effect.params[key] else { return false }
            return track.staticValue == 0 && !track.isAnimated && !track.hasActiveExpression
        }
        return zero("bend") && zero("horizontal") && zero("vertical")
    }

    static let aeWarp = EffectDefinition(
        id: warpSourceID, name: "Warp", category: .distort, aeMatchNames: [],
        summary: "Bend the layer along one axis and adjust perspective independently on each side.",
        params: [
            .choice("style", "Warp Style", ["Arc", "Arc Lower", "Arc Upper", "Arch", "Bulge",
                "Shell Lower", "Shell Upper", "Flag", "Wave", "Fish", "Rise", "FishEye", "Inflate",
                "Twist", "Squeeze"], 0, ae: 1),
            .choice("axis", "Warp Axis", ["Horizontal", "Vertical"], 0, ae: 2),
            .number("bend", "Bend", 50, -100, 100, unit: "%", ae: 3),
            .number("horizontal", "Horizontal Distortion", 0, -100, 100, unit: "%", ae: 4),
            .number("vertical", "Vertical Distortion", 0, -100, 100, unit: "%", ae: 5)
        ], stage: .pixels { ctx in
            func unit(_ key: String) -> Float {
                let v = ctx.num(key)
                return v.isFinite ? Float(max(-100, min(100, v)) / 100) : 0
            }
            let bend = unit("bend"), x = unit("horizontal"), y = unit("vertical")
            guard bend != 0 || x != 0 || y != 0 else { return ctx.input }
            let style = Float(min(14, max(0, ctx.effect.choice("style"))))
            let axis: Float = ctx.effect.choice("axis") == 1 ? 1 : 0
            return sourcePass(ctx, 15, SIMD4(bend, x, y, style), SIMD4(axis, 0, 0, 0))
        })

    static let aeLensFlare = EffectDefinition(
        id: afterEffectsTypeID("ADBE Lens Flare"), name: "Lens Flare", category: .generate, aeMatchNames: [],
        summary: "Source flare position and brightness with three optical profiles. Ghosts follow the lens axis.",
        params: [
            .point("center", "Flare Center", Vec2(0.4, 0.4), ae: 1),
            .number("brightness", "Flare Brightness", 100, 0, 300, step: 0.1, unit: "%", ae: 2),
            .choice("lens", "Lens Type", ["50-300mm Zoom", "35mm Prime", "105mm Prime"], 0, ae: 4),
            .number("blend", "Blend With Original", 0, 0, 100, step: 0.1, unit: "%", ae: 3)
        ], stage: .pixels { ctx in
            let center = ctx.effect.point("center", ctx.time)
            let strength = ctx.num("brightness"), original = ctx.num("blend")
            guard strength.isFinite, original.isFinite, strength > 0, original < 100,
                  center.x.isFinite, center.y.isFinite else { return ctx.input }
            let a = SIMD4(Float(max(-100, min(100, center.x))), Float(max(-100, min(100, center.y))),
                          Float(min(3, strength / 100)), Float(max(0, original / 100)))
            return sourcePass(ctx, 19, a, SIMD4(Float(ctx.effect.choice("lens")), 0, 0, 0))
        })

    // The descriptor order differs from the property suffixes. For example,
    // Basic Saturation appears before Exposure but is stored as field 20.
    static let aeLumetri = EffectDefinition(
        id: afterEffectsTypeID("ADBE Lumetri"), name: "Lumetri Color", category: .color, aeMatchNames: [],
        summary: "Source basic correction, creative adjustments and vignette. LUTs, wheels, curves, split toning, HDR and secondary keys are retained without rendering.",
        params: [
            .toggle("basic", "Basic Correction", true, ae: 3),
            .number("temperature", "Temperature", 0, -100, 100, step: 0.1, ae: 7),
            .number("tint", "Tint", 0, -100, 100, step: 0.1, ae: 8),
            .number("saturation", "Saturation", 100, 0, 200, step: 0.1, ae: 20),
            .number("exposure", "Exposure", 0, -5, 5, step: 0.01, ae: 11),
            .number("contrast", "Contrast", 0, -100, 100, step: 0.1, ae: 12),
            .number("highlights", "Highlights", 0, -100, 100, step: 0.1, ae: 13),
            .number("shadows", "Shadows", 0, -100, 100, step: 0.1, ae: 14),
            .number("whites", "Whites", 0, -100, 100, step: 0.1, ae: 15),
            .number("blacks", "Blacks", 0, -100, 100, step: 0.1, ae: 16),
            .toggle("creative", "Creative", true, ae: 23),
            .number("fadeFilm", "Faded Film", 0, 0, 100, step: 0.1, ae: 28),
            .number("sharpen", "Sharpen", 0, -100, 100, step: 0.1, ae: 29),
            .number("vibrance", "Vibrance", 0, -100, 100, step: 0.1, ae: 30),
            .number("creativeSat", "Creative Saturation", 100, 0, 200, step: 0.1, ae: 31),
            .toggle("vignette", "Vignette", true, ae: 50),
            .number("vAmount", "Amount", 0, -3, 3, step: 0.01, ae: 51),
            .number("vMid", "Midpoint", 50, 0, 100, step: 0.1, ae: 52),
            .number("vRound", "Roundness", 0, -100, 100, step: 0.1, ae: 53),
            .number("vFeather", "Feather", 50, 0, 100, step: 0.1, ae: 54)
        ], stage: .pixels { ctx in lumetriPass(ctx) })

    private static func lumetriPass(_ ctx: EffectContext) -> MTLTexture {
        guard ctx.effect.imported?.support != .unavailable else { return ctx.input }
        var p = EffectParams()
        func value(_ key: String, _ range: ClosedRange<Double> = -100...100, _ fallback: Double = 0) -> Float {
            let n = ctx.num(key)
            return Float(n.isFinite ? min(range.upperBound, max(range.lowerBound, n)) : fallback)
        }
        if ctx.effect.bool("basic") {
            p.a = SIMD4(value("temperature") / 100, value("tint") / 100, value("exposure", -5...5), value("contrast") / 100)
            p.b = SIMD4(value("highlights"), value("shadows"), value("whites"), value("blacks")) / 100
            p.c.x = value("saturation", 0...200, 100) / 100 - 1
        }
        if ctx.effect.bool("creative") {
            p.c.y = value("fadeFilm", 0...100) / 100
            p.c.z = value("sharpen") / 100
            p.c.w = value("vibrance") / 100
            p.d.x = value("creativeSat", 0...200, 100) / 100 - 1
        }
        var current = ctx.input
        if p.a != .zero || p.b != .zero || p.c != .zero || p.d.x != 0 {
            p.i.x = 17
            p.d.y = Float(min(4, max(0.5, ctx.unit)))
            let out = ctx.temp()
            ctx.gpu.run("fxSourceAE", ctx.cb, textures: [current, out, current], params: p, grid: out)
            current = out
        }
        let amount = value("vAmount", -3...3)
        guard ctx.effect.bool("vignette"), amount != 0 else { return current }
        p.i.x = 18
        p.a = SIMD4(amount, value("vMid", 0...100) / 100, value("vRound") / 100, value("vFeather", 0...100) / 100)
        p.c = EffectRegistry.layerRect(ctx)
        if let origin = ctx.layerPixelOrigin { p.c.x = Float(origin.x); p.c.y = Float(origin.y) }
        let out = ctx.temp()
        ctx.gpu.run("fxSourceAE", ctx.cb, textures: [current, out, current], params: p, grid: out)
        return out
    }

    static let aeBalanceHLS = EffectDefinition(
        id: afterEffectsTypeID("ADBE Color Balance (HLS)"), name: "Color Balance (HLS)", category: .color, aeMatchNames: [],
        summary: "Rotate hue and adjust HLS lightness and saturation.",
        params: [.angle("hue", "Hue", 0, ae: 1),
                 .number("lightness", "Lightness", 0, -100, 100, ae: 2),
                 .number("saturation", "Saturation", 0, -100, 100, ae: 3)],
        stage: .pixels { ctx in
            let h = ctx.num("hue").truncatingRemainder(dividingBy: 360) / 360
            let l = max(-100, min(100, ctx.num("lightness"))) / 100
            let s = max(-100, min(100, ctx.num("saturation"))) / 100
            guard h != 0 || l != 0 || s != 0 else { return ctx.input }
            return sourcePass(ctx, 13, SIMD4(Float(h), Float(l), Float(s), 0))
        })

    static let aeBevelAlpha = EffectDefinition(
        id: afterEffectsTypeID("ADBE Bevel Alpha"), name: "Bevel Alpha", category: .stylize, aeMatchNames: [],
        summary: "Light the inside contour of the source alpha, including holes and soft edges.",
        params: [.number("thickness", "Edge Thickness", 2, 0, 100, unit: " px", ae: 1),
                 .angle("angle", "Light Angle", -60, ae: 2),
                 .color("color", "Light Color", .white, ae: 3),
                 .number("intensity", "Light Intensity", 0.4, 0, 1, step: 0.01, ae: 4)],
        stage: .pixels { ctx in
            let radius = min(100, max(0, ctx.num("thickness"))) * ctx.unit
            let power = min(1, max(0, ctx.num("intensity")))
            guard radius > 0, power > 0, ctx.effect.imported?.support != .unavailable else { return ctx.input }
            let angle = ctx.num("angle").truncatingRemainder(dividingBy: 360) * .pi / 180
            let height = ctx.gpu.gaussian(ctx, input: ctx.input, sigma: radius * 0.45)
            let light = SIMD4(Float(cos(angle)), Float(sin(angle)), Float(power), Float(radius))
            return sourcePass(ctx, 14, light, ctx.effect.color("color", ctx.time).simd, auxiliary: height)
        })

    static let aeGeometry = EffectDefinition(
        id: afterEffectsTypeID("ADBE Geometry2"), name: "Transform", category: .distort, aeMatchNames: [],
        summary: "Apply a layer-space transform at this point in the stack. The project controls motion blur.",
        params: [.point("anchor", "Anchor Point", Vec2(0.5, 0.5), ae: 1),
                 .point("position", "Position", Vec2(0.5, 0.5), ae: 2),
                 .toggle("uniform", "Uniform Scale", true, ae: 11),
                 .number("height", "Scale Height", 100, -30000, 30000, unit: "%", ae: 3, scrubTravel: 300),
                 .number("width", "Scale Width", 100, -30000, 30000, unit: "%", ae: 4, scrubTravel: 300),
                 .number("skew", "Skew", 0, -89, 89, unit: "°", ae: 5),
                 .angle("axis", "Skew Axis", 0, ae: 6),
                 .angle("rotation", "Rotation", 0, ae: 7),
                 .number("opacity", "Opacity", 100, 0, 100, unit: "%", ae: 8),
                 .choice("sampling", "Sampling", ["Bilinear", "Bicubic"], 0, ae: 12)],
        stage: .pixels { ctx in
            let e = ctx.effect
            guard e.imported?.support != .unavailable else { return ctx.input }
            let anchor = e.point("anchor", ctx.time), pos = e.point("position", ctx.time)
            let sy = ctx.num("height") * 0.01, sx = e.bool("uniform") ? sy : ctx.num("width") * 0.01
            let rotation = ctx.num("rotation").truncatingRemainder(dividingBy: 360) * .pi / 180
            let axis = ctx.num("axis").truncatingRemainder(dividingBy: 360) * .pi / 180
            let skew = tan(max(-89, min(89, ctx.num("skew"))) * .pi / 180)
            let alpha = ctx.num("opacity") * 0.01
            if anchor == pos && sx == 1 && sy == 1 && rotation == 0 && skew == 0 && alpha == 1 { return ctx.input }
            // Undo rotation, axis-relative shear and signed scale in reverse order.
            let ca = cos(axis), sa = sin(axis), cr = cos(rotation), sr = sin(rotation)
            let collapsed = abs(sx) < 1e-7 || abs(sy) < 1e-7
            func inverse(_ x: Double, _ y: Double) -> SIMD2<Float> {
                if collapsed { return .zero }
                let u = cr * x + sr * y, v = cr * y - sr * x
                let delta = (ca * v - sa * u) * skew
                return SIMD2(Float((u + ca * delta) / sx), Float((v + sa * delta) / sy))
            }
            let x = inverse(1, 0), y = inverse(0, 1)
            var p = EffectParams()
            p.i.x = 12
            p.a = SIMD4(Float(anchor.x), Float(anchor.y), Float(pos.x), Float(pos.y))
            p.b = SIMD4(x.x, y.x, x.y, y.y)
            p.c = EffectRegistry.layerRect(ctx)
            if let origin = ctx.layerPixelOrigin { p.c.x = Float(origin.x); p.c.y = Float(origin.y) }
            p.d.x = collapsed ? 0 : Float(alpha)
            p.d.y = e.choice("sampling") == 1 ? 1 : 0
            let output = ctx.temp()
            ctx.gpu.run("fxSourceAE", ctx.cb, textures: [ctx.input, output, ctx.input], params: p, grid: output)
            return output
        })

    // Popup separators occupy source IDs 4 and 8 for displacement, 2 and 10
    // for pinning. Never turn a stored menu position into a browser index.
    static let turbulenceModes = [1, 2, 3, 5, 6, 7, 9, 10, 11]
    static let pinModes = [1, 3, 4, 5, 6, 7, 8, 9, 11, 12, 13, 14, 15, 16, 17]
    static let aeTurbulence = EffectDefinition(
        id: afterEffectsTypeID("ADBE Turbulent Displace"), name: "Turbulent Displace",
        category: .distort, aeMatchNames: [],
        summary: "Animate Evolution for rolling distortion. Turn on Cycle Evolution to repeat an exact number of turns.",
        params: [
            .choice("mode", "Displacement", ["Turbulent", "Bulge", "Twist", "Turbulent Smoother",
                    "Bulge Smoother", "Twist Smoother", "Vertical Displacement", "Horizontal Displacement",
                    "Cross Displacement"], 0, ae: 1),
            .number("amount", "Amount", 50, -10000, 10000, ae: 2, scrubTravel: 250),
            .number("size", "Size", 100, 2, 1000, unit: "px", ae: 3, scrubTravel: 400),
            .point("offset", "Offset (Turbulence)", Vec2(0.5, 0.5), ae: 4),
            .number("complexity", "Complexity", 1, 1, 10, step: 0.1, ae: 5),
            .angle("evolution", "Evolution", 0, ae: 6),
            .toggle("cycle", "Cycle Evolution", false, ae: 8),
            .number("turns", "Cycle (in Revolutions)", 1, 1, 88, step: 1, ae: 9),
            .number("seed", "Random Seed", 0, 0, 100000, step: 1, ae: 10, scrubTravel: 100),
            .choice("pin", "Pinning", ["None", "Pin All", "Pin Horizontal", "Pin Vertical",
                    "Pin Left", "Pin Right", "Pin Top", "Pin Bottom", "Pin All Locked",
                    "Pin Horizontal Locked", "Pin Vertical Locked", "Pin Left Locked", "Pin Right Locked",
                    "Pin Top Locked", "Pin Bottom Locked"], 1, ae: 12),
            .toggle("resize", "Resize Layer", false, ae: 13),
            .choice("quality", "Antialiasing for Best Quality", ["Low", "High"], 0, ae: 14)
        ], margin: { e, time in
            guard e.imported?.support != .unavailable, e.bool("resize") else { return 0 }
            return min(10000, abs(e.number("amount", time)))
        }, stage: .pixels { ctx in
            let e = ctx.effect
            let amount = max(-10000, min(10000, ctx.num("amount"))) * ctx.unit
            guard e.imported?.support != .unavailable, abs(amount) > 1e-6 else { return ctx.input }
            var p = EffectParams()
            let offset = e.point("offset", ctx.time)
            let size = max(2, min(1000, ctx.num("size"))) * ctx.unit
            let turns = e.bool("cycle") ? max(1, min(88, ctx.num("turns").rounded())) : 0
            let phase = ctx.num("evolution") / 360
            guard phase.isFinite, abs(phase) < 1e12, offset.x.isFinite, offset.y.isFinite else { return ctx.input }
            // Reduce before converting to Float so a closed loop has identical endpoints.
            let progress = turns > 0 ? phase - floor(phase / turns) * turns : phase
            p.a = SIMD4(Float(amount), Float(max(0.01, size)), Float(ctx.num("complexity")), Float(progress))
            p.b = SIMD4(Float(offset.x), Float(offset.y), Float(turns), Float(ctx.num("seed").rounded()))
            p.c = EffectRegistry.layerRect(ctx)
            if let origin = ctx.layerPixelOrigin { p.c.x = Float(origin.x); p.c.y = Float(origin.y) }
            p.i = SIMD4(UInt32(clamping: e.choice("mode")), UInt32(clamping: e.choice("pin")),
                        e.bool("resize") ? 1 : 0, e.choice("quality") == 1 ? 1 : 0)
            let output = ctx.temp()
            ctx.gpu.run("fxSourceTurbulence", ctx.cb, textures: [ctx.input, output], params: p, grid: output)
            return output
        })

    static let aeTile = EffectDefinition(
        id: afterEffectsTypeID("ADBE Tile"), name: "Motion Tile", category: .distort, aeMatchNames: [],
        summary: "Repeat a layer around Tile Center. Output size sets the bounds, even during a shake.",
        params: [.point("center", "Tile Center", Vec2(0.5, 0.5), ae: 1),
                 .number("tileW", "Tile Width", 100, 1, 100, unit: "%", ae: 2),
                 .number("tileH", "Tile Height", 100, 1, 100, unit: "%", ae: 3),
                 .number("outW", "Output Width", 100, 0, 1000, unit: "%", ae: 4),
                 .number("outH", "Output Height", 100, 0, 1000, unit: "%", ae: 5),
                 .toggle("mirror", "Mirror Edges", false, ae: 6),
                 .angle("phase", "Phase", 0, ae: 7),
                 .toggle("horizontal", "Horizontal Phase Shift", false, ae: 8)],
        expandedMargin: { e, t, size in
            guard e.imported?.support != .unavailable else { return 0 }
            let dx = size.x * (min(1000, e.number("outW", t)) * 0.01 - 1)
            let dy = size.y * (min(1000, e.number("outH", t)) * 0.01 - 1)
            return max(0, dx, dy) * 0.5
        },
        stage: .pixels { ctx in
            let point = ctx.effect.point("center", ctx.time)
            let tw = Float(min(100, max(1, ctx.num("tileW"))) / 100)
            let th = Float(min(100, max(1, ctx.num("tileH"))) / 100)
            let ow = Float(min(1000, max(0, ctx.num("outW"))) / 100)
            let oh = Float(min(1000, max(0, ctx.num("outH"))) / 100)
            let phase = Float(ctx.num("phase").truncatingRemainder(dividingBy: 360) / 360)
            let flags: Float = (ctx.effect.bool("mirror") ? 1 : 0) + (ctx.effect.bool("horizontal") ? 2 : 0)
            return sourcePass(ctx, 5, SIMD4(Float(point.x), Float(point.y), tw, th), SIMD4(ow, oh, phase, flags))
        })

    static let aeTint = EffectDefinition(
        id: afterEffectsTypeID("ADBE Tint"), name: "Tint", category: .color, aeMatchNames: [],
        summary: "Map luminance between two source colors and keep the matte.",
        params: [.color("black", "Map Black To", .black, ae: 1),
                 .color("white", "Map White To", .white, ae: 2),
                 .number("amount", "Amount to Tint", 100, 0, 100, unit: "%", ae: 3)],
        stage: .pixels { ctx in
            let amount = Float(min(100, max(0, ctx.num("amount"))) / 100)
            guard amount > 0 else { return ctx.input }
            var low = ctx.effect.color("black", ctx.time).simd
            low.w = amount
            return sourcePass(ctx, 6, low, ctx.effect.color("white", ctx.time).simd)
        })

    static let aeFill = EffectDefinition(
        id: afterEffectsTypeID("ADBE Fill"), name: "Fill", category: .color, aeMatchNames: [],
        summary: "Recolor the existing alpha. Separate effect mask links are retained as source data.",
        params: [.color("color", "Color", RGBA(1, 0, 0), ae: 2),
                 .number("opacity", "Opacity", 100, 0, 100, unit: "%", ae: 5)],
        stage: .pixels { ctx in
            let strength = Float(min(100, max(0, ctx.num("opacity"))) / 100)
            guard strength > 0 else { return ctx.input }
            var color = ctx.effect.color("color", ctx.time).simd
            color.w = strength
            return sourcePass(ctx, 7, color)
        })

    static let aeExposure = EffectDefinition(
        id: afterEffectsTypeID("ADBE Exposure2"), name: "Exposure", category: .color, aeMatchNames: [],
        summary: "Adjust master exposure in stops, then offset and gamma. Per-channel overrides are retained as source data.",
        params: [.number("stops", "Exposure", 0, -20, 20, step: 0.01, ae: 3),
                 .number("offset", "Offset", 0, -0.5, 0.5, step: 0.001, ae: 4),
                 .number("gamma", "Gamma Correction", 1, 0.01, 10, step: 0.01, ae: 5)],
        stage: .pixels { ctx in
            let stops = Float(max(-20, min(20, ctx.num("stops"))))
            let offset = Float(max(-0.5, min(0.5, ctx.num("offset"))))
            let gamma = Float(max(0.01, min(10, ctx.num("gamma"))))
            guard stops != 0 || offset != 0 || gamma != 1 else { return ctx.input }
            return sourcePass(ctx, 8, SIMD4(stops, offset, gamma, 0))
        })

    static let aeChoker = EffectDefinition(
        id: afterEffectsTypeID("ADBE Simple Choker"), name: "Simple Choker", category: .keying, aeMatchNames: [],
        summary: "Positive values tighten the matte. Negative values expand it and extend edge colors.",
        params: [.choice("view", "View", ["Final Output", "Matte"], 0, ae: 1),
                 .number("choke", "Choke Matte", 0, -20, 20, step: 0.1, unit: "px", ae: 2)],
        margin: { e, t in e.imported?.support == .unavailable ? 0 : min(20, max(0, -e.number("choke", t))) },
        stage: .pixels { ctx in
            let radius = Float(min(20, max(-20, ctx.num("choke"))) * ctx.unit)
            let matte: Float = ctx.effect.choice("view") == 1 ? 1 : 0
            if radius == 0 && matte == 0 { return ctx.input }
            let vertical = EffectContext(gpu: ctx.gpu, cb: ctx.cb, input: sourcePass(ctx, 9, SIMD4(radius, 1, 0, 0)),
                                     effect: ctx.effect, time: ctx.time, unit: ctx.unit, pool: ctx.pool,
                                     layerPixels: ctx.layerPixels, layerPixelOrigin: ctx.layerPixelOrigin)
            return sourcePass(vertical, 9, SIMD4(radius, 0, 1, matte))
        })

    static let gradientMenu = [1, 2, 4, 5, 6, 7, 8, 9, 11, 12, 14, 15, 16, 17, 19, 20, 21, 22]
    static let linearKeyID = afterEffectsTypeID("ADBE Linear Color Key2")

    static let aeFourColor = EffectDefinition(
        id: afterEffectsTypeID("ADBE 4ColorGradient"), name: "4-Color Gradient", category: .color, aeMatchNames: [],
        summary: "Position four colors independently, including beyond the layer. Adjust Blend to soften their boundaries.",
        params: [
            .point("p1", "Point 1", Vec2(0.25, 0.25), ae: 1), .color("c1", "Color 1", RGBA(1,1,0), ae: 2),
            .point("p2", "Point 2", Vec2(0.75, 0.25), ae: 3), .color("c2", "Color 2", RGBA(0,1,0), ae: 4),
            .point("p3", "Point 3", Vec2(0.25, 0.75), ae: 5), .color("c3", "Color 3", RGBA(1,0,1), ae: 6),
            .point("p4", "Point 4", Vec2(0.75, 0.75), ae: 7), .color("c4", "Color 4", RGBA(0,0,1), ae: 8),
            .number("blend", "Blend", 100, 5, 10000, unit: "%", ae: 9),
            .number("jitter", "Jitter", 0, 0, 500, unit: "%", ae: 10),
            .number("opacity", "Opacity", 100, 0, 100, unit: "%", ae: 13),
            .choice("mode", "Blending Mode", ["None", "Normal", "Add", "Multiply", "Screen", "Overlay",
                "Soft Light", "Hard Light", "Color Dodge", "Color Burn", "Darken", "Lighten", "Difference",
                "Exclusion", "Hue", "Saturation", "Color", "Luminosity"], 0, ae: 14)
        ], stage: .pixels { ctx in
            guard ctx.effect.imported?.support != .unavailable, ctx.num("opacity") > 0 else { return ctx.input }
            var params = EffectParams()
            params.c = EffectRegistry.layerRect(ctx)
            if let origin = ctx.layerPixelOrigin {
                params.c.x = Float(origin.x)
                params.c.y = Float(origin.y)
            }
            let modes: [UInt32] = [0,0,1,3,2,4,14,15,11,8,6,5,7,20,23,24,25,26]
            let index = min(modes.count - 1, max(0, ctx.effect.choice("mode")))
            params.i.x = modes[index]
            params.i.y = index == 0 ? 1 : 0
            params.a = SIMD4(Float(100 / min(10000, max(5, ctx.num("blend")))),
                             Float(min(500, max(0, ctx.num("jitter"))) / 25500),
                             Float(min(100, ctx.num("opacity")) / 100), 0)
            var colors = [SIMD4<Float>]()
            for n in 1...4 {
                let uv = ctx.effect.point("p\(n)", ctx.time)
                let x = Float(uv.x) * params.c.z, y = Float(uv.y) * params.c.w
                colors.append(SIMD4(x,y,0,0))
                colors.append(ctx.effect.color("c\(n)", ctx.time).simd)
            }
            let output = ctx.temp()
            ctx.gpu.run("fxSourceAEGradient", ctx.cb, textures: [ctx.input, output], params: params,
                        extra: colors, grid: output)
            return output
        })

    static let aeLinearKey = EffectDefinition(
        id: linearKeyID, name: "Linear Color Key", category: .keying, aeMatchNames: [],
        summary: "Match a color by RGB, hue or chroma. Stack Keep Colors after Key Colors to recover matching detail.",
        params: [
            .choice("view", "View", ["Final Output", "Source Only", "Matte Only"], 0, ae: 2),
            .color("key", "Key Color", RGBA(0,0,1), ae: 3),
            .choice("space", "Match Colors", ["Using RGB", "Using Hue", "Using Chroma"], 0, ae: 4),
            .number("tolerance", "Matching Tolerance", 0, 0, 100, step: 0.1, unit: "%", ae: 5),
            .number("softness", "Matching Softness", 10, 0, 100, step: 0.1, unit: "%", ae: 6),
            .choice("operation", "Key Operation", ["Key Colors", "Keep Colors"], 0, ae: 7)
        ], stage: .pixels { ctx in
            let original = ctx.reference ?? ctx.input
            if ctx.effect.choice("view") == 1 { return original }
            var key = ctx.effect.color("key", ctx.time).simd
            key.w = Float(ctx.effect.choice("space"))
            let knobs = SIMD4(Float(min(100,max(0,ctx.num("tolerance")))/100),
                              Float(min(100,max(0,ctx.num("softness")))/100),
                              Float(ctx.effect.choice("operation")), ctx.effect.choice("view") == 2 ? Float(1) : 0)
            return sourcePass(ctx, 10, key, knobs, auxiliary: original)
        })

    static let aeMinimax = EffectDefinition(
        id: afterEffectsTypeID("ADBE Minimax"), name: "Minimax", category: .keying, aeMatchNames: [],
        summary: "Grow highlights or shadows in one channel or across the image. Chain the two operations to clean small gaps.",
        params: [
            .choice("operation", "Operation", ["Minimum", "Maximum", "Minimum Then Maximum", "Maximum Then Minimum"], 1, ae: 1),
            .number("radius", "Radius", 0, 0, 127, unit: "px", ae: 2),
            .choice("channel", "Channel", ["Color", "Alpha and Color", "Red", "Green", "Blue", "Alpha"], 0, ae: 3),
            .choice("direction", "Direction", ["Horizontal & Vertical", "Just Horizontal", "Just Vertical"], 0, ae: 4),
            .toggle("edges", "Don't Shrink Edges", false, ae: 5)
        ], stage: .pixels { ctx in
            guard ctx.effect.imported?.support != .unavailable else { return ctx.input }
            let radius = Int(min(4096, max(0, min(127, ctx.num("radius")) * ctx.unit)).rounded())
            guard radius > 0 else { return ctx.input }
            let op = ctx.effect.choice("operation")
            let direction = ctx.effect.choice("direction")
            let scratch = [ctx.temp(), ctx.temp()]
            guard scratch.allSatisfy({ $0.width == ctx.width && $0.height == ctx.height }) else { return ctx.input }
            var input = ctx.input
            var dst = 0
            // Three taps span every integer offset in [-r,r] when each
            // new shift is at most twice the prior coverage plus one.
            for pass in 0..<(op >= 2 ? 2 : 1) {
                for axis in 0...1 where direction == 0 || direction == axis + 1 {
                    var span = 0
                    while span < radius {
                        let shift = min(radius - span, span * 2 + 1)
                        var p = EffectParams()
                        p.i = SIMD4(11, UInt32((op + pass) & 1), UInt32(min(5,max(0,ctx.effect.choice("channel")))),
                                    ctx.effect.bool("edges") ? 1 : 0)
                        p.a = SIMD4(axis == 0 ? Float(shift) : 0, axis == 1 ? Float(shift) : 0, 0, 0)
                        p.c = EffectRegistry.layerRect(ctx)
                        if let origin = ctx.layerPixelOrigin { p.c.x = Float(origin.x); p.c.y = Float(origin.y) }
                        ctx.gpu.run("fxSourceExtrema", ctx.cb, textures: [input, scratch[dst]], params: p, grid: scratch[dst])
                        input = scratch[dst]
                        dst = 1 - dst
                        span += shift
                    }
                }
            }
            return input
        })

    static let aeInvert = EffectDefinition(
        id: afterEffectsTypeID("ADBE Invert"), name: "Invert", category: .color, aeMatchNames: [],
        summary: "Invert a source color component or the layer alpha.",
        params: [.choice("channel", "Channel", ["RGB", "Red", "Green", "Blue", "HLS", "Hue", "Lightness", "Saturation",
                                                 "YIQ", "Luminance", "In Phase Chrominance", "Quadrature Chrominance", "Alpha"], 0, ae: 1),
                 .number("blend", "Blend With Original", 0, 0, 100, unit: "%", ae: 2)],
        stage: .pixels { ctx in
            let blend = min(100, max(0, ctx.num("blend")))
            if blend == 100 { return ctx.input }
            return sourcePass(ctx, 0, SIMD4(Float(ctx.effect.choice("channel")), Float(blend / 100), 0, 0))
        })

    static let aeBrightness = EffectDefinition(
        id: afterEffectsTypeID("ADBE Brightness & Contrast 2"), name: "Brightness & Contrast", category: .color, aeMatchNames: [],
        summary: "Source brightness and contrast with a separate legacy linear response.",
        params: [.number("brightness", "Brightness", 0, -150, 150, ae: 1),
                 .number("contrast", "Contrast", 0, -100, 100, ae: 2),
                 .toggle("legacy", "Use Legacy", false, ae: 3)],
        stage: .pixels { ctx in
            let exposure = min(150, max(-150, ctx.num("brightness")))
            let contrast = min(100, max(-100, ctx.num("contrast")))
            if exposure == 0 && contrast == 0 { return ctx.input }
            return sourcePass(ctx, 1, SIMD4(Float(exposure), Float(contrast), ctx.effect.bool("legacy") ? 1 : 0, 0))
        })

    static let aeShadow = EffectDefinition(
        id: afterEffectsTypeID("ADBE Drop Shadow"), name: "Drop Shadow", category: .stylize, aeMatchNames: [],
        summary: "Offset and soften the original alpha, with optional shadow-only output.",
        params: [.color("color", "Shadow Color", .black, ae: 1),
                 .number("opacity", "Opacity", 50, 0, 100, unit: "%", ae: 2),
                 .angle("direction", "Direction", 135, ae: 3),
                 .number("distance", "Distance", 5, 0, 2000, unit: "px", ae: 4),
                 .number("softness", "Softness", 0, 0, 1000, unit: "px", ae: 5),
                 .toggle("only", "Shadow Only", false, ae: 6)],
        margin: { e, t in min(2000, max(0, e.number("distance", t))) + 1.5 * min(1000, max(0, e.number("softness", t))) },
        stage: .pixels { ctx in
            guard ctx.effect.imported?.support != .unavailable else { return ctx.input }
            let direction = ctx.num("direction").truncatingRemainder(dividingBy: 360) * .pi / 180
            let distance = min(2000, max(0, ctx.num("distance"))) * ctx.unit
            let radius = min(1000, max(0, ctx.num("softness"))) * ctx.unit * 0.5
            let softened = ctx.gpu.gaussian(ctx, input: ctx.input, sigma: radius)
            let offset = SIMD4<Float>(Float(sin(direction) * distance), Float(-cos(direction) * distance),
                                      Float(min(100, max(0, ctx.num("opacity"))) / 100), ctx.effect.bool("only") ? 1 : 0)
            return sourcePass(ctx, 2, offset, ctx.effect.color("color", ctx.time).simd, auxiliary: softened)
        })

    static let aeUnsharp = EffectDefinition(
        id: afterEffectsTypeID("ADBE Unsharp Mask2"), name: "Unsharp Mask", category: .blur, aeMatchNames: [],
        summary: "Restore contrast around edges above the source threshold.",
        params: [.number("amount", "Amount", 50, 0, 500, unit: "%", ae: 1),
                 .number("radius", "Radius", 1, 0, 250, unit: "px", ae: 2),
                 .number("threshold", "Threshold", 0, 0, 255, ae: 3),
                 .toggle("color", "Color Mode", false, ae: 4)],
        stage: .pixels { ctx in
            let amount = min(500, max(0, ctx.num("amount"))) / 100
            let radius = min(250, max(0, ctx.num("radius"))) * ctx.unit
            guard amount > 0, radius > 0 else { return ctx.input }
            let softened = ctx.gpu.gaussian(ctx, input: ctx.input, sigma: radius)
            return sourcePass(ctx, 3, SIMD4(Float(amount), Float(ctx.num("threshold") / 255),
                                           ctx.effect.bool("color") ? 1 : 0, 0), auxiliary: softened)
        })

    static let aeOptics = EffectDefinition(
        id: afterEffectsTypeID("ADBE Optics Compensation"), name: "Optics Compensation", category: .distort, aeMatchNames: [],
        summary: "Bend the source around its view center. Resize fits within the existing composition.",
        params: [.number("fov", "Field of View", 0, 0, 180, unit: "deg", ae: 1),
                 .toggle("reverse", "Reverse Lens Distortion", false, ae: 2),
                 .choice("orientation", "FOV Orientation", ["Horizontal", "Vertical", "Diagonal"], 0, ae: 3),
                 .point("center", "View Center", Vec2(0.5, 0.5), ae: 4),
                 .toggle("optimal", "Optimal Pixels", false, ae: 5),
                 .choice("resize", "Resize", ["Off", "Max 2X", "Max 4X", "Unlimited"], 0, ae: 6)],
        stage: .pixels { ctx in
            let half = min(179.8, max(0, ctx.num("fov"))) * Double.pi / 360
            guard half > 0.00001 else { return ctx.input }
            let center = ctx.effect.point("center", ctx.time)
            let shape = SIMD4<Float>(Float(half), Float(ctx.effect.choice("orientation")),
                                     ctx.effect.bool("reverse") ? 1 : 0, ctx.effect.bool("optimal") ? 1 : 0)
            return sourcePass(ctx, 4, shape, SIMD4(Float(center.x), Float(center.y), Float(ctx.effect.choice("resize")), 0))
        })
}
