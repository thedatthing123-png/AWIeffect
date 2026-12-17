#include <metal_stdlib>
using namespace metal;

struct EffectParams { float4 a; float4 b; float4 c; float4 d; uint4 i; };

static float4 aeLensEnergy(float4 pixel, float gamma, float ceiling) {
    if (pixel.a <= 0.0f) return 0.0f;
    float3 straight = clamp(pixel.rgb / pixel.a, 0.0f, ceiling);
    return float4(pow(straight, float3(gamma)) * pixel.a, pixel.a);
}

kernel void fxSourceBCCFastLensBlur(texture2d<half, access::sample> src [[texture(0)]],
                                    texture2d<half, access::write> dst [[texture(1)]],
                                    texture2d<half, access::read> original [[texture(2)]],
                                    texture2d<half, access::sample> coarse [[texture(3)]],
                                    constant EffectParams& p [[buffer(0)]],
                                    constant float4* taps [[buffer(1)]],
                                    uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    const uint mode = p.i.x;
    constexpr sampler s(coord::pixel, address::clamp_to_zero, filter::linear);
    float2 xy = float2(gid) + 0.5f;
    if (mode == 0u) {
        dst.write(half4(aeLensEnergy(float4(original.read(gid)), p.a.x, p.b.x)), gid);
        return;
    }
    if (mode == 1u || mode == 2u) {
        // Reduce anchored 2x2 footprints. A missing final row or column on
        // an odd texture contributes transparent black, never a repeated edge.
        float4 sum = 0.0f;
        for (uint i = 0u; i < 4u; ++i) {
            uint2 index = gid * 2u + uint2(i & 1u, i >> 1u);
            if (index.x >= src.get_width() || index.y >= src.get_height()) continue;
            float4 pixel = float4(src.read(index));
            sum += mode == 1u ? aeLensEnergy(pixel, p.a.x, p.b.x) : pixel;
        }
        dst.write(half4(sum * 0.25f), gid);
        return;
    }
    float4 light = 0.0f;
    if (mode == 3u || mode == 4u) {
        for (uint i = 0u; i < p.i.y; ++i) {
            const float4 tap = taps[i];
            light += float4(src.sample(s, xy - tap.xy)) * tap.z;
        }
        if (mode == 3u) {
            dst.write(half4(light), gid);
            return;
        }
    } else {
        light = float4(src.sample(s, xy * p.a.z));
    }
    if (p.a.w > 0.0f) {
        light = mix(light, float4(coarse.sample(s, xy * (0.5f * p.a.z))), p.a.w);
    }
    float4 base = float4(original.read(gid));
    float alpha = p.i.z != 0u ? saturate(light.a) : base.a;
    // Gamma acts on straight color only. When preserving coverage, borrow
    // color from the filtered neighborhood and use the input alpha exactly.
    float3 energy = max(light.rgb / max(light.a, 1.0e-7f), 0.0f);
    float3 straight = pow(min(energy, p.b.y), float3(1.0f / p.a.x));
    float4 filtered = float4(min(straight, p.b.x) * alpha, alpha);
    dst.write(half4(mix(filtered, base, p.a.y)), gid);
}
