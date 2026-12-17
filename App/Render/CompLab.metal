#include <metal_stdlib>
using namespace metal;

struct CompLabParams { float4 a, b, c, d; uint4 i; };
constexpr sampler compLabLinear(coord::pixel, filter::linear, address::clamp_to_edge);

static inline float compLabY(float3 c) {
    return dot(c, float3(0.2126f, 0.7152f, 0.0722f));
}

static inline half4 compLabMix(float4 base, float4 result, float amount) {
    float4 v = mix(base, result, saturate(amount));
    return v.a > 0.0f ? half4(clamp(v, -65504.0f, 65504.0f)) : half4(0);
}

static inline half4 compLabApplyMask(float4 base, float k, constant CompLabParams& p) {
    float4 result = base * (p.i.x == 1u ? 1.0f - k : k);
    if (p.i.x == 2u) result = float4(float3(k), 1.0f) * base.a;
    return compLabMix(base, result, p.d.w);
}

// Two registered composites share a premultiplied foreground. Project their
// RGB difference onto the change in backing color to find transmission.
kernel void fxCompLabDualBacking(texture2d<half, access::read> src [[texture(0)]],
                                  texture2d<half, access::write> dst [[texture(1)]],
                                  texture2d<half, access::read> ref [[texture(2)]],
                                  constant CompLabParams& p [[buffer(0)]],
                                  uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    float4 base = float4(src.read(gid)), second = float4(ref.read(gid));
    float3 delta = p.b.rgb - p.a.rgb;
    float norm = dot(delta, delta);
    if (norm < 1e-4f || base.a <= 0.0f || second.a <= 0.0f) {
        dst.write(half4(base), gid);
        return;
    }
    float3 a = base.rgb / base.a, b = second.rgb / second.a;
    float t = saturate(dot(b - a, delta) / norm);
    float k = 1.0f - t;
    float coverage = saturate((k - p.c.x) / (1.0f - p.c.x));
    float3 fg = 0.5f * (a + b - t * (p.a.rgb + p.b.rgb));
    float4 result = float4(max(fg, 0.0f) * (coverage / max(k, 1e-6f)), coverage);
    if (p.i.x == 1u) result = float4(float3(coverage), 1.0f);
    if (p.i.x == 2u) result = float4(saturate(4.0f * abs(b - a - t * delta)), 1.0f);
    dst.write(compLabMix(base, result * base.a, p.d.w * second.a), gid);
}

// Barycentric coordinate of the target in a four-color ID palette. A mixed
// edge can contain all three other IDs, even when none is pure black.
kernel void fxCompLabIDCoverage(texture2d<half, access::read> src [[texture(0)]],
                                 texture2d<half, access::write> dst [[texture(1)]],
                                 texture2d<half, access::read> ref [[texture(2)]],
                                 constant CompLabParams& p [[buffer(0)]],
                                 uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    float4 base = float4(src.read(gid)), ids = float4(ref.read(gid));
    float3 axis = cross(p.b.rgb - p.d.rgb, p.c.rgb - p.d.rgb);
    float denom = dot(p.a.rgb - p.d.rgb, axis);
    if (abs(denom) < 1e-4f) { dst.write(half4(base), gid); return; }
    // The pass is already premultiplied. Subtract the origin at that alpha.
    float k = dot(ids.rgb - ids.a * p.d.rgb, axis) / denom;
    dst.write(compLabApplyMask(base, clamp(k, 0.0f, ids.a), p), gid);
}

// Local linear guided filter. Weight the fit by source alpha to avoid
// inventing dark guide samples outside a layer. A fixed 5x5 lattice limits
// the cost at large radii. Radius two at native scale samples every pixel.
kernel void fxCompLabGuideFit(texture2d<half, access::sample> src [[texture(0)]],
                               texture2d<half, access::write> dst [[texture(1)]],
                               texture2d<half, access::sample> ref [[texture(2)]],
                               constant CompLabParams& p [[buffer(0)]],
                               uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    float4 moments = float4(0);
    float weight = 0.0f;
    for (int y = -2; y <= 2; ++y) {
        for (int x = -2; x <= 2; ++x) {
            float2 pos = float2(gid) + 0.5f + float2(x, y) * p.a.x;
            float4 art = float4(src.sample(compLabLinear, pos));
            float4 mask = float4(ref.sample(compLabLinear, pos));
            float guide = saturate(compLabY(art.rgb) / max(art.a, 1e-6f));
            float k = p.i.y == 1u ? saturate(compLabY(mask.rgb)) : mask.a;
            moments += art.a * float4(guide, k, guide * guide, guide * k);
            weight += art.a;
        }
    }
    moments /= max(weight, 1e-6f);
    float variance = max(0.0f, moments.z - moments.x * moments.x);
    float slope = (moments.w - moments.x * moments.y) / (variance + p.a.y);
    float offset = moments.y - slope * moments.x;
    dst.write(half4(float4(slope, offset, 1.0f, 0.0f) * (weight / 25.0f)), gid);
}

kernel void fxCompLabGuideResolve(texture2d<half, access::read> src [[texture(0)]],
                                   texture2d<half, access::write> dst [[texture(1)]],
                                   texture2d<half, access::sample> fit [[texture(2)]],
                                   constant CompLabParams& p [[buffer(0)]],
                                   uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    float4 base = float4(src.read(gid));
    if (base.a <= 0.0f) { dst.write(half4(0), gid); return; }
    float3 coeff = float3(0);
    for (int y = -2; y <= 2; ++y) {
        for (int x = -2; x <= 2; ++x) {
            float2 pos = float2(gid) + 0.5f + float2(x, y) * p.a.x;
            coeff += float3(fit.sample(compLabLinear, pos).rgb);
        }
    }
    float guide = saturate(compLabY(base.rgb) / base.a);
    float k = saturate((coeff.x * guide + coeff.y) / max(coeff.z, 1e-6f));
    dst.write(compLabApplyMask(base, k, p), gid);
}

// Invert Normal / source-over on all four premultiplied channels. A known
// overlay cannot reveal the destination behind a fully opaque pixel.
kernel void fxCompLabUndoOver(texture2d<half, access::read> src [[texture(0)]],
                               texture2d<half, access::write> dst [[texture(1)]],
                               texture2d<half, access::read> ref [[texture(2)]],
                               constant CompLabParams& p [[buffer(0)]],
                               uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    float4 base = float4(src.read(gid)), front = float4(ref.read(gid)) * p.a.x;
    float transmission = 1.0f - front.a;
    bool lost = transmission <= 1e-5f || transmission < p.a.y || front.a > base.a + 0.001f;
    float4 result = float4(0);
    if (p.i.x == 2u) {
        result = float4(float3(lost ? 1.0f : front.a), 1.0f) * base.a;
    } else if (lost) {
        if (p.i.x == 1u) result = base;
    } else {
        result = max((base - front) / transmission, 0.0f);
        result.a = saturate(result.a);
        if (result.a <= 0.0f) result = float4(0);
    }
    dst.write(compLabMix(base, result, p.d.w), gid);
}

// Equal thresholds favor highlights. Reverse slope distinguishes shadows
// even when both marker colors appear identical to the viewer.
kernel void fxCompLabZebras(texture2d<half, access::read> src [[texture(0)]],
                             texture2d<half, access::write> dst [[texture(1)]],
                             constant CompLabParams& p [[buffer(0)]],
                             uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    float4 base = float4(src.read(gid));
    if (base.a <= 0.0f) { dst.write(half4(0), gid); return; }
    float3 rgb = base.rgb / base.a;
    float value = p.i.x == 1u ? compLabY(rgb) : max(rgb.r, max(rgb.g, rgb.b));
    bool hot = value >= p.a.x;
    if (!hot && value > p.a.y) { dst.write(half4(base), gid); return; }
    float diagonal = float(gid.x) + (hot ? float(gid.y) : -float(gid.y));
    float distance = abs(fract(diagonal / p.a.z) - 0.5f) * p.a.z;
    float stripe = saturate(0.5f + 0.25f * p.a.z - distance);
    float4 tint = hot ? p.b : p.c;
    float4 marker = float4(tint.rgb * base.a, base.a);
    dst.write(compLabMix(base, marker, p.a.w * stripe * tint.a), gid);
}
