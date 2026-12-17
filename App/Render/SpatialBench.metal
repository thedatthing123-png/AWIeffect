#include <metal_stdlib>
using namespace metal;

struct SpatialBenchParams { float4 a, b, c, d; uint4 i; };
constexpr sampler spatialBenchLinear(coord::pixel, filter::linear, address::clamp_to_zero);

static inline half4 spatialMix(float4 host, float4 result, float amount) {
    float4 color = mix(host, result, saturate(amount));
    return color.a > 0.f ? half4(clamp(color, -65504.f, 65504.f)) : half4(0);
}

static inline float spatialDepth(float4 sampleValue, uint invert) {
    float depth = saturate(dot(sampleValue.rgb, float3(0.2126f, 0.7152f, 0.0722f)) / max(sampleValue.a, 1e-6f));
    return invert == 0u ? depth : 1.f - depth;
}

// The insert is a plane in normalized inverse depth. Integrate coverage
// across the pixel rather than comparing a single center sample.
kernel void fxSpatialBenchHoldout(texture2d<half, access::read> src [[texture(0)]],
                                 texture2d<half, access::write> dst [[texture(1)]],
                                 texture2d<half, access::sample> guide [[texture(2)]],
                                 constant SpatialBenchParams& p [[buffer(0)]],
                                 uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    float4 host = float4(src.read(gid));
    if (host.a <= 0.f || float(guide.read(gid).a) <= 0.f) { dst.write(half4(host), gid); return; }
    float occlusion = 0.f;
    float2 xy = float2(gid) + 0.5f;
    for (int i = 0; i < 4; ++i) {
        float2 pos = xy + float2((i & 1) ? 0.25f : -0.25f, (i & 2) ? 0.25f : -0.25f);
        float2 uv = (pos - p.c.xy) / max(p.c.zw, float2(1.f)) - 0.5f;
        float plane = p.a.x + dot(p.a.yz, uv);
        float4 hit = float4(guide.sample(spatialBenchLinear, pos));
        occlusion += saturate(hit.a) * smoothstep(plane - p.a.w, plane + p.a.w, spatialDepth(hit, p.i.x));
    }
    occlusion *= 0.25f;
    float4 result = p.i.y == 0u ? host * (1.f - occlusion) : float4(float3(occlusion), 1.f) * host.a;
    dst.write(spatialMix(host, result, p.d.w), gid);
}

// Two variable-width Gaussian sweeps with a range weight from the original
// depth pass. Fetch discrete texels so filtering cannot mix two surfaces
// before their depth difference is tested. Fractional radii fade in the last tap.
kernel void fxSpatialBenchDefocus(texture2d<half, access::read> src [[texture(0)]],
                                 texture2d<half, access::write> dst [[texture(1)]],
                                 texture2d<half, access::read> guide [[texture(2)]],
                                 texture2d<half, access::read> original [[texture(3)]],
                                 constant SpatialBenchParams& p [[buffer(0)]],
                                 uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    float4 host = float4(original.read(gid));
    float4 map = float4(guide.read(gid));
    float depth = spatialDepth(map, p.i.x);
    float radius = p.a.z * saturate((abs(depth - p.a.x) - p.a.y) / max(0.01f, 1.f - p.a.y));
    if (host.a <= 0.f || map.a <= 0.f || radius < 0.35f) { dst.write(half4(host), gid); return; }
    float4 sum = float4(src.read(gid));
    int2 direction = p.i.z == 0u ? int2(1, 0) : int2(0, 1);
    int2 size = int2(src.get_width(), src.get_height());
    // Consecutive Gaussian weights differ by an odd power of the first one.
    float first = exp(-3.125f / (radius * radius));
    float weight = 1.f, factor = first;
    int taps = min(16, int(ceil(radius)));
    for (int i = 1; i <= taps; ++i) {
        weight *= factor;
        factor *= first * first;
        float w = weight * saturate(radius + 1.f - float(i));
        for (int side = -1; side <= 1; side += 2) {
            int2 at = int2(gid) + direction * (i * side);
            if (any(at < int2(0)) || any(at >= size)) continue;
            float4 neighbor = float4(guide.read(uint2(at)));
            float delta = abs(spatialDepth(neighbor, p.i.x) - depth);
            float agree = 1.f - smoothstep(0.5f * p.a.w, p.a.w, delta);
            sum += float4(src.read(uint2(at))) * (w * agree * saturate(neighbor.a));
        }
    }
    float4 color = float4(sum.rgb * (host.a / max(sum.a, 1e-6f)), host.a);
    float amount = p.i.z == 0u ? 1.f : p.d.w * saturate(map.a);
    dst.write(spatialMix(host, color, amount), gid);
}

// Trace from near to far. The first bracket is essential where a near
// overhang and a distant surface both project onto the same output pixel.
kernel void fxSpatialBenchParallax(texture2d<half, access::sample> src [[texture(0)]],
                                  texture2d<half, access::write> dst [[texture(1)]],
                                  texture2d<half, access::sample> guide [[texture(2)]],
                                  constant SpatialBenchParams& p [[buffer(0)]],
                                  uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    float4 host = float4(src.read(gid));
    float coverage = float(guide.read(gid).a);
    if (host.a <= 0.f || coverage <= 0.f) { dst.write(half4(host), gid); return; }
    float2 xy = float2(gid) + 0.5f;
    float high = 1.f, low = -1.f;
    for (int i = 0; i <= 16; ++i) {
        float z = 1.f - float(i) / 16.f;
        float2 at = xy - p.a.xy * (z - p.a.z);
        float4 value = float4(guide.sample(spatialBenchLinear, at));
        if (value.a > 0.001f && spatialDepth(value, p.i.x) >= z) { low = z; break; }
        high = z;
    }
    if (low < 0.f) { dst.write(half4(host), gid); return; }
    for (int j = 0; j < 5; ++j) {
        float z = 0.5f * (low + high);
        float2 at = xy - p.a.xy * (z - p.a.z);
        float4 value = float4(guide.sample(spatialBenchLinear, at));
        if (value.a > 0.001f && spatialDepth(value, p.i.x) >= z) low = z;
        else high = z;
    }
    // Finish at the exact depth of a constant or locally flat patch.
    float2 hit = xy - p.a.xy * (low - p.a.z);
    float4 value = float4(guide.sample(spatialBenchLinear, hit));
    float z = clamp(spatialDepth(value, p.i.x), low, high);
    if (abs(z - p.a.z) < 1e-6f) { dst.write(half4(host), gid); return; }
    float4 ray = float4(src.sample(spatialBenchLinear, xy - p.a.xy * (z - p.a.z)));
    float support = max(host.a, ray.a);
    float3 color = host.rgb * (1.f - ray.a / support) + ray.rgb * (host.a / support);
    dst.write(spatialMix(host, float4(color, host.a), p.d.w * min(coverage, value.a)), gid);
}

kernel void fxSpatialBenchNormals(texture2d<half, access::read> src [[texture(0)]],
                                 texture2d<half, access::write> dst [[texture(1)]],
                                 texture2d<half, access::read> guide [[texture(2)]],
                                 constant SpatialBenchParams& p [[buffer(0)]],
                                 uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    float4 host = float4(src.read(gid));
    float4 map = float4(guide.read(gid));
    if (host.a <= 0.f || map.a <= 0.f) { dst.write(half4(host), gid); return; }
    float3 axis = map.rgb * (2.f / map.a) - 1.f;
    axis.y *= p.b.z;
    float norm = dot(axis, axis);
    if (norm < 0.0001f) { dst.write(half4(host), gid); return; }
    float score = dot(axis * rsqrt(norm), p.a.xyz);
    float mask = smoothstep(p.b.x, p.b.y, score);
    float4 result = host * (p.i.y == 1u ? 1.f - mask : mask);
    if (p.i.y == 2u) result = float4(float3(mask), 1.f) * host.a;
    dst.write(spatialMix(host, result, p.d.w * map.a), gid);
}

static inline float2 spatialVelocity(float4 map, float flip) {
    float2 rg = clamp(map.rg * (2.f / max(map.a, 1e-6f)) - 1.f, -1.f, 1.f);
    // Either neighboring eight-bit code can represent a neutral channel.
    return select(rg, float2(0.f), abs(rg) <= float2(0.0041f)) * float2(1.f, flip);
}

kernel void fxSpatialBenchVelocity(texture2d<half, access::sample> src [[texture(0)]],
                                  texture2d<half, access::write> dst [[texture(1)]],
                                  texture2d<half, access::sample> guide [[texture(2)]],
                                  constant SpatialBenchParams& p [[buffer(0)]],
                                  uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    float4 host = float4(src.read(gid));
    float4 map = float4(guide.read(gid));
    float2 velocity = spatialVelocity(map, p.a.w);
    float speed = length(velocity);
    if (host.a <= 0.f || map.a <= 0.f || speed < 1e-5f) { dst.write(half4(host), gid); return; }
    float2 travel = velocity * min(p.a.x, 32.f / speed);
    float2 xy = float2(gid) + 0.5f;
    float4 sum = 0.f;
    for (int i = 0; i < 32; ++i) {
        float t = (float(i) + 0.5f) / 32.f - 0.5f + p.a.y;
        float2 at = xy - travel * t;
        float4 other = float4(guide.sample(spatialBenchLinear, at));
        float delta = length(spatialVelocity(other, p.a.w) - velocity) / max(speed, 0.0625f);
        float w = saturate(other.a) * (1.f - p.a.z * smoothstep(0.12f, 0.6f, delta));
        sum += float4(src.sample(spatialBenchLinear, at)) * w;
    }
    float3 color = sum.a > 1e-6f ? sum.rgb * (host.a / sum.a) : host.rgb;
    dst.write(spatialMix(host, float4(color, host.a), p.d.w * map.a), gid);
}
