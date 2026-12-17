#include <metal_stdlib>
using namespace metal;

struct TransitionBenchParams { float4 a; float4 b; float4 c; float4 d; uint4 i; };
constexpr sampler benchPlate(coord::pixel, address::clamp_to_zero, filter::linear);

static inline half4 benchOutput(float4 premul) {
    if (premul.a <= 0.0f) return half4(0.0h);
    return half4(half3(clamp(premul.rgb, -65504.0f, 65504.0f)), half(saturate(premul.a)));
}

// A virtual plane in reciprocal depth. Different strips of the image leave
// focus at different positions of the focus ring. The aperture integrates
// premultiplied color AND coverage, so isolated lettering can defocus freely.
kernel void fxBenchFocusHandoff(texture2d<half, access::sample> src [[texture(0)]],
                                texture2d<half, access::write> dst [[texture(1)]],
                                texture2d<half, access::sample> soft [[texture(2)]],
                                constant TransitionBenchParams& p [[buffer(0)]],
                                uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    float2 pixel = float2(gid) + 0.5f;
    float2 relative = pixel - p.d.xy;
    float onset = (1.0f - p.a.z) * saturate(0.5f + p.a.y * dot(relative, p.b.xy) / p.b.z);
    float phase = saturate((p.a.x - onset) / p.a.z);
    if (phase >= 1.0f) { dst.write(half4(0), gid); return; }
    float2 pos = p.d.xy + relative / (1.0f + p.a.x * p.b.w);
    float4 image = float4(src.sample(benchPlate, pos));
    float radius = p.a.w * phase;
    if (radius > 0.001f) {
        // Equal-area pupil samples using a golden-angle recurrence. No per-
        // frame jitter, varying tap count or trigonometry inside this loop.
        float2 ray = float2(1.0f, 0.0f);
        float4 disk = 0.0f;
        float2 aperture = float2(radius / p.d.z, radius);
        for (int i = 0; i < 32; ++i) {
            float2 offset = aperture * ray * sqrt((float(i) + 0.5f) / 32.0f);
            disk += float4(soft.sample(benchPlate, pos + offset));
            ray = float2(-0.73736888f * ray.x - 0.67549029f * ray.y,
                          0.67549029f * ray.x - 0.73736888f * ray.y);
        }
        image = mix(image, disk / 32.0f, smoothstep(0.0f, max(0.8f, 2.0f * p.d.w), radius));
    }
    dst.write(benchOutput(image * (1.0f - smoothstep(0.0f, 1.0f, phase))), gid);
}

// One gate, one moving image. Space vacated by the film is transparent.
// The optional short exposure prefilter integrates along film travel only.
kernel void fxBenchFilmPulldown(texture2d<half, access::sample> src [[texture(0)]],
                                texture2d<half, access::write> dst [[texture(1)]],
                                constant TransitionBenchParams& p [[buffer(0)]],
                                constant float4* taps [[buffer(1)]],
                                uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    float2 pixel = float2(gid) + 0.5f;
    float4 image = 0.0f;
    if (p.i.y != 0) {
        float2 axis = p.b.xy * p.a.z * smoothstep(1.0f, 2.0f, p.a.z);
        for (int i = 0; i < 12; ++i) {
            float t = (float(i) + 0.5f) / 12.0f - 0.5f;
            image += float4(src.sample(benchPlate, pixel + axis * t));
        }
        dst.write(benchOutput(image / 12.0f), gid);
        return;
    }
    for (uint i = 0; i < p.i.x; ++i) {
        float4 pose = taps[i];
        float2 point = pixel - p.d.xy - pose.xy;
        float2 source = float2(pose.z * point.x + pose.w * point.y,
                               pose.z * point.y - pose.w * point.x) + p.d.xy;
        image += float4(src.sample(benchPlate, source));
    }
    // Let existing padded detail settle into the gate before it moves.
    float2 edge = min(pixel - p.c.xy, p.c.xy + p.c.zw - pixel);
    float clip = saturate(min(edge.x, edge.y) + 0.5f);
    float gate = mix(1.0f, clip, smoothstep(0.0f, 0.16f, p.a.y));
    gate *= 1.0f - smoothstep(0.92f, 1.0f, p.a.y);
    dst.write(benchOutput(image * (gate / float(p.i.x))), gid);
}

// Treat straight display RGB as three print transmittances. Optical density
// is proportional to dye concentration. A small black floor keeps log(0)
// finite. The clear base also contributes to the denominator on white stock.
kernel void fxBenchDyeWashout(texture2d<half, access::read> src [[texture(0)]],
                              texture2d<half, access::write> dst [[texture(1)]],
                              constant TransitionBenchParams& p [[buffer(0)]],
                              uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    float4 base = float4(src.read(gid));
    if (base.a <= 0.0f) { dst.write(half4(0), gid); return; }
    float3 original = base.rgb / base.a;
    float3 color = saturate(original);
    float3 density = -log2((color + 0.01f) / 1.01f);
    float3 transmission = saturate(exp2(-density * p.a.yzw) * 1.01f - 0.01f);
    float oldInk = dot(1.0f - color, float3(1.0f));
    float ink = dot(1.0f - transmission, float3(1.0f));
    float retention = saturate((ink + 0.15f * p.b.x) / (oldInk + 0.15f));
    float alpha = base.a * mix(p.b.x, retention, p.b.y);
    float3 decoded = transmission + (original - color) * p.b.x;
    dst.write(benchOutput(float4(decoded * alpha, alpha)), gid);
}

// Opposite signed circulation with a finite core at each center. Coordinates
// are in half-separations so the same curl works at any layer resolution.
static inline float2 benchDipole(float2 q) {
    float2 a = q - float2(0.0f, 1.0f);
    float2 b = q + float2(0.0f, 1.0f);
    float2 field = a / (0.36f + dot(a, a)) - b / (0.36f + dot(b, b));
    return float2(-field.y, field.x);
}

kernel void fxBenchVortexWake(texture2d<half, access::sample> src [[texture(0)]],
                              texture2d<half, access::write> dst [[texture(1)]],
                              constant TransitionBenchParams& p [[buffer(0)]],
                              uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    float2 pixel = float2(gid) + 0.5f;
    float2 along = p.b.xy, across = float2(-along.y, along.x);
    float2 front = p.d.xy + (p.a.x - 0.5f) * p.b.z * along;
    float2 relative = pixel - front;
    float2 start = float2(dot(relative, along), dot(relative, across)) / p.a.y;
    float2 q = start;
    float pulse = 4.0f * p.a.x * (1.0f - p.a.x);
    float stepSize = p.a.z * pulse / 12.0f;
    // Midpoint backtrace over a short segment of the moving pair's path.
    // Analytic evaluation from progress prevents history-dependent drift.
    for (int i = 0; i < 12; ++i) {
        float lag = float(i) * pulse / 12.0f;
        float2 a = benchDipole(q + float2(lag, 0.0f));
        float2 midpoint = q - 0.5f * stepSize * a;
        q -= stepSize * benchDipole(midpoint + float2(lag + pulse / 24.0f, 0.0f));
    }
    float2 delta = ((q.x - start.x) * along + (q.y - start.y) * across) * p.a.y;
    float2 center = p.c.xy + 0.5f * p.c.zw;
    float rank = saturate(0.5f + dot(pixel + delta - center, along) / p.b.z);
    float width = p.b.w / p.b.z;
    float threshold = mix(-width, 1.0f + width, p.a.x);
    float coverage = smoothstep(-width, width, rank - threshold);
    float4 original = float4(src.sample(benchPlate, pixel + p.a.w * delta));
    dst.write(benchOutput(original * coverage), gid);
}
