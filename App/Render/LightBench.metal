#include <metal_stdlib>
using namespace metal;

struct LightBenchParams { float4 a, b, c, d; uint4 i; };
constexpr sampler lightBenchZero(coord::pixel, address::clamp_to_zero, filter::linear);
constexpr sampler lightBenchEdge(coord::pixel, address::clamp_to_edge, filter::linear);

static inline float lightBenchLuma(float3 v) {
    return dot(v, float3(0.2126f, 0.7152f, 0.0722f));
}

static inline float3 lightBenchColor(float4 v) {
    return v.a > 1e-6f ? saturate(v.rgb / v.a) : float3(0);
}

static inline float3 lightBenchLinear(float3 c) {
    return select(pow((c + 0.055f) / 1.055f, float3(2.4f)), c / 12.92f, c <= 0.04045f);
}

static inline float3 lightBenchDisplay(float3 c) {
    c = saturate(c);
    return select(1.055f * pow(c, float3(1.0f / 2.4f)) - 0.055f, 12.92f * c, c <= 0.0031308f);
}

static inline half4 lightBenchGrade(float4 src, float3 result, float mixAmount) {
    if (src.a <= 0.0f) return half4(0);
    float3 change = saturate(result) - lightBenchColor(src);
    return half4(half3(clamp(src.rgb + src.a * saturate(mixAmount) * change, -65504.0f, 65504.0f)), half(src.a));
}

// Invert the affine floor projection at each subpixel. The emitter disk
// expands with height above the fixed contact line. The 24 evenly spaced
// vertical phases also integrate a compressed (foreshortened) silhouette.
kernel void fxLightBenchShadow(texture2d<half, access::sample> src [[texture(0)]],
                               texture2d<half, access::write> dst [[texture(1)]],
                               constant LightBenchParams& p [[buffer(0)]],
                               constant float4* disk [[buffer(1)]],
                               uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    float4 base = float4(src.read(gid));
    float2 pixel = float2(gid) + 0.5f;
    float height = max(1.0f, p.a.x * p.c.w);
    float foot = p.c.y + height;
    float dy = pixel.y - foot;
    float alpha = 0.0f;
    if (dy > -0.5f && dy <= (height + p.a.w) * p.a.z + 0.5f) {
        for (int i = 0; i < 24; ++i) {
            float rise = (dy + disk[i].z) / p.a.z;
            if (rise < 0.0f) continue;
            float t = saturate(rise / height);
            float2 q = float2(pixel.x - rise * p.a.y, foot - rise) + disk[i].xy * (t * p.a.w);
            alpha += float(src.sample(lightBenchZero, q).a) * (1.0f - p.d.x * t);
        }
        alpha *= p.b.a * p.d.y / 24.0f;
    }
    float4 shadow = float4(p.b.rgb * alpha, alpha);
    float4 result = p.i.x == 1u ? shadow : base + (1.0f - base.a) * shadow;
    dst.write(half4(mix(base, result, p.d.w)), gid);
}

// Light transport starts from a premultiplied linear-light plate. The
// background path rejects pixels hidden by the foreground. The panel path
// instead integrates an 8x8 subgrid in each of its 12x12 emitter tiles.
kernel void fxLightBenchOutside(texture2d<half, access::read> src [[texture(0)]],
                                texture2d<half, access::write> dst [[texture(1)]],
                                texture2d<half, access::sample> ref [[texture(2)]],
                                constant LightBenchParams& p [[buffer(0)]],
                                uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    if (p.i.w == 0u) {
        float4 guide = float4(ref.read(gid));
        float coverage = guide.a * (1.0f - float(src.read(gid).a));
        float3 color = lightBenchLinear(lightBenchColor(guide));
        dst.write(half4(half3(color * coverage), half(coverage)), gid);
        return;
    }
    float2 tile = p.c.zw / float2(dst.get_width(), dst.get_height());
    float4 sum = float4(0);
    for (int y = 0; y < 8; ++y) {
        for (int x = 0; x < 8; ++x) {
            float2 q = p.c.xy + (float2(gid) + (float2(x, y) + 0.5f) / 8.0f) * tile;
            float4 sampleColor = float4(ref.sample(lightBenchEdge, q));
            sum += float4(lightBenchLinear(lightBenchColor(sampleColor)) * sampleColor.a, sampleColor.a);
        }
    }
    dst.write(half4(sum / 64.0f), gid);
}

// Parallel emitter and receiver. The projected solid angle contributes
// cos(theta)^2 / (pi * r^2) per unit area, where cos(theta) = height / r.
kernel void fxLightBenchPanel(texture2d<half, access::read> tiles [[texture(0)]],
                              texture2d<half, access::write> dst [[texture(1)]],
                              constant LightBenchParams& p [[buffer(0)]],
                              uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    float scale = max(1.0f, max(p.c.z, p.c.w));
    float2 size = p.c.zw / scale;
    float2 cell = size / float2(tiles.get_width(), tiles.get_height());
    float2 pixel = (float2(gid) + 0.5f) * p.d.xy / float2(dst.get_width(), dst.get_height());
    float2 receiver = (pixel - p.c.xy) / scale - p.a.xy * size;
    float h2 = p.a.z * p.a.z;
    float factor = cell.x * cell.y * h2 / 3.14159265f;
    float4 total = float4(0);
    for (uint y = 0; y < tiles.get_height(); ++y) {
        for (uint x = 0; x < tiles.get_width(); ++x) {
            uint2 tile = uint2(x, y);
            float2 d = (float2(tile) + 0.5f) * cell - receiver;
            float r2 = h2 + dot(d, d);
            total += float4(tiles.read(tile)) * (factor / (r2 * r2));
        }
    }
    dst.write(half4(total), gid);
}

kernel void fxLightBenchSpill(texture2d<half, access::read> src [[texture(0)]],
                              texture2d<half, access::write> dst [[texture(1)]],
                              texture2d<half, access::sample> field [[texture(2)]],
                              constant LightBenchParams& p [[buffer(0)]],
                              uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    float4 base = float4(src.read(gid));
    if (base.a <= 0.0f) { dst.write(half4(0), gid); return; }
    float2 q = (float2(gid) + 0.5f) * float2(field.get_width(), field.get_height())
             / float2(dst.get_width(), dst.get_height());
    float4 light = float4(field.sample(lightBenchEdge, q));
    float3 rgb = lightBenchLinear(lightBenchColor(base));
    float3 result;
    float amount = p.d.w;
    if (p.i.w != 0u) {
        float3 irradiance = light.rgb * p.a.w;
        result = lightBenchDisplay(p.i.x == 1u ? irradiance : rgb * (p.b.x + irradiance));
        // A fully missing emitter is neutral, including in gaps in its timing.
        amount *= smoothstep(0.0f, 0.005f, light.a);
    } else {
        float reach = 1.0f - exp(-2.0f * p.a.x * light.a);
        float3 surround = lightBenchColor(light);
        float3 target = p.i.x == 0u ? max(rgb, surround) : surround;
        result = p.i.x == 2u ? float3(reach) : lightBenchDisplay(mix(rgb, target, reach));
    }
    dst.write(lightBenchGrade(base, result, amount), gid);
}

static inline float lightBenchStrength(texture2d<half, access::read> plate, uint2 gid, float3 center,
                                       constant LightBenchParams& p) {
    float3 offset = center - 0.5f;
    float score = -dot(offset, offset) * p.a.y * 1.44269504f;
    if (p.a.z <= 0.0f) return score;
    int2 last = int2(plate.get_width(), plate.get_height()) - 1;
    const int2 steps[4] = { int2(1, 0), int2(-1, 0), int2(0, 1), int2(0, -1) };
    float laplace = 0.0f;
    for (int i = 0; i < 4; ++i) {
        uint2 at = uint2(clamp(int2(gid) + steps[i], int2(0), last));
        float4 v = float4(plate.read(at));
        laplace += lightBenchLuma(center - lightBenchColor(v)) * v.a;
    }
    return score + p.a.z * log2(1.0f + 16.0f * abs(laplace));
}

// Store signed plate difference and fine-scale exposure preference together.
// Their Gaussian is sufficient for a two-level Laplacian fusion, avoiding
// separate full-sized pyramids for both images.
kernel void fxLightBenchWeights(texture2d<half, access::read> src [[texture(0)]],
                                texture2d<half, access::write> dst [[texture(1)]],
                                texture2d<half, access::read> ref [[texture(2)]],
                                constant LightBenchParams& p [[buffer(0)]],
                                uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    float4 base = float4(src.read(gid)), guide = float4(ref.read(gid));
    if (base.a <= 0.0f || guide.a <= 0.0f) { dst.write(half4(0), gid); return; }
    float3 a = lightBenchColor(base), b = lightBenchColor(guide);
    float odds = p.a.x + lightBenchStrength(ref, gid, b, p) - lightBenchStrength(src, gid, a, p);
    float weight = 1.0f / (1.0f + exp2(clamp(-odds, -20.0f, 20.0f)));
    dst.write(half4(half3(b - a), half(weight)), gid);
}

kernel void fxLightBenchFusion(texture2d<half, access::read> src [[texture(0)]],
                               texture2d<half, access::write> dst [[texture(1)]],
                               texture2d<half, access::read> ref [[texture(2)]],
                               texture2d<half, access::read> detail [[texture(3)]],
                               texture2d<half, access::read> low [[texture(4)]],
                               constant LightBenchParams& p [[buffer(0)]],
                               uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    float4 base = float4(src.read(gid)), fine = float4(detail.read(gid)), broad = float4(low.read(gid));
    float3 delta = fine.a * (fine.rgb - broad.rgb) + broad.a * broad.rgb;
    float3 result = p.i.x == 1u ? float3(fine.a) : lightBenchColor(base) + delta;
    dst.write(lightBenchGrade(base, result, p.d.w * float(ref.read(gid).a)), gid);
}

static inline float lightBenchLogY(float4 v) {
    return log2(max(1.0f / 4096.0f, lightBenchLuma(lightBenchLinear(lightBenchColor(v)))));
}

kernel void fxLightBenchLog(texture2d<half, access::read> src [[texture(0)]],
                            texture2d<half, access::write> dst [[texture(1)]],
                            constant LightBenchParams& p [[buffer(0)]],
                            uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    float4 v = float4(src.read(gid));
    dst.write(half4(half(lightBenchLogY(v) * v.a), half(v.a), 0.0h, 0.0h), gid);
}

kernel void fxLightBenchSplit(texture2d<half, access::read> src [[texture(0)]],
                              texture2d<half, access::write> dst [[texture(1)]],
                              texture2d<half, access::read> surround [[texture(2)]],
                              constant LightBenchParams& p [[buffer(0)]],
                              uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    float4 v = float4(src.read(gid));
    float2 low = float2(surround.read(gid).rg);
    float y = lightBenchLogY(v);
    float light = low.y > 1e-6f ? low.x / low.y : y;
    float detail = y - light;
    float gain = (light - p.a.z) * (p.a.x - 1.0f) + detail * (p.a.y - 1.0f);
    float3 result = lightBenchLinear(lightBenchColor(v)) * exp2(clamp(gain, -12.0f, 12.0f));
    if (p.i.x == 1u) result = float3(exp2(light));
    if (p.i.x == 2u) result = float3(exp2(p.a.z + detail));
    dst.write(lightBenchGrade(v, lightBenchDisplay(result), p.d.w), gid);
}

// Separable minimum of airlight-normalized RGB over a square patch.
// Missing coverage cannot act as a black sample at a cutout boundary.
kernel void fxLightBenchMinimum(texture2d<half, access::read> src [[texture(0)]],
                                texture2d<half, access::write> dst [[texture(1)]],
                                constant LightBenchParams& p [[buffer(0)]],
                                uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    int radius = int(p.a.w);
    int2 axis = p.i.x == 0u ? int2(1, 0) : int2(0, 1);
    int2 size = int2(src.get_width(), src.get_height());
    float minimum = 1.0f;
    for (int k = -radius; k <= radius; ++k) {
        int2 at = int2(gid) + k * axis;
        if (any(at < 0) || any(at >= size)) continue;
        float4 v = float4(src.read(uint2(at)));
        if (p.i.x == 1u) minimum = min(minimum, v.r);
        else if (v.a > 0.001f) {
            float3 ratio = lightBenchColor(v) / max(p.a.rgb, 0.05f);
            minimum = min(minimum, min(ratio.r, min(ratio.g, ratio.b)));
        }
        if (minimum <= 0.0f) break;
    }
    dst.write(half4(half(minimum)), gid);
}

kernel void fxLightBenchHaze(texture2d<half, access::sample> src [[texture(0)]],
                             texture2d<half, access::write> dst [[texture(1)]],
                             texture2d<half, access::sample> field [[texture(2)]],
                             constant LightBenchParams& p [[buffer(0)]],
                             uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    float4 base = float4(src.read(gid));
    if (base.a <= 0.0f) { dst.write(half4(0), gid); return; }
    float3 color = lightBenchColor(base);
    float value = float(field.read(gid).r);
    if (p.b.z > 0.01f) {
        float sum = value, weight = 1.0f;
        float2 center = float2(gid) + 0.5f;
        for (int y = -1; y <= 1; ++y) {
            for (int x = -1; x <= 1; ++x) {
                if (x == 0 && y == 0) continue;
                float2 at = center + float2(x, y) * p.b.z;
                float4 other = float4(src.sample(lightBenchZero, at));
                float3 d = color - lightBenchColor(other);
                float w = other.a * exp2(-16.0f * dot(d, d) - 0.5f * float(x * x + y * y));
                sum += w * float(field.sample(lightBenchEdge, at).r);
                weight += w;
            }
        }
        value = sum / weight;
    }
    float trans = max(p.b.y, 1.0f - p.b.x * value);
    float3 result = p.i.y == 1u ? float3(trans) : p.a.rgb + (color - p.a.rgb) / trans;
    dst.write(lightBenchGrade(base, result, p.d.w), gid);
}
