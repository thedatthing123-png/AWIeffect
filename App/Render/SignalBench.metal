#include <metal_stdlib>
using namespace metal;

struct SignalBenchParams { float4 a, b, c, d; uint4 i; };
constexpr sampler sbLinear(coord::pixel, address::clamp_to_edge, filter::linear);

static inline float sbY(float3 c) { return dot(c, float3(0.2126f, 0.7152f, 0.0722f)); }
static inline float sbLow(float3 c) { return min(c.x, min(c.y, c.z)); }
static inline float sbHigh(float3 c) { return max(c.x, max(c.y, c.z)); }
static inline float3 sbStraight(float4 c, float3 fallback) {
    return c.a > 0.f ? c.rgb / c.a : fallback;
}

// When the source is in display range, scale chroma uniformly at a gamut
// excursion. A simple per-channel clamp would change the luma being protected.
static inline float3 sbFitChroma(float3 color, float3 original) {
    if (sbLow(original) < 0.f || sbHigh(original) > 1.f) return color;
    float y = saturate(sbY(original));
    float3 chroma = color - sbY(color);
    float k = 1.f;
    if (sbLow(chroma) < -y) k = min(k, y / -sbLow(chroma));
    if (sbHigh(chroma) > 1.f - y) k = min(k, (1.f - y) / sbHigh(chroma));
    return y + k * chroma;
}

static inline float3 sbChannel(float3 base, float3 result, uint mode) {
    if (mode == 1u) return base + sbY(result - base);
    if (mode == 2u) return sbFitChroma(base + (result - base) - sbY(result - base), base);
    return result;
}

static inline half4 sbFinish(float4 base, float3 signal, float mixAmount) {
    if (base.a <= 0.f) return half4(0);
    if (sbLow(base.rgb) >= 0.f && sbHigh(base.rgb) <= base.a) signal = saturate(signal);
    float3 rgb = mix(base.rgb, signal * base.a, mixAmount);
    return half4(half3(clamp(rgb, -65504.f, 65504.f)), half(base.a));
}

static inline float3 sbFieldTap(texture2d<half, access::read> src, int x, int y, float3 fallback) {
    int xx = clamp(x, 0, int(src.get_width()) - 1);
    return sbStraight(float4(src.read(uint2(xx, y))), fallback);
}

kernel void fxSBField(texture2d<half, access::read> src [[texture(0)]],
                      texture2d<half, access::write> dst [[texture(1)]],
                      constant SignalBenchParams& p [[buffer(0)]],
                      uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    float4 host = float4(src.read(gid));
    if (host.a <= 0.f) { dst.write(half4(0), gid); return; }
    int pitch = int(p.i.w);
    int row = int(floor((float(gid.y) + 0.5f - p.c.y) / float(pitch)));
    if ((row & 1) == int(p.i.x)) { dst.write(half4(host), gid); return; }
    int x = int(gid.x), above = int(gid.y) - pitch, below = int(gid.y) + pitch;
    if (above < 0 && below >= int(src.get_height())) { dst.write(half4(host), gid); return; }
    if (above < 0) above = below;
    if (below >= int(src.get_height())) below = above;
    float3 original = host.rgb / host.a;
    float3 a = sbFieldTap(src, x, above, original);
    float3 b = sbFieldTap(src, x, below, original);
    float strength = p.d.w;
    if (p.i.y == 0u) {
        // A comb tooth is an outlier on the same side of BOTH neighbors.
        // A smooth spatial ramp has opposing differences and stays intact.
        float3 da = a - original, db = b - original;
        float la = length(da), lb = length(db);
        float comb = 0.577350269f * min(la, lb) * saturate(dot(da, db) / max(1e-8f, la * lb));
        strength *= smoothstep(p.a.x, p.a.x + 0.1f, comb);
        if (strength <= 0.f) { dst.write(half4(host), gid); return; }
    }
    float3 estimate = (a + b) * 0.5f;
    if (p.i.z != 0u && above != below) {
        // Score opposite line offsets over a three-pixel window. A small
        // distance cost breaks flat-field ties in favor of the vertical pair.
        float best = 1e30f;
        for (int k = -2; k <= 2; ++k) {
            int step = k * pitch;
            float score = 0.002f * float(k * k);
            float3 center = 0.f;
            for (int j = -1; j <= 1; ++j) {
                float3 top = sbFieldTap(src, x + step + j, above, original);
                float3 bottom = sbFieldTap(src, x - step + j, below, original);
                float3 d = top - bottom;
                score += dot(d, d) * (j == 0 ? 2.f : 1.f);
                if (j == 0) center = 0.5f * (top + bottom);
            }
            if (score < best) { best = score; estimate = center; }
        }
    }
    dst.write(sbFinish(host, estimate, strength), gid);
}

// Average in premultiplied space over all luma sites assigned to a chroma
// sample. The final reconstruction divides once by accumulated coverage.
static inline float4 sbCell(texture2d<half, access::sample> src, float2 center,
                            constant SignalBenchParams& p) {
    float2 step = float2(p.b.z, 0.f);
    if (p.i.x == 4u) {
        return 0.25f * (float4(src.sample(sbLinear, center - 1.5f * step))
                     + float4(src.sample(sbLinear, center - 0.5f * step))
                     + float4(src.sample(sbLinear, center + 0.5f * step))
                     + float4(src.sample(sbLinear, center + 1.5f * step)));
    }
    float2 dx = 0.5f * step;
    if (p.i.y == 1u)
        return 0.5f * (float4(src.sample(sbLinear, center - dx)) + float4(src.sample(sbLinear, center + dx)));
    float2 dy = dx.yx;
    return 0.25f * (float4(src.sample(sbLinear, center - dx - dy)) + float4(src.sample(sbLinear, center + dx - dy))
                  + float4(src.sample(sbLinear, center - dx + dy)) + float4(src.sample(sbLinear, center + dx + dy)));
}

kernel void fxSBChroma(texture2d<half, access::sample> src [[texture(0)]],
                       texture2d<half, access::write> dst [[texture(1)]],
                       constant SignalBenchParams& p [[buffer(0)]],
                       uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    float4 host = float4(src.read(gid));
    if (host.a <= 0.f) { dst.write(half4(0), gid); return; }
    float2 origin = p.c.xy + p.b.xy;
    float2 grid = (float2(gid) + 0.5f - origin) / p.a.xy - p.a.zw;
    float4 average;
    if (p.i.z != 0u) {
        average = sbCell(src, origin + floor(grid + 0.5f) * p.a.xy, p);
    } else {
        float2 point = origin + floor(grid) * p.a.xy;
        float2 f = fract(grid);
        float2 dx = float2(p.a.x, 0.f), dy = float2(0.f, p.a.y);
        float4 top = mix(sbCell(src, point, p), sbCell(src, point + dx, p), f.x);
        float4 bottom = mix(sbCell(src, point + dy, p), sbCell(src, point + dx + dy, p), f.x);
        average = mix(top, bottom, f.y);
    }
    float3 rgb = host.rgb / host.a;
    float3 chromaSource = sbStraight(average, rgb);
    float3 result = sbFitChroma(sbY(rgb) + chromaSource - sbY(chromaSource), rgb);
    dst.write(sbFinish(host, result, p.d.w), gid);
}

static inline float3 sbShrink(float3 value, float limit) {
    return sign(value) * max(abs(value) - limit, 0.f);
}

// Inverse Haar detail for one point of a 2x2 tile. Mean coefficients use
// 1/4 normalization, so thresholds are in input intensity units.
static inline float3 sbDetail(float3 a, float3 b, float3 c, float3 d,
                              int2 q, float limit, float bias) {
    float x = (q.x & 1) == 0 ? 1.f : -1.f;
    float y = (q.y & 1) == 0 ? 1.f : -1.f;
    float3 h = 0.25f * (a - b + c - d);
    float3 v = 0.25f * (a + b - c - d);
    float3 diagonal = 0.25f * (a - b - c + d);
    return x * sbShrink(h, limit * (1.f + bias))
         + y * sbShrink(v, limit * (1.f - bias))
         + x * y * sbShrink(diagonal, limit);
}

static inline float3 sbHaarTap(texture2d<half, access::read> src, int2 q, int2 edge, float3 fallback) {
    return sbStraight(float4(src.read(uint2(clamp(q, int2(0), edge)))), fallback);
}

kernel void fxSBWavelet(texture2d<half, access::read> src [[texture(0)]],
                        texture2d<half, access::write> dst [[texture(1)]],
                        constant SignalBenchParams& p [[buffer(0)]],
                        uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    float4 host = float4(src.read(gid));
    if (host.a <= 0.f) { dst.write(half4(0), gid); return; }
    float3 rgb = host.rgb / host.a;
    int stride = int(p.i.x);
    int2 local = int2(floor((float2(gid) + 0.5f - p.c.xy) / float(stride)));
    int2 q = local & int2(3);
    // Interleave independent transforms at wider spacings. Each original
    // pixel is still present in its own lane before thresholding.
    int2 start = int2(gid) - q * stride;
    int2 edge = int2(src.get_width(), src.get_height()) - 1;
    float3 approx[4];
    float3 fine = 0.f;
    for (int i = 0; i < 4; ++i) {
        int2 origin = start + int2(i & 1, i >> 1) * (2 * stride);
        float3 a = sbHaarTap(src, origin, edge, rgb);
        float3 b = sbHaarTap(src, origin + int2(stride, 0), edge, rgb);
        float3 c = sbHaarTap(src, origin + int2(0, stride), edge, rgb);
        float3 d = sbHaarTap(src, origin + stride, edge, rgb);
        approx[i] = (a + b + c + d) * 0.25f;
        if (i == ((q.x >> 1) + 2 * (q.y >> 1)))
            fine = sbDetail(a, b, c, d, q, p.a.x, p.a.z);
    }
    float3 coarse = sbDetail(approx[0], approx[1], approx[2], approx[3], q / 2,
                             p.a.x * p.a.y, p.a.z);
    float3 dc = (approx[0] + approx[1] + approx[2] + approx[3]) * 0.25f;
    dst.write(sbFinish(host, sbChannel(rgb, dc + coarse + fine, p.i.y), p.d.w), gid);
}

kernel void fxSBReflection(texture2d<half, access::sample> src [[texture(0)]],
                           texture2d<half, access::write> dst [[texture(1)]],
                           constant SignalBenchParams& p [[buffer(0)]],
                           uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    float4 host = float4(src.read(gid));
    if (host.a <= 0.f) { dst.write(half4(0), gid); return; }
    float3 rgb = host.rgb / host.a;
    float2 point = float2(gid) + 0.5f;
    float3 echo = 0.f;
    float weight = 1.f, total = 0.f;
    // A finite geometric echo train. Differences reject DC and normalization
    // keeps the reflection control independent of the return coefficient.
    for (int j = 1; j <= 6; ++j) {
        float4 tap = float4(src.sample(sbLinear, point - float(j) * p.a.xy));
        echo += weight * (sbStraight(tap, rgb) - rgb);
        total += weight;
        weight *= p.a.w;
    }
    float3 result = rgb + (p.a.z / total) * echo;
    dst.write(sbFinish(host, sbChannel(rgb, result, p.i.y), p.d.w), gid);
}

// First and second integrals of a unit-period rectangular lamp waveform.
// floor, rather than truncation, keeps the negative phase continuous.
static inline float sbLampIntegral(float x, float duty) {
    return floor(x) * duty + min(fract(x), duty);
}
static inline float sbLampSecond(float x, float duty) {
    float n = floor(x), f = x - n, u = min(f, duty);
    return 0.5f * duty * n * (n + 1.f - duty) + n * duty * f + u * (f - 0.5f * u);
}

// Average the integrated waveform across one sensor row. For narrow rows
// add the exact quadratic correction near each corner to avoid subtracting
// two nearly equal second integrals at high resolution.
static inline float sbRowIntegral(float x, float duty, float span) {
    if (span > 1.f)
        return (sbLampSecond(x + span * 0.5f, duty) - sbLampSecond(x - span * 0.5f, duty)) / span;
    float2 dist = abs(fract(float2(x, x - duty) + 0.5f) - 0.5f);
    float2 w = max(0.5f * span - dist, 0.f);
    return sbLampIntegral(x, duty) + (w.x * w.x - w.y * w.y) / (2.f * span);
}

kernel void fxSBExposure(texture2d<half, access::read> src [[texture(0)]],
                         texture2d<half, access::write> dst [[texture(1)]],
                         constant SignalBenchParams& p [[buffer(0)]],
                         uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    float4 host = float4(src.read(gid));
    if (host.a <= 0.f) { dst.write(half4(0), gid); return; }
    float2 q = float2(gid) + 0.5f - p.c.xy;
    bool across = p.i.x >= 2u;
    float span = p.a.x / (across ? p.c.z : p.c.w);
    float pos = (across ? q.x : q.y) * span;
    if ((p.i.x & 1u) != 0u) pos = p.a.x - pos;
    float phase = fract(pos + p.b.x);
    float open = sbRowIntegral(phase - 0.5f * p.a.z, p.a.y, span);
    float close = sbRowIntegral(phase + 0.5f * p.a.z, p.a.y, span);
    float lit = saturate((close - open) / p.a.z);
    float gain = 1.f + p.a.w * (lit - p.a.y);
    dst.write(sbFinish(host, host.rgb * (gain / host.a), p.d.w), gid);
}
