#include <metal_stdlib>
using namespace metal;

struct ColorBenchParams { float4 a, b, c, d; uint4 i; };

static inline float cbY(float3 v) { return dot(v, float3(0.212639006f, 0.715168679f, 0.072192315f)); }
static inline float cbPeak(float3 v) { return max(max(v.x, v.y), v.z); }
static inline float cbLow(float3 v) { return min(min(v.x, v.y), v.z); }

// Sign-symmetric extension of sRGB. Do not clip extended values to display white.
static inline float3 cbLinear(float4 host, uint linearInput) {
    float3 rgb = clamp(host.rgb / max(host.a, 1e-8f), -65504.f, 65504.f);
    if (linearInput != 0u) return rgb;
    float3 v = abs(rgb);
    return sign(rgb) * select(v / 12.92f, pow((v + 0.055f) / 1.055f, float3(2.4f)), v > 0.04045f);
}

static inline half4 cbFinish(float4 host, float3 rgb, constant ColorBenchParams& p) {
    if (host.a <= 0.f) return half4(0);
    if (p.i.x == 0u) {
        float3 v = abs(rgb);
        rgb = sign(rgb) * select(12.92f * v, 1.055f * pow(v, float3(1.f / 2.4f)) - 0.055f, v > 0.0031308f);
    }
    float3 mixed = mix(host.rgb, rgb * host.a, p.d.w);
    return half4(half3(clamp(mixed, -65504.f, 65504.f)), half(host.a));
}

static inline float3 cbPreserveY(float3 inputRGB, float3 result) {
    float before = cbY(inputRGB), after = cbY(result);
    return before > 0.f && after > 1e-7f ? result * (before / after) : result;
}

kernel void fxColorBenchTone(texture2d<half, access::read> src [[texture(0)]],
                             texture2d<half, access::write> dst [[texture(1)]],
                             constant ColorBenchParams& p [[buffer(0)]],
                             uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    float4 host = float4(src.read(gid));
    float3 v = cbLinear(host, p.i.x) * p.a.x;
    float y = max(0.f, cbY(v));
    float3 channelResponse = (1.f + abs(v) * p.a.y) / (1.f + abs(v));
    float response = (1.f + y * p.a.y) / (1.f + y);
    dst.write(cbFinish(host, v * mix(channelResponse, float3(response), p.a.z), p), gid);
}

kernel void fxColorBenchAdapt(texture2d<half, access::read> src [[texture(0)]],
                              texture2d<half, access::write> dst [[texture(1)]],
                              constant ColorBenchParams& p [[buffer(0)]],
                              uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    float4 host = float4(src.read(gid));
    float3 rgb = cbLinear(host, p.i.x);
    float3 lms = p.a.xyz * float3(dot(rgb, float3(0.422658041f, 0.491356640f, 0.027364497f)),
                                  dot(rgb, float3(0.055690800f, 0.961556209f, 0.023189375f)),
                                  dot(rgb, float3(0.021379241f, 0.087643922f, 0.980743433f)));
    float3 adapted = float3(dot(lms, float3(2.538447977f, -1.293482568f, -0.040243246f)),
                            dot(lms, float3(-0.146000366f, 1.116622407f, -0.022328519f)),
                            dot(lms, float3(-0.042288376f, -0.071590070f, 1.022507310f)));
    if (p.a.w > 0.f) adapted = cbPreserveY(rgb, adapted);
    dst.write(cbFinish(host, adapted, p), gid);
}

static inline float3 cbLab(float3 v) {
    float3 t = float3(dot(v, float3(0.4122214708f, 0.5363325363f, 0.0514459929f)),
                      dot(v, float3(0.2119034982f, 0.6806995451f, 0.1073969566f)),
                      dot(v, float3(0.0883024619f, 0.2817188376f, 0.6299787005f)));
    t = sign(t) * pow(abs(t), float3(1.f / 3.f));
    return float3(dot(t, float3(0.2104542553f, 0.7936177850f, -0.0040720468f)),
                  dot(t, float3(1.9779984951f, -2.4285922050f, 0.4505937099f)),
                  dot(t, float3(0.0259040371f, 0.7827717662f, -0.8086757660f)));
}

static inline float3 cbFromLab(float l, float2 ab) {
    float3 t = l + ab.x * float3(0.3963377774f, -0.1055613458f, -0.0894841775f)
                 + ab.y * float3(0.2158037573f, -0.0638541728f, -1.2914855480f);
    t = t * t * t;
    return float3(dot(t, float3(4.0767416621f, -3.3077115913f, 0.2309699292f)),
                  dot(t, float3(-1.2684380046f, 2.6097574011f, -0.3413193965f)),
                  dot(t, float3(-0.0041960863f, -0.7034186147f, 1.7076147010f)));
}

kernel void fxColorBenchHarmony(texture2d<half, access::read> src [[texture(0)]],
                                texture2d<half, access::write> dst [[texture(1)]],
                                constant ColorBenchParams& p [[buffer(0)]],
                                uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    float4 host = float4(src.read(gid));
    float3 rgb = cbLinear(host, p.i.x), lab = cbLab(rgb);
    float chroma = length(lab.yz);
    float weight = smoothstep(0.01f, 0.04f, chroma / max(0.04f, abs(lab.x)));
    if (weight == 0.f || host.a <= 0.f) {
        dst.write(host.a > 0.f ? half4(host) : half4(0), gid);
        return;
    }
    // Continuous periodic attraction avoids hard divisions between palette sectors.
    float hue = atan2(lab.z, lab.y);
    hue -= weight * p.a.z * sin(p.a.y * (hue - p.a.x)) / p.a.y;
    float2 ab = float2(cos(hue), sin(hue)) * chroma * mix(1.f, p.a.w, weight);
    float3 outputRGB = cbFromLab(lab.x, ab);
    float ceiling = max(1.f, cbPeak(rgb));
    // Search chroma at fixed lightness and hue only on a gamut excursion.
    if (cbLow(rgb) >= 0.f && (cbLow(outputRGB) < 0.f || cbPeak(outputRGB) > ceiling)) {
        float low = 0.f, high = 1.f;
        for (int j = 0; j < 9; ++j) {
            float mid = 0.5f * (low + high);
            float3 trial = cbFromLab(lab.x, ab * mid);
            if (cbLow(trial) >= 0.f && cbPeak(trial) <= ceiling) low = mid;
            else high = mid;
        }
        outputRGB = cbFromLab(lab.x, ab * low);
    }
    dst.write(cbFinish(host, outputRGB, p), gid);
}

kernel void fxColorBenchGamut(texture2d<half, access::read> src [[texture(0)]],
                              texture2d<half, access::write> dst [[texture(1)]],
                              constant ColorBenchParams& p [[buffer(0)]],
                              uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    float4 host = float4(src.read(gid));
    float3 rgb = cbLinear(host, p.i.x);
    float peak = cbPeak(rgb);
    float spread = (peak - cbLow(rgb)) / max(1e-7f, peak);
    if (peak <= 1e-7f || spread <= p.a.y || host.a <= 0.f) {
        dst.write(host.a > 0.f ? half4(host) : half4(0), gid);
        return;
    }
    float width = p.a.x - p.a.y;
    float delta = spread - p.a.y;
    float compressed = p.a.y + width * delta / (width + delta);
    float3 result = peak - (peak - rgb) * (compressed / spread);
    if (p.a.z > 0.f) result = cbPreserveY(rgb, result);
    dst.write(cbFinish(host, result, p), gid);
}

kernel void fxColorBenchNegative(texture2d<half, access::read> src [[texture(0)]],
                                 texture2d<half, access::write> dst [[texture(1)]],
                                 constant ColorBenchParams& p [[buffer(0)]],
                                 uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    float4 host = float4(src.read(gid));
    float3 rgb = cbLinear(host, p.i.x);
    float3 result;
    if (p.i.y == 0u) {
        float3 density = -log10(max(rgb / p.a.xyz, 1e-6f));
        result = pow(saturate((density - p.b.x) / p.b.y), float3(p.b.z));
    } else {
        float3 density = p.b.x + p.b.y * pow(saturate(rgb), float3(1.f / p.b.z));
        result = p.a.xyz * exp2(-3.321928095f * density);
    }
    dst.write(cbFinish(host, result, p), gid);
}

kernel void fxColorBenchZone(texture2d<half, access::read> src [[texture(0)]],
                             texture2d<half, access::write> dst [[texture(1)]],
                             constant ColorBenchParams& p [[buffer(0)]],
                             uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    float4 host = float4(src.read(gid));
    float3 rgb = cbLinear(host, p.i.x);
    float ev = log2(max(1e-8f, cbY(rgb)) / 0.18f);
    float weight = 1.f - smoothstep(0.f, p.a.y, abs(ev - p.a.x));
    float3 result = p.a.w > 0.f ? float3(weight) : rgb * exp2(p.a.z * weight);
    dst.write(cbFinish(host, result, p), gid);
}

constexpr sampler cbSampler(coord::pixel, filter::linear, address::clamp_to_zero);
kernel void fxColorBenchChroma(texture2d<half, access::sample> src [[texture(0)]],
                               texture2d<half, access::write> dst [[texture(1)]],
                               constant ColorBenchParams& p [[buffer(0)]],
                               uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    float4 host = float4(src.read(gid));
    if (host.a <= 0.f) { dst.write(half4(0), gid); return; }
    float3 rgb = cbLinear(host, p.i.x);
    float y = cbY(rgb);
    // A 13-tap diamond. Weight in straight color space, accumulate by
    // coverage, and restore the original luminance at the end.
    float3 sum = (rgb - y) * host.a * 6.f;
    float total = host.a * 6.f;
    for (int j = -2; j <= 2; ++j) {
        for (int i = -2; i <= 2; ++i) {
            int r2 = i * i + j * j;
            if (r2 == 0 || r2 > 4) continue;
            float2 pt = float2(gid) + 0.5f + float2(i, j) * (0.5f * p.a.x);
            float4 tap = float4(src.sample(cbSampler, pt));
            if (tap.a <= 0.f) continue;
            float3 other = cbLinear(tap, p.i.x);
            float lum = cbY(other);
            float diff = (lum - y) / p.a.y;
            float spatial = r2 == 1 ? 4.f : (r2 == 2 ? 2.f : 1.f);
            float w = tap.a * spatial * exp(-0.5f * diff * diff);
            sum += (other - lum) * w;
            total += w;
        }
    }
    float3 chroma = sum / total;
    float scale = 1.f;
    if (cbLow(rgb) >= 0.f) {
        float ceiling = max(1.f, cbPeak(rgb));
        if (cbLow(chroma) < -y) scale = min(scale, y / -cbLow(chroma));
        if (cbPeak(chroma) > ceiling - y) scale = min(scale, (ceiling - y) / cbPeak(chroma));
    }
    dst.write(cbFinish(host, y + chroma * scale, p), gid);
}
