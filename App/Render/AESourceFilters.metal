#include <metal_stdlib>
using namespace metal;

struct EffectParams { float4 a; float4 b; float4 c; float4 d; uint4 i; };

static float3 sourceAEInvert(float3 v, int mode) {
    if (mode == 0) return 1.0f - v;
    if (mode <= 3) {
        v[mode - 1] = 1.0f - v[mode - 1];
        return v;
    }
    if (mode <= 7) {
        float high = max(v.x, max(v.y,v.z)), low = min(v.x, min(v.y,v.z));
        float chroma = high - low;
        float l = (high + low) * 0.5f;
        float sat = chroma / max(1e-6f, 1.0f - abs(2.0f*l - 1.0f));
        float h = 0;
        if (chroma > 1e-6f) {
            if (high == v.x) h = (v.y - v.z) / chroma;
            else if (high == v.y) h = (v.z - v.x) / chroma + 2;
            else h = (v.x - v.y) / chroma + 4;
        }
        if (mode == 4 || mode == 5) h = -h;
        if (mode == 4 || mode == 6) l = 1.0f - l;
        if (mode == 4 || mode == 7) sat = 1.0f - sat;
        float3 wheel = abs(fract((float3(0,4,2) + h) / 6.0f) * 6.0f - 3.0f);
        return l + (saturate(wheel - 1.0f) - 0.5f) * sat * (1.0f - abs(2*l-1));
    }
    float y = dot(v,float3(.299f,.587f,.114f));
    float i = dot(v,float3(.596f,-.274f,-.322f));
    float q = dot(v,float3(.211f,-.523f,.312f));
    if (mode == 8 || mode == 9) y = 1-y;
    if (mode == 8 || mode == 10) i = -i;
    if (mode == 8 || mode == 11) q = -q;
    return saturate(y + i*float3(.956f,-.272f,-1.106f) + q*float3(.621f,-.647f,1.703f));
}

kernel void fxSourceAE(texture2d<half,access::sample> src [[texture(0)]],
                       texture2d<half,access::write> dst [[texture(1)]],
                       texture2d<half,access::sample> aux [[texture(2)]],
                       constant EffectParams& p [[buffer(0)]], uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    constexpr sampler s(coord::pixel, address::clamp_to_zero, filter::linear);
    float2 xy = float2(gid) + 0.5f;
    float4 c = float4(src.sample(s, xy));
    float3 rgb = c.rgb / max(c.a, 1e-6f);
    if (p.i.x == 0u) {
        int channel = clamp(int(p.a.x), 0, 12);
        if (channel == 12) {
            float2 local = xy - p.c.xy;
            if (all(local >= 0.0f) && all(local < p.c.zw)) {
                float alpha = mix(1.0f - c.a, c.a, p.a.y);
                c = float4(rgb * alpha, alpha);
            }
        } else {
            c.rgb = mix(sourceAEInvert(rgb, channel), rgb, p.a.y) * c.a;
        }
    } else if (p.i.x == 1u) {
        float amount = p.a.x / 150.0f, contrast = p.a.y / 100.0f;
        if (p.a.z > 0) {
            float slope = contrast > 0 ? 1.0f / max(.01f,1.0f-contrast) : 1.0f+contrast;
            rgb = (rgb - .5f) * slope + .5f + p.a.x / 255.0f;
        } else {
            // Soft-shoulder exposure followed by a pivoted contrast curve.
            float3 v = saturate(rgb);
            float gain = exp2(amount * 3.0f);
            v = (gain * v) / (1.0f + (gain - 1.0f) * v);
            float3 a = pow(v, float3(exp2(contrast * 1.6f)));
            float3 b = pow(1.0f-v, float3(exp2(contrast * 1.6f)));
            rgb = a / max(a+b, float3(1e-6f));
        }
        c.rgb = saturate(rgb) * c.a;
    } else if (p.i.x == 2u) {
        float a = float(aux.sample(s, xy - p.a.xy).a) * p.a.z * p.b.a;
        float4 shadow = float4(p.b.rgb*a, a);
        c = p.a.w > 0 ? shadow : c + shadow*(1.0f - c.a);
    } else if (p.i.x == 3u) {
        float4 b = float4(aux.sample(s, xy));
        float3 delta = rgb - b.rgb / max(b.a, 1e-6f);
        if (p.a.z < .5f) delta = float3(dot(delta,float3(.2126f,.7152f,.0722f)));
        c.rgb = c.a * saturate(rgb + p.a.x * delta * step(float3(p.a.y), abs(delta)));
    } else {
        float2 wh = max(float2(1),p.c.zw);
        float span = 0.5f * (p.a.y < .5f ? wh.x : (p.a.y < 1.5f ? wh.y : length(wh)));
        float2 center = p.c.xy + wh*p.b.xy;
        float2 delta = xy-center;
        float r = length(delta)/span;
        float theta = p.a.x;
        float zoom = p.a.w > 0 ? tan(theta)/theta : 1.0f;
        if (p.a.z > 0 && p.b.z > 0) {
            float limit = p.b.z < 1.5f ? 2.0f : (p.b.z < 2.5f ? 4.0f : 1024.0f);
            zoom = min(limit, tan(theta)/theta);
        }
        float x = r/zoom;
        if (p.a.z < .5f && x*theta >= 1.570795f) { dst.write(half4(0),gid); return; }
        float radial = p.a.z > 0 ? atan(x*tan(theta))/theta : tan(x*theta)/tan(theta);
        c = float4(src.sample(s, center + delta * (radial/max(r,1e-7f))));
    }
    dst.write(half4(c),gid);
}
