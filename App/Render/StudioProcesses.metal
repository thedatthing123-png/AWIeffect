#include <metal_stdlib>
using namespace metal;
struct StudioPlateParams { float4 a; float4 b; float4 c; float4 d; uint4 i; };
constexpr sampler studioLinear(address::clamp_to_edge, filter::linear, coord::pixel);

inline float studioLuma(float3 rgb) { return dot(rgb,float3(.2126f,.7152f,.0722f)); }
inline float3 studioStraight(float4 s) { return s.rgb / max(s.a,0.0001f); }

kernel void fxStudioPlate(texture2d<half,access::sample> src [[texture(0)]],
                          texture2d<half,access::write> dst [[texture(1)]],
                          constant StudioPlateParams& p [[buffer(0)]],
                          uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    float2 pos=float2(gid)+.5f;
    float4 base=float4(src.sample(studioLinear,pos));
    float strength=saturate(p.a.x), r=max(.001f,p.a.y), gate=saturate(p.a.z);
    if ((base.a<.0001f && p.i.x!=3u) || strength<=0.f) { dst.write(half4(base),gid); return; }
    float3 rgb=studioStraight(base);
    float Y=studioLuma(rgb);
    float3 result=rgb;
    if (p.i.x==0u) {
        // Spread requires support from multiple directions. A single isolated dark neighbor
        // cannot dilate an entire line. Use a soft optical-density mask near corners.
        float3 absorb=float3(0);
        float support=0.f;
        for(int i=0;i<12;i++) {
            float a=float(i)*.52359878f;
            float4 q=float4(src.sample(studioLinear,pos+float2(cos(a),sin(a))*r));
            float3 c=studioStraight(q);
            float k=q.a*(1.f-smoothstep(gate-.13f,gate+.13f,studioLuma(c)));
            support+=k;
            absorb+=k*c;
        }
        float coverage=smoothstep(2.5f,8.5f,support);
        result=mix(rgb,min(rgb,absorb/max(.001f,support)),coverage);
    } else if (p.i.x==1u) {
        float2 dir=float2(cos(p.a.w),sin(p.a.w));
        float edge=0.f;
        for(int i=1;i<=7;i++) {
            float u=float(i)/7.f;
            float4 q=float4(src.sample(studioLinear,pos+dir*(r*u)));
            float difference=max(base.a-q.a,(Y-studioLuma(studioStraight(q)))*q.a);
            edge=max(edge,smoothstep(gate*.86f,gate*.86f+.14f,difference)*(1.f-u*u*.85f));
        }
        result=rgb+(1.f-saturate(rgb))*p.b.rgb*edge*p.b.a;
    } else if (p.i.x==2u) {
        float2 uv=pos/max(2.f,r);
        float t=p.d.x*2.f;
        uv+=.19f*float2(sin(uv.y*2.7f+t),cos(uv.x*2.3f-t*.73f));
        float2 cell=floor(uv);
        float2 f=fract(uv);
        float first=20.f, second=20.f;
        for(int j=-1;j<=1;j++) for(int i=-1;i<=1;i++) {
            float2 g=float2(i,j), k=cell+g;
            float2 seed=float2(dot(k,float2(1.37f,7.23f)),dot(k,float2(4.93f,2.13f)));
            float2 v=g+.5f+.37f*sin(seed+float2(t,t*.69f))-f;
            float sq=dot(v,v);
            second=min(second,max(first,sq));
            first=min(first,sq);
        }
        float separation=sqrt(second)-sqrt(first);
        float width=max(1.5f/r,mix(.36f,.028f,gate));
        float glow=1.f-smoothstep(0.f,width,separation);
        result=rgb+p.b.rgb*p.b.a*glow*smoothstep(.015f,.3f,Y)*(1.f-saturate(rgb));
    } else {
        float y=pos.y/float(dst.get_height());
        float dy=fract(y-p.d.x+.5f)-.5f;
        float band=1.f-smoothstep(.0f,max(.006f,gate*.5f),abs(dy));
        float shift=r*band*(.79f+.14f*sin(y*130.f+p.d.x*17.f)+.07f*cos(y*54.f-p.d.x*23.f));
        float4 a=float4(src.sample(studioLinear,pos+float2(shift,0)));
        float4 b=float4(src.sample(studioLinear,pos+float2(shift*1.29f,0)));
        float3 delayed=studioStraight(b);
        float3 color=studioLuma(studioStraight(a))+(delayed-studioLuma(delayed));
        // Blend premultiplied samples, including coverage, as the scanline moves.
        dst.write(half4(mix(base,float4(max(color,0.f)*a.a,a.a),strength*band)),gid);
        return;
    }
    dst.write(half4(float4(mix(rgb,result,strength)*base.a,base.a)),gid);
}
