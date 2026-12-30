#include <metal_stdlib>
using namespace metal;

// AE-style 3D lights applied to one 3D layer's local buffer (premultiplied rgba16Float, sRGB-encoded).
struct LightGPU {
    float4 posType;      // xyz world position, w type (0 point, 1 spot, 2 parallel, 3 ambient)
    float4 dirCone;      // xyz direction the light points (spot/parallel), w cos(cone half-angle)
    float4 color;        // rgb * intensity, w cone feather (0-1)
    float4 falloff;      // x radius (0 = none), y shadow darkness, z edge blur, w distance spread (%)
    float4 profile;      // x linear / full core with fade / inverse square, y fade length
};

struct LightPass {
    float4 w0;           // local (x,y) -> world: world = w0.xyz*x + w1.xyz*y + w2.xyz
    float4 w1;
    float4 w2;
    float4 normal;       // world-space plane normal facing the camera
    float4 camPos;       // xyz camera position
    float4 tex;          // x,y = texture px -> local: local = tex.xy * px + tex.zw  (uniform scale in x, offset)
    uint4 count;         // x: lights, y: casters, z: accepts shadows, w: layer half height as float bits
    float4 surface;      // depth in layer pixels, normal strength, roughness, specular
    uint4 surfaceFlags;  // normal, depth, convention and relief flags, material and preview mode
    float4 finish;       // wrap, ink protection, self-shadow strength, comparison position
    float4 reliefShape;  // depth range, silhouette refinement, slope smoothing, reserved
};

// A layer that casts shadows: world -> its local px (rows of the inverse world matrix), its plane, half size.
struct ShadowCaster {
    float4 inv0;
    float4 inv1;
    float4 plane;        // xyz normal, w = dot(normal, point on plane)
    float4 halfSize;     // xy
};

struct RelightSourceParams { float4 a; float4 b; float4 c; float4 d; uint4 i; };

kernel void fxRelightSource(texture2d<half, access::sample> source [[texture(0)]],
                            texture2d<half, access::write> output [[texture(1)]],
                            texture2d<half, access::sample> base [[texture(2)]],
                            texture2d<half, access::sample> alpha [[texture(3)]],
                            constant RelightSourceParams& params [[buffer(0)]],
                            uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= output.get_width() || gid.y >= output.get_height()) return;
    constexpr sampler sampleMap(coord::normalized, address::clamp_to_edge, filter::linear);
    const float2 uv = (float2(gid) + 0.5) / float2(output.get_width(), output.get_height());
    half4 color = source.sample(sampleMap, uv);
    if (params.i.x == 1u) color.rgb = base.sample(sampleMap, uv).rgb;
    if (params.i.y == 1u) {
        const half4 coverage = alpha.sample(sampleMap, uv);
        color.a *= coverage.r * coverage.a;
    }
    output.write(color, gid);
}

// Smooth tonal relief on the current RGBA frame. Coverage-aware samples keep clear pixels
// from creating a dark halo, and the wider samples suppress small ink strokes.
kernel void fxGenerateRelief(texture2d<half, access::sample> source [[texture(0)]],
                             texture2d<half, access::write> result [[texture(1)]],
                             constant RelightSourceParams& params [[buffer(0)]],
                             uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= result.get_width() || gid.y >= result.get_height()) return;
    constexpr sampler inputSampler(coord::normalized, address::clamp_to_edge, filter::linear);
    float2 size = float2(result.get_width(), result.get_height());
    float2 uv = params.a.xy + (float2(gid) + 0.5) / size * params.a.zw;
    float2 d = params.a.zw / size * mix(1.0, 10.0, params.b.y);
    float premulLuma = 0;
    float coverage = 0;
    const float3 luma = float3(0.2126, 0.7152, 0.0722);
    float4 center = float4(source.sample(inputSampler, uv));
    for (int y = -1; y <= 1; ++y) {
        for (int x = -1; x <= 1; ++x) {
            float4 pixel = float4(source.sample(inputSampler, uv + float2(x, y) * d));
            float weight = float((x == 0 ? 2 : 1) * (y == 0 ? 2 : 1));
            premulLuma += dot(pixel.rgb, luma) * weight;
            coverage += pixel.a * weight;
        }
    }
    float tone = saturate(premulLuma / max(coverage, 0.001));
    float centerTone = saturate(dot(center.rgb, luma) / max(center.a, 0.001));
    tone = mix(tone, centerTone, params.b.x * 0.4);
    // Keep subtle relief in areas of similar brightness and preserve smooth shaded masses.
    const float2 stepUV = params.a.zw / size * mix(2.0, 9.0, params.b.y);
    float silhouette = 0;
    for (uint ring = 1; ring <= 3; ++ring) {
        const float2 r = stepUV * float(ring);
        silhouette += (float(source.sample(inputSampler, uv + float2(r.x, 0)).a)
                     + float(source.sample(inputSampler, uv - float2(r.x, 0)).a)
                     + float(source.sample(inputSampler, uv + float2(0, r.y)).a)
                     + float(source.sample(inputSampler, uv - float2(0, r.y)).a)) / 12.0;
    }
    float depth = mix(0.5, smoothstep(0.06, 0.96, tone), mix(0.25, 1.0, params.b.x));
    depth = mix(depth, 0.18, (1 - smoothstep(0.12, 1.0, silhouette)) * 0.7);
    result.write(half4(half3(depth), 1), gid);
}

// A single linear depth fetch has already mixed the two sides of a matte.
// Near a contour, weight the four source texels *before* interpolating.
float2 reliefMaskedCenter(texture2d<half, access::sample> map, texture2d<half, access::sample> guide,
                          float2 uv, float4 guideRect, float2 fallback) {
    constexpr sampler s(coord::normalized, address::clamp_to_edge, filter::linear);
    const float2 size = float2(map.get_width(), map.get_height());
    const float2 position = uv * size - 0.5;
    const float2 f = fract(position);
    const float2 base = floor(position) + 0.5;
    float depth = 0.0, coverage = 0.0, low = 1.0, high = 0.0;
    for (int y = 0; y <= 1; ++y) {
        for (int x = 0; x <= 1; ++x) {
            const float2 at = clamp(base + float2(x, y), float2(0.5), size - 0.5) / size;
            const float alpha = saturate(float(guide.sample(s, guideRect.xy + at * guideRect.zw).a));
            const float w = (x == 0 ? 1.0 - f.x : f.x) * (y == 0 ? 1.0 - f.y : f.y) * alpha;
            low = min(low, alpha);
            high = max(high, alpha);
            depth += w * float(map.sample(s, at).r);
            coverage += w;
        }
    }
    const float visible = coverage > 0.001 ? depth / coverage : fallback.x;
    return float2(mix(fallback.x, visible, smoothstep(0.01, 0.2, high - low)), min(coverage, fallback.y));
}

// Coverage and chroma protect boundaries. Image luminance never becomes a height signal.
kernel void fxCleanEstimatedRelief(texture2d<half, access::sample> map [[texture(0)]],
                                    texture2d<half, access::write> output [[texture(1)]],
                                    texture2d<half, access::sample> guide [[texture(2)]],
                                    constant RelightSourceParams& params [[buffer(0)]],
                                    uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= output.get_width() || gid.y >= output.get_height()) return;
    constexpr sampler s(coord::normalized, address::clamp_to_edge, filter::linear);
    const float2 uv = (float2(gid) + 0.5) / float2(output.get_width(), output.get_height());
    const float2 step = mix(1.0, 2.8, params.b.x) / float2(map.get_width(), map.get_height());
    const float center = float(map.sample(s, uv).r);
    const float4 g = float4(guide.sample(s, params.a.xy + uv * params.a.zw));
    if (g.a <= 0.001) {
        output.write(half4(center, 0.0, center, 0.0), gid);
        return;
    }
    const float3 raw = g.rgb / max(g.a, 0.001);
    const float2 color = float2(raw.r - raw.g, raw.b - raw.g);
    float sum = center * 2.0;
    float weights = 2.0;
    float coverageChange = 0.0;
    for (int y = -2; y <= 2; ++y) {
        for (int x = -2; x <= 2; ++x) {
            const int dist = x * x + y * y;
            if (dist == 0 || dist > 4) continue;
            const float2 at = uv + float2(x, y) * step;
            const float depth = float(map.sample(s, at).r);
            const float4 q = float4(guide.sample(s, params.a.xy + at * params.a.zw));
            const float3 straight = q.rgb / max(q.a, 0.001);
            const float2 chroma = color - float2(straight.r - straight.g, straight.b - straight.g);
            const float dd = depth - center;
            const float alpha = q.a - g.a;
            coverageChange = max(coverageChange, abs(alpha));
            const float weight = (1.0 - smoothstep(0.0, 0.075, abs(alpha))) *
                                 exp(-(float(dist) * 0.30 + dd * dd * 96.0 + dot(chroma, chroma) * 7.0));
            sum += weight * depth;
            weights += weight;
        }
    }
    const float result = mix(center, sum / weights, params.b.x);
    // R remains the depth pass. Store a coverage-weighted copy for derivatives
    // so bilinear sampling across a matte cannot pull in hidden background Z.
    float2 tap = float2(result, saturate(g.a));
    if (coverageChange > 0.01) {
        tap = reliefMaskedCenter(map, guide, uv, params.a, tap);
    }
    output.write(half4(tap.x, tap.x * tap.y, tap.x, tap.y), gid);
}

// Local weighted least squares with an intercept. Centering both spatial moments
// handles missing neighbors at a cutout's edge without tilting a flat plane.
// Encode (depth, dz/du, dz/dv) * coverage in a half-float field, preventing
// bilinear taps from mixing a background slope into a fine foreground hair.
kernel void fxFitRelief(texture2d<half, access::sample> map [[texture(0)]],
                        texture2d<half, access::write> dst [[texture(1)]],
                        texture2d<half, access::sample> guide [[texture(2)]],
                        constant RelightSourceParams& p [[buffer(0)]],
                        uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    constexpr sampler s(coord::normalized, address::clamp_to_edge, filter::linear);
    const float2 size = float2(dst.get_width(), dst.get_height());
    const float2 uv = (float2(gid) + 0.5) / size;
    const bool cleaned = p.i.x == 1u;
    const float4 origin = float4(map.sample(s, uv));
    if (p.i.y != 0u) {
        // The local plane fit is biased toward each quantized terrace. Smooth
        // its derivatives over a wider support in two axes, preserving the
        // original fitted Z and coverage at this point. The depth gate stops
        // shoulders, ink silhouettes and overlapping objects sharing a slope.
        if (origin.a <= 0.001) { dst.write(half4(0),gid); return; }
        const float z0 = origin.r / origin.a;
        const float2 slope0 = origin.gb / origin.a;
        const float2 axis = p.i.y == 1u ? float2(1,0) : float2(0,1);
        const float2 stepUV = axis * p.b.z / size;
        float2 slopeSum = origin.gb;
        float slopeWeight = origin.a;
        for (int k = -6; k <= 6; ++k) {
            if (k == 0) continue;
            const float2 at = uv + float(k) * stepUV;
            if (any(at < 0.0) || any(at > 1.0)) continue;
            const float4 tap = float4(map.sample(s,at));
            if (tap.a <= 0.001) continue;
            const float difference = abs(tap.r / tap.a - z0);
            // A sample on the lip of a ledge can have nearly the same Z as
            // this side but a steep derivative. Don't spread that lip either.
            const float bend = length(tap.gb / tap.a - slope0);
            const float w = exp(-0.08 * float(k*k)) * (1.0 - smoothstep(0.075,0.15,difference))
                          * (1.0 - smoothstep(1.5,2.75,bend));
            slopeSum += tap.gb * w;
            slopeWeight += tap.a * w;
        }
        dst.write(half4(half(origin.r),half2(slopeSum * (origin.a / slopeWeight)),half(origin.a)),gid);
        return;
    }
    const float alpha = cleaned ? origin.a : float(guide.sample(s, p.a.xy + uv * p.a.zw).a);
    if (alpha <= 0.001) { dst.write(half4(0), gid); return; }
    const float center = cleaned ? origin.g / max(origin.a,0.001) : origin.r;
    const float stride = 0.8 + p.b.y * 1.2 + p.b.x * max(0.8, min(size.x,size.y) * 0.006);
    const float2 spacing = stride / size;
    const float2 inset = 0.5 / size;
    float total = 1.0;
    float2 spatial = float2(0);
    float3 second = float3(0);
    float depthSum = 0.0;
    float2 crossSum = float2(0);
    for (int y = -2; y <= 2; y++) {
        for (int x = -2; x <= 2; x++) {
            if (x == 0 && y == 0) continue;
            float2 at = clamp(uv + float2(x,y) * spacing, inset, 1.0-inset);
            float4 tap = float4(map.sample(s, at));
            float a = cleaned ? tap.a : float(guide.sample(s,p.a.xy + at * p.a.zw).a);
            if (a <= 0.001) continue;
            float z = cleaned ? tap.g / max(a,0.001) : tap.r;
            float delta = z - center;
            float w = saturate(a / alpha) * exp(-0.34 * float(x*x+y*y) - 54.0 * delta * delta);
            float2 d = (at - uv) / spacing;
            total += w;
            spatial += w * d;
            second += w * float3(d.x*d.x, d.x*d.y, d.y*d.y);
            depthSum += w * delta;
            crossSum += (w * delta) * d;
        }
    }
    float2 mean = spatial / total;
    float3 cov = second - float3(spatial.x*mean.x, spatial.x*mean.y, spatial.y*mean.y);
    cov.xz += float2(0.001 * total);
    float2 rhs = crossSum - mean * depthSum;
    float det = max(cov.x * cov.z - cov.y * cov.y, 1e-7);
    float2 grad = float2(cov.z*rhs.x - cov.y*rhs.y, cov.x*rhs.y - cov.y*rhs.x) / det;
    float depth = saturate(center + p.b.x * (depthSum / total - dot(grad,mean)));
    float2 slope = clamp(grad / spacing, -4096.0, 4096.0);
    dst.write(half4(float4(depth * alpha, slope * alpha, alpha)), gid);
}

float reliefValue(float d, uint flags, float range) {
    return saturate(((flags & 1u) != 0 ? 1 - d : d) * range + (1 - range) * 0.5);
}

// A raw estimated image/movie is opaque. Only the cleanup pass writes a
// coverage channel. Imported maps and tonal relief keep their red-channel data.
float2 reliefTap(texture2d<half, access::sample> map, float2 uv, uint flags, float range) {
    constexpr sampler s(coord::normalized, address::clamp_to_edge, filter::linear);
    const float4 tap = float4(map.sample(s, uv));
    if ((flags & 16u) != 0) {
        float d = tap.a > 0.001 ? tap.r / tap.a : 0.5;
        return float2(reliefValue(saturate(d), flags, range), saturate(tap.a));
    }
    const float coverage = (flags & 8u) != 0 ? saturate(tap.a) : 1.0;
    const float depth = coverage < 1.0 && coverage > 0.001 ? tap.g / coverage : tap.r;
    return float2(reliefValue(saturate(depth), flags, range), coverage);
}

float reliefDepth(texture2d<half, access::sample> map, float2 uv, uint flags, float range) {
    return reliefTap(map, uv, flags, range).x;
}

// Use the visible side of an edge to estimate its tangent. Normalizing by
// center coverage keeps a translucent layer's slope independent of opacity.
float reliefDifference(float2 minusTap, float2 center, float2 plusTap) {
    const float2 coverage = float2(minusTap.y, plusTap.y);
    if (center.y <= 0.001) return 0.0;
    if (all(coverage == 1.0)) return plusTap.x - minusTap.x;
    const float2 weight = smoothstep(float2(0.05), float2(0.95), coverage / max(center.y, 0.001));
    const float2 difference = float2(center.x - minusTap.x, plusTap.x - center.x);
    return 2.0 * dot(difference, weight) / max(1.0, weight.x + weight.y);
}

// Average slopes across the contour too. A wider two-point difference alone
// leaves grid steps in the perpendicular direction, especially on 8-bit maps.
float3 filteredRelightNormal(texture2d<half, access::sample> map, float2 uv, float soft) {
    constexpr sampler s(coord::normalized, address::clamp_to_edge, filter::linear);
    float3 n = float3(map.sample(s, uv).rgb);
    if (soft <= 0) return n * 2 - 1;
    float2 r = (0.65 + 1.5 * soft) / float2(map.get_width(), map.get_height());
    float3 total = n * 2;
    float weights = 2;
    for (int i = 0; i < 8; ++i) {
        float2 v = float2(cos(float(i)*0.78539816), sin(float(i)*0.78539816));
        float3 tap = float3(map.sample(s, uv + v * r).rgb);
        float w = 1 - smoothstep(0.15, 0.48, length(tap - n));
        total += tap * w;
        weights += w;
    }
    return mix(n,total/weights,soft) * 2 - 1;
}

// Relative inverse-depth maps have arbitrary amplitude. Calibrate their normal slope
// against the layer size while keeping the actual surface displacement in authored pixels.
float2 reliefSlope(texture2d<half, access::sample> map, float2 uv, uint flags, float2 layerSize,
                   float height, float4 shape, float2 center) {
    if ((flags & 16u) != 0) {
        constexpr sampler s(coord::normalized,address::clamp_to_edge,filter::linear);
        const float4 field = float4(map.sample(s,uv));
        if (field.a <= 0.001) return float2(0);
        const float signZ = (flags & 1u) != 0 ? -1.0 : 1.0;
        float2 gradient = field.gb * (signZ * shape.x / field.a);
        if ((flags & 8u) != 0) {
            gradient *= height / 120.0;
            return gradient * min(1.0,2.5 / max(length(gradient),0.001));
        }
        return gradient * height / max(layerSize, float2(1));
    }
    const float2 texel = 1.0 / float2(map.get_width(), map.get_height());
    const float2 step = ((flags & 8u) != 0 ? max(texel * 3.0, float2(0.008)) : texel) * (1.0 + shape.z * 4.0);
    const float dx = reliefDifference(reliefTap(map, uv - float2(step.x, 0), flags, shape.x), center,
                                      reliefTap(map, uv + float2(step.x, 0), flags, shape.x));
    const float dy = reliefDifference(reliefTap(map, uv - float2(0, step.y), flags, shape.x), center,
                                      reliefTap(map, uv + float2(0, step.y), flags, shape.x));
    float2 gradient = float2(dx,dy);
    if (shape.z > 0.0) {
        float2 sides = min(step * 0.5, texel * 2.0);
        float2 across = float2(0);
        for (int i = -1; i <= 1; i += 2) {
            float2 row = uv + float2(0, float(i)*sides.y);
            float2 col = uv + float2(float(i)*sides.x, 0);
            across.x += reliefDifference(reliefTap(map,row-float2(step.x,0),flags,shape.x), center,
                                         reliefTap(map,row+float2(step.x,0),flags,shape.x));
            across.y += reliefDifference(reliefTap(map,col-float2(0,step.y),flags,shape.x), center,
                                         reliefTap(map,col+float2(0,step.y),flags,shape.x));
        }
        gradient = mix(gradient,across * 0.5,0.55 * sqrt(shape.z));
    }
    const float2 surfaceHeight = (flags & 8u) != 0 ? layerSize * (height / 120.0) : float2(height);
    float2 slope = gradient * surfaceHeight / max(2 * step * layerSize, float2(0.01));
    if ((flags & 8u) != 0) {
        const float magnitude = length(slope);
        slope *= min(1.0, 2.5 / max(0.001, magnitude));
    }
    return slope;
}

kernel void applyLights(texture2d<half, access::sample> src [[texture(0)]],
                        texture2d<half, access::write> dst [[texture(1)]],
                        constant LightPass& lp [[buffer(0)]],
                        constant LightGPU* lights [[buffer(1)]],
                        constant ShadowCaster* casters [[buffer(2)]],
                        array<texture2d<half, access::sample>, 4> casterTex [[texture(2)]],
                        texture2d<half, access::sample> normalMap [[texture(6)]],
                        texture2d<half, access::sample> depthMap [[texture(7)]],
                        uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    float4 s = float4(src.read(gid));
    if (s.a <= 0.0001) { dst.write(half4(s), gid); return; }
    float2 local = float2(gid) * lp.tex.x + lp.tex.zw;
    float3 P = lp.w0.xyz * local.x + lp.w1.xyz * local.y + lp.w2.xyz;
    float3 N = normalize(lp.normal.xyz);
    constexpr sampler sampleMap(coord::normalized, address::clamp_to_edge, filter::linear);
    constexpr sampler sampleCoverage(coord::normalized, address::clamp_to_zero, filter::linear);
    const float3 faceNormal = N;
    const float3 tangent = lp.w0.xyz / max(1e-5, length(lp.w0.xyz));
    const float3 down = lp.w1.xyz / max(1e-5, length(lp.w1.xyz));
    const float2 mapSize = max(float2(lp.tex.y, as_type<float>(lp.count.w)) * 2, float2(1));
    const float2 uv = local / mapSize + 0.5;
    const bool onMap = all(uv >= 0) && all(uv <= 1);
    const bool hasDepthMap = lp.surfaceFlags.y == 1u && onMap;
    const bool hasDepth = hasDepthMap && lp.surface.x > 0;
    const bool hasNormal = lp.surfaceFlags.x == 1u && onMap;
    const uint flags = lp.surfaceFlags.z;
    const uint preview = lp.surfaceFlags.w >> 1;
    float edge = 1.0;
    if (lp.reliefShape.y > 0.0) {
        const float2 dim = float2(src.get_width(), src.get_height());
        const float2 center = (float2(gid) + 0.5) / dim;
        const float2 step = (1.5 + lp.reliefShape.y * 3.0) / dim;
        const float coverage = min(min(float(src.sample(sampleCoverage, center + float2(step.x, 0)).a),
                                       float(src.sample(sampleCoverage, center - float2(step.x, 0)).a)),
                                   min(float(src.sample(sampleCoverage, center + float2(0, step.y)).a),
                                       float(src.sample(sampleCoverage, center - float2(0, step.y)).a)));
        edge = mix(1.0, smoothstep(0.05, 0.95, coverage), lp.reliefShape.y);
    }
    if (preview != 0 && preview != 4 && preview != 7 && preview != 8) {
        float3 appearance = s.rgb / max(s.a, 1e-5);
        if (preview == 1) appearance = float3(hasDepthMap ? reliefDepth(depthMap, uv, flags, lp.reliefShape.x) : 0.0);
        if (preview == 2) {
            if (hasNormal) {
                float3 direction = filteredRelightNormal(normalMap, uv, lp.reliefShape.z);
                if ((flags & 2u) != 0) direction.y = -direction.y;
                appearance = normalize(float3(direction.xy * lp.surface.y * edge, max(0.05, direction.z))) * 0.5 + 0.5;
            } else if (hasDepthMap) {
                const float2 center = reliefTap(depthMap, uv, flags, lp.reliefShape.x);
                const float2 slope = reliefSlope(depthMap, uv, flags, mapSize, lp.surface.x, lp.reliefShape, center) * lp.surface.y * edge;
                appearance = normalize(float3(-slope.x, slope.y, 1)) * 0.5 + 0.5;
            } else {
                appearance = float3(0.5, 0.5, 1);
            }
        }
        if (preview == 3) appearance = float3(s.a);
        if (preview == 6) appearance = float3(hasDepthMap ? float(depthMap.sample(sampleMap, uv).r) : 0.0);
        dst.write(half4(half3(appearance * s.a), half(s.a)), gid);
        return;
    }
    if ((preview == 4 && uv.x < lp.finish.w) || (lp.count.x == 0u && preview != 7 && preview != 8)) {
        dst.write(half4(s), gid);
        return;
    }
    float height = 0;
    float2 centerDepth = float2(0.5, 1.0);
    if (hasDepth) {
        centerDepth = reliefTap(depthMap, uv, flags, lp.reliefShape.x);
        height = (centerDepth.x - 0.5) * lp.surface.x;
        P += faceNormal * height;
    }
    if (hasNormal) {
        const float3 direction = filteredRelightNormal(normalMap, uv, lp.reliefShape.z);
        const float y = (flags & 2u) != 0 ? direction.y : -direction.y;
        N = normalize(faceNormal * max(0.05, direction.z) + (direction.x * tangent + y * down) * lp.surface.y * edge);
        if (lp.surface.y == 0) N = faceNormal;
    } else if (hasDepth) {
        const float2 slope = reliefSlope(depthMap, uv, flags, mapSize, lp.surface.x, lp.reliefShape, centerDepth);
        N = normalize(faceNormal - (slope.x * tangent + slope.y * down) * lp.surface.y * edge);
    }
    float3 V = normalize(lp.camPos.xyz - P);
    float3 light = float3(0.0);
    for (uint i = 0; i < min(lp.count.x, 8u); i++) {
        LightGPU L = lights[i];
        uint type = uint(L.posType.w + 0.5);
        if (type == 3u) { if (preview != 8u) light += L.color.rgb; continue; }
        float3 Ld;
        float atten = 1.0;
        if (type == 2u) {
            Ld = normalize(-L.dirCone.xyz);
        } else {
            float3 d = L.posType.xyz - P;
            float dist = max(length(d), 1e-3);
            Ld = dot(d, d) < 1e-6 ? faceNormal : d / dist;
            const float radius = L.falloff.x;
            if (radius > 0.0) {
                if (L.profile.x > 1.5) {
                    float ratio = radius / max(radius, dist);
                    atten = ratio * ratio;
                } else if (L.profile.x > 0.5) {
                    atten = dist <= radius ? 1.0 : clamp(1.0 - (dist - radius) / max(1e-4, L.profile.y), 0.0, 1.0);
                } else {
                    atten = clamp(1.0 - dist / radius, 0.0, 1.0);
                }
            }
            if (type == 1u) {
                float c = dot(-Ld, normalize(L.dirCone.xyz));
                float inner = mix(L.dirCone.w, 1.0, 1.0 - clamp(L.color.w, 0.0, 1.0));
                atten *= smoothstep(L.dirCone.w, max(inner, L.dirCone.w + 1e-3), c);
            }
        }
        // Shadows: is a casting layer between this point and the light? (its real alpha, so cut-outs cast their shape)
        if (atten > 0.0 && L.falloff.y > 0.0 && lp.count.z == 1u) {
            float occ = 0.0;
            float maxT = type == 2u ? 1e7 : length(L.posType.xyz - P);
            for (uint k = 0; k < min(lp.count.y, 4u); k++) {
                ShadowCaster C = casters[k];
                float denom = dot(C.plane.xyz, Ld);
                if (abs(denom) < 1e-5) continue;
                float t = (C.plane.w - dot(C.plane.xyz, P)) / denom;
                if (t <= 1.0 || t >= maxT) continue;
                float4 X = float4(P + Ld * t, 1.0);
                float2 q = float2(dot(C.inv0, X), dot(C.inv1, X));
                float2 size = 2.0 * max(C.halfSize.xy, float2(1e-3));
                float2 uv = q / size + 0.5;
                // The penumbra grows away from contact. Finite lights also narrow it as the caster nears the receiver.
                float separation = type == 2u ? t : t * clamp(1.0 - t / maxT, 0.0, 1.0);
                float blur = L.falloff.z + min(100.0, separation * L.falloff.w * 0.001);
                float2 radius = blur / size;
                if (any(uv < -radius) || any(uv > 1.0 + radius)) continue;
                constexpr sampler ss(address::clamp_to_zero, filter::linear);
                float coverage = float(casterTex[k].sample(ss, uv).a);
                if (blur > 0.0) {
                    // Two rings filter the projected cutout edge. The zero-blur path stays a single read.
                    coverage *= 4.0;
                    for (int y = -1; y <= 1; y++) {
                        for (int x = -1; x <= 1; x++) {
                            if (x == 0 && y == 0) continue;
                            float2 offset = float2(x, y) * radius * 0.7071068;
                            coverage += float(casterTex[k].sample(ss, uv + offset * 0.5).a);
                            coverage += float(casterTex[k].sample(ss, uv + offset).a);
                        }
                    }
                    coverage /= 20.0;
                }
                occ = max(occ, coverage);
            }
            atten *= 1.0 - occ * L.falloff.y;
        }
        // Test the ray against the depth field in local UVs. Ignore transparent silhouette gaps.
        const float facing = dot(faceNormal, Ld);
        if (hasDepth && facing > 0.02 && (flags & 4u) != 0 && atten > 0.001) {
            const float2 along = float2(dot(tangent, Ld), dot(down, Ld)) /
                max(float2(length(lp.w0.xyz), length(lp.w1.xyz)), float2(1e-4));
            const float reach = min(lp.surface.x / max(0.1, facing), length(mapSize) * 0.4);
            const float limit = type == 2u ? reach : min(reach, distance(P, L.posType.xyz));
            float blocked = 0;
            for (uint j = 1; j <= 8; ++j) {
                const float travel = limit * float(j) / 8;
                const float2 at = uv + along * travel / mapSize;
                if (any(at < 0) || any(at > 1)) break;
                const float2 sourceUV = ((at - 0.5) * mapSize - lp.tex.zw + lp.tex.x * 0.5) /
                    (lp.tex.x * float2(src.get_width(), src.get_height()));
                const float alpha = float(src.sample(sampleCoverage, sourceUV).a);
                const float obstruction = (reliefDepth(depthMap, at, flags, lp.reliefShape.x) - 0.5) * lp.surface.x - height - travel * facing;
                blocked = max(blocked, smoothstep(0.75, 3.0 + L.falloff.z * 0.20, obstruction) * alpha);
            }
            atten *= 1 - lp.finish.z * blocked;
        }
        const bool material = (lp.surfaceFlags.w & 1u) != 0;
        const float facingTerm = dot(N, Ld);
        const float ndl = material ? saturate((facingTerm + lp.finish.x) / (1.0 + lp.finish.x)) : abs(facingTerm);
        float3 halfVector = Ld + V;
        float3 H = halfVector / max(length(halfVector), 1e-5);
        const float spec = material
            ? pow(saturate(dot(N, H)), mix(128.0, 4.0, lp.surface.z)) * lp.surface.w * ndl
            : pow(max(abs(dot(N, H)), 0.0), 40.0) * 0.25;
        light += L.color.rgb * atten * (preview == 7u ? ndl : (preview == 8u ? spec : ndl + spec));
    }
    if (preview == 7u || preview == 8u) {
        dst.write(half4(half3(light * s.a), half(s.a)),gid);
        return;
    }
    float3 rgb = s.rgb * light;
    if (lp.finish.y > 0) {
        const float luma = dot(s.rgb / max(s.a, 1e-5), float3(0.2126, 0.7152, 0.0722));
        rgb = mix(rgb, s.rgb, (1.0 - smoothstep(0.04, 0.36, luma)) * lp.finish.y);
    }
    dst.write(half4(half3(rgb), half(s.a)), gid);
}
