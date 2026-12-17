#include <metal_stdlib>
using namespace metal;

struct EffectParams { float4 a; float4 b; float4 c; float4 d; uint4 i; };

// The center tap and all symmetric pairs share exactly the same pixel origin.
// No randomized taps, even when a held title is under an animated camera.
kernel void fxSourceStreak(texture2d<half, access::sample> src [[texture(0)]],
                           texture2d<half, access::write> dst [[texture(1)]],
                           constant EffectParams& p [[buffer(0)]], uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    constexpr sampler s(coord::pixel, address::clamp_to_zero, filter::linear);
    float2 xy = float2(gid) + 0.5f;
    float4 center = float4(src.sample(s, xy));
    float4 sum = center;
    float total = 1.0f;
    uint pairs = clamp(p.i.x, 1u, 128u);
    for (uint tap = 1; tap <= pairs; ++tap) {
        float u = float(tap) / float(pairs);
        float weight = mix(exp(-4.5f * u * u), 1.0f, p.a.z);
        float2 displacement = p.a.xy * u;
        sum += (float4(src.sample(s, xy + displacement)) + float4(src.sample(s, xy - displacement))) * weight;
        total += 2.0f * weight;
    }
    float4 delta = sum / total - center;
    float4 blurred = center + sign(delta) * max(abs(delta) - p.a.w, 0.0f);
    dst.write(half4(mix(blurred, center, p.b.x)), gid);
}

// Scatter luminance through a dyadic pyramid. Normalized UVs keep even and
// odd renders aligned. All intermediate light is premultiplied and linear.
kernel void fxSourceScatter(texture2d<half, access::sample> src [[texture(0)]],
                            texture2d<half, access::write> dst [[texture(1)]],
                            texture2d<half, access::sample> halo [[texture(2)]],
                            constant EffectParams& p [[buffer(0)]], uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    constexpr sampler s(coord::normalized, address::clamp_to_zero, filter::linear);
    float2 uv = (float2(gid) + 0.5f) / float2(dst.get_width(), dst.get_height());
    float4 pixel = float4(src.sample(s, uv));
    float4 result;
    if (p.i.x == 0u) {
        float3 rgb = max(pixel.rgb / max(pixel.a, 1e-5f), 0.0f);
        float y = dot(rgb, float3(0.2126f, 0.7152f, 0.0722f));
        float knee = p.a.x * p.a.y;
        float gate = knee > 0.0001f ? smoothstep(p.a.x - knee, p.a.x + knee, y) : step(p.a.x, y);
        float3 emission = mix(rgb, y * p.b.rgb, p.b.w);
        result = float4(pow(min(emission, 32.0f), float3(2.2f)) * gate * pixel.a, 0.0f);
    } else if (p.i.x == 1u || p.i.x == 2u) {
        // Overlapping, separable tent footprint prevents coarse octave boundaries.
        float2 texel = 1.0f / float2(halo.get_width(), halo.get_height());
        float2 delta = texel * (p.i.x == 1u ? 0.85f : 0.60f);
        float4 blur = float4(halo.sample(s, uv)) * 0.25f;
        for (int axis = -1; axis <= 1; axis += 2) {
            float2 dx = float2(float(axis) * delta.x, 0.0f);
            float2 dy = float2(0.0f, float(axis) * delta.y);
            blur += (float4(halo.sample(s, uv + dx)) + float4(halo.sample(s, uv + dy))) * 0.125f;
            blur += (float4(halo.sample(s, uv + dx + dy)) + float4(halo.sample(s, uv + dx - dy))) * 0.0625f;
        }
        result = p.i.x == 1u ? blur : mix(pixel, blur, p.c.x);
    } else {
        float3 energy = max(float3(halo.sample(s, uv).rgb) * p.a.z, 0.0f);
        float3 light = pow(energy, float3(1.0f / 2.2f));
        float4 base = pixel * p.a.w;
        float coverage = saturate(max(light.r, max(light.g, light.b)));
        result = float4(base.rgb + light, base.a + (1.0f - base.a) * coverage);
    }
    dst.write(half4(result), gid);
}

static float aeCellOrder(float2 cell) {
    uint2 key = as_type<uint2>(int2(clamp(cell, -1.0e8f, 1.0e8f)));
    uint h = (key.x * 0x9e3779b9u) ^ (key.y * 0x85ebca6bu) ^ 0x68bc21ebu;
    h = (h ^ (h >> 16)) * 0x7feb352du;
    h = (h ^ (h >> 15)) * 0x846ca68bu;
    return float((h ^ (h >> 16)) >> 8) / 16777216.0f;
}

// Integral of one periodic opening. Filtering the area, including whole
// periods, avoids alternating bars when preview resolution is below pitch.
static float sourceWipeArea(float t, float fraction) {
    return floor(t) * fraction + min(fract(t), fraction);
}

kernel void fxSourceWipe(texture2d<half, access::read> src [[texture(0)]],
                         texture2d<half, access::write> dst [[texture(1)]],
                         constant EffectParams& p [[buffer(0)]], uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    const float amount = p.a.x;
    if (amount >= 1.0f) { dst.write(half4(0.0h), gid); return; }
    const float2 pos = float2(gid) + 0.5f - p.c.xy;
    const float2 forward = float2(p.a.z, -p.a.w);
    const float2 across = p.a.wz;
    float keep;
    if (p.i.x == 0u) {
        const float halfSpan = 0.5f * dot(abs(forward), p.c.zw);
        const float width = max(p.a.y, abs(forward.x) + abs(forward.y));
        const float boundary = (amount - 0.5f) * (2.0f * halfSpan + max(width - 1.0f, 0.0f));
        const float distance = dot(pos - p.c.zw * 0.5f, forward) - boundary;
        keep = smoothstep(-0.5f * width, 0.5f * width, distance);
    } else {
        float phase, period;
        if (p.i.x == 1u) {
            const float2 r = pos - p.b.xy;
            const float radius = length(r);
            phase = radius < 0.00001f ? 0.0f : atan2(dot(r, across), dot(r, forward)) / (2.0f * M_PI_F);
            if (p.i.y == 1u) phase = -phase;
            if (p.i.y == 2u) phase += 0.5f * amount;
            period = radius * (2.0f * M_PI_F);
        } else {
            period = max(p.b.z, 0.0001f);
            phase = dot(pos, across) / period;
        }
        const float footprint = max(1.0f, p.a.y) / max(0.0001f, period);
        phase = fract(phase);
        float halfSample = 0.5f * footprint;
        float removed = footprint > 64.0f ? amount :
            (sourceWipeArea(phase + halfSample, amount) - sourceWipeArea(phase - halfSample, amount)) / footprint;
        keep = saturate(1.0f - removed);
    }
    dst.write(src.read(gid) * half(keep), gid);
}

kernel void fxSourceRampAndBlocks(texture2d<half, access::read> src [[texture(0)]],
                                  texture2d<half, access::write> dst [[texture(1)]],
                                  constant EffectParams& p [[buffer(0)]], uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    float4 pixel = float4(src.read(gid));
    float2 xy = float2(gid) + 0.5f - p.c.xy;
    if (p.i.x == 1u) {
        // Integrate four subpixel cells on low-quality previews. Do not vary
        // the cell order with time, padding or the preview resolution.
        float2 spacing = max(p.a.yz * p.b.x, 0.0001f);
        float coverage = 0.0f;
        for (uint i = 0; i < 4; ++i) {
            float2 offset = (float2(i & 1u, i >> 1) - 0.5f) * 0.5f;
            float rank = aeCellOrder(floor((xy + offset) / spacing));
            float t = p.a.x * (1.0f + p.a.w) - p.a.w;
            coverage += p.a.w > 1.0e-5f ? smoothstep(t, t + p.a.w, rank) : step(p.a.x, rank);
        }
        dst.write(half4(pixel * (0.25f * coverage)), gid);
        return;
    }
    float2 from = p.a.xy * p.c.zw;
    float2 axis = (p.a.zw - p.a.xy) * p.c.zw;
    float extent = max(length(axis), 0.0001f);
    float distanceAlong = p.i.y == 1u ? length(xy - from) : dot(xy - from, axis / extent);
    float dither = p.b.w * (aeCellOrder(floor(xy)) - 0.5f);
    float t = saturate((distanceAlong + dither) / extent);
    float3 color = mix(p.b.rgb, p.d.rgb, t);
    dst.write(half4(float4(mix(color * pixel.a, pixel.rgb, p.d.w), pixel.a)), gid);
}
