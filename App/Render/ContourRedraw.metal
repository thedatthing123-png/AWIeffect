#include <metal_stdlib>
using namespace metal;
struct EffectParams { float4 a; float4 b; float4 c; float4 d; uint4 i; };

// Independent x/y lattice values. Interpolate drawings in time without moving the paper.
static inline float2 paperHash(float2 q, float n) {
    float3 h = fract(float3(q,n) * float3(.1031f,.1030f,.0973f));
    h += dot(h, h.yzx + 33.33f);
    return fract((h.xx+h.yz)*h.zy)*2.f-1.f;
}
static inline float2 paperField(float2 q, float n) {
    float2 i = floor(q), f = smoothstep(0.f,1.f,fract(q));
    return mix(mix(paperHash(i,n),paperHash(i+float2(1,0),n),f.x),
               mix(paperHash(i+float2(0,1),n),paperHash(i+1.f,n),f.x),f.y);
}
static inline float2 paperDrawing(float2 q, float t, float seed) {
    float n = floor(t) + seed;
    return mix(paperField(q,n),paperField(q,n+1.f),smoothstep(0.f,1.f,fract(t)));
}
kernel void fxContourRedraw(texture2d<half,access::sample> src [[texture(0)]],
                            texture2d<half,access::write> dst [[texture(1)]],
                            constant EffectParams& p [[buffer(0)]], uint2 gid [[thread_position_in_grid]]) {
    if (gid.x>=dst.get_width() || gid.y>=dst.get_height()) return;
    constexpr sampler s(coord::pixel, address::clamp_to_zero, filter::linear);
    float2 xy = float2(gid)+.5f, local = xy-p.c.xy;
    float2 broad = local/p.a.y;
    float2 delta = p.a.x * (.72f*paperDrawing(broad,p.b.x,p.b.y)
                         + .28f*paperDrawing(broad*2.13f,p.b.x,17.f+p.b.y));
    // Apply fine detail in the displaced coordinates to keep the strokes on the contours.
    float2 detail = (local+delta)/p.a.w;
    float2 grit = float2(0);
    float weight = .58f, wavelength = p.a.w;
    for (int i=0;i<5 && wavelength>=1.f;i++) {
        grit += weight*paperDrawing(detail,p.b.x,p.b.y+67.f+float(i)*11.f);
        detail = float2(.8f*detail.x-.6f*detail.y,.6f*detail.x+.8f*detail.y)*2.f;
        wavelength *= .5f;
        weight *= .45f;
    }
    delta += grit*p.a.z*p.a.w;
    if (p.b.z>.5f) {
        float2 border = min(local,p.c.zw-local)-.5f;
        delta *= smoothstep(0.f,max(1.f,2.f*(p.a.x+p.a.z*p.a.w)),min(border.x,border.y));
    }
    dst.write(src.sample(s,xy+delta),gid);
}
