#include <metal_stdlib>
using namespace metal;

struct EffectParams { float4 a; float4 b; float4 c; float4 d; uint4 i; };

static inline float3 opticalRGB(float4 c) {
    return c.a > 0.0001f ? c.rgb / c.a : float3(0);
}

kernel void fxOpticalProcess(texture2d<half, access::sample> src [[texture(0)]],
                             texture2d<half, access::write> dst [[texture(1)]],
                             constant EffectParams& p [[buffer(0)]],
                             uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    constexpr sampler s(coord::normalized, address::clamp_to_edge, filter::linear);
    float2 pixel = float2(gid) + 0.5f;
    float2 inv = 1.0f / float2(src.get_width(), src.get_height());
    float2 uv = pixel * inv;
    float4 base = float4(src.sample(s, uv));
    float4 value = base;
    float2 axis = p.b.xy;
    float phase = 6.2831853f * p.b.z;
    float along = dot(pixel - p.c.xy - 0.5f * p.c.zw, axis);
    if (p.i.x == 0) {
        // Luma stays at the original location. Low-pass only the delayed color difference.
        const float3 luma = float3(0.299f, 0.587f, 0.114f);
        float3 center = opticalRGB(base);
        float y = dot(center, luma);
        float2 dx = float2(inv.x, 0);
        float2 delayed = uv - dx * p.a.y;
        float4 smear = float4(src.sample(s, delayed)) * 6.0f;
        for (int i = 1; i <= 2; ++i) {
            float2 d = dx * (0.5f * float(i) * p.a.x);
            smear += (float4(src.sample(s, delayed + d)) + float4(src.sample(s, delayed - d))) * (i == 1 ? 4.0f : 1.0f);
        }
        float3 filtered = smear.a > 0.0001f ? opticalRGB(smear) : center;
        float3 color = filtered - dot(filtered, luma);
        float3 edge = opticalRGB(float4(src.sample(s, uv + dx))) - opticalRGB(float4(src.sample(s, uv - dx)));
        float dy = dot(edge, luma);
        float wave = phase + float((gid.x + 2u * gid.y) & 3u) * 1.5707963f;
        float2 carrier = float2(cos(wave), sin(wave));
        float crawl = dot(edge.rb - dy, carrier) * p.a.z * 0.55f;
        float3 falseColor = float3(carrier.x, -0.509f * carrier.x - 0.194f * carrier.y, carrier.y);
        value.rgb = max(float3(0), y + color + crawl + falseColor * dy * p.a.w) * base.a;
    } else if (p.i.x == 1) {
        float pitch = max(2.0f, p.a.x);
        float tilt = clamp(p.a.z + 0.76f * sin(phase), -1.0f, 1.0f);
        float lane = fract(along / pitch) - 0.5f;
        float split = 0.46f * tilt;
        float coverage = smoothstep(split - 0.6f / pitch, split + 0.6f / pitch, lane);
        float2 center = uv - axis * inv * (lane * pitch * 0.55f);
        float2 gap = axis * inv * (0.5f * p.a.y);
        value = mix(float4(src.sample(s, center - gap)), float4(src.sample(s, center + gap)), coverage);
        float glint = exp(-120.0f * (lane - split * 0.7f) * (lane - split * 0.7f));
        value.rgb = value.rgb * (1.0f - p.a.w * 1.8f * lane * lane) + value.a * p.a.w * glint;
    } else {
        float span = max(1.0f, dot(abs(axis), p.c.zw));
        float distance = along - (p.a.x - 0.5f) * span;
        float band = max(1.0f, p.a.y * span * 0.5f);
        float2 center = uv + axis * inv * p.a.w * (1.0f - smoothstep(-band, band, distance));
        float radius = p.a.z * (1.0f - smoothstep(0.0f, band, abs(distance)));
        value = float4(src.sample(s, center));
        if (radius > 0.25f) {
            // Equal-area spiral over the circular aperture, only inside the seam.
            float2 v = float2(1, 0);
            for (int i = 1; i <= 20; ++i) {
                float2 offset = v * (radius * sqrt(float(i) / 20.0f));
                value += float4(src.sample(s, center + offset * inv));
                v = float2(-0.737369f * v.x - 0.675490f * v.y, 0.675490f * v.x - 0.737369f * v.y);
            }
            value /= 21.0f;
        }
    }
    dst.write(half4(mix(base, value, p.b.w)), gid);
}
