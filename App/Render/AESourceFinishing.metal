#include <metal_stdlib>
using namespace metal;

struct EffectParams { float4 a; float4 b; float4 c; float4 d; uint4 i; };

static inline float sourceY(float3 c) {
    return dot(c, float3(0.2126f, 0.7152f, 0.0722f));
}

static inline float3 edgeSignal(float4 color, uint mode, uint opacity, float3 weights) {
    float3 rgb = color.rgb;
    if (opacity == 1u) rgb = color.a > 0.0001f ? rgb / color.a : float3(0);
    rgb *= weights;
    float y = sourceY(rgb);
    if (mode == 2u) return float3(y);
    return mode == 1u ? rgb - y : rgb;
}

kernel void fxSourceFinishing(texture2d<half, access::sample> src [[texture(0)]],
                              texture2d<half, access::write> dst [[texture(1)]],
                              texture2d<half, access::sample> soft [[texture(2)]],
                              constant EffectParams& p [[buffer(0)]], uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    constexpr sampler clearEdge(coord::pixel, address::clamp_to_zero, filter::linear);
    constexpr sampler repeatEdge(coord::pixel, address::clamp_to_edge, filter::linear);
    float2 xy = float2(gid) + 0.5f;
    float4 original = float4(src.sample(clearEdge, xy));
    float4 result;
    if (p.i.x == 0u) {
        float4 fg = original * saturate(p.b.z);
        float shadow = saturate(float(soft.sample(clearEdge, xy - p.b.xy).a) * p.a.w);
        result = fg + float4(p.a.rgb, 1.0f) * shadow * (1.0f - fg.a);
    } else if (p.i.x == 1u) {
        // Units are half-widths on both axes, so changing aspect never shears a rotated contour.
        float2 q = (xy - p.a.xy) / p.a.z;
        float2 uv = abs(float2(dot(q, p.b.zw), dot(q, float2(-p.b.w, p.b.z)))) / max(p.b.xy, float2(0.05f));
        float dist = mix(length(uv), max(uv.x, uv.y), saturate(p.c.x));
        float feather = max(p.c.y, 1.0f / p.a.z);
        float t = saturate(0.5f + (dist - p.a.w) / feather);
        t = mix(t, t * t * (3.0f - 2.0f * t), saturate(p.c.z));
        float4 blur = float4(soft.sample(repeatEdge, xy));
        // Avoid dark rims when the blurred border crosses the edge of transparent artwork.
        float3 diffuse = blur.a > 0.0001f ? blur.rgb * (original.a / blur.a) : original.rgb;
        float3 rgb = mix(original.rgb, diffuse, p.i.y == 1u ? 1.0f - t : t) * p.c.w;
        float3 tint = p.d.rgb * original.a;
        if (p.i.z == 1u) tint = rgb * p.d.rgb;
        if (p.i.z == 2u) tint += rgb;
        result = float4(mix(rgb, tint, saturate(t * p.d.w)), original.a);
    } else if (p.i.x == 2u) {
        float alpha = mix(original.a, 1.0f - original.a, p.a.w);
        float3 rgb = original.a > 0.0001f ? original.rgb / original.a : float3(0);
        float y = sourceY(rgb);
        rgb = mix(y, 1.0f - y, p.b.x) + (rgb - y) * (1.0f - 2.0f * p.b.y);
        rgb = mix(rgb, 1.0f - rgb, p.a.rgb);
        rgb = mix(float3(sourceY(rgb)), rgb, p.b.z);
        rgb = mix(p.d.rgb + p.d.w, p.c.rgb * p.c.w, rgb);
        result = float4(rgb * alpha * mix(1.0f, alpha, p.b.w), alpha);
    } else {
        // Scharr pairs remove the axis bias of one-sided differences. A fractional
        // sample distance keeps animated widths continuous at reduced preview scales.
        float3 dx = float3(0), dy = float3(0);
        for (int j = -1; j <= 1; ++j) {
            for (int i = -1; i <= 1; ++i) {
                if (i == 0 && j == 0) continue;
                float4 tap = float4(soft.sample(repeatEdge, xy + float2(i,j) * p.b.z));
                float3 c = edgeSignal(tap, p.i.y, p.i.z, p.a.rgb);
                dx += c * float(i) * (j == 0 ? 10.0f : 3.0f);
                dy += c * float(j) * (i == 0 ? 10.0f : 3.0f);
            }
        }
        float3 edges = max(float3(0), sqrt(dx*dx + dy*dy) / 16.0f - p.a.w) * p.b.x;
        edges = mix(float3(sourceY(edges)), edges, p.b.y);
        float alpha = p.i.z == 0u ? 1.0f : original.a;
        result = float4(edges * alpha, alpha);
    }
    dst.write(half4(clamp(result, 0.0f, 65504.0f)), gid);
}
