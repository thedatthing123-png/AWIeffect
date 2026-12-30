#include <metal_stdlib>
using namespace metal;
struct DeepParams { float4 a,b,c,d; uint4 i; };
constexpr sampler deepSampler(coord::normalized, address::clamp_to_zero, filter::linear);

// Input is premultiplied display RGB. Threshold straight color before averaging so
// a one-pixel sign does not vanish when a reduction cell also contains black.
static float4 deepEmitter(float4 s, constant DeepParams& p) {
    if (s.a <= 1e-6) return float4(0);
    float3 color = max(s.rgb / s.a, 0.0);
    float key = dot(color, float3(0.2126,0.7152,0.0722));
    if (p.i.y == 1u) key = max(color.r,max(color.g,color.b));
    else if (p.i.y == 2u) { key = s.a; color = float3(1); }
    else if (p.i.y >= 3u && p.i.y <= 5u) key = color[p.i.y - 3u];
    float gate = p.a.x > 1e-6 ? smoothstep(p.a.x-p.a.y,p.a.x+p.a.y,key) : 1.0;
    if (p.a.z > 0.5) color = pow(min(color, float3(128.0)),float3(2.2));
    return float4(color,1) * (s.a * gate);
}

kernel void fxDeepReduce(texture2d<half, access::sample> src [[texture(0)]],
                         texture2d<half, access::write> dst [[texture(1)]],
                         uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    const float2 uv = (float2(gid)+0.5)/float2(dst.get_width(),dst.get_height());
    // A separable [1 3 3 1] filter from four bilinear fetches for a 2:1 step.
    const float2 d = 0.75/float2(src.get_width(),src.get_height());
    const float2 f = float2(d.x,-d.y);
    float4 sum = float4(src.sample(deepSampler,uv-d)) + float4(src.sample(deepSampler,uv+d))
               + float4(src.sample(deepSampler,uv-f)) + float4(src.sample(deepSampler,uv+f));
    dst.write(half4(sum * 0.25),gid);
}

kernel void fxDeepMerge(texture2d<half, access::read> band [[texture(0)]],
                        texture2d<half, access::write> dst [[texture(1)]],
                        texture2d<half, access::sample> broader [[texture(2)]],
                        constant DeepParams& p [[buffer(0)]], uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    const float2 uv = (float2(gid)+0.5)/float2(dst.get_width(),dst.get_height());
    float4 sum = float4(band.read(gid)) * p.a.x;
    if (p.i.x != 0u) sum += float4(broader.sample(deepSampler,uv));
    dst.write(half4(sum),gid);
}

kernel void fxDeepSource(texture2d<half, access::sample> src [[texture(0)]], texture2d<half, access::write> dst [[texture(1)]],
                         constant DeepParams& p [[buffer(0)]], uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    float2 uv = (float2(gid)+0.5)/float2(dst.get_width(),dst.get_height());
    if (p.i.x == 1u) {
        const float2 grid = float2(dst.get_width(),dst.get_height());
        const uint2 n = uint2(clamp(ceil(float2(src.get_width(),src.get_height()) / grid),1.0,6.0));
        float4 total = float4(0);
        for (uint j = 0; j < n.y; ++j) {
            for (uint i = 0; i < n.x; ++i) {
                float2 at = (float2(gid) + (float2(i,j) + 0.5)/float2(n)) / grid;
                total += deepEmitter(float4(src.sample(deepSampler,at)),p);
            }
        }
        dst.write(half4(total / float(n.x*n.y)),gid);
        return;
    }
    float4 s = float4(src.sample(deepSampler,uv));
    float3 color = s.a > 1e-6 ? max(s.rgb/s.a,0.0) : float3(0);
    float luminance = dot(color,float3(0.2126,0.7152,0.0722));
    float threshold = p.a.x > 1e-6 ? smoothstep(p.a.x-p.a.y,p.a.x+p.a.y,luminance) : 1.0;
    if (p.a.z > 0.5) color = pow(color,float3(2.2));
    dst.write(half4(float4(color*s.a*threshold,s.a*threshold)),gid);
}

kernel void fxDeepAccumulate(texture2d<half, access::read> src [[texture(0)]], texture2d<half, access::write> dst [[texture(1)]],
                             texture2d<half, access::sample> level [[texture(2)]], constant DeepParams& p [[buffer(0)]], uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    float2 uv = (float2(gid)+0.5)/float2(dst.get_width(),dst.get_height());
    dst.write(half4(float4(src.read(gid))+float4(level.sample(deepSampler,uv))*p.a.x),gid);
}

kernel void fxDeepComposite(texture2d<half, access::sample> src [[texture(0)]], texture2d<half, access::write> dst [[texture(1)]],
                            texture2d<half, access::sample> glow [[texture(2)]], constant DeepParams& p [[buffer(0)]], uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    float2 uv = (float2(gid)+0.5)/float2(dst.get_width(),dst.get_height());
    float4 original = float4(src.sample(deepSampler,uv));
    float3 light = max(float3(glow.sample(deepSampler,uv).rgb)*p.b.rgb*p.a.x,0.0);
    if (p.a.z > 0.5) light = pow(light,float3(1.0/2.2));
    float gray = dot(light,float3(0.2126,0.7152,0.0722));
    light = max(mix(float3(gray),light,1+p.a.y),0.0);
    float peak = max(light.r,max(light.g,light.b));
    if (p.i.y == 1u) {
        // Shoulder affects the emission only. A bright colored light should never
        // rescale the entire original pixel, including its unlit channels.
        float soft = 1.0 - exp(-peak);
        float level = mix(min(peak,1.0), soft/(1.0 + 0.4*soft), p.c.x);
        light *= level / max(peak, 1e-7);
        float4 emission = float4(light,level);
        float4 outputColor = p.i.x != 0u ? emission : original + emission * max(1.0-original,0.0);
        dst.write(half4(mix(original,outputColor,p.a.w)),gid);
        return;
    }
    // Smooth hue-preserving shoulder keeps high exposure finite without channel clipping.
    if (peak > 0) light *= (1-exp(-peak))/peak;
    float coverage = clamp(max(light.r,max(light.g,light.b)),0.0,1.0);
    float4 result = p.i.x != 0 ? float4(light,coverage) : float4(original.rgb+light,original.a+coverage*(1-original.a));
    float maximum = max(result.r,max(result.g,result.b));
    if (maximum > result.a && maximum > 0) result.rgb *= result.a/maximum;
    dst.write(half4(mix(original,result,p.a.w)),gid);
}

kernel void fxProxyPremultiply(texture2d<half, access::read> src [[texture(0)]], texture2d<half, access::write> dst [[texture(1)]], uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    half4 color = src.read(gid); color.rgb *= color.a; dst.write(color,gid);
}
