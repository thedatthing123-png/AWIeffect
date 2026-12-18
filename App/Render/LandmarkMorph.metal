#include <metal_stdlib>
using namespace metal;

struct MorphControls { float4 a, b, c, d; uint4 i; };

// Inside boundary seeds let growing contours borrow ink from the nearest edge.
static float2 morphSeed(texture2d<float,access::sample> tex, float2 q, float2 pitch) {
    constexpr sampler s(coord::pixel,address::clamp_to_zero,filter::linear);
    if (tex.sample(s,q).a < 0.5f) return float2(-1.f);
    float2 dx = float2(pitch.x,0), dy = float2(0,pitch.y);
    float adjacent = min(min(tex.sample(s,q+dx).a,tex.sample(s,q-dx).a),
                         min(tex.sample(s,q+dy).a,tex.sample(s,q-dy).a));
    return adjacent < 0.5f ? floor(q/pitch) : float2(-1.f);
}

kernel void fxMorphSeeds(texture2d<float,access::sample> src [[texture(0)]],
                         texture2d<float,access::write> dst [[texture(1)]],
                         texture2d<float,access::sample> ref [[texture(2)]],
                         constant MorphControls &p [[buffer(0)]], uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    float2 q = (float2(gid)+0.5f)*p.d.zw;
    dst.write(float4(morphSeed(src,q,p.d.zw),morphSeed(ref,q,p.d.zw)),gid);
}

kernel void fxMorphJump(texture2d<float,access::read> src [[texture(0)]],
                        texture2d<float,access::write> dst [[texture(1)]],
                        constant MorphControls &p [[buffer(0)]], uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    float4 best = -1.f;
    float2 cost = 1e20f;
    for (int y=-1;y<=1;++y) for (int x=-1;x<=1;++x) {
        uint2 at = uint2(int2(gid)+int2(x,y)*int(p.i.w));
        if (at.x >= src.get_width() || at.y >= src.get_height()) continue;
        float4 seed = src.read(at);
        float4 d = (seed-float2(gid).xyxy)*p.d.zwzw;
        float2 c = float2(dot(d.xy,d.xy),dot(d.zw,d.zw));
        if (seed.x>=0 && c.x<cost.x) { best.xy=seed.xy; cost.x=c.x; }
        if (seed.z>=0 && c.y<cost.y) { best.zw=seed.zw; cost.y=c.y; }
    }
    dst.write(best,gid);
}

static float4 morphInk(texture2d<float,access::sample> tex, float4 pixel, float2 xy, float2 seed, float2 pitch) {
    constexpr sampler edge(coord::pixel,address::clamp_to_edge,filter::linear);
    float2 q = (seed+0.5f)*pitch;
    float dist = distance(q,xy);
    float halfPixel = 0.25f*(pitch.x+pitch.y);
    float sd = pixel.a >= 0.5f ? -(dist+halfPixel) : max(0.f,dist-halfPixel);
    if (pixel.a>0.001f && pixel.a<0.999f) sd = 0.5f-pixel.a;
    if (seed.x < 0.f) sd = (pixel.a<0.5f ? 1.f : -1.f)*max(float(tex.get_width()),float(tex.get_height()));
    float4 ink = pixel.a>0.01f || seed.x<0.f ? pixel : tex.sample(edge,q);
    return float4(ink.rgb/max(0.001f,ink.a),sd);
}

// Backward mapping. Every output pixel asks where its two samples came from.
// Distances are in actual pixels so circles stay round on portrait material.
// A zero-length pair fixes a feature in place. Coincident pins share influence.
kernel void fxLandmarkMorph(texture2d<float, access::sample> source [[texture(0)]],
                            texture2d<float, access::write> result [[texture(1)]],
                            texture2d<float, access::sample> target [[texture(2)]],
                            constant MorphControls &p [[buffer(0)]],
                            texture2d<float, access::read> field [[texture(3)]],
                            constant float4 *pairs [[buffer(1)]],
                            uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= result.get_width() || gid.y >= result.get_height()) return;
    constexpr sampler clearEdge(coord::pixel, address::clamp_to_zero, filter::linear);
    constexpr sampler extendEdge(coord::pixel, address::clamp_to_edge, filter::linear);
    float2 xy = float2(gid) + 0.5f;
    if (p.i.w == 2) {
        float blend = smoothstep(0.f, 1.f, p.a.x);
        result.write(mix(source.sample(clearEdge, xy), target.sample(clearEdge, xy), blend), gid);
        return;
    }
    float reach = p.c.x;
    float2 inset = min(xy - p.b.xy, p.b.xy + p.b.zw - xy);
    float edge = max(0.f, min(inset.x, inset.y));
    float fringe = reach / max(1.f, edge);
    float weight = 1.f + p.a.w * fringe * fringe * fringe * fringe;
    float sum = 0.f, variance = 0.f;
    float timeOffset = 0.f;
    const bool regional = p.i.z != 0;
    float2 mean = 0.f;
    float4 offset = 0.f, covariance = 0.f;
    for (uint i = 0; i < min(p.i.x, 8u); ++i) {
        float4 ab = pairs[i];
        float2 d = ab.zw - ab.xy;
        float pinTime = regional ? pairs[p.i.x + i].x : p.a.x;
        float2 mid = mix(ab.xy, ab.zw, pinTime) +
                     float2(-d.y, d.x) * (p.a.z * 2.f * pinTime * (1.f - pinTime));
        float2 relative = mid - xy;
        float w = reach * reach / (dot(relative, relative) + 0.0625f);
        w *= w;
        if (regional) {
            // A circular feather travels with the feature. Neighboring
            // landmarks share influence instead of creating a hard seam.
            float r2 = dot(relative, relative) * pairs[p.i.x + i].y;
            timeOffset += w * (pinTime - p.a.x) * (1.f - smoothstep(0.f, 1.f, r2));
        }
        // Weighted online covariance. Subtracting large sums of squares is
        // unstable within a fraction of a pixel of a pin, especially at 4K.
        float2 delta = relative - mean;
        float4 shift = ab - mid.xyxy - offset;
        float ratio = w / (sum + w);
        float crossWeight = sum * ratio;
        variance += crossWeight * dot(delta, delta);
        float2 perp = float2(-delta.y, delta.x);
        covariance += crossWeight * float4(dot(delta, shift.xy), dot(perp, shift.xy),
                                           dot(delta, shift.zw), dot(perp, shift.zw));
        mean += ratio * delta;
        offset += ratio * shift;
        sum += w;
    }
    // Fit a local turn and scale around the centroid of matching features.
    // Degenerate pairs revert to translation. Limit extreme stretch at folds.
    float4 c = covariance / max(variance, 1e-6f);
    c.xy *= min(1.f, 3.f / max(length(c.xy), 1e-6f));
    c.zw *= min(1.f, 3.f / max(length(c.zw), 1e-6f));
    float4 correction = c.xxzz * mean.xyxy + c.yyww * float4(-mean.y,mean.x,-mean.y,mean.x);
    float4 coords = xy.xyxy + (offset - p.c.y * correction) * (sum / (sum + weight));
    float4 a, b;
    if (p.i.y) {
        // Extend when a sample leaves the artwork. Outside it, keep the
        // pixel's existing margin (transparent padding, shadow or glow).
        // Clamping the whole buffer to the layer painted a solid box around
        // an unwarped input on the first and last in-between frames.
        float2 lo = min(xy, p.b.xy + 0.5f);
        float2 hi = max(xy, p.b.xy + p.b.zw - 0.5f);
        a = source.sample(extendEdge, clamp(coords.xy, lo, hi));
        b = target.sample(extendEdge, clamp(coords.zw, lo, hi));
    } else {
        a = source.sample(clearEdge, coords.xy);
        b = target.sample(clearEdge, coords.zw);
    }
    // Both inputs are already premultiplied. Preserve coverage at fine edges.
    float blend = p.a.y;
    if (regional) {
        float local = p.a.x + timeOffset / (sum + weight);
        float v = saturate((local - p.c.z) * p.c.w);
        blend = v * v * (3.f - 2.f * v);
    }
    if (p.i.w != 0) {
        // Interpolate signed distances, never alpha-crossfade the two silhouettes.
        float2 lim = float2(field.get_width(),field.get_height()) - 1.f;
        float2 sa = field.read(uint2(clamp(coords.xy/p.d.zw,float2(0),lim))).xy;
        float2 sb = field.read(uint2(clamp(coords.zw/p.d.zw,float2(0),lim))).zw;
        float4 ia = morphInk(source,a,coords.xy,sa,p.d.zw);
        float4 ib = morphInk(target,b,coords.zw,sb,p.d.zw);
        float travel = saturate(p.a.x + (regional ? timeOffset / (sum + weight) : 0.f));
        float bell = 4.f*travel*(1.f-travel);
        float dist = mix(ia.w,ib.w,travel) - bell*p.d.x;
        float feather = 0.75f + bell*p.d.y;
        float alpha = 1.f-smoothstep(-feather,feather,dist);
        float3 color = mix(ia.rgb,ib.rgb,blend);
        result.write(float4(color*alpha,alpha),gid);
        return;
    }
    result.write(mix(a, b, blend), gid);
}
