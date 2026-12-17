#include <metal_stdlib>
using namespace metal;

struct EffectParams { float4 a; float4 b; float4 c; float4 d; uint4 i; };

kernel void fxSourceUnmult(texture2d<half, access::read> src [[texture(0)]],
                           texture2d<half, access::write> dst [[texture(1)]],
                           constant EffectParams& p [[buffer(0)]], uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    float4 c = float4(src.read(gid));
    float3 rgb = saturate(c.rgb / max(c.a, 1.0e-6f));
    // Remove the known backing color in straight RGB before reapplying
    // existing coverage. A white backplate must not leave a pale fringe.
    bool white = p.i.x != 0;
    float mask = white ? 1.0f - min(rgb.r,min(rgb.g,rgb.b)) : max(rgb.r,max(rgb.g,rgb.b));
    float alpha = saturate((mask - p.a.x) / max(1.0f - p.a.x, 0.00001f)) * c.a;
    float3 recovered = white ? rgb - (1.0f - mask) : rgb;
    float3 foreground = saturate(recovered / max(mask, 0.00001f));
    dst.write(half4(float4(foreground * alpha, alpha)), gid);
}

kernel void fxSourceColorRamp(texture2d<half, access::read> src [[texture(0)]],
                              texture2d<half, access::write> dst [[texture(1)]],
                              constant EffectParams& p [[buffer(0)]],
                              constant float4* colors [[buffer(1)]], uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    float2 local = float2(gid) + 0.5f - p.a.xy;
    float2 axis = (p.b.zw - p.b.xy) * p.a.zw;
    float2 delta = local - p.b.xy * p.a.zw;
    float extent = max(length(axis), 0.0001f);
    float t = p.i.y == 1u ? length(delta) * saturate(p.c.y) / extent : dot(delta, axis) / (extent * extent);
    float mid = clamp(p.c.x, 0.0001f, 0.9999f);
    t = saturate(t <= mid ? 0.5f * t / mid : 0.5f + 0.5f * (t - mid) / (1.0f - mid));
    bool three = p.i.x == 1u;
    float4 a = colors[three && t > 0.5f ? 1 : 0];
    float4 b = colors[three && t <= 0.5f ? 1 : 2];
    if (three) t = t <= 0.5f ? 2.0f * t : 2.0f * t - 1.0f;
    if (p.i.z == 1u) t = t * t * (3.0f - 2.0f * t);
    float4 ramp = mix(a, b, t);
    float alpha = saturate(ramp.a) * (p.i.w == 1u ? float(src.read(gid).a) : 1.0f);
    if (any(local < 0.0f) || any(local >= p.a.zw)) alpha = 0.0f;
    // Lock noise to source pixels so a hold or a new camera sample cannot shimmer.
    float2 cell = floor(local / max(0.0001f, p.c.w));
    float noise = fract(52.982f * fract(dot(cell, float2(0.06711f, 0.005837f)))) - 0.5f;
    float3 rgb = saturate(ramp.rgb + noise * saturate(p.c.z) * (2.0f / 255.0f));
    dst.write(half4(float4(rgb * alpha, alpha)), gid);
}
