#include <metal_stdlib>
using namespace metal;

struct PrintBenchParams { float4 a, b, c, d; uint4 i; };
constexpr sampler pbEdge(coord::pixel, address::clamp_to_edge, filter::linear);
constexpr sampler pbClear(coord::pixel, address::clamp_to_zero, filter::linear);

static inline float pbY(float3 c) { return dot(c, float3(0.2126f, 0.7152f, 0.0722f)); }
static inline float pbMax(float3 c) { return max(c.r, max(c.g, c.b)); }
static inline float3 pbColor(float4 pixel) { return saturate(pixel.rgb / max(pixel.a, 1e-7f)); }
static inline half4 pbFinish(float4 host, float3 color, float coverage, float amount) {
    float a = host.a * saturate(coverage);
    float4 out = mix(host, float4(color * a, a), amount);
    return half(out.a) > half(0) ? half4(clamp(out, -65504.f, 65504.f)) : half4(0);
}

kernel void fxPBProcess(texture2d<half, access::read> src [[texture(0)]],
                        texture2d<half, access::write> dst [[texture(1)]],
                        constant PrintBenchParams& p [[buffer(0)]],
                        uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    float4 host = float4(src.read(gid));
    if (host.a <= 0.f) { dst.write(half4(0), gid); return; }
    float3 rgb = pbColor(host);
    float k = p.a.x * (1.f - pbMax(rgb));
    float3 cmy = k > 0.999999f ? float3(0.f) : saturate(1.f - rgb / (1.f - k));
    float colors = cmy.r + cmy.g + cmy.b;
    float before = colors + k;
    // Reserve black first. Limit the remaining colorants proportionally.
    cmy *= min(1.f, (p.a.y - k) / max(1e-6f, colors));
    float4 plate = float4(cmy, k);
    float3 result;
    if (p.i.x == 0u) {
        float4 printed = plate + 4.f * p.a.z * plate * (1.f - plate);
        result = (1.f - printed.xyz) * (1.f - printed.w);
    } else if (p.i.x <= 4u) {
        result = float3(1.f - plate[p.i.x - 1u]);
    } else if (p.i.x == 5u) {
        result = float3(dot(plate, float4(0.25f)));
    } else {
        result = before > p.a.y ? float3(1.f, 0.12f, 0.05f) : float3(pbY(rgb));
    }
    dst.write(pbFinish(host, result, 1.f, p.d.w), gid);
}

static inline float2 pbDirection(int i) {
    float d = 0.707106781f;
    int axis = i & 3;
    float2 dir = axis == 0 ? float2(1.f, 0.f) : (axis == 1 ? float2(d, d) :
                 (axis == 2 ? float2(0.f, 1.f) : float2(-d, d)));
    return i < 4 ? dir : -dir;
}

kernel void fxPBTrap(texture2d<half, access::sample> src [[texture(0)]],
                     texture2d<half, access::write> dst [[texture(1)]],
                     constant PrintBenchParams& p [[buffer(0)]],
                     uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    float4 host = float4(src.read(gid));
    if (host.a <= 0.f) { dst.write(half4(0), gid); return; }
    float3 rgb = pbColor(host), reduction = 0.f;
    float2 point = float2(gid) + 0.5f;
    for (int i = 0; i < 8; ++i) {
        float2 ray = pbDirection(i) * p.a.x;
        for (int ring = 1; ring <= 4; ++ring) {
            float4 tap = float4(src.sample(pbClear, point + ray * (float(ring) * 0.25f)));
            if (tap.a <= 0.f) continue;
            float3 other = pbColor(tap);
            float contrast = pbMax(abs(other - rgb));
            float gate = smoothstep(p.a.y, p.a.y + 0.08f, contrast);
            float side = smoothstep(-0.035f, 0.035f, pbY(other) - pbY(rgb));
            // Add only the neighboring colorants missing on the darker side.
            reduction = max(reduction, (rgb - other) * (gate * side * tap.a));
        }
    }
    float3 result = p.i.x == 0u ? rgb - p.a.z * reduction : float3(pbMax(reduction) * p.a.z);
    dst.write(pbFinish(host, result, 1.f, p.d.w), gid);
}

kernel void fxPBUnderbase(texture2d<half, access::sample> src [[texture(0)]],
                          texture2d<half, access::write> dst [[texture(1)]],
                          constant PrintBenchParams& p [[buffer(0)]],
                          uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    float4 host = float4(src.read(gid));
    if (host.a <= 0.f) { dst.write(half4(0), gid); return; }
    float3 rgb = pbColor(host);
    float alpha = host.a;
    if (p.a.y > 0.f) {
        float2 center = float2(gid) + 0.5f;
        for (int i = 0; i < 8; ++i) {
            float2 ray = pbDirection(i) * p.a.y;
            for (int j = 1; j <= 4; ++j)
                alpha = min(alpha, float(src.sample(pbClear, center + ray * (float(j) * 0.25f)).a));
        }
    }
    float demand = mix(1.f, pbMax(rgb), p.a.z);
    float backing = p.a.x * demand * saturate(alpha / host.a);
    float3 result = rgb * mix(p.b.rgb, p.c.rgb, backing);
    if (p.i.x == 1u) result = p.c.rgb;
    if (p.i.x == 2u) result = float3(backing);
    dst.write(pbFinish(host, result, p.i.x == 1u ? backing : 1.f, p.d.w), gid);
}

static inline float pbPaper(float4 tap) {
    // Composite over white before measuring a boundary in a cutout.
    return saturate(pbY(tap.rgb) + 1.f - tap.a);
}

static inline float pbCrossing(texture2d<half, access::sample> src, float2 point,
                               float2 ray, float center, float reach, float threshold) {
    float previous = center, last = 0.f;
    float stride = max(1.f, reach / 12.f);
    for (int j = 1; j <= 12; ++j) {
        float offset = min(reach, stride * float(j));
        float paper = pbPaper(float4(src.sample(pbClear, point + ray * offset)));
        if (paper >= threshold) {
            float fraction = saturate((threshold - previous) / max(1e-6f, paper - previous));
            return mix(last, offset, fraction);
        }
        if (offset >= reach) break;
        previous = paper;
        last = offset;
    }
    return -1.f;
}

kernel void fxPBCenterline(texture2d<half, access::sample> src [[texture(0)]],
                           texture2d<half, access::write> dst [[texture(1)]],
                           constant PrintBenchParams& p [[buffer(0)]],
                           uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    float4 host = float4(src.read(gid));
    if (host.a <= 0.f) { dst.write(half4(0), gid); return; }
    float center = pbPaper(host);
    float line = 0.f;
    if (center < p.a.y) {
        float2 point = float2(gid) + 0.5f;
        float shortest = 1e6f;
        for (int i = 0; i < 4; ++i) {
            float2 dir = pbDirection(i);
            float a = pbCrossing(src, point, dir, center, p.a.x, p.a.y);
            if (a < 0.f) continue;
            float b = pbCrossing(src, point, -dir, center, p.a.x, p.a.y);
            if (b < 0.f || a + b >= shortest) continue;
            shortest = a + b;
            float distance = 0.5f * abs(a - b);
            line = min(p.a.z, saturate(0.5f + 0.5f * p.a.z - distance));
        }
    }
    float3 result = p.i.x == 0u ? mix(p.c.rgb, p.b.rgb, line) : p.b.rgb;
    dst.write(pbFinish(host, result, p.i.x == 0u ? 1.f : line, p.d.w), gid);
}

kernel void fxPBProfile(texture2d<half, access::sample> src [[texture(0)]],
                        texture2d<half, access::write> dst [[texture(1)]],
                        constant PrintBenchParams& p [[buffer(0)]],
                        constant float4* inks [[buffer(1)]],
                        uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    float4 host = float4(src.read(gid));
    if (host.a <= 0.f) { dst.write(half4(0), gid); return; }
    float2 point = float2(gid) + 0.5f;
    float2 axis = p.b.xy, normal = float2(-axis.y, axis.x);
    float v = dot(point - p.b.zw, normal);
    float pitch = p.a.x, amplitude = p.a.y * pitch;
    float radius = min(0.4f * pitch, 0.5f * p.a.z);
    float start = (floor(v / pitch - p.a.w) + p.a.w) * pitch;
    float ink = 0.f;
    // A profile only moves upward, by at most four rows. Integrate the
    // profile over a pixel-wide segment and remove hidden back lines.
    for (int j = -1; j <= 5; ++j) {
        float base = start + float(j) * pitch;
        if (base - amplitude > v + radius + 1.f) break;
        float2 source = point + normal * (base - v);
        float left = base - amplitude * pbY(pbColor(float4(src.sample(pbEdge, source - axis * 0.5f))));
        float right = base - amplitude * pbY(pbColor(float4(src.sample(pbEdge, source + axis * 0.5f))));
        float slope = right - left;
        float delta = v - 0.5f * (left + right);
        float distance = max(abs(delta) * rsqrt(1.f + slope * slope), abs(delta) - 0.5f * abs(slope));
        float line = min(saturate(radius + 0.5f - distance), 2.f * radius);
        if (p.i.x != 0u) ink *= 1.f - smoothstep(-0.5f, 0.5f, delta);
        ink = max(ink, line);
    }
    dst.write(pbFinish(host, mix(inks[1].rgb, inks[0].rgb, ink), 1.f, p.d.w), gid);
}

// Four 2x2 structure tensors around each pixel. Accumulate across RGB so
// equally bright colors still guide the brush. Store the unsigned double-
// angle tangent and its confidence for continuous interpolation.
kernel void fxPBTensor(texture2d<half, access::sample> src [[texture(0)]],
                       texture2d<half, access::write> field [[texture(1)]],
                       constant PrintBenchParams& p [[buffer(0)]],
                       uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= field.get_width() || gid.y >= field.get_height()) return;
    float2 q = float2(gid) + 0.5f;
    float4 center = float4(src.read(gid));
    if (center.a <= 0.f) { field.write(half4(0), gid); return; }
    float3 rgb = pbColor(center);
    float3 sites[9];
    for (int j = 0; j < 9; ++j) {
        float4 s = float4(src.sample(pbEdge, q + float2(j % 3 - 1, j / 3 - 1)));
        sites[j] = s.a > 0.f ? pbColor(s) : rgb;
    }
    float3 tensor = 0.f;
    for (int j = 0; j < 4; ++j) {
        int k = j + j / 2;
        float3 dx = sites[k + 1] + sites[k + 4] - sites[k] - sites[k + 3];
        float3 dy = sites[k + 3] + sites[k + 4] - sites[k] - sites[k + 1];
        tensor += float3(dot(dx, dx), dot(dy, dy), dot(dx, dy));
    }
    float trace = tensor.x + tensor.y;
    float2 tangent = float2(tensor.y - tensor.x, -2.f * tensor.z) / (trace + 0.008f);
    field.write(half4(half2(tangent), half(0), half(1)), gid);
}

static inline float2 pbFlowDirection(float2 field, float2 previous, float2 axis, float follow) {
    float coherence = length(field);
    if (coherence <= 1e-5f) return axis;
    float cos2 = clamp(field.x / coherence, -1.f, 1.f);
    float2 tangent = sqrt(max(0.5f * float2(1.f + cos2, 1.f - cos2), 0.f));
    if (field.y < 0.f) tangent.y = -tangent.y;
    if (dot(previous, tangent) < 0.f) tangent = -tangent;
    float2 d = mix(axis, tangent, saturate(coherence * follow));
    return dot(d, d) > 1e-7f ? normalize(d) : previous;
}

kernel void fxPBFlow(texture2d<half, access::sample> src [[texture(0)]],
                     texture2d<half, access::write> dst [[texture(1)]],
                     texture2d<half, access::sample> field [[texture(2)]],
                     constant PrintBenchParams& p [[buffer(0)]],
                     uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    float4 host = float4(src.read(gid));
    if (host.a <= 0.f) { dst.write(half4(0), gid); return; }
    float4 sum = host;
    for (int side = -1; side <= 1; side += 2) {
        float2 q = float2(gid) + 0.5f;
        float2 direction = p.a.xy;
        for (int j = 1; j <= 8; ++j) {
            float2 local = float2(field.sample(pbEdge, q).xy);
            direction = pbFlowDirection(local, direction, p.a.xy, p.a.w);
            q += float(side) * p.a.z * direction;
            float t = float(j) / 8.f;
            float w = (1.f - 0.85f * t) * (1.f + float(side) * p.b.x * t);
            sum += float4(src.sample(pbClear, q)) * w;
        }
    }
    dst.write(pbFinish(host, sum.rgb / sum.a, 1.f, p.d.w), gid);
}

// Seven printable ink combinations plus bare stock. Subtracting the
// nearest distance keeps the soft assignments stable even at low softness.
kernel void fxPBSpot(texture2d<half, access::read> src [[texture(0)]],
                     texture2d<half, access::write> dst [[texture(1)]],
                     constant PrintBenchParams& p [[buffer(0)]],
                     constant float4* colors [[buffer(1)]],
                     uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    float4 host = float4(src.read(gid));
    if (host.a <= 0.f) { dst.write(half4(0), gid); return; }
    float3 rgb = pbColor(host);
    float errors[8];
    float best = 1e10f;
    int nearest = 0;
    for (int i = 0; i < 8; ++i) {
        float3 delta = colors[i].rgb - rgb;
        float y = pbY(delta);
        errors[i] = dot(delta, delta) + 1.5f * y * y;
        if (errors[i] < best) { best = errors[i]; nearest = i; }
    }
    float3 result = 0.f;
    float mask = 0.f, total = 0.f;
    float inverse = 1.f / max(1e-6f, 0.35f * p.a.x * p.a.x);
    int bit = 1 << max(0, int(p.i.x) - 1);
    for (int j = 0; j < 8; ++j) {
        float w = p.a.x > 0.f ? exp2(-(errors[j] - best) * inverse) : (j == nearest ? 1.f : 0.f);
        result += colors[j].rgb * w;
        if ((j & bit) != 0) mask += w;
        total += w;
    }
    bool plate = p.i.x != 0u;
    dst.write(pbFinish(host, plate ? p.b.rgb : result / total, plate ? mask / total : 1.f, p.d.w), gid);
}
