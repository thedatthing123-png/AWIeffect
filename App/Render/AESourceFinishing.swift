import Foundation
import Metal

// The original AE controls are sparse. Use their actual parameter numbers
// (including the later additions 101 and 102), never their order in the UI.
extension ImportedEffectRenderers {
    static let sourceShadow = EffectDefinition(
        id: afterEffectsTypeID("S_DropShadow"), name: "S_DropShadow", category: .color, aeMatchNames: [],
        summary: "Project the source alpha with independent softness, color and foreground opacity. External mattes and background inputs are stored only.",
        params: [
            .color("color", "Shadow Color", .black, ae: 50),
            .number("opacity", "Shadow Opacity", 1, 0, 8, step: 0.01, ae: 51),
            .number("blur", "Shadow Blur", 96, 0, 4096, unit: " px", ae: 52, scrubTravel: 250),
            .number("x", "Shift X", 40, -32768, 32768, unit: " px", ae: 53, scrubTravel: 500),
            .number("y", "Shift Y", 40, -32768, 32768, unit: " px", ae: 54, scrubTravel: 500),
            .number("fg", "Fg Opacity", 1, 0, 1, step: 0.01, ae: 55)
        ], stage: .pixels { sourceFinishing($0, 0) })

    static let sourceVignette = EffectDefinition(
        id: afterEffectsTypeID("S_Vignette"), name: "S_Vignette", category: .color, aeMatchNames: [],
        summary: "Shape the vignette around a movable center. Tint or defocus the perimeter independently of the image inside.",
        params: [
            .point("center", "Center XY", Vec2(0.5, 0.5), ae: 50),
            .number("square", "Squareness", 0, 0, 1, step: 0.01, ae: 51),
            .number("radius", "Radius", 0.9, 0, 16, step: 0.001, ae: 52, scrubTravel: 2),
            .number("height", "Rel Height", 0.75, 0.05, 16, step: 0.01, ae: 53, scrubTravel: 2),
            .number("width", "Rel Width", 1, 0.05, 16, step: 0.01, ae: 54, scrubTravel: 2),
            .angle("angle", "Rotate", 0, ae: 55),
            .number("soft", "Edge Softness", 1, 0, 8, step: 0.01, ae: 56),
            .number("curve", "Smooth Curve", 0.4, 0, 1, step: 0.01, ae: 57),
            .color("color", "Color", .black, ae: 58),
            .number("opacity", "Opacity", 1, 0, 4, step: 0.01, ae: 59),
            .number("blur", "Blur Amount", 0, 0, 2048, unit: " px", ae: 101, scrubTravel: 200),
            .toggle("inside", "Blur Inside", false, ae: 102),
            .number("brightness", "Source Brightness", 1, 0, 8, step: 0.01, ae: 60),
            .choice("combine", "Combine", ["Composite", "Mult", "Add"], 0, ae: 61)
        ], stage: .pixels { sourceFinishing($0, 1) })

    static let sourceNegative = EffectDefinition(
        id: afterEffectsTypeID("S_Invert"), name: "S_Invert", category: .color, aeMatchNames: [],
        summary: "Invert luminance and chroma separately, then invert selected channels and tint the light and dark endpoints.",
        params: [
            .toggle("luma", "Invert Luma", true, ae: 50),
            .toggle("chroma", "Invert Chroma", true, ae: 51),
            .toggle("red", "Invert Red", false, ae: 52),
            .toggle("green", "Invert Green", false, ae: 53),
            .toggle("blue", "Invert Blue", false, ae: 54),
            .toggle("alpha", "Invert Alpha", false, ae: 55),
            .toggle("remult", "Remult By Alpha", false, ae: 56),
            .number("scale", "Scale Lights", 1, 0, 8, step: 0.01, ae: 57),
            .color("lights", "Tint Lights", .white, ae: 58),
            .color("darks", "Tint Darks", .black, ae: 59),
            .number("offset", "Offset Darks", 0, -8, 2, step: 0.01, ae: 60),
            .number("saturation", "Saturation", 1, -2, 8, step: 0.01, ae: 61)
        ], stage: .pixels { sourceFinishing($0, 2) })

    static let sourceEdges = EffectDefinition(
        id: afterEffectsTypeID("S_EdgeDetect"), name: "S_EdgeDetect", category: .color, aeMatchNames: [],
        summary: "Trace RGB, chroma or luminance boundaries. Use threshold to suppress texture before increasing brightness.",
        params: [
            .choice("mode", "Mode", ["RGB Edges", "Chroma Edges", "Mono Edges"], 0, ae: 1),
            .number("smooth", "Edge Smooth", 21.5, 0, 2048, unit: " px", ae: 50, scrubTravel: 80),
            .toggle("subpixel", "Subpixel Smooth", true, ae: 51),
            .number("brightness", "Brightness", 1, 0, 20, step: 0.01, ae: 52, scrubTravel: 4),
            .number("saturation", "Saturation", 1, -2, 10, step: 0.01, ae: 53),
            .number("threshold", "Threshold", 0, 0, 1, step: 0.001, ae: 54),
            .number("red", "Weight Red", 1, 0, 8, step: 0.01, ae: 55),
            .number("green", "Weight Green", 1, 0, 8, step: 0.01, ae: 56),
            .number("blue", "Weight Blue", 1, 0, 8, step: 0.01, ae: 57),
            .choice("opacity", "Opacity", ["All Opaque", "Normal", "As Premult"], 1, ae: 58)
        ], stage: .pixels { sourceFinishing($0, 3) })

    private static func sourceFinishing(_ ctx: EffectContext, _ mode: UInt32) -> MTLTexture {
        let e = ctx.effect
        guard e.imported?.support != .unavailable else { return ctx.input }
        let mark = ctx.pool.beginEncodingScope()
        let output = ctx.temp()
        defer { ctx.pool.recycleScratch(since: mark, keeping: { $0 === output }) }
        var p = EffectParams()
        p.i.x = mode
        var sigma = 0.0
        func value(_ key: String) -> Float { Float(ctx.num(key)) }
        func flag(_ key: String) -> Float { e.bool(key) ? 1 : 0 }
        switch mode {
        case 0:
            sigma = max(0, ctx.num("blur")) * ctx.unit * 0.5
            p.a = e.color("color", ctx.time).simd
            p.a.w = value("opacity")
            p.b = SIMD4(Float(ctx.num("x") * ctx.unit), Float(ctx.num("y") * ctx.unit), value("fg"), 0)
        case 1:
            sigma = max(0, ctx.num("blur")) * ctx.unit * 0.5
            var rect = EffectRegistry.layerRect(ctx)
            if let origin = ctx.layerPixelOrigin { rect.x = Float(origin.x); rect.y = Float(origin.y) }
            let center = e.point("center", ctx.time)
            let angle = ctx.num("angle").truncatingRemainder(dividingBy: 360) * .pi / 180
            p.a = SIMD4(rect.x + Float(center.x) * rect.z, rect.y + Float(center.y) * rect.w,
                        max(1, rect.z) * 0.5, value("radius"))
            p.b = SIMD4(value("width"), value("height"), Float(cos(angle)), Float(sin(angle)))
            p.c = SIMD4(value("square"), value("soft"), value("curve"), value("brightness"))
            p.d = e.color("color", ctx.time).simd
            p.d.w = value("opacity")
            p.i.y = e.bool("inside") ? 1 : 0
            p.i.z = UInt32(clamping: e.choice("combine"))
        case 2:
            p.a = SIMD4(flag("red"), flag("green"), flag("blue"), flag("alpha"))
            p.b = SIMD4(flag("luma"), flag("chroma"), value("saturation"), flag("remult"))
            p.c = e.color("lights", ctx.time).simd
            p.c.w = value("scale")
            p.d = e.color("darks", ctx.time).simd
            p.d.w = value("offset")
        default:
            let radius = min(2048, max(0, ctx.num("smooth"))) * ctx.unit
            let width = e.bool("subpixel") ? radius : radius.rounded()
            sigma = width * 0.35
            p.a = SIMD4(value("red"), value("green"), value("blue"), value("threshold"))
            p.b = SIMD4(value("brightness"), value("saturation"), Float(max(1, width * 0.5)), 0)
            p.i.y = UInt32(clamping: e.choice("mode"))
            p.i.z = UInt32(clamping: e.choice("opacity"))
        }
        let soft = ctx.gpu.gaussian(ctx, input: ctx.input, sigma: sigma)
        ctx.gpu.run("fxSourceFinishing", ctx.cb, textures: [ctx.input, output, soft], params: p, grid: output)
        return output
    }
}
