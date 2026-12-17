#include <metal_stdlib>
using namespace metal;

struct OpticalBenchParams { float4 a; float4 b; float4 c; float4 d; uint4 i; };
constexpr sampler benchLinear(coord::pixel, address::clamp_to_zero, filter::linear);

// Keep the incoming coverage. A missing sample falls back to the artwork
// under the current pixel instead of introducing a dark fringe.
static inline float3 benchTransmit(float4 host, float4 ray) {
    float scale = max(host.a, ray.a);
    return host.rgb * (1.f - ray.a / scale) + ray.rgb * (host.a / scale);
}

static inline half4 benchMix(float4 host, float3 color, float amount) {
    return half4(half3(clamp(mix(host.rgb, color, saturate(amount)), -65504.f, 65504.f)), half(host.a));
}

static inline bool benchOutside(float2 xy, float4 frame) {
    return any(xy < frame.xy) || any(xy >= frame.xy + frame.zw);
}

static inline float2 benchLimit(float2 xy, float4 frame) {
    return clamp(xy, frame.xy + 0.5f, frame.xy + frame.zw - 0.5f);
}

// Rectilinear input x/f = tan(longitude). The Panini transform scales both
// axes by A = (1+d)/(1+d*sec(longitude)). Invert x via the half angle,
// then independently undo the artist's vertical compression.
kernel void fxOpticalBenchPanini(texture2d<half, access::sample> src [[texture(0)]],
                                 texture2d<half, access::write> dst [[texture(1)]],
                                 constant OpticalBenchParams& p [[buffer(0)]],
                                 uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    float4 host = float4(src.read(gid));
    if (host.a <= 0.f) { dst.write(half4(0), gid); return; }
    float2 xy = float2(gid) + 0.5f;
    if (benchOutside(xy, p.c)) { dst.write(half4(host), gid); return; }
    float2 point = (xy - p.d.xy) * p.a.y;
    float x = point.x * p.a.z, d = p.a.x;
    float t = x / (1.f + sqrt(max(0.f, 1.f - x*x * (d - 1.f)/(d + 1.f))));
    float u = 2.f * t / max(0.0001f, 1.f - t*t);
    float secant = sqrt(1.f + u*u);
    float gain = (1.f + d) / (1.f + d * secant);
    float vertical = mix(gain, 1.f, p.a.w);
    float2 at = float2(u / p.a.z, point.y / vertical) + p.d.xy;
    // The inverse footprint stretches along the horizontal derivative,
    // including the cross-axis term on lines far from the horizon.
    float dx = p.a.y * (1.f + d) / ((1.f + d / secant) * gain * gain);
    float dy = (at.y - p.d.y) * (1.f - p.a.w) * gain / vertical;
    dy *= d * u * p.a.z * dx / (secant * (1.f + d * secant));
    float2 slope = float2(dx, dy);
    float support = dot(slope, slope);
    float4 ray = float4(src.sample(benchLinear, benchLimit(at, p.c)));
    if (support > 1.f) {
        float2 step = slope * sqrt(1.f - 1.f / support) * 0.2f;
        for (int i = 1; i <= 2; ++i) {
            ray += float4(src.sample(benchLinear, benchLimit(at + float(i) * step, p.c)));
            ray += float4(src.sample(benchLinear, benchLimit(at - float(i) * step, p.c)));
        }
        ray *= 0.2f;
    }
    dst.write(benchMix(host, benchTransmit(host, ray), p.d.w), gid);
}

kernel void fxOpticalBenchStereo(texture2d<half, access::sample> src [[texture(0)]],
                                 texture2d<half, access::write> dst [[texture(1)]],
                                 constant OpticalBenchParams& p [[buffer(0)]],
                                 uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    float4 host = float4(src.read(gid));
    if (host.a <= 0.f) { dst.write(half4(0), gid); return; }
    float2 xy = float2(gid) + 0.5f;
    if (benchOutside(xy, p.c)) { dst.write(half4(host), gid); return; }
    float2 fit = p.i.x == 0u ? float2(0.5f, 1.f) : float2(1.f, 0.5f);
    float2 size = p.c.zw * fit;
    float2 gap = p.c.zw - size;
    float4 leftFrame = float4(p.c.xy + (p.i.y == 0u ? float2(0.f) : gap), size);
    float4 rightFrame = float4(p.c.xy + (p.i.y == 0u ? gap : float2(0.f)), size);
    float2 local = xy - p.c.xy;
    // Offset in decoded pixels, not in half-sized packed coordinates.
    // Clamp to each eye independently to prevent leakage across the seam.
    float2 l = benchLimit(leftFrame.xy + (local - p.a.xy) * fit, leftFrame);
    float2 r = benchLimit(rightFrame.xy + (local + p.a.xy) * fit, rightFrame);
    // If an odd packed dimension straddles a texel, exclude that texel
    // from both eyes. The two filters must never read one another's edge.
    uint axis = p.i.x == 0u ? 0u : 1u;
    float seam = p.c[axis] + size[axis];
    if (size[axis] >= 2.f) {
        float low = floor(seam) - 0.5f, high = ceil(seam) + 0.5f;
        l[axis] = p.i.y == 0u ? min(l[axis], low) : max(l[axis], high);
        r[axis] = p.i.y == 0u ? max(r[axis], high) : min(r[axis], low);
    }
    float3 left = benchTransmit(host, float4(src.sample(benchLinear, l)));
    float3 right = benchTransmit(host, float4(src.sample(benchLinear, r)));
    float red = mix(left.r, dot(left.gb, float2(0.7f, 0.3f)), p.a.z);
    dst.write(benchMix(host, float3(red, right.gb), p.d.w), gid);
}

// Four rotations of each pupil point. Its projected samples are stratified
// on both axes, including at line focus where the ellipse collapses.
constant float2 benchQuarterPupil[7] = {
    float2(0.197644f, 0.140715f), float2(0.498319f, 0.255249f),
    float2(0.084250f, 0.796019f), float2(0.028054f, 0.434874f),
    float2(0.710579f, 0.564569f), float2(0.903034f, 0.313777f),
    float2(0.373527f, 0.634705f)
};

kernel void fxOpticalBenchAstigmatism(texture2d<half, access::sample> src [[texture(0)]],
                                      texture2d<half, access::write> dst [[texture(1)]],
                                      texture2d<half, access::sample> smoothPlate [[texture(2)]],
                                      constant OpticalBenchParams& p [[buffer(0)]],
                                      uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    float4 host = float4(src.read(gid));
    if (host.a <= 0.f) { dst.write(half4(0), gid); return; }
    float2 xy = float2(gid) + 0.5f;
    float2 delta = xy - p.d.xy;
    float r2 = dot(delta, delta);
    float field = saturate(r2 * p.a.z);
    if (field * max(p.a.x, p.a.y) < 0.005f) { dst.write(half4(host), gid); return; }
    float2 axis = delta * rsqrt(r2);
    float2 radial = axis * (field * p.a.x);
    float2 tangent = float2(-axis.y, axis.x) * (field * p.a.y);
    float4 sum = 0.f;
    for (int i = 0; i < 7; ++i) {
        float2 a = benchQuarterPupil[i];
        float2 v = radial * a.x + tangent * a.y;
        float2 w = tangent * a.x - radial * a.y;
        sum += float4(smoothPlate.sample(benchLinear, xy + v));
        sum += float4(smoothPlate.sample(benchLinear, xy - v));
        sum += float4(smoothPlate.sample(benchLinear, xy + w));
        sum += float4(smoothPlate.sample(benchLinear, xy - w));
    }
    // Fade out the finite sampling prefilter near the optical axis.
    float strength = mix(1.f, smoothstep(0.f, 0.35f, field), smoothstep(0.05f, 0.6f, p.a.w));
    dst.write(benchMix(host, benchTransmit(host, sum / 28.f), p.d.w * strength), gid);
}

kernel void fxOpticalBenchBreathing(texture2d<half, access::sample> src [[texture(0)]],
                                    texture2d<half, access::write> dst [[texture(1)]],
                                    texture2d<half, access::sample> focused [[texture(2)]],
                                    constant OpticalBenchParams& p [[buffer(0)]],
                                    uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    float4 host = float4(src.read(gid));
    if (host.a <= 0.f) { dst.write(half4(0), gid); return; }
    float2 xy = float2(gid) + 0.5f;
    if (benchOutside(xy, p.c)) { dst.write(half4(host), gid); return; }
    float2 at = p.d.xy + (xy - p.d.xy) * p.a.x;
    float4 ray = float4(focused.sample(benchLinear, benchLimit(at, p.c)));
    dst.write(benchMix(host, benchTransmit(host, ray), p.d.w), gid);
}
