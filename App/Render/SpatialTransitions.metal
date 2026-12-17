#include <metal_stdlib>
using namespace metal;

struct SpatialParams { float4 a; float4 b; float4 c; float4 d; uint4 i; };
constexpr sampler spatialSource(coord::pixel, address::clamp_to_zero, filter::linear);

// Widen the timing range by the filter support. Even a heavily feathered
// transition approaches opaque and transparent continuously at its endpoints.
static inline float spatialCoverage(float rank, float progress, float softness) {
    float width = max(softness, 0.0001f);
    float threshold = mix(-width, 1.0f + width, progress);
    return smoothstep(-width, width, rank - threshold);
}

// Contour Retreat. Approximate Euclidean distance using Rong & Tan, JFA+1.
// https://www.comp.nus.edu.sg/~tants/jfa/i3d06.pdf
// Store offsets in source pixels relative to each cell's top left pixel.
// Half precision can therefore still resolve one-pixel edges on 4K layers.
static inline bool spatialBoundary(texture2d<half, access::read> src, uint2 at,
                                   float contrast, bool detail) {
    float4 base = float4(src.read(at));
    if (base.a <= 0.0f) return false;
    uint2 size(src.get_width(), src.get_height());
    if (at.x == 0 || at.y == 0 || at.x + 1 >= size.x || at.y + 1 >= size.y) return true;
    const int2 offsets[4] = { int2(-1, 0), int2(1, 0), int2(0, -1), int2(0, 1) };
    const float3 luma(0.2126f, 0.7152f, 0.0722f);
    float brightness = dot(base.rgb, luma);
    for (int j = 0; j < 4; ++j) {
        float4 next = float4(src.read(uint2(int2(at) + offsets[j])));
        if (next.a <= base.a * 0.5f) return true;
        // Compare straight luminance by cross multiplication. A translucent
        // solid color must not turn into false texture along its alpha ramp.
        if (detail && min(base.a, next.a) > 0.004f &&
            abs(brightness * next.a - dot(next.rgb, luma) * base.a) >= contrast * base.a * next.a) return true;
    }
    return false;
}

kernel void fxSpatialContourSeed(texture2d<half, access::read> src [[texture(0)]],
                                 texture2d<half, access::write> dst [[texture(1)]],
                                 constant SpatialParams& p [[buffer(0)]], uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    uint cell = p.i.x;
    uint2 first = gid * cell;
    float2 best = float2(30000.0f);
    float nearest = 1e10f;
    for (uint y = 0; y < cell; ++y) {
        for (uint x = 0; x < cell; ++x) {
            uint2 at = first + uint2(x, y);
            if (at.x >= src.get_width() || at.y >= src.get_height()) continue;
            if (!spatialBoundary(src, at, p.a.z, p.i.y != 0)) continue;
            float2 delta = float2(x, y) - 0.5f * float(cell - 1);
            float d2 = dot(delta, delta);
            if (d2 < nearest) { best = float2(x, y); nearest = d2; }
        }
    }
    dst.write(half4(half2(best), 0.0h, 0.0h), gid);
}

kernel void fxSpatialContourJump(texture2d<half, access::read> src [[texture(0)]],
                                 texture2d<half, access::write> dst [[texture(1)]],
                                 constant SpatialParams& p [[buffer(0)]], uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    int2 size(src.get_width(), src.get_height());
    float2 best = float2(30000.0f);
    float nearest = 1e10f;
    for (int y = -1; y <= 1; ++y) {
        for (int x = -1; x <= 1; ++x) {
            int2 step = int2(x, y) * int(p.i.z);
            int2 at = int2(gid) + step;
            if (any(at < 0) || any(at >= size)) continue;
            float2 candidate = float2(src.read(uint2(at)).xy);
            if (candidate.x > 16000.0f) continue;
            candidate += float2(step) * float(p.i.x);
            float2 delta = candidate - 0.5f * float(p.i.x - 1);
            float d2 = dot(delta, delta);
            if (d2 < nearest) { best = candidate; nearest = d2; }
        }
    }
    dst.write(half4(half2(best), 0.0h, 0.0h), gid);
}

kernel void fxSpatialContourRetreat(texture2d<half, access::read> src [[texture(0)]],
                                    texture2d<half, access::write> dst [[texture(1)]],
                                    texture2d<half, access::read> field [[texture(2)]],
                                    constant SpatialParams& p [[buffer(0)]], uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    float4 plate = float4(src.read(gid));
    if (plate.a <= 0.0f) { dst.write(half4(0), gid); return; }
    uint cell = p.i.x;
    uint2 tile = gid / cell;
    float2 within = float2(gid - tile * cell);
    float nearest = length(float2(field.read(tile).xy) - within);
    if (cell > 1) {
        // Reconstruct distance to actual edge pixels instead of interpolating
        // seed coordinates through a medial axis or across a hole in a letter.
        int2 size(field.get_width(), field.get_height());
        for (int y = -1; y <= 1; ++y) {
            for (int x = -1; x <= 1; ++x) {
                int2 at = int2(tile) + int2(x, y);
                if (any(at < 0) || any(at >= size)) continue;
                float2 seed = float2(field.read(uint2(at)).xy) + float2(x, y) * float(cell);
                nearest = min(nearest, length(seed - within));
            }
        }
        if (nearest < float(cell) * 2.0f && spatialBoundary(src, gid, p.a.z, p.i.y != 0)) nearest = 0;
    }
    float depth = nearest + 0.5f;
    float rank = depth / (depth + p.a.y);
    float radius = saturate(length(float2(gid) + 0.5f - p.d.xy) * p.d.w);
    float bias = abs(p.d.z);
    rank = mix(rank, p.d.z < 0.0f ? 1.0f - radius : radius, bias);
    float slope = mix(p.a.y / ((depth + p.a.y) * (depth + p.a.y)), p.d.w, bias);
    float opacity = spatialCoverage(rank, p.a.x, max(p.a.w, 0.5f * slope));
    dst.write(half4(plate * opacity), gid);
}

// Superpose two square-membrane modes (m,n) and (n,m). Their vibration
// frequencies coincide. The analytic gradient of the combined displacement
// directs an inverse warp toward the stationary lines of the standing wave.
// https://homepage.villanova.edu/robert.jantzen/courses/mat8800/AEM/aem28.pdf
// https://physicslabs.colorado.edu/demos/oscillations-and-waves/instruments/resonance-in-plates-bars-solids/chladni-figures/
kernel void fxSpatialStandingWave(texture2d<half, access::sample> src [[texture(0)]],
                                  texture2d<half, access::write> dst [[texture(1)]],
                                  constant SpatialParams& p [[buffer(0)]], uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    float2 pixel = float2(gid) + 0.5f;
    float2 axis = p.b.xy, normal = float2(-axis.y, axis.x);
    float2 local = pixel - p.d.xy;
    float2 phase = float2(dot(local, axis), dot(local, normal)) * p.b.z + M_PI_F * 0.5f;
    float m = p.a.y, n = p.a.z, balance = p.a.w;
    float4 theta = phase.xyxy * float4(m, n, n, m);
    float4 s = sin(theta), c = cos(theta);
    float norm = 1.0f / (1.0f + abs(balance));
    float mode = (s.x * s.y + balance * s.z * s.w) * norm;
    float2 derivative = float2(m * c.x * s.y + balance * n * c.z * s.w,
                               n * s.x * c.y + balance * m * s.z * c.w) * (p.b.z * norm);
    float2 grad = derivative.x * axis + derivative.y * normal;
    float g2 = dot(grad, grad);
    float node = saturate(1.0f - abs(mode));
    float coverage = spatialCoverage(node * node, p.a.x, max(p.d.z, node * sqrt(g2)));
    if (coverage <= 0.0f) { dst.write(half4(0), gid); return; }
    // Regularization avoids singular jumps at a crest or node crossing.
    float k = n * p.b.z;
    float gain = 2.0f * p.b.w * sin(M_PI_F * p.a.x);
    float2 pull = grad * (gain * mode / (g2 + 0.12f * k * k));
    float4 color = float4(src.sample(spatialSource, pixel + pull));
    if (gain > 0.05f && g2 > 1e-8f) {
        // Integrate a short footprint along the compressed source direction.
        float2 blur = grad * (0.36f * gain * sqrt(g2) / (g2 + 0.12f * k * k));
        color = 0.5f * color + 0.25f * (float4(src.sample(spatialSource, pixel + pull + blur))
                                     + float4(src.sample(spatialSource, pixel + pull - blur)));
    }
    dst.write(half4(color * coverage), gid);
}

// Two-fixed-point conjugation, F(z) = (z - a)/(z - b).
// The inverse warp solves F(source) = r F(pixel), without explicitly dividing
// by pixel - b at the repeller. Complex coordinates are isotropic pixel units.
// https://quantum.lvc.edu/lyons/algeom_text/algeom_text_files/section-12.html
static inline float2 spatialMultiply(float2 a, float2 b) {
    return float2(a.x * b.x - a.y * b.y, a.x * b.y + a.y * b.x);
}

static inline float2 spatialInverse(float2 pixel, constant SpatialParams& p, thread float& footprint) {
    float2 a = p.a.xy, b = p.a.zw;
    float2 num = spatialMultiply(p.b.xy, (pixel - a) * p.b.w);
    float2 den = (pixel - b) * p.b.w - num;
    float squared = dot(den, den);
    footprint = p.b.z / max(squared, 1e-12f);
    if (squared < 1e-12f) return float2(-2.0f);
    float2 ratio = spatialMultiply(num, float2(den.x, -den.y)) / squared;
    return a + spatialMultiply(a - b, ratio);
}

kernel void fxSpatialMobius(texture2d<half, access::sample> src [[texture(0)]],
                            texture2d<half, access::write> dst [[texture(1)]],
                            constant SpatialParams& p [[buffer(0)]], uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    float2 pixel = float2(gid) + 0.5f;
    float footprint;
    float2 location = spatialInverse(pixel, p, footprint);
    float4 color = float4(src.sample(spatialSource, location));
    if (p.i.x > 0 && footprint > 1.0f) {
        // Exact local scale |r| |a-b|² / |D|². A fixed grid per quality
        // avoids visible popping when the pole moves through fine detail.
        int count = p.i.x == 1 ? 2 : 4;
        float4 sum = float4(0.0f);
        for (int y = 0; y < count; ++y) {
            for (int x = 0; x < count; ++x) {
                float2 offset = (float2(x, y) + 0.5f) / float(count) - 0.5f;
                float unused;
                float2 sampleAt = spatialInverse(pixel + offset, p, unused);
                sum += float4(src.sample(spatialSource, sampleAt));
            }
        }
        color = mix(color, sum / float(count * count), smoothstep(1.0f, 1.8f, footprint));
    }
    dst.write(half4(color), gid);
}
