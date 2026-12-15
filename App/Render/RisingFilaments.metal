#include <metal_stdlib>
using namespace metal;
struct EffectParams { float4 a; float4 b; float4 c; float4 d; uint4 i; };

kernel void fxRisingFilaments(texture2d<half,access::read> src [[texture(0)]],
                               texture2d<half,access::write> dst [[texture(1)]],
                               constant EffectParams& p [[buffer(0)]],
                               constant float4* bins [[buffer(1)]],uint2 gid [[thread_position_in_grid]]) {
    if (gid.x>=dst.get_width() || gid.y>=dst.get_height()) return;
    float4 c = float4(src.read(gid));
    float2 size = max(float2(1),p.a.zw);
    float2 uv = (float2(gid)+.5f-p.a.xy)/size;
    if (c.a<=0.f || any(uv<0.f) || any(uv>1.f)) { dst.write(half4(c*p.c.w),gid); return; }
    float unit = min(size.x,size.y);
    float3 light = float3(0);
    // Look only in bins intersecting the maximum sway + glow footprint.
    float reach = .13f + .034f*p.c.x + 2.f/size.x;
    int left = clamp(int((uv.x-reach)*16.f),0,15);
    int right = clamp(int((uv.x+reach)*16.f),0,15);
    int last = int(bins[right].y);
    for(int i=int(bins[left].x); i<last; ++i) {
        float4 h = bins[i];
        float dy = uv.y-h.y;
        float radius = (.0027f+.0045f*h.z*h.z)*unit*p.c.x;
        float w = max(.8f,radius);
        float span = .068f+.145f*h.z;
        if (dy*size.y < -4.f*w || dy>span || abs(uv.x-h.x)*size.x > 4.f*w+abs(dy)*size.x*.67f) continue;
        float age = saturate(dy/span);
        float theta = h.w+9.f*max(0.f,dy);
        float bend = .044f*(sin(theta)-sin(h.w))+.012f*(sin(2.3f*theta)-sin(2.3f*h.w));
        float dx = (uv.x-h.x-bend)*size.x;
        float taper = 1.f-age;
        float r = dx/w;
        float axial = dy*size.y/w;
        float d2 = r*r+.67f*axial*axial;
        float focus = saturate(radius/.8f);
        float glow = exp(-.35f*d2)*.37f;
        float core = exp(-1.8f*d2);
        float strand = dx/max(.62f,w*.43f*taper);
        float wake = exp(-strand*strand)*taper*taper*smoothstep(-.4f,.8f,axial)
            *(.72f+.28f*cos(age*18.f*p.c.y+h.w));
        float3 whiteHot = mix(p.b.rgb,float3(1.f,.90f,.72f),.67f);
        light += (whiteHot*core+p.b.rgb*(glow+wake))*(.45f+.95f*h.z)*focus;
    }
    c.rgb += (c.a-c.rgb)*(1.f-exp(-light*p.c.z*p.b.a));
    dst.write(half4(c*p.c.w),gid);
}
