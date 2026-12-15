import Foundation
import Metal

extension EffectRegistry {
    // Only new browser instances use the new mode. Source XML retains its own
    // renderer, and previously saved instances can opt into this material.
    static func risingFilaments(_ source: ReferenceFragmentDefinition) -> EffectDefinition {
        let original = source.definition
        return EffectDefinition(id: original.id, name: original.name, category: original.category, aeMatchNames: [],
            summary: "Float glowing embers up through curls of air. Adjust tail frequency to change the ripple along the cooling wake.",
            params: original.params + [.toggle("silk", "Continuous Wake", true)],
            stage: .pixels { ctx in
                guard ctx.effect.bool("silk") else { return ctx.gpu.referenceFragments.render(source, ctx) }
                let count = Int(min(200, max(1, ctx.num("particleCount").rounded())))
                let time = EffectRate.phase(ctx.effect, key: "speedScale", time: ctx.time, range: 0...3, fallback: 1)
                let seed = UInt32(min(1000, max(0, ctx.num("seedOffset").rounded())))
                var p = EffectParams()
                p.a = layerRect(ctx)
                p.b = ctx.effect.color("tint",ctx.time).simd
                p.c = SIMD4(Float(min(3,max(0.5,ctx.num("sizeScale")))),Float(ctx.num("tailFreqScale")),
                            Float(ctx.num("intensity")*ctx.num("blend")),Float(ctx.num("alpha")/100))
                let out = ctx.temp()
                let samples = filamentBins(count: count, seed: seed, time: time)
                ctx.gpu.run("fxRisingFilaments",ctx.cb,textures:[ctx.input,out],params:p,extra:samples,grid:out)
                return out
            })
    }

    // One record per emitter, binned horizontally. The first sixteen vectors
    // delimit the bins. Even 200 emitters fit the Metal inline byte limit.
    static func filamentBins(count: Int, seed: UInt32, time: Double) -> [SIMD4<Float>] {
        var bins = [[SIMD4<Float>]](repeating: [], count: 16)
        var bits = seed &* 747796405 &+ 2891336453
        func random() -> Double {
            bits = bits &* 1664525 &+ 1013904223
            return Double(bits >> 8) / 16777216.0
        }
        let t = time.isFinite ? time.truncatingRemainder(dividingBy: 1000000) : 0
        for _ in 0..<min(200,max(0,count)) {
            let depth = random(), base = random(), phase = random() * 6.28318530718
            let travel = random() + t * (0.075 + 0.12 * depth)
            let y = 1.12 - 1.46 * (travel - floor(travel))
            let turn = phase + y * 9
            let x = base + 0.044 * sin(turn) + 0.012 * sin(2.3 * turn)
            let bin = min(15,max(0,Int(x*16)))
            bins[bin].append(SIMD4(Float(x),Float(y),Float(depth),Float(turn)))
        }
        var result = [SIMD4<Float>](repeating: .zero, count: 16)
        for index in bins.indices {
            let start = result.count
            result.append(contentsOf: bins[index])
            result[index] = SIMD4(Float(start),Float(result.count),0,0)
        }
        return result
    }
}
