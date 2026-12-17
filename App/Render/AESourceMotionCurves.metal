#include <metal_stdlib>
using namespace metal;
struct EffectParams { float4 a; float4 b; float4 c; float4 d; uint4 i; };

static inline float awiMotionEdge(float x, float size, uint mode) {
    if (mode == 1u) return fract(x / size) * size;
    if (mode == 2u) return clamp((1.0f - abs(fract(x / (2.0f*size))*2.0f - 1.0f))*size,
                                  0.5f, size-0.5f);
    return x;
}

kernel void fxSourceMotionCurves(texture2d<half, access::sample> src [[texture(0)]],
                                 texture2d<half, access::write> dst [[texture(1)]],
                                 constant EffectParams &p [[buffer(0)]],
                                 constant float4 *matrices [[buffer(1)]],
                                 uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    constexpr sampler linearSample(coord::pixel, address::clamp_to_zero, filter::linear);
    constexpr sampler tiled(coord::normalized, address::repeat, filter::linear);
    const float2 pos = float2(gid) + 0.5f, size = max(p.a.zw, float2(1));
    const float2 extent = float2(src.get_width(), src.get_height());
    const bool full = all(size == extent) && all(p.a.xy == 0.0f);
    float4 sum = 0;
    for (uint i = 0; i < p.i.x; ++i) {
        float4 m = matrices[i];
        float2 q = m.zw + m.x * pos + m.y * float2(-pos.y, pos.x);
        float2 d = q - p.a.xy;
        float2 f = float2(awiMotionEdge(d.x, size.x, p.i.y), awiMotionEdge(d.y, size.y, p.i.z));
        float4 color;
        if (full && p.i.y == 1u && p.i.z == 1u) {
            color = float4(src.sample(tiled, q / extent));
        } else {
            // Interpolate across the opposite edge only on tiled axes, even
            // for mixed reflected or transparent borders and padded textures.
            float2 b = clamp(f, float2(0.5f), size - 0.5f);
            float2 w = abs(b - f);
            if (p.i.y != 1u) { b.x = f.x; w.x = 0; }
            if (p.i.z != 1u) { b.y = f.y; w.y = 0; }
            float2 a = p.a.xy + b, opposite = p.a.xy + size - b;
            color = float4(src.sample(linearSample, a));
            if (w.x > 0) color = mix(color, float4(src.sample(linearSample, float2(opposite.x, a.y))), w.x);
            if (w.y > 0) {
                float4 other = float4(src.sample(linearSample, float2(a.x, opposite.y)));
                if (w.x > 0) other = mix(other, float4(src.sample(linearSample, opposite)), w.x);
                color = mix(color, other, w.y);
            }
        }
        float u = (float(i) + 0.5f) / float(p.i.x);
        sum += color * (1.0f + (2.0f * p.b.x - 1.0f) * (2.0f * u - 1.0f));
    }
    sum /= float(p.i.x);
    dst.write(half4(half3(sum.rgb * p.b.y), half(sum.a)), gid);
}
