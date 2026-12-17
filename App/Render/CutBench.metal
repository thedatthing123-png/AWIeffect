#include <metal_stdlib>
using namespace metal;

struct CutBenchParams { float4 a, b, c, d; uint4 i; };
constexpr sampler cutPanSampler(coord::pixel, address::clamp_to_zero, filter::linear);
constexpr sampler cutRasterSampler(coord::normalized, address::clamp_to_edge, filter::linear);

static inline half4 cutPremul(float4 color) {
    half a = half(saturate(color.a));
    return a > half(0) ? half4(half3(clamp(color.rgb, -65504.f, 65504.f)), a) : half4(0);
}

// Compare straight color to the local alpha-normalized low pass. Alpha
// contrast also registers a contour in a solid-color title or silhouette.
kernel void fxCutDetail(texture2d<half, access::read> src [[texture(0)]],
                        texture2d<half, access::write> dst [[texture(1)]],
                        texture2d<half, access::read> blur [[texture(2)]],
                        constant CutBenchParams& p [[buffer(0)]],
                        uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    float4 base = float4(src.read(gid));
    if (base.a <= 0.f) { dst.write(half4(0), gid); return; }
    float4 soft = float4(blur.read(gid));
    float3 rgb = base.rgb / base.a;
    float3 mean = soft.a > 1e-6f ? soft.rgb / soft.a : rgb;
    float contrast = length(rgb - mean) * 0.577350269f;
    float detail = max(contrast, abs(base.a - soft.a));
    float weight = 1.f - exp2(-p.a.w * detail);
    dst.write(cutPremul(base * mix(p.a.y, p.a.z, weight)), gid);
}

// Project the three primaries onto a continuous chroma circle. The dot
// product with the chosen hue has no seam at red. Do not assign gray a hue.
kernel void fxCutPalette(texture2d<half, access::read> src [[texture(0)]],
                         texture2d<half, access::write> dst [[texture(1)]],
                         constant CutBenchParams& p [[buffer(0)]],
                         uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    float4 base = float4(src.read(gid));
    if (base.a <= 0.f) { dst.write(half4(0), gid); return; }
    float3 v = base.rgb / base.a;
    float2 uv = float2(v.r - 0.5f * (v.g + v.b), 0.866025404f * (v.g - v.b));
    float chroma = length(uv);
    float distance = saturate(0.5f - 0.5f * dot(uv, p.b.xy) / max(1e-6f, chroma));
    float hueTime = pow(distance, p.a.y);
    float order = mix(p.a.z, hueTime, smoothstep(0.035f, 0.23f, chroma));
    float delay = (order - 0.5f) * p.a.w;
    // Both timing branches have bounded endpoint slopes, including extreme
    // stagger. A reciprocal power here would visibly pop on the last frame.
    float retention = delay > 0.f ? 1.f - pow(p.a.x, 1.f + delay) : pow(1.f - p.a.x, 1.f - delay);
    dst.write(cutPremul(base * retention), gid);
}

// Inverse pinhole projection for a pure rotation around the lens center.
// Roll the exposure along the sensor normal, then integrate the same
// angular shutter interval at each pixel, including transparent samples.
kernel void fxCutPan(texture2d<half, access::sample> src [[texture(0)]],
                     texture2d<half, access::write> dst [[texture(1)]],
                     constant CutBenchParams& p [[buffer(0)]],
                     uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    float2 axis = p.b.xy;
    float2 normal = float2(-axis.y, axis.x);
    float2 q = float2(gid) + 0.5f - p.b.zw;
    float u = dot(q, axis), v = dot(q, normal);
    float f = p.a.z;
    // Keep even the first/last exposed row within the edited pan interval.
    float phase = p.a.x + v * p.a.w;
    float theta = clamp(p.a.y * phase, p.d.z, p.a.y - p.d.z) - p.d.z;
    float2 cs = float2(cos(theta), sin(theta));
    float4 sum = 0.f;
    for (uint i = 0; i < p.i.x; ++i) {
        float z = cs.x * f - cs.y * u;
        if (z > f * 1e-5f) {
            float along = cs.x * u + cs.y * f;
            float2 point = p.b.zw + (axis * along + normal * v) * (f / z);
            sum += float4(src.sample(cutPanSampler, point));
        }
        cs = float2(cs.x * p.d.x - cs.y * p.d.y, cs.x * p.d.y + cs.y * p.d.x);
    }
    // Long glows can extend beyond the nominal frame. Ease those tails out
    // before the exact terminal clear even if the projection still sees them.
    float gate = 1.f - smoothstep(0.92f, 1.f, p.a.x);
    dst.write(cutPremul(sum * (gate / float(p.i.x))), gid);
}

// Blend the two adjacent reductions per axis. The beam is a filtered
// projection of the actual plate, with exact box coverage at its edges.
kernel void fxCutRaster(texture2d<half, access::sample> nearNear [[texture(0)]],
                        texture2d<half, access::write> dst [[texture(1)]],
                        texture2d<half, access::sample> nearFar [[texture(2)]],
                        texture2d<half, access::sample> farNear [[texture(3)]],
                        texture2d<half, access::sample> farFar [[texture(4)]],
                        constant CutBenchParams& p [[buffer(0)]],
                        uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    float2 size = float2(dst.get_width(), dst.get_height());
    float2 pos = float2(gid) + 0.5f;
    float2 scale = p.b.xy, pivot = p.b.zw;
    float2 lo = pivot * (1.f - scale), hi = lo + size * scale;
    float2 covered = saturate(min(pos + 0.5f, hi) - max(pos - 0.5f, lo));
    float coverage = covered.x * covered.y;
    if (coverage <= 0.f) { dst.write(half4(0), gid); return; }
    float2 uv = (pos - lo) / (size * scale);
    float4 a = mix(float4(nearNear.sample(cutRasterSampler, uv)),
                   float4(nearFar.sample(cutRasterSampler, uv)), p.d.y);
    float4 b = mix(float4(farNear.sample(cutRasterSampler, uv)),
                   float4(farFar.sample(cutRasterSampler, uv)), p.d.y);
    float4 image = mix(a, b, p.d.x);
    if (image.a <= 0.f) { dst.write(half4(0), gid); return; }
    float3 signal = saturate(image.rgb / image.a);
    // Increase brilliance without inventing light in black or empty areas.
    image.rgb += image.a * (1.f - signal) * (1.f - exp2(-5.f * signal * p.a.y));
    float tail = 1.f - smoothstep(0.88f, 1.f, p.a.x);
    dst.write(cutPremul(image * (coverage * tail)), gid);
}

kernel void fxCutFlash(texture2d<half, access::read> src [[texture(0)]],
                       texture2d<half, access::write> dst [[texture(1)]],
                       texture2d<half, access::read> blur [[texture(2)]],
                       constant CutBenchParams& p [[buffer(0)]],
                       uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    float4 base = float4(src.read(gid));
    if (base.a <= 0.f) { dst.write(half4(0), gid); return; }
    float3 rgb = base.rgb / base.a;
    float4 soft = float4(blur.read(gid));
    float3 mean = soft.a > 1e-6f ? soft.rgb / soft.a : rgb;
    float3 y = float3(0.2126f, 0.7152f, 0.0722f);
    float energy = 0.04f + 0.55f * saturate(dot(rgb, y)) + 1.4f * saturate(dot(mean, y));
    float3 result = mix(rgb, p.b.rgb, 1.f - exp2(-p.a.y * energy));
    float alpha = base.a * (1.f - smoothstep(0.55f * p.a.z, 1.f, p.a.x));
    dst.write(cutPremul(float4(result * alpha, alpha)), gid);
}
