#include <metal_stdlib>
using namespace metal;

struct XMLControls { float4 a; float4 b; float4 c; float4 d; uint4 mode; };

static float3 sourceYUV(float3 c) {
    return float3(dot(c, float3(.299f,.587f,.114f)), dot(c, float3(-.14713f,-.28886f,.436f)),
                  dot(c, float3(.615f,-.51499f,-.10001f)));
}

kernel void fxSourceXML(texture2d<half,access::read> src [[texture(0)]],
                        texture2d<half,access::write> dst [[texture(1)]],
                        constant XMLControls& p [[buffer(0)]], uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    float4 c = float4(src.read(gid));
    if (p.mode.x == 0u || c.a <= 0) {
        dst.write(half4(c * (c.a <= 0 ? 0.0f : p.a.x)),gid);
        return;
    }
    if (p.mode.x == 3u) {
        // Integrate overlap at each pixel. This keeps slow subpixel changes smooth
        // and leaves effect padding and the layer's alpha untouched.
        float2 q = float2(gid) - p.c.xy;
        float x = saturate(min(q.x + 1.0f, p.c.z) - max(0.0f, q.x));
        float top = saturate(min(q.y + 1.0f, p.a.x) - max(0.0f, q.y));
        float bottom = saturate(min(q.y + 1.0f, p.c.w) - max(p.c.w - p.a.x, q.y));
        c.rgb *= 1.0f - x * saturate(top + bottom);
        dst.write(half4(c), gid);
        return;
    }
    float3 rgb = c.rgb / max(1e-6f,c.a);
    float3 delta = sourceYUV(rgb - p.a.rgb);
    if (p.mode.x == 1u) {
        float d = length(delta * float3(.25f,1,1));
        float mask = smoothstep(p.b.x - .5f*p.b.y,p.b.x + .5f*p.b.y,d);
        if (p.b.w > 0) mask = 1-mask;
        if (p.b.z > 0) c = max(float4(0), c - p.a*(1-mask));
        float2 local = float2(gid)+0.5f-p.c.xy;
        if (any(local <= 0.5f) || any(local >= p.c.zw-0.5f)) mask = 0;
        c = float4(c.rgb,1.0f) * (mask * c.a);
    } else {
        float d = length(delta * float3(.5f,4,4));
        float hi = min(4.0f, p.c.x+p.c.y);
        float lo = min(hi-.0005f,max(0.0f,p.c.x-p.c.y));
        float weight = (1.0f-smoothstep(lo,hi,d))*p.c.z*p.b.a;
        float3 adjusted = rgb-p.a.rgb+p.b.rgb;
        if (p.c.w > 0) {
            float3 yuv = sourceYUV(p.b.rgb);
            adjusted = sourceYUV(rgb).x + yuv.y*float3(0,-.39465f,2.03211f)
                     + yuv.z*float3(1.13983f,-.58060f,0);
        }
        c.rgb = mix(c.rgb, adjusted*c.a,weight);
    }
    dst.write(half4(c),gid);
}
