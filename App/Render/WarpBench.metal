#include <metal_stdlib>
using namespace metal;

struct WarpBenchParams { float4 a, b, c, d; uint4 i; };
constexpr sampler wbLinear(coord::pixel, address::clamp_to_zero, filter::linear);

static inline float4 wbSample(texture2d<half, access::sample> src, float2 q, constant WarpBenchParams& p,
                              bool finiteDomain) {
    float2 size = p.c.zw;
    if (finiteDomain && (any(q < 0.0f) || any(q >= size))) return float4(0);
    if (p.i.x == 2u) q = size * (1.0f - abs(2.0f*fract(q / (2.0f*size)) - 1.0f));
    if (finiteDomain || p.i.x != 0u) q = clamp(q, float2(0.5f), size-0.5f);
    return float4(src.sample(wbLinear, p.c.xy+q));
}

static inline float2 wbLattice(float2 pos, constant WarpBenchParams& p) {
    // Bernstein positions at the four corners have zero displacement.
    float2 uv = saturate(pos / p.c.zw), inv = 1.0f-uv;
    float2 mid = 2.0f*uv*inv;
    float2 displacement = mid.x*(inv.y*inv.y*p.a.xy + uv.y*uv.y*p.a.zw)
                        + mid.y*(inv.x*inv.x*p.b.xy + uv.x*uv.x*p.b.zw)
                        + mid.x*mid.y*p.d.xy;
    return pos - p.d.z*displacement*p.c.zw;
}

// Invert y = x + d w(|x|) along a line, in radius units. The derivative
// of the Wendland C2 kernel has magnitude <= 135/64. At |d| <= .45
// this leaves a positive Jacobian everywhere, including behind the grab.
static inline float2 wbGrab(float2 pos, constant WarpBenchParams& p) {
    float2 y = (pos-p.a.xy)/p.a.z;
    if (dot(y,y) >= 1.0f) return pos;
    float2 d = p.b.xy;
    float lo = 0.0f, hi = 1.0f, t = 0.5f;
    for (int step = 0; step < 10; ++step) {
        float2 x = y-t*d;
        float r = length(x), u = max(0.0f, 1.0f-r), cube = u*u*u;
        float f = t - cube*u*(1.0f+4.0f*r);
        if (abs(f) < 1e-6f) break;
        if (f > 0.0f) hi = t; else lo = t;
        float slope = 1.0f - 20.0f*cube*dot(x,d);
        float next = t - f/slope;
        t = next >= lo && next <= hi ? next : 0.5f*(lo+hi);
    }
    return pos - t*d*p.a.z;
}

// Elliptical grid, with k in [0,.5]. The inverse uses a rationalized
// quadratic root so coordinates do not lose significance near either axis.
static inline float2 wbDisc(float2 pos, constant WarpBenchParams& p) {
    float2 a = 2.0f*pos - p.c.zw;
    float k = p.a.z;
    if (p.i.z != 0u) {
        float2 q = a / p.c.zw;
        if (any(abs(q) > 1.0f)) return float2(-1);
        return 0.5f * (p.c.zw + p.a.xy*q*sqrt(max(1.0f - k*q.yx*q.yx, 0.0f)));
    }
    float2 v = a / p.a.xy;
    if (any(abs(v) > 1.0f)) return float2(-1);
    float2 b = 1.0f + k*(v*v - v.yx*v.yx);
    float2 disc = b*b - (4.0f*k)*v*v;
    if (any(disc < -1e-6f)) return float2(-1);
    float2 q = v * sqrt(2.0f / (b + sqrt(max(disc, 0.0f))));
    return (0.5f+0.5f*q)*p.c.zw;
}

static inline float wbSlice(float x, float center, float size, float target, float2 caps) {
    if (target == size) return center;
    float t = x + 0.5f*(target-size);
    if (t < 0.0f || t >= target) return -1.0f;
    float2 original = caps*size;
    // Reserve a middle texel even if both protected ends cannot fit.
    float factor = min(1.0f, (target-1.0f)/max(1e-6f, original.x+original.y));
    float2 ends = original*factor;
    // A protected cap is just a translation. Sampling that texel at the
    // center avoids re-blurring rivets and single-pixel rules at higher AA.
    float middle = center + 0.5f*(target-size);
    if (factor == 1.0f && middle >= 0.5f && middle <= target-0.5f) {
        if (middle+0.5f <= ends.x) return middle;
        if (middle-0.5f >= target-ends.y) return size-(target-middle);
    }
    if (t < ends.x) return t/factor;
    if (t > target-ends.y) return size-(target-t)/factor;
    return original.x + (t-ends.x)*(size-original.x-original.y)/(target-ends.x-ends.y);
}

static inline float2 wbTangential(float2 x, float2 a) {
    return x + a*dot(x,x) + 2.0f*x*dot(a,x);
}

// The two tangential coefficients have a symmetric 2x2 Jacobian.
// Reapplication rejects folded or non-converged rays rather than sampling
// an unrelated root of the distortion polynomial.
static inline bool wbDecenter(float2 pos, constant WarpBenchParams& p, thread float2& q) {
    float2 target = (pos-p.a.xy)/p.a.zw, a = p.b.xy;
    float2 x = target;
    if (p.i.z == 0u) {
        x = wbTangential(target, a);
    } else {
        for (int n = 0; n < 7; ++n) {
            float2 diagonal = 1.0f + 2.0f*dot(a,x) + 4.0f*a*x;
            float off = 2.0f*dot(a,x.yx);
            float determinant = diagonal.x*diagonal.y - off*off;
            if (determinant < 1e-5f || diagonal.x <= 0.0f) return false;
            float2 error = wbTangential(x,a)-target;
            if (dot(error,error) < 1e-15f) break;
            x -= (diagonal.yx*error - off*error.yx)/determinant;
        }
        if (any(abs((wbTangential(x,a)-target)*p.a.zw) > 0.1f)) return false;
    }
    q = p.a.xy + p.a.zw*x;
    return all(isfinite(q));
}

// Select the nearest winding analytically. One strip is used once, with
// optional arc-length spacing along its Archimedean centerline.
static inline float2 wbSpiral(float2 pos, constant WarpBenchParams& p) {
    float2 d = (2.0f*pos-p.c.zw)/min(p.c.z,p.c.w);
    float r = length(d);
    if (r > 1.0f || r < 1e-7f) return float2(-1);
    float angle = fract(atan2(d.y,d.x)/(2.0f*M_PI_F) - p.b.w);
    float winding = angle + round((r-p.a.x)/p.a.y - angle);
    if (winding < 0.0f || winding > p.a.w) return float2(-1);
    float center = p.a.x + p.a.y*winding;
    float y = 0.5f - (r-center)/p.a.z;
    if (y < 0.0f || y >= 1.0f) return float2(-1);
    float x = winding/p.a.w;
    if (p.i.z == 0u) {
        float s = p.b.x;
        float len = sqrt(center*center+s*s);
        float integral = center*len + s*s*log((center+len)/s);
        x = (integral - p.b.y)*p.b.z;
    }
    return float2(saturate(x),y)*p.c.zw;
}

static inline float2 wbFlow(float2 pos, constant WarpBenchParams& p) {
    float2 q = pos - 0.5f*p.c.zw;
    for (uint j = 0; j < p.i.z; ++j) {
        // Each elementary shear has determinant 1. Undo in reverse order
        // with the updated coordinate of the preceding shear.
        if (p.i.w == 0u) {
            q.x += p.a.x*sin(p.a.y*q.y+p.a.z);
            q.y += p.a.x*sin(p.a.y*q.x-p.a.z);
        } else {
            q.y -= p.a.x*sin(p.a.y*q.x-p.a.z);
            q.x -= p.a.x*sin(p.a.y*q.y+p.a.z);
        }
    }
    return q + 0.5f*p.c.zw;
}

// The per-kernel mode is constant at compile time. Filter inverse positions
// rather than averaging source coordinates across a seam, fold or empty zone.
template<int Kind>
static inline half4 wbRender(texture2d<half, access::sample> src, uint2 gid, constant WarpBenchParams& p) {
    float4 base = float4(src.read(gid));
    float2 pos = float2(gid)+0.5f-p.c.xy;
    if (Kind == 1 && distance(pos, p.a.xy) >= p.a.z+0.71f) return half4(base);
    int n = int(p.i.y);
    float4 result = float4(0);
    for (int j = 0; j < n; ++j) {
        for (int i = 0; i < n; ++i) {
            float2 here = pos + (float2(i,j)+0.5f)/float(n) - 0.5f;
            float2 q = here;
            if (Kind == 0) q = wbLattice(here, p);
            if (Kind == 1) q = wbGrab(here, p);
            if (Kind == 2) q = wbDisc(here, p);
            if (Kind == 3) q = float2(wbSlice(here.x, pos.x, p.c.z, p.b.x, p.a.xy),
                                      wbSlice(here.y, pos.y, p.c.w, p.b.y, p.a.zw));
            if (Kind == 4 && !wbDecenter(here,p,q)) continue;
            if (Kind == 5) q = wbSpiral(here, p);
            if (Kind == 6) q = wbFlow(here, p);
            result += wbSample(src, q, p, Kind == 2 || Kind == 3 || Kind == 5);
        }
    }
    float4 c = mix(base, result / float(n*n), saturate(p.d.w));
    return c.a > 0.0f ? half4(clamp(c, -65504.0f, 65504.0f)) : half4(0);
}

kernel void fxWarpBenchLattice(texture2d<half, access::sample> src [[texture(0)]],
                              texture2d<half, access::write> dst [[texture(1)]],
                              constant WarpBenchParams& p [[buffer(0)]],
                              uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    dst.write(wbRender<0>(src, gid, p), gid);
}

kernel void fxWarpBenchGrab(texture2d<half, access::sample> src [[texture(0)]],
                              texture2d<half, access::write> dst [[texture(1)]],
                              constant WarpBenchParams& p [[buffer(0)]],
                              uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    dst.write(wbRender<1>(src, gid, p), gid);
}

kernel void fxWarpBenchDisc(texture2d<half, access::sample> src [[texture(0)]],
                              texture2d<half, access::write> dst [[texture(1)]],
                              constant WarpBenchParams& p [[buffer(0)]],
                              uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    dst.write(wbRender<2>(src, gid, p), gid);
}

kernel void fxWarpBenchSlices(texture2d<half, access::sample> src [[texture(0)]],
                              texture2d<half, access::write> dst [[texture(1)]],
                              constant WarpBenchParams& p [[buffer(0)]],
                              uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    dst.write(wbRender<3>(src, gid, p), gid);
}

kernel void fxWarpBenchDecenter(texture2d<half, access::sample> src [[texture(0)]],
                              texture2d<half, access::write> dst [[texture(1)]],
                              constant WarpBenchParams& p [[buffer(0)]],
                              uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    dst.write(wbRender<4>(src, gid, p), gid);
}

kernel void fxWarpBenchSpiral(texture2d<half, access::sample> src [[texture(0)]],
                              texture2d<half, access::write> dst [[texture(1)]],
                              constant WarpBenchParams& p [[buffer(0)]],
                              uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    dst.write(wbRender<5>(src, gid, p), gid);
}

kernel void fxWarpBenchFlow(texture2d<half, access::sample> src [[texture(0)]],
                              texture2d<half, access::write> dst [[texture(1)]],
                              constant WarpBenchParams& p [[buffer(0)]],
                              uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    dst.write(wbRender<6>(src, gid, p), gid);
}
