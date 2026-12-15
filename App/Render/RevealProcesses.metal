#include <metal_stdlib>
using namespace metal;

struct EffectParams { float4 a; float4 b; float4 c; float4 d; uint4 i; };

static inline float impactHash(float v) {
    float h = fract(v * 0.1031f);
    h *= h + 33.33f;
    return fract(h * (h + h));
}

kernel void fxImpactGlass(texture2d<half, access::sample> src [[texture(0)]],
                          texture2d<half, access::write> dst [[texture(1)]],
                          constant EffectParams& p [[buffer(0)]], uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    if (p.d.x >= 1) { dst.write(half4(0), gid); return; }
    constexpr sampler s(coord::pixel, address::clamp_to_zero, filter::linear);
    float2 xy = float2(gid) + 0.5f;
    float2 v = xy - p.c.xy - p.c.zw * p.a.xy;
    float radius = length(v);
    float extent = max(1.0f, length(max(abs(p.a.xy), abs(1.0f - p.a.xy)) * p.c.zw));
    float seed = p.b.z;
    float turns = atan2(v.y, v.x + 0.00001f) * 0.159154943f;
    float count = max(4.0f, p.a.z);
    float sector = fract(turns + impactHash(seed + 8.0f)) * count;
    // Periodic distortion keeps both sides of the polar seam coincident.
    sector += 0.23f * sin(turns * 18.849556f + seed) + 0.13f * sin(turns * 43.982297f);
    sector = fract(sector / count) * count;
    float spoke = floor(sector);
    float band = radius / extent * p.a.w + 0.62f * impactHash(spoke + seed)
               + (fract(sector) - 0.5f) * (impactHash(spoke + seed + 77.0f) - 0.5f);
    float id = spoke + 53.0f * floor(band) + 7.0f * seed;
    float random = impactHash(id);
    float lead = p.d.x * 1.62f - radius / extent - 0.24f * random;
    if (lead <= 0) { dst.write(src.sample(s, xy), gid); return; }
    if (lead >= 0.36f) { dst.write(half4(0), gid); return; }
    float opening = smoothstep(0.07f, 0.36f, lead);
    float crack = smoothstep(0.0f, 0.055f, lead);
    float2 radial = v / max(1.0f, radius);
    float2 side = float2(-radial.y, radial.x);
    float2 move = (radial + side * (random - 0.5f)) * p.b.x * (opening + 0.06f * crack);
    float4 color = float4(src.sample(s, xy - move));
    float line = min(abs(fract(sector + 0.5f) - 0.5f) * radius * 6.2831853f / count,
                     abs(fract(band + 0.5f) - 0.5f) * extent / max(2.0f, p.a.w));
    float gloss = (1.0f - smoothstep(0.2f, 1.35f, line)) * p.b.y * crack;
    color.rgb = mix(color.rgb, float3(color.a), gloss * (0.35f + 0.65f * random));
    dst.write(half4(color * (1.0f - opening)), gid);
}

kernel void fxInkPull(texture2d<half, access::sample> src [[texture(0)]],
                      texture2d<half, access::write> dst [[texture(1)]],
                      constant EffectParams& p [[buffer(0)]], uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    if (p.d.x >= 1) { dst.write(half4(0), gid); return; }
    constexpr sampler s(coord::pixel, address::clamp_to_zero, filter::linear);
    float2 xy = float2(gid) + 0.5f;
    float2 axis = p.a.xy;
    float span = max(1.0f, dot(abs(axis), p.c.zw));
    float x = dot(xy - p.c.xy - p.c.zw * 0.5f, axis) / span + 0.5f;
    float width = max(p.a.z, 0.001f);
    float u = (p.d.x * (1.0f + width * 1.5f) - x) / width;
    if (u <= 0) { dst.write(src.sample(s, xy), gid); return; }
    if (u >= 1.5f) { dst.write(half4(0), gid); return; }
    float4 paper = float4(src.sample(s, xy));
    float ink = saturate(paper.a - dot(paper.rgb, float3(0.2126f, 0.7152f, 0.0722f)));
    float t = saturate(u - 0.5f * p.b.x * ink);
    float pull = smoothstep(0.0f, 0.45f, t) * pow(max(0.0f, 1.0f - smoothstep(0.45f, 1.0f, t)), p.b.z);
    float2 q = xy - axis * p.a.w * pull;
    float2 shift = axis * p.b.y * pull;
    float4 c = float4(src.sample(s, q));
    float4 r = float4(src.sample(s, q + shift));
    float4 b = float4(src.sample(s, q - shift));
    c.r = r.a > 0.0001f ? r.r * c.a / r.a : c.r;
    c.b = b.a > 0.0001f ? b.b * c.a / b.a : c.b;
    dst.write(half4(c * (1.0f - smoothstep(0.52f, 1.0f, t))), gid);
}

static inline float fogDepth(texture2d<half, access::sample> map, float2 xy, constant EffectParams& p) {
    constexpr sampler s(coord::pixel, address::clamp_to_edge, filter::linear);
    float slope = saturate((xy.y - p.d.y) / max(1.0f, p.d.w));
    if (p.i.y != 0u) {
        float4 m = float4(map.sample(s, xy));
        // A partially covered guide falls back to the slope outside the matte.
        slope = saturate(dot(m.rgb, float3(0.2126f, 0.7152f, 0.0722f)) + slope * (1.0f - m.a));
    }
    return p.i.x != 0u ? 1.0f - slope : slope;
}

kernel void fxFogBank(texture2d<half, access::read> src [[texture(0)]],
                      texture2d<half, access::write> dst [[texture(1)]],
                      texture2d<half, access::sample> map [[texture(2)]],
                      constant EffectParams& p [[buffer(0)]], uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    if (p.a.x >= 1.0f) { dst.write(half4(0), gid); return; }
    float4 color = float4(src.read(gid));
    float2 xy = float2(gid) + 0.5f;
    float z = fogDepth(map, xy, p);
    float phase = (p.a.x * (1.0f + p.a.y) - z) / p.a.y;
    if (phase <= 0 || color.a <= 0) { dst.write(half4(color), gid); return; }
    if (phase >= 1) { dst.write(half4(0), gid); return; }
    float2 axis = as_type<float2>(p.i.zw);
    float2 uv = (xy - p.d.xy) / max(p.d.zw, float2(1)) - 0.5f;
    float light = saturate(0.5f + dot(axis, uv));
    // March toward the light. Nearer surfaces cut off the warm scattering lobe.
    if (p.i.y != 0u && p.a.w > 0) {
        float blocked = 0;
        for (int i = 1; i <= 8; ++i) {
            float t = float(i) * 0.125f;
            float sampleZ = fogDepth(map, xy + axis * p.a.w * t * t, p);
            blocked = max(blocked, smoothstep(0.015f, 0.18f, sampleZ - z) * (1.0f - t * 0.65f));
        }
        light *= 1.0f - blocked;
    }
    float4 air = mix(p.b, p.c, light);
    float extinction = 1.0f - exp(-4.0f * phase * p.a.z);
    color.rgb = mix(color.rgb, air.rgb * color.a, extinction * air.a);
    dst.write(half4(color * (1.0f - smoothstep(0.38f, 1.0f, phase))), gid);
}
