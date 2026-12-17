#include <metal_stdlib>
using namespace metal;

struct SurfaceBenchParams { float4 a, b, c, d; uint4 i; };
constexpr sampler surfaceBenchEdge(coord::pixel, address::clamp_to_edge, filter::linear);
constexpr sampler surfaceBenchZero(coord::pixel, address::clamp_to_zero, filter::linear);

static inline float3 surfaceBenchStraight(float4 p) {
    return p.a > 1e-6f ? p.rgb / p.a : float3(0);
}

static inline float surfaceBenchLuma(float3 c) {
    return dot(c, float3(0.2126f, 0.7152f, 0.0722f));
}

static inline float3 surfaceBenchDecode(float3 c) {
    c = saturate(c);
    return select(pow((c + 0.055f) / 1.055f, float3(2.4f)), c / 12.92f, c <= 0.04045f);
}

static inline float3 surfaceBenchEncode(float3 c) {
    c = saturate(c);
    return select(1.055f * pow(c, float3(1.0f / 2.4f)) - 0.055f, 12.92f * c, c <= 0.0031308f);
}

// The material model operates on the SDR portion. Reapply its change to
// premultiplied input, preserving both extended-range residuals and coverage.
static inline half4 surfaceBenchResolve(float4 base, float3 rgb, float weight) {
    if (base.a <= 0.0f) return half4(0);
    float3 change = saturate(rgb) - saturate(surfaceBenchStraight(base));
    float3 result = base.rgb + change * base.a * saturate(weight);
    return half4(half3(clamp(result, -65504.0f, 65504.0f)), half(base.a));
}

// A yarn has a cylindrical cross section. The highlight favors light
// arriving across the yarn, so the two sets exchange sheen under rotation.
static inline float3 surfaceBenchYarn(float3 dye, float x, float light, float sheen) {
    float crown = sqrt(max(0.0f, 1.0f - x * x));
    float diffuse = 0.54f + 0.53f * crown + 0.17f * light * x;
    float center = x - 0.54f * light;
    float glint = sheen * (0.1f + 0.9f * light * light) * exp2(-10.0f * center * center);
    return dye * diffuse + (0.19f + 0.31f * dye) * glint;
}

static inline float3 surfaceBenchCrossing(float2 loc, float3 warp, float3 weft, float face,
                                         constant SurfaceBenchParams& p) {
    int2 cell = int2(floor(loc));
    float2 offset = 2.0f * fract(loc) - 1.0f;
    // 1/1 tabby, 2/2 twill and five-end satin with a two-end advance.
    int diagonal = cell.x + cell.y;
    float over = (diagonal & 1) == 0 ? 1.0f : 0.0f;
    if (p.i.x == 1u) over = (diagonal & 3) < 2 ? 1.0f : 0.0f;
    if (p.i.x == 2u) over = (cell.x + 2 * cell.y) % 5 == 0 ? 0.0f : 1.0f;
    over = mix(1.0f - over, over, face);
    float3 a = surfaceBenchYarn(warp, offset.x, p.b.x, p.b.z);
    float3 b = surfaceBenchYarn(weft, offset.y, p.b.y, p.b.z);
    return mix(b, a, over);
}

kernel void fxSurfaceBenchWeave(texture2d<half, access::read> src [[texture(0)]],
                                texture2d<half, access::write> dst [[texture(1)]],
                                constant SurfaceBenchParams& p [[buffer(0)]],
                                constant float4* dyes [[buffer(1)]],
                                uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    float4 base = float4(src.read(gid));
    if (base.a <= 0.0f) { dst.write(half4(0), gid); return; }
    float3 rgb = saturate(surfaceBenchStraight(base));
    float y = surfaceBenchLuma(rgb);
    float face = smoothstep(0.27f, 0.73f, y);
    float3 warp = mix(rgb, dyes[0].rgb * (0.35f + 0.77f * y), (1.0f - p.a.w) * dyes[0].a);
    float3 weft = mix(rgb, dyes[1].rgb * (0.35f + 0.77f * y), (1.0f - p.a.w) * dyes[1].a);
    float2 pos = float2(gid) + 0.5f - p.c.xy;
    float2 dx = float2(p.a.x, -p.a.y) / p.a.z;
    float2 dy = p.a.yx / p.a.z;
    float2 center = pos.x * dx + pos.y * dy;
    float3 sum = float3(0);
    if (p.a.z > 1.5f) {
        for (int i = 0; i < 4; ++i) {
            float2 q = center + ((i & 1) == 0 ? -0.25f : 0.25f) * dx
                              + ((i & 2) == 0 ? -0.25f : 0.25f) * dy;
            sum += surfaceBenchCrossing(q, warp, weft, face, p);
        }
    }
    // As yarns become subpixel, converge to the draft's mean face coverage.
    float ratio = p.i.x == 2u ? mix(0.2f, 0.8f, face) : 0.5f;
    float3 bulk = mix(weft, warp, ratio);
    float3 cloth = mix(bulk, 0.25f * sum, smoothstep(1.5f, 3.6f, p.a.z));
    dst.write(surfaceBenchResolve(base, cloth, p.d.w), gid);
}

// The radial cutter oscillates an integer number of times per revolution.
// Differentiate its phase analytically in the radial and tangent directions
// to orient reflections and suppress grooves above the sampling limit.
kernel void fxSurfaceBenchGuilloche(texture2d<half, access::read> src [[texture(0)]],
                                    texture2d<half, access::write> dst [[texture(1)]],
                                    constant SurfaceBenchParams& p [[buffer(0)]],
                                    uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    float4 base = float4(src.read(gid));
    if (base.a <= 0.0f) { dst.write(half4(0), gid); return; }
    float2 q = float2(gid) + 0.5f - p.a.xy;
    float radius = length(q);
    float2 radial = radius > 1e-4f ? q / radius : float2(1, 0);
    float2 tangent = float2(-radial.y, radial.x);
    float orbit = p.a.w * atan2(radial.y, radial.x) + p.b.y * radius;
    float phase = radius / p.a.z + p.b.x * sin(orbit);
    float swing = p.b.x * cos(orbit);
    float2 gradient = radial * (1.0f / p.a.z + swing * p.b.y)
                    + tangent * (swing * p.a.w / max(radius, 0.5f));
    float footprint = length(gradient);
    float lobeAA = smoothstep(0.5f, 1.5f, 3.14159265f * radius / p.a.w);
    float grooveAA = 1.0f - smoothstep(0.22f, 0.50f, footprint);
    float alignment = dot(gradient / max(footprint, 1e-5f), p.b.zw);
    float slope = sin(6.28318531f * phase) * grooveAA;
    float spec = pow(abs(alignment), 8.0f);
    float3 color = saturate(surfaceBenchStraight(base));
    float3 cut = color * (0.64f + 0.26f * spec + 0.38f * slope * alignment);
    float line = saturate(0.5f + 0.5f * slope * alignment);
    cut += (0.15f + 0.48f * color) * spec * (0.48f + 0.9f * line * line);
    dst.write(surfaceBenchResolve(base, cut, p.d.w * p.d.x * lobeAA), gid);
}

// Decode before spatial averaging. A partial cell at an odd-sized boundary
// has the same weight per valid texel as any complete cell.
kernel void fxSurfaceBenchLinear(texture2d<half, access::read> src [[texture(0)]],
                                 texture2d<half, access::write> dst [[texture(1)]],
                                 constant SurfaceBenchParams& p [[buffer(0)]],
                                 uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    uint2 start = gid * p.i.x;
    uint2 end = min(start + p.i.x, uint2(src.get_width(), src.get_height()));
    float4 sum = float4(0);
    for (uint y = start.y; y < end.y; ++y) {
        for (uint x = start.x; x < end.x; ++x) {
            float4 v = float4(src.read(uint2(x, y)));
            sum += float4(surfaceBenchDecode(surfaceBenchStraight(v)) * v.a, v.a);
        }
    }
    uint2 span = end - start;
    dst.write(half4(sum / float(max(1u, span.x * span.y))), gid);
}

kernel void fxSurfaceBenchWax(texture2d<half, access::read> src [[texture(0)]],
                              texture2d<half, access::write> dst [[texture(1)]],
                              texture2d<half, access::sample> narrow [[texture(2)]],
                              texture2d<half, access::sample> wide [[texture(3)]],
                              constant SurfaceBenchParams& p [[buffer(0)]],
                              uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    float4 base = float4(src.read(gid));
    if (base.a <= 0.0f) { dst.write(half4(0), gid); return; }
    float2 at = (float2(gid) + 0.5f) / float(p.i.x);
    float4 low = float4(narrow.sample(surfaceBenchEdge, at));
    float4 farField = float4(wide.sample(surfaceBenchEdge, at));
    float3 local = surfaceBenchDecode(surfaceBenchStraight(base));
    float3 a = low.a > 1e-6f ? surfaceBenchStraight(low) : local;
    float3 b = farField.a > 1e-6f ? surfaceBenchStraight(farField) : local;
    float3 nearWeight = mix(float3(0.46f), float3(0.23f, 0.43f, 0.47f), p.a.x);
    float3 farWeight = mix(float3(0.27f), float3(0.70f, 0.24f, 0.05f), p.a.x);
    float3 radiance = local + nearWeight * (a - local) + farWeight * (b - local);
    dst.write(surfaceBenchResolve(base, surfaceBenchEncode(radiance), p.d.w), gid);
}

static inline float surfaceBenchHeight(float4 v, uint mode) {
    if (mode == 2u) return v.a;
    float h = clamp(surfaceBenchLuma(v.rgb), 0.0f, v.a);
    return mode == 1u ? v.a - h : h;
}

// Estimate the maximum slope toward the light, then integrate a finite
// angular source around that horizon. Sample densely near the receiver.
kernel void fxSurfaceBenchRake(texture2d<half, access::sample> src [[texture(0)]],
                               texture2d<half, access::write> dst [[texture(1)]],
                               constant SurfaceBenchParams& p [[buffer(0)]],
                               uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    float4 base = float4(src.read(gid));
    if (base.a <= 0.0f) { dst.write(half4(0), gid); return; }
    float height = surfaceBenchHeight(base, p.i.x);
    float2 center = float2(gid) + 0.5f;
    int taps = int(clamp(ceil(p.a.w), 1.0f, float(p.i.y)));
    float linearPart = min(1.0f, float(taps) / max(1.0f, p.a.w));
    float slope = 0.0f;
    for (int i = 1; i <= taps; ++i) {
        float t = float(i) / float(taps);
        float span = max(0.001f, p.a.w * mix(t * t, t, linearPart));
        if ((1.0f - height) * p.a.z < p.b.x * span) break;
        float4 caster = float4(src.sample(surfaceBenchZero, center + p.a.xy * span));
        slope = max(slope, (surfaceBenchHeight(caster, p.i.x) - height) * p.a.z / span);
        if (slope >= p.b.y) break;
    }
    float shade = smoothstep(p.b.x, p.b.y, slope) * p.b.z;
    float3 color = saturate(surfaceBenchStraight(base)) * (1.0f - shade);
    dst.write(surfaceBenchResolve(base, color, p.d.w), gid);
}

// Finite two-flux layer over a reflecting substrate. Multiplying numerator
// and denominator by tanh(bX)/b avoids overflow in thick, dark coatings.
kernel void fxSurfaceBenchGlaze(texture2d<half, access::read> src [[texture(0)]],
                                texture2d<half, access::write> dst [[texture(1)]],
                                constant SurfaceBenchParams& p [[buffer(0)]],
                                uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    float4 base = float4(src.read(gid));
    if (base.a <= 0.0f) { dst.write(half4(0), gid); return; }
    float3 rgb = saturate(surfaceBenchStraight(base));
    float y = surfaceBenchLuma(rgb);
    float fraction = smoothstep(0.0f, 1.0f, y + p.d.x);
    float4 pigment = mix(p.a, p.b, fraction);
    float deposit = p.i.x == 1u ? 1.0f - y : (p.i.x == 2u ? y : 1.0f);
    float path = p.d.y * deposit * saturate(pigment.a);
    if (path <= 0.0f) { dst.write(half4(base), gid); return; }
    float3 ground = surfaceBenchDecode(rgb);
    float3 a = 1.0f + pigment.rgb;
    float3 b = sqrt(max(a * a - 1.0f, 1e-8f));
    float3 f = tanh(b * path) / b;
    float3 coated = (f + (1.0f - a * f) * ground) / (1.0f + (a - ground) * f);
    dst.write(surfaceBenchResolve(base, surfaceBenchEncode(coated), p.d.w), gid);
}
