import Foundation
import Metal

extension EffectRegistry {
    static let compLab = [dualBacking, idCoverage, guidedCoverage, undoOver, zebraMonitor]
    static let compLabReferenceIDs: Set<String> = [dualBacking.id, idCoverage.id, guidedCoverage.id, undoOver.id]
    static let compLabKernels: [String] = [
        "fxCompLabDualBacking", "fxCompLabIDCoverage", "fxCompLabGuideFit",
        "fxCompLabGuideResolve", "fxCompLabUndoOver", "fxCompLabZebras"
    ]

    private static let compLabAmount = ParamDef.number("amount", "Amount", 100, 0, 100, unit: "%")
    private static let compLabOutput = ParamDef.choice("mode", "Output", ["Keep", "Hold Out", "Inspect Matte"], 0)

    private static func compLabPass(_ ctx: EffectContext, _ kernel: String, _ controls: EffectParams,
                                    guide: Bool = false) -> MTLTexture {
        guard ctx.num("amount") > 0, let ref = ctx.reference,
              ref.width == ctx.width, ref.height == ctx.height else { return ctx.input }
        var p = controls
        p.d.w = Float(ctx.num("amount") / 100)
        p.i.x = UInt32(min(2, max(0, ctx.effect.choice("mode"))))
        let out = ctx.temp()
        if guide {
            // Signed slopes and offsets need a floating-point intermediate.
            let fit = ctx.temp()
            ctx.gpu.run("fxCompLabGuideFit", ctx.cb, textures: [ctx.input, fit, ref], params: p, grid: fit)
            ctx.gpu.run(kernel, ctx.cb, textures: [ctx.input, out, fit], params: p, grid: out)
        } else {
            ctx.gpu.run(kernel, ctx.cb, textures: [ctx.input, out, ref], params: p, grid: out)
        }
        return out
    }

    static let dualBacking = EffectDefinition(
        id: "awi.dualBacking", name: "Dual Backing Matte", category: .keying, aeMatchNames: [],
        summary: "Use two aligned renders of the same subject on different solid colors. Apply to the first and link the second. Check Registration Error for movement or lighting changes.",
        params: [
            .color("backA", "First Backing", .black),
            .color("backB", "Second Backing", .white),
            .number("floor", "Noise Floor", 0, 0, 25, step: 0.1, unit: "%"),
            .choice("mode", "Output", ["Foreground", "Inspect Matte", "Registration Error"], 0),
            compLabAmount
        ], stage: .pixels { ctx in
            var p = EffectParams()
            p.a = ctx.effect.color("backA", ctx.time).simd
            p.b = ctx.effect.color("backB", ctx.time).simd
            p.c.x = Float(ctx.num("floor") / 100)
            return compLabPass(ctx, "fxCompLabDualBacking", p)
        })

    static let idCoverage = EffectDefinition(
        id: "awi.idCoverage", name: "Palette ID Matte", category: .keying, aeMatchNames: [],
        summary: "Link a flat object ID pass with up to four colors. Pick the target and the three other swatches to recover blended edge coverage. Use distinct colors that span RGB space.",
        params: [
            .color("target", "Target ID", RGBA(1, 0, 0)),
            .color("otherA", "Other ID A", RGBA(0, 1, 0)),
            .color("otherB", "Other ID B", RGBA(0, 0, 1)),
            .color("background", "Background ID", .black),
            compLabOutput, compLabAmount
        ], stage: .pixels { ctx in
            var p = EffectParams()
            p.a = ctx.effect.color("target", ctx.time).simd
            p.b = ctx.effect.color("otherA", ctx.time).simd
            p.c = ctx.effect.color("otherB", ctx.time).simd
            p.d = ctx.effect.color("background", ctx.time).simd
            return compLabPass(ctx, "fxCompLabIDCoverage", p)
        })

    static let guidedCoverage = EffectDefinition(
        id: "awi.guidedCoverage", name: "Guided Matte", category: .keying, aeMatchNames: [],
        summary: "Link a rough mask. Choose Alpha for a cutout or Luma for a black-and-white plate. The source guides the edges. Raise Regularization to suppress texture from the source.",
        params: [
            .choice("channel", "Mask Channel", ["Alpha", "Luma"], 0),
            .number("radius", "Fit Radius", 2, 1, 8, step: 0.1, unit: "px"),
            .number("regularization", "Regularization", 5, 1, 50, step: 0.1, unit: "%"),
            compLabOutput, compLabAmount
        ], stage: .pixels { ctx in
            var p = EffectParams()
            let sigma = Float(ctx.num("regularization") / 100)
            p.a.x = Float(ctx.num("radius") * ctx.unit * 0.5)
            p.a.y = sigma * sigma
            p.i.y = ctx.effect.choice("channel") == 1 ? 1 : 0
            return compLabPass(ctx, "fxCompLabGuideResolve", p, guide: true)
        })

    static let undoOver = EffectDefinition(
        id: "awi.undoOver", name: "Unmerge Over", category: .keying, aeMatchNames: [],
        summary: "Link the original overlay and match its opacity to undo a Normal blend. Raise Minimum Transmission to reject noisy recovery. Opaque regions hide the underlying image completely.",
        params: [
            .number("overlayOpacity", "Overlay Opacity", 100, 0, 100, step: 0.1, unit: "%"),
            .number("minimum", "Minimum Transmission", 5, 0, 100, step: 0.1, unit: "%"),
            .choice("mode", "Output", ["Reveal Holes", "Keep Composite in Holes", "Inspect Loss"], 0),
            compLabAmount
        ], stage: .pixels { ctx in
            var p = EffectParams()
            p.a.x = Float(ctx.num("overlayOpacity") / 100)
            p.a.y = Float(ctx.num("minimum") / 100)
            return compLabPass(ctx, "fxCompLabUndoOver", p)
        })

    static let zebraMonitor = EffectDefinition(
        id: "awi.zebraMonitor", name: "Exposure Zebras", category: .color, aeMatchNames: [],
        summary: "Check highlights and shadows with opposite stripe directions. Peak RGB catches a single hot channel. Thresholds use working RGB percentages. Disable this effect before export.",
        params: [
            .choice("signal", "Signal", ["Peak RGB", "Luma"], 0),
            .number("high", "Highlight Threshold", 85, 0, 150, step: 0.1, unit: "%"),
            .number("low", "Shadow Threshold", 10, 0, 50, step: 0.1, unit: "%"),
            .number("pitch", "Stripe Spacing", 9, 3, 48, step: 0.1, unit: "px"),
            .color("highColor", "Highlights", RGBA(1, 0.25, 0)),
            .color("lowColor", "Shadows", RGBA(0, 0.85, 1)),
            compLabAmount
        ], stage: .pixels { ctx in
            guard ctx.num("amount") > 0 else { return ctx.input }
            var p = EffectParams()
            p.a = SIMD4(Float(ctx.num("high") / 100), Float(ctx.num("low") / 100),
                        Float(max(3, ctx.num("pitch") * ctx.unit)), Float(ctx.num("amount") / 100))
            p.b = ctx.effect.color("highColor", ctx.time).simd
            p.c = ctx.effect.color("lowColor", ctx.time).simd
            p.i.x = ctx.effect.choice("signal") == 1 ? 1 : 0
            let out = ctx.temp()
            ctx.gpu.run("fxCompLabZebras", ctx.cb, textures: [ctx.input, out], params: p, grid: out)
            return out
        })
}
