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

// Morphology operates on exact texels. Filtering repeated minima can erode
// opaque pixels, especially when a sampler crosses a transparent boundary.
static float4 sourceTap(texture2d<half, access::read> img, int2 pt) {
    if (any(pt < 0) || any(pt >= int2(img.get_width(), img.get_height()))) return float4(0);
    return float4(img.read(uint2(pt)));
}

kernel void fxSourceExtrema(texture2d<half, access::read> img [[texture(0)]],
                            texture2d<half, access::write> dst [[texture(1)]],
                            constant EffectParams& p [[buffer(0)]], uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    int2 pt = int2(gid), offset = int2(p.a.xy);
    int2 left = pt - offset, right = pt + offset;
    float4 c = float4(img.read(gid));
    if (p.i.w != 0u) {
        int2 low = int2(ceil(p.c.xy - .5f));
        int2 high = max(low, int2(ceil(p.c.xy + p.c.zw - .5f)) - 1);
        if (any(pt < low) || any(pt > high)) { dst.write(half4(c), gid); return; }
        left = clamp(left, low, high);
        right = clamp(right, low, high);
    }
    float4 a = sourceTap(img, left);
    float4 b = sourceTap(img, right);
    bool grow = p.i.y != 0u;
    float alpha = grow ? max(c.a, max(a.a, b.a)) : min(c.a, min(a.a, b.a));
    float3 rgb = c.rgb / max(c.a, 1e-6f);
    float3 lo = a.rgb / max(a.a, 1e-6f);
    float3 hi = b.rgb / max(b.a, 1e-6f);
    float3 value = grow ? max(rgb, max(lo, hi)) : min(rgb, min(lo, hi));
    switch (p.i.z) {
        case 0: rgb = value; break;
        case 1: rgb = value; c.a = alpha; break;
        case 2: rgb.r = value.r; break;
        case 3: rgb.g = value.g; break;
        case 4: rgb.b = value.b; break;
        case 5:
            if (c.a <= 1e-6f) rgb = a.a > b.a ? lo : hi;
            c.a = alpha;
            break;
    }
    dst.write(half4(float4(rgb * c.a, c.a)), gid);
}

static float4 sourceCubicWeights(float t) {
    float t2 = t*t, t3 = t2*t;
    return float4(-.5f*t + t2 - .5f*t3, 1.f - 2.5f*t2 + 1.5f*t3,
                  .5f*t + 2.f*t2 - 1.5f*t3, -.5f*t2 + .5f*t3);
}

kernel void fxSourceAE(texture2d<half,access::sample> src [[texture(0)]],
                       texture2d<half,access::write> dst [[texture(1)]],
                       texture2d<half,access::sample> aux [[texture(2)]],
                       constant EffectParams& p [[buffer(0)]], uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    constexpr sampler s(coord::pixel, address::clamp_to_zero, filter::linear);
    float2 xy = float2(gid) + 0.5f;
    if (p.i.x == 12u) {
        float2 delta = xy - p.c.xy - p.a.zw * p.c.zw;
        float2 q = p.c.xy + p.a.xy * p.c.zw + float2(dot(p.b.xy, delta), dot(p.b.zw, delta));
        if (p.d.x <= 0 || !all(isfinite(q))) { dst.write(half4(0), gid); return; }
        if (p.d.y < .5f) { dst.write(half4(float4(src.sample(s, q)) * p.d.x), gid); return; }
        float2 origin = floor(q - .5f) + .5f;
        float4 wx = sourceCubicWeights(q.x - origin.x), wy = sourceCubicWeights(q.y - origin.y);
        float4 sum = 0;
        for (int j=0; j<4; ++j) {
            for (int i=0; i<4; ++i) {
                sum += wx[i]*wy[j]*float4(src.sample(s, origin + float2(i-1, j-1)));
            }
        }
        sum.a = saturate(sum.a);
        sum.rgb = clamp(sum.rgb, float3(0), float3(sum.a));
        dst.write(half4(sum * p.d.x), gid);
        return;
    }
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
    } else if (p.i.x == 5u) {
        // All extents and phase are relative to the *unpadded* artwork. Form
        // alternating row/column parity with floor so negative tiles agree.
        float2 size = max(p.c.zw, float2(1.0f));
        float2 uv = (xy-p.c.xy)/size;
        float2 cover = saturate((0.5f*p.b.xy-abs(uv-0.5f))*size + 0.5f);
        if (any(cover <= float2(0))) { dst.write(half4(0),gid); return; }
        float2 q = (uv-p.a.xy)/p.a.zw + 0.5f;
        bool horizontal = p.b.w >= 2.0f;
        if (horizontal) q.x -= p.b.z * (2.0f*fract(floor(q.y)*0.5f));
        else q.y -= p.b.z * (2.0f*fract(floor(q.x)*0.5f));
        float2 u = fract(q);
        if (fract(p.b.w*0.5f) > 0.25f) {
            u = mix(u,1.0f-u,2.0f*fract(floor(q)*0.5f));
        }
        // Sample the border pixel itself rather than blending exterior clear
        // padding into repeated edges on subpixel camera moves.
        float2 sampleAt = p.c.xy + clamp(u*size, float2(0.5f), size-0.5f);
        c = float4(src.sample(s,sampleAt)) * cover.x*cover.y;
    } else if (p.i.x == 6u) {
        float luma = dot(rgb,float3(0.299f,0.587f,0.114f));
        c.rgb = mix(c.rgb, mix(p.a.rgb,p.b.rgb,luma)*c.a,p.a.w);
    } else if (p.i.x == 7u) {
        c.rgb = mix(c.rgb,p.a.rgb*c.a,p.a.w);
    } else if (p.i.x == 8u) {
        // AWI's unassociated SDR colors are encoded, exposure operates in light.
        float3 v = abs(rgb);
        float3 light = select(pow((v+0.055f)/1.055f,float3(2.4f)),v/12.92f,v<=0.04045f);
        light = sign(rgb)*light*exp2(p.a.x) + p.a.y;
        v = pow(abs(light),float3(1.0f/p.a.z));
        v = select(1.055f*pow(v,float3(1.0f/2.4f))-0.055f,12.92f*v,v<=0.0031308f);
        c.rgb = clamp(sign(light)*v,-65504.0f,65504.0f)*c.a;
    } else if (p.i.x == 9u) {
        // Fractional separable erosion/dilation. Extend premultiplied edge
        // color with its alpha instead of leaving a dark outline on expansion.
        float radius = min(abs(p.a.x),64.0f);
        float4 best = c;
        for (int i = 1; i <= int(ceil(radius)); ++i) {
            float2 delta = p.a.yz*float(i);
            float4 lo = float4(src.sample(s,xy-delta));
            float4 hi = float4(src.sample(s,xy+delta));
            float4 next = best;
            if (p.a.x < 0) {
                if (lo.a > next.a) next = lo;
                if (hi.a > next.a) next = hi;
            } else {
                next.a = min(next.a,min(lo.a,hi.a));
                next.rgb = rgb * next.a;
            }
            best = mix(best,next,saturate(radius + 1.0f - float(i)));
        }
        c = best;
        if (p.a.w > 0) {
            float2 inLayer = xy-p.c.xy;
            c = all(inLayer >= 0.0f) && all(inLayer < p.c.zw) ? float4(c.aaa,1.0f) : float4(0);
        }
    } else if (p.i.x == 10u) {
        float4 original = float4(aux.sample(s,xy));
        float3 source = saturate(original.rgb / max(original.a,1e-6f));
        float3 key = saturate(p.a.rgb);
        float dist = distance(key,source) * 0.577350269f;
        if (p.a.w > 0.5f) {
            // Project onto the plane perpendicular to neutral gray.
            float2 x = float2(source.r - 0.5f*(source.g+source.b), 0.8660254f*(source.g-source.b));
            float2 y = float2(key.r - 0.5f*(key.g+key.b), 0.8660254f*(key.g-key.b));
            if (p.a.w > 1.5f) dist = 0.5f * distance(x,y);
            else if (max(length(x),length(y)) < 1e-5f) dist = 0;
            else if (min(length(x),length(y)) < 1e-5f) dist = 1;
            else dist = atan2(abs(x.x*y.y-x.y*y.x),dot(x,y)) / M_PI_F;
        }
        float matched = dist <= p.b.x ? 1.0f : saturate(1.0f - (dist-p.b.x)/max(1e-6f,p.b.y));
        if (p.b.z > 0.5f) c = mix(c,original,matched);
        else c *= 1.0f-matched;
        if (p.b.w > 0.5f) {
            float2 uv = xy - p.c.xy;
            c = all(uv >= 0.0f) && all(uv < p.c.zw) ? float4(c.aaa,1.0f) : float4(0);
        }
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
