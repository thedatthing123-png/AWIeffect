import Foundation
import simd

extension ImportedEffectRenderers {
    // Parameter indices, defaults and popup order come from the effect's parT
    // table. The inverse rotation maps a view-space ray hit into the source.
    static let sourceSphere = EffectDefinition(
        id: afterEffectsTypeID("CC Sphere"), name: "CC Sphere", category: .distort, aeMatchNames: [],
        summary: "Wrap a layer around a sphere. Outside and Inside can sandwich artwork. The projection and lighting are approximations. External reflections are stored only.",
        params: [.angle("rx", "Rotation X", 0, ae: 2), .angle("ry", "Rotation Y", 0, ae: 3),
                 .angle("rz", "Rotation Z", 0, ae: 4),
                 .choice("order", "Rotation Order", ["XYZ", "XZY", "YXZ", "YZX", "ZXY", "ZYX"], 0, ae: 26),
                 .number("radius", "Radius", 200, 0, 16000, ae: 6, scrubTravel: 600),
                 .point("offset", "Offset", Vec2(0.5, 0.5), ae: 7),
                 .choice("render", "Render", ["Full", "Outside", "Inside"], 0, ae: 8),
                 .number("light", "Light Intensity", 100, 0, 1000, unit: "%", ae: 10),
                 .color("lightColor", "Light Color", .white, ae: 11),
                 .number("height", "Light Height", 40, -100, 100, ae: 12),
                 .angle("direction", "Light Direction", -85, ae: 13),
                 .number("ambient", "Ambient", 10, 0, 200, unit: "%", ae: 16),
                 .number("diffuse", "Diffuse", 100, 0, 200, unit: "%", ae: 17),
                 .number("specular", "Specular", 10, 0, 200, unit: "%", ae: 18),
                 .number("rough", "Roughness", 0.05, 0.001, 1, step: 0.001, ae: 19),
                 .number("metal", "Metal", 100, 0, 100, unit: "%", ae: 20)],
        stage: .pixels { ctx in
            guard ctx.effect.imported?.support != .unavailable else { return ctx.input }
            var p = EffectParams()
            p.a = EffectRegistry.layerRect(ctx)
            if let origin = ctx.layerPixelOrigin { p.a.x = Float(origin.x); p.a.y = Float(origin.y) }
            let offset = ctx.effect.point("offset", ctx.time)
            p.b = SIMD4(Float(offset.x), Float(offset.y), Float(max(0, ctx.num("radius") * ctx.unit)),
                        Float(ctx.num("metal") / 100))
            p.c = SIMD4(Float(ctx.num("ambient") / 100), Float(ctx.num("diffuse") / 100),
                        Float(ctx.num("specular") / 100), Float(ctx.num("rough")))
            func angle(_ key: String) -> Float {
                Float(ctx.num(key).truncatingRemainder(dividingBy: 360) * .pi / 180)
            }
            let az = angle("direction")
            let z = Float(min(1, max(-1, ctx.num("height") / 100)))
            let h = sqrt(max(0, 1 - z*z))
            p.d = SIMD4(sin(az) * h, -cos(az) * h, z, Float(ctx.num("light") / 100))
            p.i.x = UInt32(clamping: ctx.effect.choice("render"))
            let rotation = sphereInverse(x: angle("rx"), y: angle("ry"), z: angle("rz"),
                                         order: ctx.effect.choice("order"))
            let extra = [rotation.columns.0, rotation.columns.1, rotation.columns.2,
                         ctx.effect.color("lightColor", ctx.time).simd]
            let output = ctx.temp()
            ctx.gpu.run("fxSourceSphere", ctx.cb, textures: [ctx.input, output], params: p, extra: extra, grid: output)
            return output
        })

    static func sphereInverse(x: Float, y: Float, z: Float, order: Int) -> simd_float4x4 {
        // Display coordinates are right/down/towards the viewer. A positive
        // Z angle rotates clockwise. Invert in reverse order for sampling.
        let axes = [SIMD3<Float>(1,0,0), SIMD3<Float>(0,1,0), SIMD3<Float>(0,0,1)]
        let angles = [x, y, z]
        let sequence = [[0,1,2],[0,2,1],[1,0,2],[1,2,0],[2,0,1],[2,1,0]][min(5, max(0, order))]
        var inverse = matrix_identity_float4x4
        for axis in sequence {
            inverse = inverse * simd_float4x4(simd_quatf(angle: -angles[axis], axis: axes[axis]))
        }
        return inverse
    }
}
