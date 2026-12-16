#include <metal_stdlib>
using namespace metal;

struct MorphControls { float4 a, b, c, d; uint4 i; };

// Backward mapping. Every output pixel asks where its two samples came from.
// Distances are in actual pixels so circles stay round on portrait material.
// A zero-length pair fixes a feature in place. Coincident pins share influence.
kernel void fxLandmarkMorph(texture2d<float, access::sample> source [[texture(0)]],
                            texture2d<float, access::write> result [[texture(1)]],
                            texture2d<float, access::sample> target [[texture(2)]],
                            constant MorphControls &p [[buffer(0)]],
                            constant float4 *pairs [[buffer(1)]],
                            uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= result.get_width() || gid.y >= result.get_height()) return;
    constexpr sampler clearEdge(coord::pixel, address::clamp_to_zero, filter::linear);
    constexpr sampler extendEdge(coord::pixel, address::clamp_to_edge, filter::linear);
    float2 xy = float2(gid) + 0.5f;
    float reach = p.c.x;
    float2 inset = min(xy - p.b.xy, p.b.xy + p.b.zw - xy);
    float edge = max(0.f, min(inset.x, inset.y));
    float fringe = reach / max(1.f, edge);
    float weight = 1.f + p.a.w * fringe * fringe * fringe * fringe;
    float4 offsets = 0.f;
    for (uint i = 0; i < min(p.i.x, 8u); ++i) {
        float4 ab = pairs[i];
        float2 d = ab.zw - ab.xy;
        float2 mid = mix(ab.xy, ab.zw, p.a.x) +
                     float2(-d.y, d.x) * (p.a.z * 2.f * p.a.x * (1.f - p.a.x));
        float2 r = xy - mid;
        float w = reach * reach / (dot(r, r) + 0.0625f);
        w *= w;
        weight += w;
        offsets += (ab - mid.xyxy) * w;
    }
    float4 coords = xy.xyxy + offsets / weight;
    float4 a, b;
    if (p.i.y) {
        float2 lo = p.b.xy + 0.5f, hi = max(lo, p.b.xy + p.b.zw - 0.5f);
        a = source.sample(extendEdge, clamp(coords.xy, lo, hi));
        b = target.sample(extendEdge, clamp(coords.zw, lo, hi));
    } else {
        a = source.sample(clearEdge, coords.xy);
        b = target.sample(clearEdge, coords.zw);
    }
    // Both inputs are already premultiplied. Preserve coverage at fine edges.
    result.write(mix(a, b, p.a.y), gid);
}
