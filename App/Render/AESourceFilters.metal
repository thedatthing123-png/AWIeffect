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

// Compute the field in unpadded layer space so it follows editorial scale,
// changes of preview density and tile margins without a jump in its phase.
static float4 awiTurbCell(int2 cell, uint seed) {
    uint2 bits = as_type<uint2>(cell);
    uint h = bits.x * 0x9e3779b9u + bits.y * 0x85ebca6bu + seed * 0xc2b2ae35u;
    uint4 v = h + uint4(0xa511e9b3u, 0x63d83595u, 0x873e2fabu, 0x2c1b3c6du);
    v = (v ^ (v >> 16u)) * 0x7feb352du;
    v = (v ^ (v >> 15u)) * 0x846ca68bu;
    return float4(v >> 8u) * (2.0f / 16777216.0f) - 1.0f;
}

static float2 awiTurbField(float2 point, constant EffectParams& p) {
    uint mode = min(p.i.x, 8u);
    bool smoother = mode >= 3u && mode <= 5u;
    float phase = p.a.w;
    float angle = phase * (2.0f * M_PI_F);
    float2 evolution = float2(cos(angle), sin(angle));
    // A second, slower orbit distinguishes successive turns. In loop mode
    // both orbits meet with the same derivative at the chosen cycle boundary.
    float orbit = angle / (p.b.z > 0.0f ? p.b.z : 6.472136f);
    float2 drift = float2(cos(orbit) - 1.0f, sin(orbit)) * (p.b.z > 0.0f ? p.b.z : 6.472136f) * .18f;
    float2 pos = (point - p.c.xy - p.c.zw * p.b.xy) / p.a.y + drift + float2(.37f,.65f);
    float2 field = 0.0f;
    float weight = 1.f, total = 0.f, scale = p.a.y;
    for (uint octave=0; octave<10u; ++octave) {
        float coverage = saturate(p.a.z - float(octave));
        if (coverage <= 0.0f || (scale <= .75f && octave > 0u)) break;
        float w = weight * coverage * (octave == 0u ? 1.0f : smoothstep(.75f, 2.5f, scale));
        float2 q = clamp(pos, float2(-1e8f), float2(1e8f));
        int2 cell = int2(floor(q));
        float2 f = fract(q);
        float2 blend = f*f*f*(f*(f*6.0f - 15.0f) + 10.0f);
        float2 slope = 30.0f*f*f*(1.0f-f)*(1.0f-f);
        if (smoother) {
            slope = 140.0f * f*f*f*(1.0f-f)*(1.0f-f)*(1.0f-f);
            blend = f*f*f*f*(35.0f + f*(-84.0f + f*(70.0f-20.0f*f)));
        }
        uint seed = uint(clamp(p.b.w, 0.f, 100000.f)) + octave * 37u;
        // Cross mode uses two independent 1D fields. Taking values from
        // the shared 2D cell would create seams across every row and column.
        int2 origin = mode == 8u ? int2(0,cell.y) : cell;
        int2 row = mode == 8u ? int2(cell.x,0) : cell;
        float4 a = awiTurbCell(origin, seed), c = awiTurbCell(origin + int2(0,1), seed);
        float4 b = awiTurbCell(row + int2(1,0), seed);
        float4 d = awiTurbCell(mode == 8u ? row : cell + 1, seed);
        float2 v;
        if (mode == 8u) {
            v = float2(dot(mix(a.xy,c.xy,blend.y),evolution), dot(mix(d.zw,b.zw,blend.x),evolution));
        } else if (mode < 6u && (mode % 3u) != 0u) {
            // Derivatives of one potential give a radial field. Turning that
            // gradient by 90 degrees produces a divergence-free swirl.
            float2 gx = mix(b.xy-a.xy, d.xy-c.xy, blend.y);
            float2 gy = mix(c.xy-a.xy, d.xy-b.xy, blend.x);
            v = float2(dot(gx,evolution), dot(gy,evolution)) * slope * .45f;
            if (mode % 3u == 2u) v = float2(-v.y, v.x);
        } else {
            float4 sample4 = mix(mix(a,b,blend.x), mix(c,d,blend.x), blend.y);
            v = float2(dot(sample4.xy,evolution), dot(sample4.zw,evolution));
            if (mode == 6u) v.x = 0;
            if (mode == 7u) v.y = 0;
        }
        field += w * v;
        total += w;
        weight *= smoother ? .36f : .5f;
        scale *= .5f;
        pos = pos * 2.f + float2(13.71f, 7.83f);
    }
    field /= max(1e-5f, total);
    if (mode == 8u) {
        field.x *= rsqrt(1.f + 2.f * field.x * field.x);
        field.y *= rsqrt(1.f + 2.f * field.y * field.y);
    } else {
        field *= rsqrt(1.f + dot(field,field));
    }
    uint pin = min(14u,p.i.y);
    if (pin != 0u) {
        bool locked = pin > 7u;
        uint edge = locked ? pin - 7u : pin;
        float2 dist = point - p.c.xy - .5f;
        float2 remaining = p.c.zw - 1.0f - dist;
        float2 nearest = min(dist, remaining);
        if (edge == 4u) nearest.x = dist.x;
        if (edge == 5u) nearest.x = remaining.x;
        if (edge == 6u) nearest.y = dist.y;
        if (edge == 7u) nearest.y = remaining.y;
        float2 reach = max(float2(1.f), min(p.c.zw * .45f, float2(max(p.a.y*.5f, abs(p.a.x)))));
        float2 fade = smoothstep(float2(0.f), reach, nearest);
        if (edge == 2u || edge == 6u || edge == 7u) fade.x = 1.f;
        if (edge == 3u || edge == 4u || edge == 5u) fade.y = 1.f;
        field *= locked ? float2(min(fade.x, fade.y)) : fade;
    }
    return field * p.a.x;
}

kernel void fxSourceTurbulence(texture2d<half, access::sample> src [[texture(0)]],
                               texture2d<half, access::write> dst [[texture(1)]],
                               constant EffectParams& p [[buffer(0)]], uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    float2 center = float2(gid) + .5f;
    constexpr sampler s(coord::pixel, address::clamp_to_zero, filter::linear);
    if (p.i.z == 0u && (any(center < p.c.xy) || any(center >= p.c.xy + p.c.zw))) {
        dst.write(half4(0), gid); return;
    }
    if (p.i.w == 0u) {
        dst.write(src.sample(s, center + awiTurbField(center,p)), gid);
    } else {
        float4 result = 0.f;
        for (int i=0; i<4; ++i) {
            float2 sub = center + float2((i&1) ? .25f : -.25f, (i&2) ? .25f : -.25f);
            result += float4(src.sample(s, sub + awiTurbField(sub,p)));
        }
        dst.write(half4(result*.25f),gid);
    }
}

static float4 sourceCubicWeights(float t) {
    float t2 = t*t, t3 = t2*t;
    return float4(-.5f*t + t2 - .5f*t3, 1.f - 2.5f*t2 + 1.5f*t3,
                  .5f*t + 2.f*t2 - 1.5f*t3, -.5f*t2 + .5f*t3);
}

// Inverse layer-plane warp. Work in signed layer coordinates so padding and
// render scale cannot move the center. Radial maps stay monotone at +/-100%.
static float2 sourceWarpPoint(float2 xy, constant EffectParams& p) {
    float2 size = max(p.c.zw, float2(1.0f));
    float2 uv = (xy - p.c.xy) * 2.0f / size - 1.0f;
    float2 q = uv / max(float2(0.08f), 1.0f + 0.85f * p.a.zy * clamp(uv.yx, -1.0f, 1.0f));
    bool vertical = p.b.x > 0.5f;
    if (vertical) q = q.yx;
    float b = p.a.x;
    float x = q.x, y = q.y;
    float arch = saturate(1.0f - x*x);
    float side = saturate(1.0f - y*y);
    int style = int(p.a.w);
    switch (style) {
        case 0: {
            // Invert a circular baseline instead of just translating each column.
            float k = b * 1.45f;
            if (abs(k) > 0.0001f) {
                float v = y + 0.5f * b;
                float2 r = float2(k*x, 1.0f - k*v);
                q.x = atan2(r.x, r.y) / k;
                q.y = (2.0f*v - k*(x*x + v*v)) / (1.0f + length(r));
            }
            break;
        }
        case 1: q.y = (y + 1.0f) / (1.0f + 0.75f*b*arch) - 1.0f; break;
        case 2: q.y = 1.0f - (1.0f - y) / (1.0f + 0.75f*b*arch); break;
        case 3: q.y += b*arch; break;
        case 4: q.y /= 1.0f + 0.8f*b*arch; break;
        case 5:
        case 6: {
            float signY = style == 5 ? 1.0f : -1.0f;
            float t = saturate(0.5f + 0.5f*y*signY);
            q.x /= 1.0f + 0.56f*b*t;
            q.y -= signY*b*t*arch;
            break;
        }
        case 7: q.y += b * sin(M_PI_F*x); break;
        case 8: q.y += b * sin(2.0f*M_PI_F*x); break;
        case 9: q.y /= max(0.12f, 1.0f + 0.7f*b*x); q.x += b*0.25f*side; break;
        case 10: q.y += b * sin(0.5f*M_PI_F*x); break;
        case 11: {
            float r = length(q);
            float f = exp2(-2.0f * b);
            if (r < 1.0f) q *= f / (1.0f + (f-1.0f)*r);
            break;
        }
        case 12: q *= exp2(-0.85f*b*arch*side); break;
        case 13: {
            float a = -b*M_PI_F*smoothstep(0.0f, 1.0f, 1.0f - length(q));
            float cs = cos(a), sn = sin(a);
            q = float2(x*cs - y*sn, x*sn + y*cs);
            break;
        }
        case 14: q *= exp2(0.85f*b*float2(side, arch)); break;
    }
    return p.c.xy + ((vertical ? q.yx : q) + 1.0f) * size * 0.5f;
}

// Catmull-Rom reconstruction with a bounded local envelope. Derive the
// noise estimate from the same 4x4 footprint, in premultiplied color.
static float4 sourceAEWeights(float t) {
    float t2 = t*t, t3 = t2*t;
    return float4(-0.5f*t + t2 - 0.5f*t3, 1.0f - 2.5f*t2 + 1.5f*t3,
                  0.5f*t + 2.0f*t2 - 1.5f*t3, 0.5f*(t3-t2));
}

static float4 sourceAEUpscale(texture2d<half,access::sample> src, float2 xy, constant EffectParams& p) {
    constexpr sampler readPixel(coord::pixel, address::clamp_to_zero, filter::nearest);
    float2 center = p.c.xy + p.c.zw * 0.5f;
    float2 q = center + (xy-center) / p.a.x;
    float2 origin = floor(q - 0.5f) + 0.5f;
    float2 f = q-origin;
    float4 wx = sourceAEWeights(f.x), wy = sourceAEWeights(f.y);
    float4 low = float4(65504), high = float4(-65504);
    float4 value = 0, neighborhood = 0;
    float mass = 0;
    constexpr sampler filtered(coord::pixel, address::clamp_to_zero, filter::linear);
    float4 guide = float4(src.sample(filtered, q));
    float tolerance = .012f + p.a.y * .14f;
    for (int j=0; j<4; ++j) {
        for (int i=0; i<4; ++i) {
            float2 delta = float2(i-1,j-1);
            float4 pixel = float4(src.sample(readPixel, origin+delta));
            if (i>=1 && i<=2 && j>=1 && j<=2) {
                low = min(low, pixel);
                high = max(high, pixel);
            }
            value += pixel * (wx[i]*wy[j]);
            float4 diff = pixel-guide;
            float relative = dot(diff,diff) / (tolerance*tolerance);
            float2 d = delta-f;
            float weight = 1.0f / ((1.0f+relative)*(1.0f+dot(d,d)*2.0f));
            neighborhood += pixel * weight;
            mass += weight;
        }
    }
    value = clamp(value,low,high);
    float4 clean = mix(value,neighborhood/max(.00001f,mass),p.a.y * .85f);
    float4 contrast = clean - 0.5f*(low+high);
    float4 range = high-low;
    float4 sharp = clean + contrast * smoothstep(float4(.02f),float4(.35f),range) * p.a.z;
    float4 result = clamp(sharp, min(low,clean), max(high,clean));
    float alpha = saturate(p.a.w < 0.5f ? result.a : value.a);
    if (alpha < 1e-5f || result.a < 1e-5f) return float4(0);
    // Avoid colored fringes when alpha and RGB use different reconstructions.
    return float4(max(float3(0), result.rgb) * (alpha / result.a), alpha);
}

// Pupil reflections travel along the line from the light to the optical
// centre. Use physical pixel distance so a portrait layer keeps round rings.
static float3 sourcePupil(float2 delta, float radius, float softness, float pixel) {
    float d = length(delta);
    float w = max(pixel * 1.4f, radius * softness);
    float3 edge = (float3(d) - radius * float3(1.036f, 1.0f, 0.957f)) / w;
    float disc = 1.0f - smoothstep(radius - w, radius + w, d);
    return 0.27f * disc + exp2(-edge*edge*1.6f) * min(1.0f, radius*softness/w);
}

static float3 sourceLens(float2 xy, constant EffectParams& p) {
    float2 size = max(p.c.zw, float2(1));
    float pixel = 1.0f / max(size.x, size.y);
    float2 q = (xy - p.c.xy - size * 0.5f) * pixel;
    float2 axis = (p.a.xy - 0.5f) * size * pixel;
    float2 ray = q - axis;
    int lens = int(p.b.x);
    float radius = lens == 1 ? 0.046f : (lens == 2 ? 0.017f : 0.029f);
    radius = max(radius * sqrt(p.a.z), pixel * 1.25f);
    float d = length(ray);
    float r = d / radius;
    float3 tint = lens == 1 ? float3(0.72f,0.88f,1.0f) : (lens == 2 ? float3(1.0f,0.93f,0.81f) : float3(1.0f,0.66f,0.39f));
    float3 glow = 4.5f * exp2(-r*r*2.6f) + tint * (0.9f / (1.0f + 0.38f*r*r));
    // Integrate the blade streaks over a finite width even at preview scale.
    float width = max(pixel, radius * 0.061f);
    float2 a = abs(ray) / width;
    float2 b = abs(float2(ray.x + ray.y, ray.x - ray.y)) * (0.70710678f / width);
    float star = exp2(-min(a.x,a.y)) + 0.58f * exp2(-min(b.x,b.y));
    glow += tint * star * exp2(-0.38f*r) * (lens == 2 ? 0.87f : 0.45f);
    float3 ghosts;
    if (lens == 0) {
        ghosts = float3(0.13f,0.08f,0.04f) * sourcePupil(q - axis,0.172f,0.047f,pixel)
               + float3(0.04f,0.17f,0.12f) * sourcePupil(q + axis*0.52f,0.036f,0.16f,pixel)
               + float3(0.21f,0.087f,0.044f) * sourcePupil(q + axis*1.20f,0.085f,0.112f,pixel)
               + float3(0.10f,0.17f,0.25f) * sourcePupil(q - axis*0.36f,0.013f,0.48f,pixel);
    } else if (lens == 1) {
        ghosts = float3(0.07f,0.13f,0.24f) * sourcePupil(q + axis*0.92f,0.137f,0.32f,pixel)
               + float3(0.16f,0.07f,0.13f) * sourcePupil(q - axis*0.15f,0.041f,0.22f,pixel);
    } else {
        ghosts = float3(0.28f,0.20f,0.08f) * sourcePupil(q + axis*1.34f,0.022f,0.19f,pixel)
               + float3(0.09f,0.13f,0.14f) * sourcePupil(q - axis,0.071f,0.065f,pixel);
    }
    return 1.0f - exp2(-p.a.z * (glow + ghosts));
}

// SDR grading in straight color. Keep the blend weights smooth at the
// boundaries between shadows, middle values and highlights.
static float3 sourceBasicGrade(float3 rgb, constant EffectParams& p) {
    const float3 Y = float3(0.2126f, 0.7152f, 0.0722f);
    float3 gains = exp2(float3(0.42f*p.a.x + 0.17f*p.a.y, -0.24f*p.a.y, -0.52f*p.a.x + 0.17f*p.a.y));
    rgb *= gains * (exp2(p.a.z) / dot(Y, gains));
    float luma = dot(Y, rgb);
    rgb += p.c.x * (rgb - luma);
    float y = saturate(luma);
    // A contrast pivot followed by an ordered quartic curve keeps a
    // grayscale ramp monotone even when the controls oppose one another.
    float k = exp2(p.a.w * 1.6f) - 1.0f;
    float t = saturate(0.5f + (y - 0.5f) * (1.0f + k) / (1.0f + 2.0f*k*abs(y - 0.5f)));
    float u = 1.0f - t;
    float black = p.b.w * 0.23f, white = 1.0f + p.b.z * 0.23f;
    float shadow = max(black, 0.25f + p.b.y * 0.25f);
    float light = min(white, 0.75f + p.b.x * 0.25f);
    float tone = u*u*u*(u*black + 4.0f*t*shadow) + 3.0f*u*u*t*t
               + t*t*t*(4.0f*u*light + t*white);
    rgb += tone - y;
    return mix(rgb, float3(0.14f) + 0.75f * rgb, p.c.y);
}

kernel void fxSourceAE(texture2d<half,access::sample> src [[texture(0)]],
                       texture2d<half,access::write> dst [[texture(1)]],
                       texture2d<half,access::sample> aux [[texture(2)]],
                       constant EffectParams& p [[buffer(0)]], uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    constexpr sampler s(coord::pixel, address::clamp_to_zero, filter::linear);
    float2 xy = float2(gid) + 0.5f;
    if (p.i.x == 16u) {
        dst.write(half4(sourceAEUpscale(src,xy,p)),gid);
        return;
    }
    if (p.i.x == 15u) {
        float2 q = sourceWarpPoint(xy, p);
        float2 dx = sourceWarpPoint(xy + float2(0.5f, 0), p) - q;
        float2 dy = sourceWarpPoint(xy + float2(0, 0.5f), p) - q;
        if (!all(isfinite(q)) || !all(isfinite(dx)) || !all(isfinite(dy))) {
            dst.write(half4(0), gid);
            return;
        }
        if (max(dot(dx,dx), dot(dy,dy)) <= 0.36f) {
            dst.write(src.sample(s, q), gid);
        } else {
            // Integrate a compressed footprint in premultiplied space.
            float2 a = (dx + dy) * 0.5f, b = (dx - dy) * 0.5f;
            half4 c = src.sample(s, q-a) + src.sample(s, q+a) + src.sample(s, q-b) + src.sample(s, q+b);
            dst.write(c * 0.25h, gid);
        }
        return;
    }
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
    if (p.i.x == 19u) {
        float3 light = sourceLens(xy, p) * (1.0f - p.a.w);
        c.rgb += light * max(float3(0.0f), float3(c.a) - c.rgb);
    } else if (p.i.x == 17u) {
        float3 v = sourceBasicGrade(rgb, p);
        if (p.c.z != 0.0f && c.a > 0.0f) {
            // Sum premultiplied samples before division. Transparent neighbours
            // must not paint an outline into a partly covered foreground.
            float2 dx = float2(p.d.y, 0.0f), dy = dx.yx;
            float4 neighbours = float4(src.sample(s, xy-dx)) + float4(src.sample(s, xy+dx))
                              + float4(src.sample(s, xy-dy)) + float4(src.sample(s, xy+dy));
            if (neighbours.a > 1e-5f) {
                float3 base = sourceBasicGrade(neighbours.rgb / neighbours.a, p);
                v += clamp(v - base, float3(-0.20f), float3(0.20f)) * p.c.z;
            }
        }
        float chroma = saturate(max(v.r, max(v.g, v.b)) - min(v.r, min(v.g, v.b)));
        float gray = dot(v, float3(0.2126f, 0.7152f, 0.0722f));
        float gain = (1.0f + p.c.w * (1.0f - chroma)) * (1.0f + p.d.x);
        c.rgb = saturate(gray + (v - gray) * gain) * c.a;
    } else if (p.i.x == 18u) {
        float2 size = max(p.c.zw, float2(1.0f));
        float2 uv = abs((xy - p.c.xy) * 2.0f / size - 1.0f);
        float circular = length(uv * (size / min(size.x, size.y)));
        float radius = mix(length(uv), circular, max(p.a.z, 0.0f));
        radius = mix(radius, max(uv.x, uv.y), max(-p.a.z, 0.0f));
        float soft = max(1.0f / min(size.x, size.y), p.a.w * 0.72f);
        float middle = 0.25f + 1.16f * p.a.y;
        float weight = smoothstep(middle - soft, middle + soft, radius);
        c.rgb = saturate(rgb * exp2(p.a.x * weight)) * c.a;
    } else if (p.i.x == 0u) {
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
    } else if (p.i.x == 13u) {
        float3 v = saturate(rgb);
        float hi = max(v.r, max(v.g, v.b)), lo = min(v.r, min(v.g, v.b));
        float chroma = hi - lo, l = (hi + lo) * .5f;
        float sat = chroma / max(1e-6f, 1.0f - abs(2*l - 1));
        float h = 0;
        if (chroma > 1e-6f) {
            if (hi == v.r) h = (v.g - v.b) / chroma;
            else if (hi == v.g) h = (v.b - v.r) / chroma + 2;
            else h = (v.r - v.g) / chroma + 4;
            sat += p.a.z * (p.a.z > 0 ? 1 - sat : sat);
        }
        l += p.a.y * (p.a.y > 0 ? 1 - l : l);
        float3 wheel = abs(fract((float3(0,4,2) + h) / 6.0f + p.a.x) * 6.0f - 3.0f);
        c.rgb = saturate(l + (saturate(wheel - 1.0f) - 0.5f) * sat * (1.0f - abs(2*l-1))) * c.a;
    } else if (p.i.x == 14u) {
        // Central differences on a softened coverage field. Sampling either
        // side of the light axis keeps diagonal text and curved holes smooth.
        float2 axis = p.a.xy * max(.5f, p.a.w * .6f);
        float2 crossAxis = float2(-axis.y, axis.x) * .45f;
        float slope = 0;
        for (int tap = -1; tap <= 1; ++tap) {
            float2 center = xy + crossAxis * float(tap);
            float back = float(aux.sample(s, center - axis).a);
            float front = float(aux.sample(s, center + axis).a);
            slope += (back - front) * (tap == 0 ? .5f : .25f);
        }
        float gain = clamp(slope * p.a.z * min(1.0f, p.a.w) * 1.3f, -1.0f, 1.0f);
        c.rgb = mix(c.rgb, gain > 0 ? p.b.rgb * c.a : float3(0), abs(gain));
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

// Evaluate all active color ranges against the original hue. Four ordered
// handles bound a flat central interval and independently feathered sides.
kernel void fxSourceHueRanges(texture2d<half,access::read> src [[texture(0)]],
                              texture2d<half,access::write> dst [[texture(1)]],
                              constant EffectParams& p [[buffer(0)]],
                              constant float4* ranges [[buffer(1)]],
                              uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    float4 c = float4(src.read(gid));
    if (c.a <= 0.0f) { dst.write(half4(0), gid); return; }
    float3 rgb = saturate(c.rgb / c.a);
    float hi = max(rgb.r, max(rgb.g, rgb.b)), lo = min(rgb.r, min(rgb.g, rgb.b));
    float chroma = hi - lo, l = (hi + lo) * .5f;
    float3 adjust = p.a.xyz;
    if (chroma > 1e-6f) {
        float hue;
        if (hi == rgb.r) hue = (rgb.g - rgb.b) / chroma;
        else if (hi == rgb.g) hue = (rgb.b - rgb.r) / chroma + 2;
        else hue = (rgb.r - rgb.g) / chroma + 4;
        float degrees = fract(hue / 6.0f) * 360.0f;
        for (uint n = 0; n < p.i.x; ++n) {
            float4 range = ranges[2*n];
            float h = degrees < range.x ? degrees + 360.0f : degrees;
            if (h > range.w) continue;
            float amount = h < range.y ? (h-range.x)/max(.0001f,range.y-range.x) :
                           h > range.z ? (range.w-h)/max(.0001f,range.w-range.z) : 1.0f;
            adjust += saturate(amount) * ranges[2*n+1].xyz;
        }
        float3 wheel = abs(fract((float3(0,4,2) + hue) / 6.0f + adjust.x) * 6.0f - 3.0f);
        float maxChroma = 1.0f - abs(2.0f*l-1.0f);
        float span = adjust.y > 0 ? min(maxChroma, chroma/max(.0001f,1-adjust.y)) :
                                     chroma * max(0.0f,1.0f+adjust.y);
        rgb = l + (saturate(wheel-1.0f) - .5f) * span;
    }
    rgb = mix(rgb, float3(adjust.z > 0 ? 1.0f : 0.0f), saturate(abs(adjust.z)));
    dst.write(half4(float4(saturate(rgb) * c.a, c.a)),gid);
}

inline float sourceCurveSample(constant uchar *table, float value) {
    float index = saturate(value) * 255.0f;
    uint left = min(uint(index), 254u);
    return mix(float(table[left]), float(table[left + 1u]), index - float(left)) / 255.0f;
}

kernel void fxSourceCurves(texture2d<half, access::read> src [[texture(0)]],
                           texture2d<half, access::write> dst [[texture(1)]],
                           constant EffectParams& p [[buffer(0)]],
                           constant uchar *table [[buffer(1)]],
                           uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    float4 pixel = float4(src.read(gid));
    if (pixel.a <= 0.0f) { dst.write(half4(0), gid); return; }
    float3 straight = pixel.rgb / pixel.a;
    float3 channels;
    for (uint i = 0; i < 3; ++i) {
        float component = sourceCurveSample(table + (i+1u)*256u, straight[i]);
        channels[i] = sourceCurveSample(table, component);
    }
    float alpha = sourceCurveSample(table + 1024u, pixel.a);
    dst.write(half4(mix(pixel, float4(channels * alpha, alpha), p.a.x)), gid);
}
