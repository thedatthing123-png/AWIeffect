
#include <metal_stdlib>
using namespace metal;
struct GlassControls { float4 a,b,c,d; uint4 i; };
struct GlassEdge { float4 endpoints, center, pose; };
struct GlassVarying {
    float4 position [[position]];
    float2 texel [[centroid_perspective]];
    float distanceToCut [[centroid_perspective]];
    float4 light;
    float2 offset;
};

static float3 glassRotate(float3 v, float3 axis, float angle) {
    float co = cos(angle);
    return co*v + sin(angle)*cross(axis,v) + (1.f-co)*axis*dot(axis,v);
}

vertex GlassVarying glassShardVertex(uint id [[vertex_id]], uint instance [[instance_id]],
                                     device const GlassEdge* edges [[buffer(0)]],
                                     constant GlassControls& u [[buffer(1)]]) {
    GlassEdge face = edges[instance];
    float2 a = face.endpoints.xy, b = face.endpoints.zw, center = face.center.xy;
    float2 pixel = id==0 ? center : ((id==1 || id==3 || id==6 || id==8) ? a : b);
    bool wall = id>=3;
    bool back = id==5 || id==7 || id==8;
    float spin = face.pose.y, depth = face.pose.z;
    float2 direction = center-u.a.zw;
    direction /= max(.0001f,length(direction));
    float2 side = float2(-direction.y,direction.x);
    float progress = u.b.x;
    float delay = face.pose.x;
    float crack = smoothstep(.0f,.085f,progress-.47f*(delay-.1f));
    float age = u.i.x != 0u ? 0.f : saturate((progress-delay)/max(.001f,1.f-delay));
    float open = age*(1.66f-.66f*age);
    float2 flight = direction*(.63f+.85f*depth) + side*spin*.44f;
    float3 axis = normalize(float3(cos(6.28f*depth),sin(6.28f*depth),spin*.7f));
    float angle = u.b.z*open*spin;
    float3 normal = glassRotate(float3(0,0,1),axis,angle);
    float thickness = min(u.c.x,.28f*face.pose.w);
    float3 v = glassRotate(float3(pixel-center,back ? -thickness : 0.f),axis,angle);
    float2 pane = center+v.xy + flight*u.b.y*open + float2(0,u.b.w*age*age);
    float focal = 1.7f*length(u.a.xy);
    float w = max(.42f, 1.f-v.z/focal-.35f*open*(depth-.3f));
    float2 anchor = u.a.zw/u.a.xy;
    float2 ndc = ((pane-u.a.zw)/u.a.xy + (anchor-.5f)*w)*float2(2.f,-2.f);
    float2 edge = normalize(b-a);
    float2 light = float2(cos(u.c.z),sin(u.c.z));
    float incidence = dot(float2(edge.y,-edge.x),light);
    float fresnel = pow(1.f-saturate(abs(normal.z)),3.f);
    float gleam = smoothstep(.72f,1.f,dot(normal,normalize(float3(light,.85f))));
    float reflection = crack*(.035f*depth+.45f*fresnel+.65f*gleam);
    float glint = crack*(.13f+.87f*pow(saturate(.5f+.5f*incidence),3.f));
    float opacity = 1.f-smoothstep(.68f+.12f*depth,1.f,age);
    GlassVarying out;
    out.position = float4(ndc,.5f*w,w);
    out.texel = pixel;
    out.distanceToCut = id==0 ? face.center.z : 0.f;
    out.light = float4(reflection,glint*face.center.w,wall ? 1.f : 0.f,opacity);
    out.offset = (normal.xy+spin*direction*.3f)*u.c.w*crack;
    return out;
}

fragment half4 glassShardFragment(GlassVarying in [[stage_in]],
                                  texture2d<half,access::sample> src [[texture(0)]],
                                  constant GlassControls& u [[buffer(1)]]) {
    constexpr sampler linearGlass(coord::pixel,filter::linear,address::clamp_to_edge);
    float4 c = float4(src.sample(linearGlass,in.texel+in.offset));
    float d = in.distanceToCut/max(.25f,length(float2(dfdx(in.distanceToCut),dfdy(in.distanceToCut))));
    float glint = in.light.y*(1.f-smoothstep(.18f,1.24f,d));
    float bevel = (1.f-smoothstep(.5f,3.2f,d))*in.light.y*.16f;
    float rim = saturate((glint+bevel+in.light.x)*u.c.y*u.d.w);
    c.rgb *= 1.f-.48f*in.light.z;
    c.rgb = mix(c.rgb,c.a*u.d.rgb,rim);
    return half4(c*in.light.w);
}
