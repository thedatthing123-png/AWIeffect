#include <metal_stdlib>
using namespace metal;

struct MatteBenchParams { float4 a, b, c, d; uint4 i; };
constexpr sampler mbZero(coord::pixel, filter::linear, address::clamp_to_zero);
constexpr sampler mbEdge(coord::pixel, filter::linear, address::clamp_to_edge);

static inline float3 mbColor(float4 c) {
    return c.a > 1e-6f ? c.rgb / c.a : float3(0);
}
static inline float mbLuma(float3 rgb) {
    return dot(rgb, float3(0.2126f, 0.7152f, 0.0722f));
}
static inline float4 mbGray(float value) {
    return float4(float3(saturate(value)), 1.0f);
}
static inline half4 mbMix(float4 src, float4 result, float amount) {
    float4 c = mix(src, result, saturate(amount));
    return c.a > 0.0f ? half4(clamp(c, -65504.0f, 65504.0f)) : half4(0);
}

// The joint area of two soft mattes lives in [max(a+b-1,0), min(a,b)].
// Independent coverage uses the product. Nested and adjacent use the bounds.
kernel void fxMatteBenchBoolean(texture2d<half, access::read> src [[texture(0)]],
                                texture2d<half, access::write> dst [[texture(1)]],
                                texture2d<half, access::read> ref [[texture(2)]],
                                constant MatteBenchParams& p [[buffer(0)]],
                                uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    float4 base = float4(src.read(gid)), guide = float4(ref.read(gid));
    float a = saturate(base.a);
    float b = p.i.z == 0u ? saturate(guide.a) : clamp(mbLuma(guide.rgb), 0.0f, guide.a);
    float share = p.i.y == 1u ? min(a,b) : (p.i.y == 2u ? max(0.0f, a+b-1.0f) : a*b);
    float front = p.i.x == 1u ? share : (p.i.x == 2u ? a : a-share);
    float behind = p.i.x >= 2u ? b-share : 0.0f;
    float4 result = float4(mbColor(base)*front + mbColor(guide)*behind, saturate(front+behind));
    if (p.i.w != 0u) result = mbGray(result.a);
    dst.write(mbMix(base, result, p.d.w), gid);
}

// Only the uncertain band needs a color fit. Accumulate nearby *known*
// samples separately, then project the pixel onto their RGB segment.
kernel void fxMatteBenchTrimap(texture2d<half, access::read> src [[texture(0)]],
                               texture2d<half, access::write> dst [[texture(1)]],
                               texture2d<half, access::read> ref [[texture(2)]],
                               constant MatteBenchParams& p [[buffer(0)]],
                               uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    float4 base = float4(src.read(gid)), guide = float4(ref.read(gid));
    if (guide.a <= 1e-6f || base.a <= 1e-6f) { dst.write(half4(base), gid); return; }
    float key = saturate(mbLuma(mbColor(guide))), cut = p.a.y;
    float coverage = key >= 1.0f-cut ? 1.0f : 0.0f, confidence = 1.0f;
    float3 color = mbColor(base);
    if (key > cut && key < 1.0f-cut) {
        float4 fg = float4(0), bg = float4(0);
        int2 size = int2(src.get_width(), src.get_height());
        for (int j = -1; j <= 1; ++j) {
            for (int i = -1; i <= 1; ++i) {
                if (i == 0 && j == 0) continue;
                float2 dir = normalize(float2(i, j));
                int2 prior = int2(0);
                for (int k = 1; k <= 4; ++k) {
                    int2 offset = int2(round(dir * max(1.0f, p.a.x * float(k*k) / 16.0f)));
                    if (all(offset == prior)) continue;
                    prior = offset;
                    int2 q = int2(gid) + offset;
                    if (any(q < 0) || any(q >= size)) break;
                    float4 g = float4(ref.read(uint2(q)));
                    if (g.a < 0.95f) continue;
                    float label = mbLuma(mbColor(g));
                    if (label > cut && label < 1.0f-cut) continue;
                    float4 tap = float4(src.read(uint2(q)));
                    if (tap.a <= 1e-6f) continue;
                    float weight = 1.0f / (1.0f + length(float2(offset)));
                    if (label <= cut) bg += tap * weight;
                    else fg += tap * weight;
                    break;
                }
            }
        }
        coverage = key;
        confidence = 0.0f;
        if (fg.a > 1e-6f && bg.a > 1e-6f) {
            float3 back = mbColor(bg), line = mbColor(fg) - back;
            float length2 = dot(line, line);
            float t = saturate(dot(color-back, line) / max(length2, 1e-6f));
            float3 residual = color - (back + t*line);
            confidence = smoothstep(0.0004f, 0.01f, length2) /
                         (1.0f + dot(residual, residual) * 120.0f);
            coverage = mix(key, t, confidence);
            // At low coverage a direct division would amplify plate noise.
            float3 recovered = mbColor(fg) + residual / max(t, 0.15f);
            color = mix(color, clamp(recovered, float3(0), max(float3(1), max(color, mbColor(fg)))),
                        p.a.z * confidence);
        }
    }
    float4 result = float4(color*coverage, coverage);
    if (p.i.x != 0u) result = mbGray(p.i.x == 1u ? coverage : confidence);
    dst.write(mbMix(base, result * base.a, p.d.w * guide.a), gid);
}

// Screen C = B + (1-B)L. Treat the three channels independently because
// a white backing in one channel says nothing about the other two.
kernel void fxMatteBenchPeel(texture2d<half, access::read> src [[texture(0)]],
                             texture2d<half, access::write> dst [[texture(1)]],
                             texture2d<half, access::read> ref [[texture(2)]],
                             constant MatteBenchParams& p [[buffer(0)]],
                             uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    float4 base = float4(src.read(gid)), guide = float4(ref.read(gid));
    if (guide.a <= 1e-6f || base.a <= 1e-6f) { dst.write(half4(base), gid); return; }
    float3 back = mbColor(guide);
    float3 gain = p.i.x == 0u ? max(1.0f - back, 0.0f) : float3(1);
    float3 difference = max(mbColor(base) - back, 0.0f);
    float peak = max(difference.x, max(difference.y, difference.z));
    float gate = p.a.y > 0 ? smoothstep(p.a.y, 2.0f*p.a.y, peak) : 1.0f;
    float3 light = gate * difference / max(gain, p.a.x);
    if (p.i.x == 0u) light = select(light, float3(0), gain <= 0.0f);
    float a = p.i.y == 0u ? saturate(max(light.x, max(light.y, light.z))) : 1.0f;
    float4 result = float4(p.i.y == 2u ? saturate(gain) : light, a);
    dst.write(mbMix(base, result * base.a, p.d.w * guide.a), gid);
}

// Fringe over core must reproduce the incoming alpha and associated color.
// Subtracting the core alone would count the background twice.
kernel void fxMatteBenchSplit(texture2d<half, access::sample> src [[texture(0)]],
                              texture2d<half, access::write> dst [[texture(1)]],
                              constant MatteBenchParams& p [[buffer(0)]],
                              uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    float2 xy = float2(gid) + 0.5f;
    float4 base = float4(src.sample(mbEdge, xy));
    float low = base.a;
    if (p.a.x > 0 && low > p.a.y) {
        for (int j = -1; j <= 1; ++j) {
            for (int i = -1; i <= 1; ++i) {
                if (i == 0 && j == 0) continue;
                float2 step = normalize(float2(i,j))*p.a.x;
                low = min(low, float(src.sample(mbZero, xy+step).a));
                low = min(low, float(src.sample(mbZero, xy+0.5f*step).a));
            }
        }
    }
    float core = min(base.a, saturate((low - p.a.y) / (1.0f - p.a.y)));
    float fringe = saturate((base.a-core) / max(1e-6f, 1.0f-core));
    float a = (p.i.x & 1u) == 0u ? fringe : core;
    float4 result = p.i.x > 1u ? mbGray(a) : float4(mbColor(base)*a, a);
    dst.write(mbMix(base, result, p.d.w), gid);
}

static inline float4 mbCubic(float t) {
    float u = 1.0f - t;
    return float4(-0.5f*t*u*u, 1.0f-2.5f*t*t+1.5f*t*t*t,
                  1.0f-2.5f*u*u+1.5f*u*u*u, -0.5f*u*t*t);
}

kernel void fxMatteBenchRegister(texture2d<half, access::sample> src [[texture(0)]],
                                 texture2d<half, access::write> dst [[texture(1)]],
                                 constant MatteBenchParams& p [[buffer(0)]],
                                 uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    float2 xy = float2(gid)+0.5f, sampleAt = xy-p.a.xy;
    float4 base = float4(src.sample(mbZero, xy));
    float4 shifted = float4(src.sample(mbZero, sampleAt));
    float a = shifted.a;
    if (p.i.x == 1u) {
        float2 corner = floor(sampleAt-0.5f)+0.5f;
        float2 t = sampleAt-corner;
        float4 wx = mbCubic(t.x), wy = mbCubic(t.y);
        float sum = 0;
        for (int j = 0; j < 4; ++j) {
            for (int i = 0; i < 4; ++i) {
                float2 tap = corner+float2(i-1,j-1);
                sum += wx[i]*wy[j]*float(src.sample(mbZero,tap).a);
            }
        }
        // A cubic undershoot must not create an unsupported colored outline.
        a = shifted.a > 0.0f ? saturate(sum) : 0.0f;
    }
    float3 color = base.a > 1e-6f ? mbColor(base) : mbColor(shifted);
    float4 result = float4(color*a, a);
    if (p.i.y != 0u) {
        float change = a-base.a;
        result = float4(max(-change,0.0f), max(change,0.0f), 0.0f, 1.0f);
    }
    dst.write(mbMix(base, result, p.d.w), gid);
}

// A seed stores its relative subpixel contour location in RG. Match the
// invalid-cell sentinel used by fxSpatialContourJump in SpatialTransitions.
kernel void fxMatteBenchSeeds(texture2d<half, access::read> src [[texture(0)]],
                              texture2d<half, access::write> dst [[texture(1)]],
                              constant MatteBenchParams& p [[buffer(0)]],
                              uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    int2 size = int2(src.get_width(), src.get_height());
    float a = float(src.read(gid).a);
    float2 nearest = float2(30000.0f);
    float closest = 2.0f;
    for (int k = 0; k < 4; ++k) {
        int2 delta = k < 2 ? int2(k*2-1,0) : int2(0,k*2-5);
        int2 q = int2(gid)+delta;
        if (any(q < 0) || any(q >= size)) continue;
        float b = float(src.read(uint2(q)).a);
        if ((a >= p.a.y) == (b >= p.a.y)) continue;
        float fraction = saturate((p.a.y-a)/(b-a));
        if (fraction < closest) {
            closest = fraction;
            nearest = float2(delta)*fraction;
        }
    }
    dst.write(half4(half2(nearest), 0.0h, 0.0h), gid);
}

kernel void fxMatteBenchDistance(texture2d<half, access::read> src [[texture(0)]],
                                 texture2d<half, access::write> dst [[texture(1)]],
                                 texture2d<half, access::read> field [[texture(2)]],
                                 constant MatteBenchParams& p [[buffer(0)]],
                                 uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    float4 base = float4(src.read(gid)), seed = float4(field.read(gid));
    float r = seed.r > 16000.0f ? 1.0f : saturate(length(seed.rg) / p.a.x);
    float d = base.a < p.a.y ? -r : r;
    float value = p.i.y == 1u ? d : (p.i.y == 2u ? -d : 0.5f+0.5f*d);
    dst.write(mbMix(base, mbGray(value), p.d.w), gid);
}
