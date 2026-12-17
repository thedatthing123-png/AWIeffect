#include <metal_stdlib>
using namespace metal;

struct SphereSourceParams { float4 a; float4 b; float4 c; float4 d; uint4 i; };

// Sample a longitude seam across the two edges of the unpadded source.
// Clamping the polar coordinate prevents a top-to-bottom leak at the poles.
static inline float4 sphereUVSample(texture2d<half, access::sample> src, float3 n, float4 rect) {
    constexpr sampler linearPixel(coord::pixel, address::clamp_to_zero, filter::linear);
    float u = dot(n.xz,n.xz) < 1e-12f ? 0.5f : 0.5f + atan2(n.x,n.z) * (0.5f/M_PI_F);
    float v = 0.5f + asin(clamp(n.y,-1.0f,1.0f))/M_PI_F;
    float2 size = max(float2(1),rect.zw);
    float2 pt = float2(fract(u), v) * size;
    float2 safe = clamp(pt, float2(0.5f), size-0.5f);
    float4 tap = float4(src.sample(linearPixel, rect.xy+safe));
    float weight = abs(pt.x-safe.x);
    if (weight > 0.0f) {
        safe.x = pt.x < 0.5f ? size.x-0.5f : 0.5f;
        tap = mix(tap, float4(src.sample(linearPixel,rect.xy+safe)), weight);
    }
    return tap;
}

static inline float4 sphereSide(texture2d<half, access::sample> src, float3 hit, bool inner,
                                constant SphereSourceParams& p, constant float4* terms) {
    float3 object = terms[0].xyz * hit.x + terms[1].xyz * hit.y + terms[2].xyz * hit.z;
    float4 albedo = sphereUVSample(src, object, p.a);
    float3 normal = inner ? -hit : hit;
    float incidence = max(dot(normal, p.d.xyz), 0.0f);
    float rough = clamp(p.c.w, 0.001f, 1.0f);
    float shine = incidence > 0.0f ? pow(saturate(reflect(-p.d.xyz,normal).z), 1.0f/rough) : 0.0f;
    float3 highlight = mix(float3(albedo.a),albedo.rgb,saturate(p.b.w)) * (p.c.z*shine);
    float3 lamp = terms[3].rgb * p.d.w;
    return float4(albedo.rgb*p.c.x + lamp*(albedo.rgb*p.c.y*incidence + highlight), albedo.a);
}

kernel void fxSourceSphere(texture2d<half, access::sample> src [[texture(0)]],
                           texture2d<half, access::write> dst [[texture(1)]],
                           constant SphereSourceParams& p [[buffer(0)]],
                           constant float4* terms [[buffer(1)]], uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    float2 ray = float2(gid)+0.5f - (p.a.xy+p.b.xy*p.a.zw);
    float distance = length(ray), radius = p.b.z;
    if (radius <= 0.0f || distance >= radius+0.5f) { dst.write(half4(0),gid); return; }
    float2 xy = ray / max(radius,distance);
    float z = sqrt(max(0.0f,1.0f-dot(xy,xy)));
    float4 color = 0;
    if (p.i.x != 2u) color = sphereSide(src,float3(xy,z),false,p,terms);
    if (p.i.x != 1u && color.a < 1.0f) color += (1.0f-color.a)*sphereSide(src,float3(xy,-z),true,p,terms);
    dst.write(half4(color*saturate(radius-distance+0.5f)),gid);
}
