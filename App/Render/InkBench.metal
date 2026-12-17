#include <metal_stdlib>
using namespace metal;

struct InkBenchParams { float4 a, b, c, d; uint4 i; };
constexpr sampler inkBenchLinear(coord::pixel, filter::linear, address::clamp_to_edge);
constexpr sampler inkBenchPaper(coord::pixel, filter::linear, address::clamp_to_zero);

static inline float3 inkBenchRGB(float4 c) {
    return c.rgb / max(1e-6f, c.a);
}

static inline float inkBenchTone(float4 c) {
    return saturate(dot(inkBenchRGB(c), float3(0.2126f, 0.7152f, 0.0722f)));
}

static inline half4 inkBenchResult(float4 base, float4 changed, float mixAmount) {
    float4 result = mix(base, changed, saturate(mixAmount));
    return result.a > 0.0f ? half4(clamp(result, -65504.0f, 65504.0f)) : half4(0);
}

// Under a subtractive two-pigment model the optical densities add. Project
// onto the calibrated dual vector to reject the second pigment at crossings.
kernel void fxInkBenchSeparate(texture2d<half, access::read> src [[texture(0)]],
                                texture2d<half, access::write> dst [[texture(1)]],
                                constant InkBenchParams& p [[buffer(0)]],
                                uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    float4 base = float4(src.read(gid));
    if (base.a <= 0.0f) { dst.write(half4(0), gid); return; }
    float3 white = max(p.a.rgb, 1.0f / 1024.0f);
    float3 density = max(log(white / max(inkBenchRGB(base), 1.0f / 1024.0f)), 0.0f);
    float k = saturate((dot(density, p.c.rgb) * p.d.x - p.d.y) / (1.0f - p.d.y));
    float4 plate = p.i.x == 2u ? float4(mix(p.a.rgb, p.b.rgb, k), 1.0f)
                               : float4(p.b.rgb, 1.0f) * k;
    dst.write(inkBenchResult(base, plate * base.a, p.d.w), gid);
}

// Horizontal moments of the scan. Alpha weights exclude empty padding.
kernel void fxInkBenchMoments(texture2d<half, access::sample> src [[texture(0)]],
                               texture2d<half, access::write> dst [[texture(1)]],
                               constant InkBenchParams& p [[buffer(0)]],
                               uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    float2 pos = float2(gid) + 0.5f;
    float3 sums = float3(0);
    for (int x = -4; x <= 4; ++x) {
        float4 patch = float4(src.sample(inkBenchLinear, pos + float2(float(x) * p.a.x, 0)));
        float tone = inkBenchTone(patch);
        sums += float3(tone, tone * tone, 1.0f) * patch.a;
    }
    dst.write(half4(float4(sums / 9.0f, 0.0f)), gid);
}

// Sauvola threshold with a deep-black floor to retain solid fills. Native
// radius four has a dense 9x9 support. Other radii scale the sample lattice.
kernel void fxInkBenchAdaptive(texture2d<half, access::read> src [[texture(0)]],
                                texture2d<half, access::write> dst [[texture(1)]],
                                texture2d<half, access::sample> stats [[texture(2)]],
                                constant InkBenchParams& p [[buffer(0)]],
                                uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    float4 base = float4(src.read(gid));
    if (base.a <= 0.0f) { dst.write(half4(0), gid); return; }
    float2 pos = float2(gid) + 0.5f;
    float3 sums = float3(0);
    for (int y = -4; y <= 4; ++y) {
        sums += float3(stats.sample(inkBenchLinear, pos + float2(0, float(y) * p.a.x)).rgb);
    }
    float mean = sums.x / max(1e-6f, sums.z);
    float sigma = sqrt(max(0.0f, sums.y / max(1e-6f, sums.z) - mean * mean));
    float threshold = max(0.16f, mean * (1.0f + p.a.y * (2.0f * sigma - 1.0f)));
    float soft = max(1e-5f, p.a.z);
    float k = 1.0f - smoothstep(threshold - soft, threshold + soft, inkBenchTone(base));
    float4 result = float4(mix(p.c.rgb, p.b.rgb, k), 1.0f);
    if (p.i.x == 1u) result = float4(p.b.rgb, 1.0f) * k;
    if (p.i.x == 2u) result = float4(float3(threshold), 1.0f);
    dst.write(inkBenchResult(base, result * base.a, p.d.w), gid);
}

// Reconstruct a two-dimensional printed cell. A full-period mismatch on
// either grid axis suggests a real edge, so keep more of the original there.
// Each bilinear sample covers 2x2 texels for even aligned periods up to
// 16 pixels. Cap the work beyond that at 64 samples per dot cell.
kernel void fxInkBenchDescreen(texture2d<half, access::sample> src [[texture(0)]],
                                texture2d<half, access::write> dst [[texture(1)]],
                                constant InkBenchParams& p [[buffer(0)]],
                                uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    float4 base = float4(src.read(gid));
    if (base.a <= 0.0f) { dst.write(half4(0), gid); return; }
    float2 pos = float2(gid) + 0.5f;
    float2 u = p.a.xy, v = float2(-u.y, u.x);
    float2 extent = float2(src.get_width(), src.get_height());
    float mismatch = 0.0f, second = 0.0f;
    float2 obstacle = float2(0);
    int support = 0;
    for (int i = 0; i < 4; ++i) {
        float2 dir = (i < 2 ? u : v) * (i % 2 == 0 ? 1.0f : -1.0f);
        float2 q = pos + dir;
        if (any(q < 0.5f) || any(q > extent - 0.5f)) continue;
        ++support;
        float4 patch = float4(src.sample(inkBenchLinear, q));
        float3 delta = abs(inkBenchRGB(patch) - inkBenchRGB(base));
        float error = max(max(delta.r, delta.g), max(delta.b, abs(base.a - patch.a)));
        second = max(second, min(mismatch, error));
        if (error > mismatch) { mismatch = error; obstacle = dir; }
    }
    // One neighbouring cell may overlap a letter. Check the opposite
    // half-cells on BOTH axes before treating an isolated mark as a dot.
    // A continuous stem stays dark along its tangent.
    float2 center = pos + 0.5f;
    if (support == 4 && mismatch > 0.08f && second < 0.32f) {
        float tone = inkBenchTone(base);
        float low = 1.0f, high = -1.0f;
        for (int i = 0; i < 4; ++i) {
            float2 d = (i < 2 ? u : v) * (i % 2 == 0 ? 0.5f : -0.5f);
            float delta = inkBenchTone(float4(src.sample(inkBenchLinear, pos + d))) - tone;
            low = min(low, delta);
            high = max(high, delta);
        }
        float isolated = smoothstep(0.08f, 0.32f, max(low, -high));
        float confidence = isolated * (1.0f - smoothstep(0.08f, 0.32f, second));
        center -= 0.5f * obstacle * confidence * saturate(1.5f * p.a.z);
        mismatch = mix(mismatch, second, confidence);
    }
    // Keep the complete averaging cell in bounds rather than stretching
    // the last sample across the missing part of a dot at a page edge.
    float2 inset = min(0.5f * (abs(u) + abs(v)), extent * 0.5f);
    center = clamp(center, inset, extent - inset);
    float blend = 1.0f - saturate(1.5f * p.a.z * smoothstep(0.08f, 0.32f, mismatch));
    if (blend <= 0.0f) { dst.write(half4(base), gid); return; }
    float4 sum = float4(0);
    int grid = clamp(int(p.i.x), 2, 8);
    float middle = 0.5f * float(grid - 1);
    for (int y = 0; y < grid; ++y) {
        for (int x = 0; x < grid; ++x) {
            float2 q = center + (u * (float(x) - middle) + v * (float(y) - middle)) / float(grid);
            sum += float4(src.sample(inkBenchLinear, q));
        }
    }
    float4 changed = sum.a > 1e-6f ? float4(sum.rgb / sum.a * base.a, base.a) : base;
    dst.write(inkBenchResult(base, changed, blend * p.d.w), gid);
}

static inline bool inkBenchDark(float4 pixel, float threshold) {
    return pixel.a > 0.0f && inkBenchTone(pixel) < threshold;
}

// Find an actual tip. Demand another dark sample along the stroke and clear
// paper on both flanks, so parallel strokes and solid blocks don't fuse.
static inline int inkBenchTip(texture2d<half, access::sample> src, float2 pos, float2 stepDir,
                              float2 flank, int budget, float threshold, thread float3& color) {
    for (int j = 1; j <= budget; ++j) {
        float2 q = pos + float(j) * stepDir;
        float4 tip = float4(src.sample(inkBenchPaper, q));
        if (!inkBenchDark(tip, threshold)) continue;
        float4 behind = float4(src.sample(inkBenchPaper, q + stepDir));
        if (!inkBenchDark(behind, threshold)) return 0;
        float4 a = float4(src.sample(inkBenchPaper, q + flank));
        float4 b = float4(src.sample(inkBenchPaper, q - flank));
        if (a.a <= 0.0f || b.a <= 0.0f || inkBenchDark(a, threshold) || inkBenchDark(b, threshold)) return 0;
        color = inkBenchRGB(tip);
        return j;
    }
    return 0;
}

kernel void fxInkBenchBridge(texture2d<half, access::sample> src [[texture(0)]],
                              texture2d<half, access::write> dst [[texture(1)]],
                              constant InkBenchParams& p [[buffer(0)]],
                              uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    float4 base = float4(src.read(gid));
    if (base.a <= 0.0f || inkBenchDark(base, p.a.z)) { dst.write(half4(base), gid); return; }
    float2 pos = float2(gid) + 0.5f;
    float best = 100.0f;
    float3 replacement = inkBenchRGB(base);
    for (int i = 0; i < 4; ++i) {
        float2 axis = i == 0 ? float2(1, 0) : i == 1 ? float2(0, 1)
                     : i == 2 ? float2(1, 1) : float2(1, -1);
        float stepSize = length(axis);
        int budget = min(8, int(floor(p.a.x / stepSize)));
        if (budget < 1) continue;
        float2 stepDir = axis * p.a.w;
        float2 flank = float2(-axis.y, axis.x) * (p.a.y / stepSize);
        float3 a = float3(0), b = float3(0);
        int left = inkBenchTip(src, pos, -stepDir, flank, budget, p.a.z, a);
        if (left == 0) continue;
        int right = inkBenchTip(src, pos, stepDir, flank, budget + 1 - left, p.a.z, b);
        if (right == 0) continue;
        float width = float(left + right - 1) * stepSize;
        if (width >= best) continue;
        best = width;
        replacement = mix(a, b, float(left) / float(left + right));
    }
    if (best == 100.0f) { dst.write(half4(base), gid); return; }
    if (p.i.x != 0u) replacement = float3(1.0f, 0.27f, 0.05f);
    dst.write(inkBenchResult(base, float4(replacement * base.a, base.a), p.d.w), gid);
}
