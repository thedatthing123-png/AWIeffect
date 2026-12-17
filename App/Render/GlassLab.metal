#include <metal_stdlib>
using namespace metal;

struct GlassLabParams { float4 a; float4 b; float4 c; float4 d; uint4 i; };
constexpr sampler glassLabPlate(coord::pixel, address::clamp_to_zero, filter::linear);

// Preserve the host matte, including thin ink. A displaced sample only
// replaces as much of the destination as its own coverage can support.
static inline float3 glassLabTransmit(float4 host, float4 ray) {
    float support = max(host.a, ray.a);
    return host.rgb * (1.f - ray.a / support) + ray.rgb * (host.a / support);
}

static inline half4 glassLabMix(float4 host, float3 rgb, float amount) {
    return half4(half3(clamp(mix(host.rgb, rgb, saturate(amount)), -65504.f, 65504.f)), half(host.a));
}

static inline float2 glassLabNormal(float2 axis) { return float2(-axis.y, axis.x); }

// A single quadratic path with continuous tangent. Growth reveals a fixed
// curve, so the already-fractured region does not slide as the tip advances.
kernel void fxGlassLabFissure(texture2d<half, access::sample> src [[texture(0)]],
                              texture2d<half, access::write> dst [[texture(1)]],
                              constant GlassLabParams& p [[buffer(0)]],
                              uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    float4 host = float4(src.read(gid));
    if (host.a <= 0) { dst.write(half4(0), gid); return; }
    float2 xy = float2(gid) + 0.5f;
    float2 axis = p.a.zw, normal = glassLabNormal(axis);
    float u = dot(xy - p.a.xy, axis) / p.b.x;
    if (u <= 0.f || u >= p.b.z) { dst.write(half4(host), gid); return; }
    float bend = 4.f * p.b.y;
    float derivative = bend * (1.f - 2.f * u);
    float factor = rsqrt(1.f + derivative * derivative);
    float distance = (dot(xy - p.a.xy, normal) - bend * p.b.x * u * (1.f - u)) * factor;
    float radius = max(0.5f, p.b.w);
    if (abs(distance) >= radius + 0.75f) { dst.write(half4(host), gid); return; }
    float fade = smoothstep(0.f, min(radius, p.b.x * 0.12f), min(u, p.b.z - u) * p.b.x);
    float stress = fade * (1.f - smoothstep(0.f, radius, abs(distance)));
    float2 tangent = (axis + derivative * normal) * factor;
    float2 offset = (glassLabNormal(tangent) * p.d.x + tangent * p.d.y) * stress;
    float3 a = glassLabTransmit(host, float4(src.sample(glassLabPlate, xy - offset)));
    float3 b = glassLabTransmit(host, float4(src.sample(glassLabPlate, xy + offset)));
    float3 rgb = mix(a, b, smoothstep(-0.65f, 0.65f, distance));
    float rim = 1.f - smoothstep(0.f, 1.25f, abs(distance));
    float shade = 1.f - smoothstep(0.f, 1.75f, abs(distance + 1.3f));
    float shine = p.d.z * stress;
    rgb = mix(rgb * (1.f - 0.55f * shade * shine), host.a * float3(0.83f, 0.94f, 1.f), rim * shine);
    dst.write(glassLabMix(host, rgb, p.d.w), gid);
}

// A Dove prism reverses the transverse coordinate in its rotating frame.
// R(a) * diag(1,-1) * R(-a) rotates the inverted image twice as fast as the mount.
kernel void fxGlassLabDove(texture2d<half, access::sample> src [[texture(0)]],
                           texture2d<half, access::write> dst [[texture(1)]],
                           constant GlassLabParams& p [[buffer(0)]],
                           uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    float4 host = float4(src.read(gid));
    if (host.a <= 0) { dst.write(half4(0), gid); return; }
    float2 xy = float2(gid) + 0.5f;
    float2 v = xy - p.d.xy, normal = glassLabNormal(p.a.xy);
    float2 local = float2(dot(v, p.a.xy), dot(v, normal));
    float2 q = abs(local) - p.a.zw;
    float cut = p.b.x * min(p.a.z, p.a.w);
    float border = max(max(q.x, q.y), (q.x + q.y + cut) * 0.70710678f);
    float feather = max(0.5f, p.b.y);
    if (border >= feather) { dst.write(half4(host), gid); return; }
    float2 at = xy - 2.f * local.y * normal;
    float3 rgb = glassLabTransmit(host, float4(src.sample(glassLabPlate, at)));
    dst.write(glassLabMix(host, rgb, p.d.w * (1.f - smoothstep(-feather, feather, border))), gid);
}

// Ordinary and extraordinary rays are parallel and differently polarized.
// The CPU evaluates the analyzer transmission separately for R, G and B.
kernel void fxGlassLabCalcite(texture2d<half, access::sample> src [[texture(0)]],
                              texture2d<half, access::write> dst [[texture(1)]],
                              constant GlassLabParams& p [[buffer(0)]],
                              uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    float4 host = float4(src.read(gid));
    if (host.a <= 0) { dst.write(half4(0), gid); return; }
    float2 at = float2(gid) + 0.5f - p.a.xy;
    float3 shifted = glassLabTransmit(host, float4(src.sample(glassLabPlate, at)));
    dst.write(glassLabMix(host, mix(host.rgb, shifted, p.b.xyz), p.d.w), gid);
}

static inline float3 glassLabEmission(float4 c, float threshold) {
    float luma = dot(c.rgb, float3(0.2126f, 0.7152f, 0.0722f));
    float excess = max(0.f, luma - threshold * c.a);
    return c.rgb * (excess / max(1.e-6f, luma));
}

// Extract light before resampling. Integrate the exact overlap of each
// contributing texel so a one-pixel lamp survives an animated radius change.
kernel void fxGlassLabEmitters(texture2d<half, access::read> src [[texture(0)]],
                               texture2d<half, access::write> dst [[texture(1)]],
                               constant GlassLabParams& p [[buffer(0)]],
                               uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    if (src.get_width() == dst.get_width() && src.get_height() == dst.get_height()) {
        dst.write(half4(half3(glassLabEmission(float4(src.read(gid)), p.a.y)), half(1)), gid);
        return;
    }
    float2 lo = float2(gid) / p.b.xy;
    float2 hi = (float2(gid) + 1.f) / p.b.xy;
    uint2 first = uint2(floor(lo));
    uint2 end = min(uint2(ceil(hi)), uint2(src.get_width(), src.get_height()));
    float3 light = 0.f;
    // The reduced texture is always at least a quarter of each source axis.
    for (uint y = first.y; y < end.y; ++y) {
        for (uint x = first.x; x < end.x; ++x) {
            float2 at = float2(x, y);
            float2 area = max(float2(0.f), min(hi, at + 1.f) - max(lo, at));
            light += glassLabEmission(float4(src.read(uint2(x, y))), p.a.y) * (area.x * area.y);
        }
    }
    dst.write(half4(half3(light * (p.b.x * p.b.y)), half(1)), gid);
}

// One octant, sampled at the midpoints of four equal arcs. Reflect and rotate
// to cover the full ring with equal weights and no time-dependent jitter.
constant float2 glassLabOctant[4] = {
    float2(0.99518473f, 0.09801714f), float2(0.95694034f, 0.29028468f),
    float2(0.88192126f, 0.47139674f), float2(0.77301045f, 0.63439328f)
};

kernel void fxGlassLabAxicon(texture2d<half, access::sample> src [[texture(0)]],
                             texture2d<half, access::write> dst [[texture(1)]],
                             texture2d<half, access::sample> emitters [[texture(2)]],
                             constant GlassLabParams& p [[buffer(0)]],
                             uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    float4 host = float4(src.read(gid));
    if (host.a <= 0) { dst.write(half4(0), gid); return; }
    float2 xy = float2(gid) + 0.5f;
    float3 halo = 0.f;
    for (int i = 0; i < 4; ++i) {
        float2 v = glassLabOctant[i] * p.a.x;
        for (int j = 0; j < 4; ++j) {
            halo += float3(emitters.sample(glassLabPlate, (xy + v) * p.b.xy).rgb);
            halo += float3(emitters.sample(glassLabPlate, (xy + float2(v.y, v.x)) * p.b.xy).rgb);
            v = glassLabNormal(v);
        }
    }
    float3 rgb = host.rgb + halo * (host.a * p.a.z * p.a.w / 32.f);
    dst.write(glassLabMix(host, rgb, p.d.w), gid);
}

// Third-order coma is quadratic in pupil radius. Six symmetric angles
// at each of four equal-area rings integrate its one-sided pupil footprint.
constant float2 glassLabPupil[6] = {
    float2(1.f, 0.f), float2(0.5f, 0.8660254f), float2(-0.5f, 0.8660254f),
    float2(-1.f, 0.f), float2(-0.5f, -0.8660254f), float2(0.5f, -0.8660254f)
};

kernel void fxGlassLabComa(texture2d<half, access::sample> src [[texture(0)]],
                           texture2d<half, access::write> dst [[texture(1)]],
                           texture2d<half, access::sample> smoothPlate [[texture(2)]],
                           constant GlassLabParams& p [[buffer(0)]],
                           uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    float4 host = float4(src.read(gid));
    if (host.a <= 0) { dst.write(half4(0), gid); return; }
    float2 xy = float2(gid) + 0.5f;
    float2 field = (xy - p.d.xy) / max(1.f, 0.5f * length(p.c.zw));
    float distance = length(field);
    if (distance < 1.e-5f) { dst.write(half4(host), gid); return; }
    float2 tail = field * (p.a.x / (3.f * max(1.f, distance)));
    float2 side = glassLabNormal(tail);
    float4 rays = 0.f;
    for (int ring = 0; ring < 4; ++ring) {
        float r2 = (float(ring) + 0.5f) * 0.25f;
        for (int j = 0; j < 6; ++j) {
            float2 a = glassLabPupil[j];
            float2 offset = r2 * ((2.f + a.x) * tail + a.y * side);
            rays += float4(smoothPlate.sample(glassLabPlate, xy - offset));
        }
    }
    float3 rgb = glassLabTransmit(host, rays / 24.f);
    dst.write(glassLabMix(host, rgb, p.d.w * smoothstep(0.f, 0.32f, distance)), gid);
}
