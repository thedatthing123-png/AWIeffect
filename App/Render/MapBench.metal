#include <metal_stdlib>
using namespace metal;

struct MapBenchParams { float4 a, b, c, d; uint4 i; };
constexpr sampler mapBenchLinear(coord::pixel, address::clamp_to_edge, filter::linear);

static inline float3 mapBenchStraight(float4 c) {
    return c.a > 1e-6f ? c.rgb / c.a : float3(0.0f);
}

static inline float mapBenchLuma(float3 c) {
    return dot(c, float3(0.2126f, 0.7152f, 0.0722f));
}

static inline half4 mapBenchMix(float4 base, float4 other, float weight) {
    float4 c = mix(base, other, saturate(weight));
    return c.a > 0.0f ? half4(clamp(c, -65504.0f, 65504.0f)) : half4(0);
}

// Absolute backward mapping. The frame is the unpadded layer, including
// any fractional origin left by earlier growth or preview resolution.
static inline float2 mapBenchPoint(float4 guide, float2 here, constant MapBenchParams& p) {
    float2 uv = mapBenchStraight(guide).rg;
    if (p.i.x == 0u) uv.y = 1.0f - uv.y;
    float2 size = max(p.c.zw, 1.0f);
    float inset = p.i.y == 1u ? 0.5f : 0.0f;
    return mix(here, p.c.xy + inset + uv * (size - 2.0f * inset), p.a.x);
}

// Use the coherent side at a UV seam. Across a cut the central difference
// would integrate a long stripe of unrelated image into one output pixel.
static inline float2 mapBenchAxis(texture2d<half, access::read> ref, uint2 gid, uint2 dir,
                                  float2 center, constant MapBenchParams& p) {
    uint2 extent = uint2(ref.get_width(), ref.get_height());
    float4 lo = all(gid >= dir) ? float4(ref.read(gid - dir)) : float4(0);
    float4 hi = all(gid + dir < extent) ? float4(ref.read(gid + dir)) : float4(0);
    float2 here = float2(gid) + 0.5f;
    float2 a = center - mapBenchPoint(lo, here - float2(dir), p);
    float2 b = mapBenchPoint(hi, here + float2(dir), p) - center;
    if (lo.a <= 1e-6f) return hi.a <= 1e-6f ? float2(0) : b;
    if (hi.a <= 1e-6f) return a;
    float aa = dot(a, a), bb = dot(b, b);
    if (dot(a - b, a - b) > max(1.0f, min(aa, bb))) return aa < bb ? a : b;
    return 0.5f * (a + b);
}

static inline float4 mapBenchSample(texture2d<half, access::sample> src, float2 q,
                                    constant MapBenchParams& p) {
    float2 upper = p.c.xy + max(p.c.zw, 1.0f);
    if (p.i.z == 1u && (any(q < p.c.xy) || any(q > upper))) return float4(0);
    return float4(src.sample(mapBenchLinear, clamp(q, p.c.xy + 0.5f, upper - 0.5f)));
}

kernel void fxMapBenchCoordinates(texture2d<half, access::sample> src [[texture(0)]],
                                   texture2d<half, access::write> dst [[texture(1)]],
                                   texture2d<half, access::read> ref [[texture(2)]],
                                   constant MapBenchParams& p [[buffer(0)]],
                                   uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    float4 base = float4(src.read(gid)), guide = float4(ref.read(gid));
    if (guide.a <= 1e-6f) { dst.write(half4(base), gid); return; }
    float2 pt = mapBenchPoint(guide, float2(gid) + 0.5f, p);
    float2 dx = float2(0), dy = float2(0);
    int nx = 1, ny = 1;
    if (p.i.w != 0u) {
        dx = mapBenchAxis(ref, gid, uint2(1, 0), pt, p);
        dy = mapBenchAxis(ref, gid, uint2(0, 1), pt, p);
        float cap = p.i.w == 2u ? 4.0f : 2.0f;
        nx = int(clamp(ceil(length(dx) - 0.125f), 1.0f, cap));
        ny = int(clamp(ceil(length(dy) - 0.125f), 1.0f, cap));
    }
    float4 sum = float4(0);
    for (int j = 0; j < ny; ++j) {
        float2 row = pt + dy * ((float(j) + 0.5f) / float(ny) - 0.5f);
        for (int i = 0; i < nx; ++i) {
            float2 q = row + dx * ((float(i) + 0.5f) / float(nx) - 0.5f);
            sum += mapBenchSample(src, q, p);
        }
    }
    dst.write(mapBenchMix(base, sum / float(nx * ny), p.d.w * guide.a), gid);
}

static inline float mapBenchRoute(uint route, float original, float4 a, float4 b) {
    if (route == 0u) return original;
    if (route == 11u) return 0.0f;
    if (route == 12u) return 1.0f;
    float4 plate = route > 5u ? a : b;
    uint ch = (route - 1u) % 5u;
    if (ch == 4u) return plate.a;
    return ch == 3u ? mapBenchLuma(plate.rgb) : plate[ch];
}

kernel void fxMapBenchSplice(texture2d<half, access::read> src [[texture(0)]],
                             texture2d<half, access::write> dst [[texture(1)]],
                             texture2d<half, access::read> ref [[texture(2)]],
                             constant MapBenchParams& p [[buffer(0)]],
                             uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    float4 base = float4(src.read(gid)), donor = float4(ref.read(gid));
    float4 a = float4(mapBenchStraight(base), base.a), b = float4(mapBenchStraight(donor), donor.a);
    float3 rgb = float3(mapBenchRoute(p.i.x, a.r, a, b), mapBenchRoute(p.i.y, a.g, a, b),
                        mapBenchRoute(p.i.z, a.b, a, b));
    float weight = p.d.w * (p.i.w == 1u ? 1.0f : donor.a);
    dst.write(mapBenchMix(base, float4(rgb * base.a, base.a), weight), gid);
}

// Divide the blurred premultiplied signal by its own blurred support.
// A flat swatch remains flat all the way to the edge of a cutout.
kernel void fxMapBenchGraft(texture2d<half, access::read> src [[texture(0)]],
                            texture2d<half, access::write> dst [[texture(1)]],
                            texture2d<half, access::read> ref [[texture(2)]],
                            texture2d<half, access::read> lowRef [[texture(3)]],
                            texture2d<half, access::read> lowSrc [[texture(4)]],
                            constant MapBenchParams& p [[buffer(0)]],
                            uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    float4 base = float4(src.read(gid)), donor = float4(ref.read(gid));
    if (base.a <= 1e-6f || donor.a <= 1e-6f) { dst.write(half4(base), gid); return; }
    float3 host = mapBenchStraight(base);
    float3 donorBand = mapBenchStraight(donor) - mapBenchStraight(float4(lowRef.read(gid)));
    float3 delta = p.a.x * donorBand;
    if (p.a.y > 0.0f) delta -= p.a.y * (host - mapBenchStraight(float4(lowSrc.read(gid))));
    float3 luma = float3(mapBenchLuma(delta));
    if (p.i.x == 0u) delta = luma;
    if (p.i.x == 2u) delta -= luma;
    // Limit all three channels by one factor to preserve the band hue.
    float peak = max(abs(delta.r), max(abs(delta.g), abs(delta.b)));
    delta *= min(1.0f, p.a.z / max(1e-6f, peak));
    float3 rgb = clamp(host + delta, min(host, 0.0f), max(host, 1.0f));
    dst.write(mapBenchMix(base, float4(rgb * base.a, base.a), p.d.w * donor.a), gid);
}

static inline float mapBenchRange(float3 rgb, uint channel, float4 split) {
    float x = saturate(channel == 0u ? mapBenchLuma(rgb) : rgb[channel - 1u]);
    // Equal handles give a hard cutoff and include the endpoint. Avoid
    // smoothstep(a,a,x), which is undefined even when the value is zero.
    float lo = split.x == split.y ? float(x >= split.x) : smoothstep(split.x, split.y, x);
    float hi = split.z == split.w ? float(x <= split.w) : 1.0f - smoothstep(split.z, split.w, x);
    return lo * hi;
}

kernel void fxMapBenchRanges(texture2d<half, access::read> src [[texture(0)]],
                             texture2d<half, access::write> dst [[texture(1)]],
                             texture2d<half, access::read> ref [[texture(2)]],
                             constant MapBenchParams& p [[buffer(0)]],
                             uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    float4 base = float4(src.read(gid)), guide = float4(ref.read(gid));
    float overlap = mapBenchRange(mapBenchStraight(base), p.i.x, p.a)
                  * mapBenchRange(mapBenchStraight(guide), p.i.y, p.b);
    float4 result = base * (p.i.z == 1u ? 1.0f - overlap : overlap);
    if (p.i.z == 2u) result = float4(float3(overlap), 1.0f) * base.a;
    dst.write(mapBenchMix(base, result, p.d.w * guide.a), gid);
}
