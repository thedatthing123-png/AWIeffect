#include <metal_stdlib>
using namespace metal;

struct EffectParams { float4 a; float4 b; float4 c; float4 d; uint4 i; };

kernel void fxSourceToner(texture2d<half, access::read> src [[texture(0)]],
                          texture2d<half, access::write> dst [[texture(1)]],
                          constant EffectParams& p [[buffer(0)]],
                          constant float4* inks [[buffer(1)]], uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    float4 c = float4(src.read(gid));
    float y = saturate(dot(c.rgb, float3(0.299f, 0.587f, 0.114f)) / max(0.00001f, c.a));
    uint stride = p.i.x == 0u ? 4u : (p.i.x == 1u ? 2u : 1u);
    float x = 4.0f * y / float(stride);
    uint a = min(4u, uint(x) * stride);
    float3 ink = p.i.x == 3u ? inks[2].rgb : mix(inks[a].rgb, inks[min(4u, a + stride)].rgb, fract(x));
    dst.write(half4(float4(mix(ink * c.a, c.rgb, p.a.x), c.a)), gid);
}

// Evaluate the two edge profiles independently in layer pixels. Use a
// projected pixel footprint along steep walls to avoid stair-stepping.
static inline float jawProfile(float x, float pitch, float amplitude, uint shape) {
    float phase = x / pitch;
    float tooth = 1.0f - 4.0f * abs(fract(phase) - 0.5f);
    if (shape == 1u) tooth = clamp(tooth * 2.0f, -1.0f, 1.0f);
    if (shape == 2u) tooth = tooth < 0.0f ? -1.0f : 1.0f;
    if (shape == 3u) tooth = -cos(phase * 6.283185307f);
    return tooth * amplitude;
}

kernel void fxSourceJaws(texture2d<half, access::read> src [[texture(0)]],
                         texture2d<half, access::write> dst [[texture(1)]],
                         constant EffectParams& p [[buffer(0)]], uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    if (p.c.x >= 1.0f) { dst.write(half4(0), gid); return; }
    float2 pos = float2(gid) + 0.5f - p.a.xy - p.b.xy * p.a.zw;
    float2 along = p.b.zw, normal = float2(-along.y, along.x);
    float reach = dot(abs(normal), p.a.zw) * 0.5f;
    float offset = dot((0.5f - p.b.xy) * p.a.zw, normal);
    float amp = saturate(p.c.y) * reach;
    float pitch = max(1.0f, p.c.z * p.a.z);
    float gap = p.c.x * (reach + amp + abs(offset) + 0.5f);
    float x = dot(pos, along), y = dot(pos, normal);
    float coverage = 0;
    if (amp < 0.001f) {
        coverage = saturate(abs(y) - gap + 0.5f);
    } else {
        for (int i = 0; i < 4; ++i) {
            float dx = (float(i) - 1.5f) * 0.25f;
            float f = jawProfile(x + dx, pitch, amp, p.i.x);
            float slope = p.i.x == 2u ? 0.0f : jawProfile(x + dx + 0.125f, pitch, amp, p.i.x)
                                             - jawProfile(x + dx - 0.125f, pitch, amp, p.i.x);
            float footprint = sqrt(1.0f + slope * slope);
            float top = saturate(0.5f + (y - f - gap) / footprint);
            float bottom = saturate(0.5f + (f - y - gap) / footprint);
            coverage += (top + bottom) * 0.25f;
        }
    }
    dst.write(half4(float4(src.read(gid)) * saturate(coverage)), gid);
}
