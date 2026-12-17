#include <metal_stdlib>
using namespace metal;

struct EffectParams { float4 a; float4 b; float4 c; float4 d; uint4 i; };

// The center tap and all symmetric pairs share exactly the same pixel origin.
// No randomized taps, even when a held title is under an animated camera.
kernel void fxSourceStreak(texture2d<half, access::sample> src [[texture(0)]],
                           texture2d<half, access::write> dst [[texture(1)]],
                           constant EffectParams& p [[buffer(0)]], uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    constexpr sampler s(coord::pixel, address::clamp_to_zero, filter::linear);
    float2 xy = float2(gid) + 0.5f;
    float4 center = float4(src.sample(s, xy));
    float4 sum = center;
    float total = 1.0f;
    uint pairs = clamp(p.i.x, 1u, 128u);
    for (uint tap = 1; tap <= pairs; ++tap) {
        float u = float(tap) / float(pairs);
        float weight = mix(exp(-4.5f * u * u), 1.0f, p.a.z);
        float2 displacement = p.a.xy * u;
        sum += (float4(src.sample(s, xy + displacement)) + float4(src.sample(s, xy - displacement))) * weight;
        total += 2.0f * weight;
    }
    float4 delta = sum / total - center;
    float4 blurred = center + sign(delta) * max(abs(delta) - p.a.w, 0.0f);
    dst.write(half4(mix(blurred, center, p.b.x)), gid);
}

// Scatter luminance through a dyadic pyramid. Normalized UVs keep even and
// odd renders aligned. All intermediate light is premultiplied and linear.
kernel void fxSourceScatter(texture2d<half, access::sample> src [[texture(0)]],
                            texture2d<half, access::write> dst [[texture(1)]],
                            texture2d<half, access::sample> halo [[texture(2)]],
                            constant EffectParams& p [[buffer(0)]], uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    constexpr sampler s(coord::normalized, address::clamp_to_zero, filter::linear);
    float2 uv = (float2(gid) + 0.5f) / float2(dst.get_width(), dst.get_height());
    float4 pixel = float4(src.sample(s, uv));
    float4 result;
    if (p.i.x == 0u) {
        float3 rgb = max(pixel.rgb / max(pixel.a, 1e-5f), 0.0f);
        float y = dot(rgb, float3(0.2126f, 0.7152f, 0.0722f));
        float knee = p.a.x * p.a.y;
        float gate = knee > 0.0001f ? smoothstep(p.a.x - knee, p.a.x + knee, y) : step(p.a.x, y);
        float3 emission = mix(rgb, y * p.b.rgb, p.b.w);
        result = float4(pow(min(emission, 32.0f), float3(2.2f)) * gate * pixel.a, 0.0f);
    } else if (p.i.x == 1u || p.i.x == 2u) {
        // Overlapping, separable tent footprint prevents coarse octave boundaries.
        float2 texel = 1.0f / float2(halo.get_width(), halo.get_height());
        float2 delta = texel * (p.i.x == 1u ? 0.85f : 0.60f);
        float4 blur = float4(halo.sample(s, uv)) * 0.25f;
        for (int axis = -1; axis <= 1; axis += 2) {
            float2 dx = float2(float(axis) * delta.x, 0.0f);
            float2 dy = float2(0.0f, float(axis) * delta.y);
            blur += (float4(halo.sample(s, uv + dx)) + float4(halo.sample(s, uv + dy))) * 0.125f;
            blur += (float4(halo.sample(s, uv + dx + dy)) + float4(halo.sample(s, uv + dx - dy))) * 0.0625f;
        }
        result = p.i.x == 1u ? blur : mix(pixel, blur, p.c.x);
    } else {
        float3 energy = max(float3(halo.sample(s, uv).rgb) * p.a.z, 0.0f);
        float3 light = pow(energy, float3(1.0f / 2.2f));
        float4 base = pixel * p.a.w;
        float coverage = saturate(max(light.r, max(light.g, light.b)));
        result = float4(base.rgb + light, base.a + (1.0f - base.a) * coverage);
    }
    dst.write(half4(result), gid);
}
