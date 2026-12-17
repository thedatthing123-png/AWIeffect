#include <metal_stdlib>
using namespace metal;

struct MatteProcessParams { float4 a, b, c, d; uint4 i; };
constexpr sampler mattePlateSampler(coord::pixel, filter::linear, address::clamp_to_zero);
constexpr sampler matteLocalSampler(coord::pixel, filter::linear, address::clamp_to_edge);

static inline float3 matteStraight(float4 sampleColor) {
    return sampleColor.rgb / max(1e-6f, sampleColor.a);
}

static inline float matteBrightness(float3 color) {
    return dot(color, float3(0.2126f, 0.7152f, 0.0722f));
}

static inline half4 matteResult(float4 base, float4 changed, float amount) {
    float4 result = mix(base, changed, saturate(amount));
    if (result.a <= 0.0f) return half4(0);
    return half4(clamp(result, -65504.0f, 65504.0f));
}

// https://helpx.adobe.com/after-effects/desktop/animate-in-after-effects/work-with-keying-effects/keying-effects.html
// Difference key with independent luminance sensitivity. Average corresponding
// differences for the decision only. Keep texture and decontaminate from the
// original two pixels so the denoising pass never blurs the retained subject.
kernel void fxCleanPlateKey(texture2d<half, access::sample> src [[texture(0)]],
                            texture2d<half, access::write> dst [[texture(1)]],
                            texture2d<half, access::sample> plate [[texture(2)]],
                            constant MatteProcessParams& p [[buffer(0)]],
                            uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    float2 pixel = float2(gid) + 0.5f;
    float2 aligned = pixel - p.a.xy;
    float4 base = float4(src.read(gid));
    float4 ref = float4(plate.sample(mattePlateSampler, aligned));
    if (base.a <= 0.0f || ref.a <= 0.0f) { dst.write(half4(base), gid); return; }
    float3 source = matteStraight(base);
    float3 background = matteStraight(ref) * p.a.z;
    float3 delta = source - background;
    if (p.b.w > 0.0f) {
        float sum = 4.0f * min(base.a, ref.a);
        delta *= sum;
        for (int y = -1; y <= 1; ++y) {
            for (int x = -1; x <= 1; ++x) {
                if (x == 0 && y == 0) continue;
                float2 d = float2(float(x), float(y)) * p.b.w;
                float4 s = float4(src.sample(mattePlateSampler, pixel + d));
                float4 r = float4(plate.sample(mattePlateSampler, aligned + d));
                float w = min(s.a, r.a) * (x == 0 || y == 0 ? 2.0f : 1.0f);
                delta += w * (matteStraight(s) - matteStraight(r) * p.a.z);
                sum += w;
            }
        }
        delta /= max(sum, 1e-6f);
    }
    float y = matteBrightness(delta);
    float3 chroma = delta - y;
    float distance = sqrt(matteBrightness(chroma * chroma) + y * y * p.b.z * p.b.z);
    float keep = smoothstep(p.b.x, p.b.x + max(0.0001f, p.b.y), distance);
    // C = k F + (1-k) B. Recover kF directly and never divide by a near-zero k.
    float3 recovered = clamp(source - (1.0f - keep) * background, float3(0), keep * max(source, float3(1)));
    float3 foreground = mix(source * keep, recovered, p.c.x);
    float4 result = p.i.y ? float4(float3(keep), 1) : float4(foreground, keep);
    dst.write(matteResult(base, result * base.a, p.a.w * ref.a), gid);
}

// https://www.csie.ntu.edu.tw/~cyy/publications/papers/Chuang2003SMC.pdf
// A limited two-image model for a fixed camera and a diffuse receiver. Fit
// the closest scalar attenuation of the lit plate, rejecting color residuals.
// A dark object proportional to the plate still needs a separate holdout.
kernel void fxShadowExtract(texture2d<half, access::sample> src [[texture(0)]],
                            texture2d<half, access::write> dst [[texture(1)]],
                            texture2d<half, access::sample> plate [[texture(2)]],
                            constant MatteProcessParams& p [[buffer(0)]],
                            uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    float2 aligned = float2(gid) + 0.5f - p.a.xy;
    float4 base = float4(src.read(gid));
    float4 ref = float4(plate.sample(mattePlateSampler, aligned));
    if (base.a <= 0.0f || ref.a <= 0.0f) { dst.write(half4(base), gid); return; }
    float3 observed = matteStraight(base);
    float3 lit = matteStraight(ref) * p.a.z;
    float power = dot(lit, lit);
    float transmission = saturate(dot(observed, lit) / max(power, 1e-6f));
    float mismatch = length(observed - lit * transmission) * rsqrt(max(power, 1e-6f));
    float confidence = smoothstep(0.0003f, 0.006f, power)
                     * (1.0f - smoothstep(p.b.y, p.b.y + 0.08f, mismatch));
    float adjusted = saturate(transmission / (1.0f - p.b.x));
    float loss = p.b.z <= 0.0f ? 0.0f : 1.0f - powr(max(1e-6f, adjusted), p.b.z);
    float mask = confidence * loss;
    float4 result = p.i.y ? float4(float3(mask), 1) : float4(p.c.rgb, 1) * (mask * p.c.a);
    dst.write(matteResult(base, result * base.a, p.a.w * ref.a), gid);
}

// https://learn.foundry.com/nuke/17.0v4/content/comp_environment/filters/edge_extend.html
// Pull straight color from the denser side of a matte, favoring nearby donors
// along the inward normal. Preserve fractional coverage and decline to paint
// translucent artwork with no solid interior.
kernel void fxFringeRebuild(texture2d<half, access::sample> src [[texture(0)]],
                             texture2d<half, access::write> dst [[texture(1)]],
                             constant MatteProcessParams& p [[buffer(0)]],
                             uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    float4 base = float4(src.read(gid));
    if (base.a <= 0.0f || base.a >= p.b.y) { dst.write(half4(base), gid); return; }
    float2 pixel = float2(gid) + 0.5f;
    float2 dx = float2(1, 0), dy = float2(0, 1);
    float2 normal = float2(float(src.sample(matteLocalSampler, pixel + dx).a) - float(src.sample(matteLocalSampler, pixel - dx).a),
                           float(src.sample(matteLocalSampler, pixel + dy).a) - float(src.sample(matteLocalSampler, pixel - dy).a));
    normal /= max(0.05f, length(normal));
    float3 sum = 0;
    float total = 0;
    for (int ring = 1; ring <= 5; ++ring) {
        float radius = p.b.x * float(ring) * 0.2f;
        float2 dir = ring % 2 == 1 ? float2(1, 0) : float2(0.92387953f, 0.38268343f);
        for (int i = 0; i < 8; ++i) {
            float4 donor = float4(src.sample(matteLocalSampler, pixel + radius * dir));
            float core = smoothstep(p.b.y - 0.12f, p.b.y, donor.a);
            float facing = max(0.0f, 1.0f + dot(normal, dir));
            float weight = core * max(0.0f, donor.a - base.a) * facing * facing / (1.0f + radius * radius);
            sum += donor.rgb * weight;
            total += donor.a * weight;
            dir = float2(dir.x - dir.y, dir.x + dir.y) * 0.70710678f;
        }
    }
    if (total <= 1e-6f) { dst.write(half4(base), gid); return; }
    float3 color = sum / total;
    // Move toward white or black in the available gamut instead of raising
    // a saturated channel past its original headroom to match brightness.
    float localY = matteBrightness(matteStraight(base));
    float donorY = matteBrightness(color);
    float3 toned = localY > donorY
        ? mix(color, max(color, float3(1)), saturate((localY - donorY) / max(1e-5f, 1.0f - donorY)))
        : color * saturate(localY / max(1e-5f, donorY));
    color = mix(color, toned, p.b.z);
    float coverage = smoothstep(0.0f, 0.45f * p.b.y, p.b.y - base.a);
    float support = smoothstep(0.0f, 0.003f, total);
    dst.write(matteResult(base, float4(color * base.a, base.a), p.a.w * coverage * support), gid);
}

// https://scikit-image.org/docs/stable/auto_examples/applications/plot_morphology.html
// Local spot repair, not a connected-component area filter. Only replace an
// outlier when the surrounding ring agrees. A crossing edge, line or counter
// produces a mixed ring, unlike a small isolated speck or pinhole.
kernel void fxMatteRepair(texture2d<half, access::sample> src [[texture(0)]],
                          texture2d<half, access::write> dst [[texture(1)]],
                          constant MatteProcessParams& p [[buffer(0)]],
                          uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    float4 base = float4(src.read(gid));
    if ((p.i.x == 1 && base.a >= 1) || (p.i.x == 2 && base.a <= 0)) {
        dst.write(half4(base), gid);
        return;
    }
    float2 pixel = float2(gid) + 0.5f;
    float2 dir = float2(1, 0);
    float low = 1.0f, high = 0.0f;
    float4 donors = 0;
    for (int i = 0; i < 32; ++i) {
        float4 tap = float4(src.sample(matteLocalSampler, pixel + dir * p.b.x));
        low = min(low, tap.a);
        high = max(high, tap.a);
        donors += tap;
        if (high - low >= 0.45f) { dst.write(half4(base), gid); return; }
        dir = 0.98078528f * dir + 0.19509032f * float2(-dir.y, dir.x);
    }
    float4 repaired = base;
    if (p.i.x != 2 && base.a < low) {
        repaired.rgb += matteStraight(donors) * (low - base.a);
        repaired.a = low;
    } else if (p.i.x != 1 && base.a > high) {
        repaired = float4(matteStraight(base) * high, high);
    }
    float agreement = 1.0f - smoothstep(0.02f, 0.45f, high - low);
    dst.write(matteResult(base, repaired, p.a.w * agreement), gid);
}
