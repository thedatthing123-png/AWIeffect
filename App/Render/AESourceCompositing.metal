#include <metal_stdlib>
using namespace metal;

struct EffectParams { float4 a; float4 b; float4 c; float4 d; uint4 i; };

static float screenExcess(float3 c, uint key, float balance) {
    float m = c[(key + 1u) % 3u], n = c[(key + 2u) % 3u];
    return c[key] - mix(max(m, n), min(m, n), balance);
}

// Work in straight color before clipping. The keyed alpha can never increase
// the plate's incoming coverage, even after softening or an earlier key pass.
kernel void fxSourceScreenKey(texture2d<half, access::read> src [[texture(0)]],
                              texture2d<half, access::write> dst [[texture(1)]],
                              texture2d<half, access::read> aux [[texture(2)]],
                              constant EffectParams &p [[buffer(0)]], uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    float4 base = float4(src.read(gid)), plate = float4(aux.read(gid));
    float alpha = plate.a;
    if (p.i.z != 2u) {
        float3 straight = plate.rgb / max(plate.a, 1e-5f);
        float amount = screenExcess(straight, p.i.x, p.b.y);
        float ref = screenExcess(p.a.xyz, p.i.x, p.b.y);
        float coverage = saturate(1.0f - p.b.x * max(0.0f, amount) / max(ref, 1e-5f));
        alpha = ref < 1e-5f ? 1.0f : saturate((coverage - p.b.z) / max(0.0001f, p.b.w - p.b.z));
        if (p.i.z == 1u) {
            dst.write(half4(half(alpha)), gid);
            return;
        }
    }
    float a = alpha * base.a;
    if (p.i.y != 0u) {
        dst.write(half4(half3(half(a)), 1.0h), gid);
        return;
    }
    float3 foreground = base.rgb - p.a.xyz * (base.a - a);
    dst.write(half4(half3(clamp(foreground, float3(0), float3(a))), half(a)), gid);
}

// All channels share a mirrored sample domain. A held pose must remain stable
// as the timeline is scrubbed or exported in arbitrary frame order.
kernel void fxSourceTwitch(texture2d<half, access::sample> src [[texture(0)]],
                            texture2d<half, access::write> dst [[texture(1)]],
                            constant EffectParams &p [[buffer(0)]], uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    constexpr sampler s(coord::normalized, address::mirrored_repeat, filter::linear);
    float2 size = float2(dst.get_width(), dst.get_height());
    float2 center = ((float2(gid) + 0.5f) / size - 0.5f) * p.b.x + 0.5f;
    float2 slide = p.a.xy / size;
    float2 split = slide * p.a.w;
    float4 sum = 0;
    for (uint j = 0; j < p.i.x; ++j) {
        float u = (float(j) + 0.5f) / float(p.i.x) - 0.5f;
        float2 xy = center - slide * (1.0f + u * p.a.z);
        float4 tap = float4(src.sample(s, xy));
        if (p.a.w > 0.0f) {
            float4 r = float4(src.sample(s, xy - split)), b = float4(src.sample(s, xy + split));
            tap = float4(r.r, tap.g, b.b, max(tap.a, max(r.a, b.a)));
        }
        sum += tap;
    }
    float4 c = sum / float(p.i.x);
    if (p.b.z != 0.0f) {
        float3 axis = float3(0.577350269f);
        float co = cos(p.b.z);
        c.rgb = c.rgb * co + cross(axis, c.rgb) * sin(p.b.z) + axis * dot(axis, c.rgb) * (1.0f - co);
    }
    dst.write(half4(half3(max(c.rgb * p.b.y, float3(0))), half(c.a)), gid);
}

kernel void fxSourceSetMatte(texture2d<half, access::read> src [[texture(0)]],
                             texture2d<half, access::write> dst [[texture(1)]],
                             texture2d<half, access::read> ref [[texture(2)]],
                             constant EffectParams &p [[buffer(0)]], uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    float4 base = float4(src.read(gid)), matte = float4(ref.read(gid));
    float3 c = saturate(matte.rgb / max(matte.a, 1e-5f));
    float hi = max(c.r, max(c.g, c.b)), lo = min(c.r, min(c.g, c.b));
    float span = hi - lo, lightness = (hi + lo) * 0.5f;
    float channel = matte.a;
    switch (p.i.x) {
        case 0: case 1: case 2: channel = c[p.i.x]; break;
        case 4: channel = dot(c, float3(0.299f, 0.587f, 0.114f)); break;
        case 5: {
            float delta = max(span, 1e-5f);
            float sector = hi == c.r ? (c.g - c.b) / delta :
                           hi == c.g ? 2.0f + (c.b - c.r) / delta : 4.0f + (c.r - c.g) / delta;
            channel = fract(sector / 6.0f);
            break;
        }
        case 6: channel = lightness; break;
        case 7: channel = span / max(1.0f - abs(2.0f * lightness - 1.0f), 1e-5f); break;
        case 8: channel = 1.0f; break;
        case 9: channel = 0.0f; break;
    }
    if (p.i.w && p.i.x != 3u && p.i.x < 8u) channel *= matte.a;
    if (p.i.y) channel = 1.0f - channel;
    float2 pos = float2(gid) + 0.5f - p.a.xy;
    float alpha = saturate(channel) * (p.i.z ? base.a : 1.0f);
    if (!p.i.z && (any(pos < 0.0f) || any(pos >= p.a.zw))) alpha = 0.0f;
    float3 rgb = base.rgb * (alpha / max(base.a, 1e-5f));
    dst.write(half4(float4(rgb, alpha)), gid);
}
