#include <metal_stdlib>
using namespace metal;

struct TypeBenchParams { float4 a, b, c, d; uint4 i; };
constexpr sampler typeBenchSampler(coord::pixel, address::clamp_to_zero, filter::linear);

static inline half4 typeBenchStore(float4 c) {
    return c.a > 0.0f ? half4(clamp(c, -65504.0f, 65504.0f)) : half4(0);
}

// Two rails share pinned endpoints. Their separation controls local scale.
// The cubic term has unit peak so all three displacements use layer pixels.
kernel void fxTypeBenchEnvelope(texture2d<half, access::sample> src [[texture(0)]],
                                texture2d<half, access::write> dst [[texture(1)]],
                                constant TypeBenchParams& p [[buffer(0)]],
                                uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    bool vertical = p.i.x == 1u;
    float2 pixel = float2(gid) + 0.5f;
    float2 local = pixel - p.c.xy;
    float2 size = max(p.c.zw, 1.0f);
    if (vertical) { local = local.yx; size = size.yx; }
    float t = saturate(local.x / size.x);
    float arch = 4.0f * t * (1.0f - t);
    float flag = arch * (2.0f * t - 1.0f) * 2.59807621f;
    float center = 0.5f * size.y;
    float shift = 0.5f * (p.a.x + p.a.y) * arch + p.a.z * flag;
    float scale = max(0.25f, 1.0f + (p.a.x - p.a.y) * arch / size.y);
    float source = center + (local.y - center + shift) / scale;
    int count = int(clamp(ceil(1.0f / scale - 0.1f), 1.0f, 4.0f));
    float4 result = float4(0);
    for (int k = 0; k < count; ++k) {
        float step = ((float(k) + 0.5f) / float(count) - 0.5f) / scale;
        float2 q = float2(local.x, source + step);
        result += float4(src.sample(typeBenchSampler, p.c.xy + (vertical ? q.yx : q)));
    }
    dst.write(typeBenchStore(result / float(count)), gid);
}

// A rectangular pen is the composition of two perpendicular line segments.
// Compare alpha, never independent color maxima. New coverage borrows the
// winning texel's straight color and leaves the existing artwork untouched.
kernel void fxTypeBenchNib(texture2d<half, access::sample> src [[texture(0)]],
                           texture2d<half, access::write> dst [[texture(1)]],
                           constant TypeBenchParams& p [[buffer(0)]],
                           uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    float4 base = float4(src.read(gid)), winner = base;
    bool erode = p.i.x == 1u;
    if ((erode && base.a <= 0.0f) || (!erode && base.a >= 1.0f)) {
        dst.write(half4(base), gid);
        return;
    }
    int count = int(clamp(ceil(p.a.z), 1.0f, 40.0f));
    float2 here = float2(gid) + 0.5f;
    for (int i = 1; i <= count; ++i) {
        float2 step = p.a.xy * (float(i) * p.a.z / float(count));
        float4 left = float4(src.sample(typeBenchSampler, here - step));
        float4 right = float4(src.sample(typeBenchSampler, here + step));
        float4 best = (erode ? left.a <= right.a : left.a >= right.a) ? left : right;
        if (erode ? best.a < winner.a : best.a > winner.a) winner = best;
        if ((erode && winner.a <= 0.0f) || (!erode && winner.a >= 1.0f)) break;
    }
    if (erode) {
        dst.write(typeBenchStore(base * (winner.a / max(base.a, 1e-6f))), gid);
    } else {
        float extra = (winner.a - base.a) / max(winner.a, 1e-6f);
        dst.write(typeBenchStore(float4(base.rgb + winner.rgb * extra, winner.a)), gid);
    }
}

static inline float typeBenchRule(float depth, float start, float width) {
    return saturate(depth - start + 0.5f) - saturate(depth - start - width + 0.5f);
}

kernel void fxTypeBenchInline(texture2d<half, access::read> src [[texture(0)]],
                              texture2d<half, access::write> dst [[texture(1)]],
                              texture2d<half, access::read> field [[texture(2)]],
                              constant TypeBenchParams& p [[buffer(0)]],
                              uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    float4 base = float4(src.read(gid));
    if (base.a <= 0.0f) { dst.write(half4(0), gid); return; }
    uint cell = p.i.x;
    uint2 tile = gid / cell;
    float2 offset = float2(gid - tile * cell);
    float2 delta = float2(field.read(tile).xy) - offset;
    float nearest = dot(delta, delta);
    if (cell > 1u) {
        int2 size = int2(field.get_width(), field.get_height());
        for (int y = -1; y <= 1; ++y) {
            for (int x = -1; x <= 1; ++x) {
                int2 at = int2(tile) + int2(x, y);
                if (any(at < 0) || any(at >= size)) continue;
                float2 d = float2(field.read(uint2(at)).xy) + float2(x, y) * float(cell) - offset;
                nearest = min(nearest, dot(d, d));
            }
        }
    }
    float depth = sqrt(nearest) + 0.5f;
    float line = typeBenchRule(depth, p.a.x, p.a.y);
    line += typeBenchRule(depth, p.a.x + p.a.y + p.a.z, p.a.w);
    line = saturate(line);
    float4 result = base * (1.0f - line);
    if (p.i.y == 1u) {
        float4 inlay = float4(p.b.rgb * base.a, base.a);
        result = mix(base, inlay, line * saturate(p.b.a));
    } else if (p.i.y == 2u) {
        result = base * line;
    }
    dst.write(typeBenchStore(mix(base, result, p.d.w)), gid);
}

static inline uint2 typeBenchAt(uint along, uint line, bool vertical) {
    return vertical ? uint2(line, along) : uint2(along, line);
}

// Alternate maximal horizontal and vertical runs of non-ink. Only runs
// touching a border or previously reached exterior can become exterior.
// R8 state: 0 = ink, 1/2 = possible counter, 1 = open background.
kernel void fxTypeBenchExterior(texture2d<half, access::read> src [[texture(0)]],
                                texture2d<half, access::write> dst [[texture(1)]],
                                constant TypeBenchParams& p [[buffer(0)]],
                                uint2 gid [[thread_position_in_grid]]) {
    bool vertical = p.i.x != 0u;
    uint line = gid.x;
    uint count = vertical ? dst.get_height() : dst.get_width();
    uint lines = vertical ? dst.get_width() : dst.get_height();
    if (gid.y != 0u || line >= lines) return;
    uint start = 0u;
    bool outside = true;
    for (uint i = 0u; i <= count; ++i) {
        float state = 0.0f;
        if (i < count) {
            float4 value = float4(src.read(typeBenchAt(i, line, vertical)));
            state = p.i.y == 0u ? (value.a < p.a.x ? 0.5f : 0.0f) : value.r;
        }
        if (state > 0.25f) {
            outside = outside || state > 0.75f;
            continue;
        }
        bool reached = outside || i == count || line == 0u || line + 1u == lines;
        half4 fill = reached ? half4(1.0h) : half4(0.5h);
        for (uint k = start; k < i; ++k) dst.write(fill, typeBenchAt(k, line, vertical));
        if (i < count) dst.write(half4(0), typeBenchAt(i, line, vertical));
        start = i + 1u;
        outside = false;
    }
}

static inline bool typeBenchHole(float code) {
    return code > 0.25f && code < 0.75f;
}

kernel void fxTypeBenchCounters(texture2d<half, access::read> src [[texture(0)]],
                                texture2d<half, access::write> dst [[texture(1)]],
                                texture2d<half, access::read> field [[texture(2)]],
                                constant TypeBenchParams& p [[buffer(0)]],
                                uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    float4 base = float4(src.read(gid));
    float code = float(field.read(gid).r);
    bool fill = typeBenchHole(code);
    if (code < 0.25f && base.a < 1.0f) {
        // Preserve antialiased hole edges without painting the exterior rim.
        const int2 dir[4] = { int2(-1, 0), int2(1, 0), int2(0, -1), int2(0, 1) };
        int2 size = int2(field.get_width(), field.get_height());
        for (int i = 0; i < 4; ++i) {
            int2 at = int2(gid) + dir[i];
            if (all(at >= 0) && all(at < size) && typeBenchHole(float(field.read(uint2(at)).r))) fill = true;
        }
    }
    float coverage = fill ? saturate(p.b.a) * (1.0f - base.a) : 0.0f;
    float4 ink = float4(p.b.rgb * coverage, coverage);
    float4 result = p.i.x == 0u ? base + ink : ink;
    dst.write(typeBenchStore(mix(base, result, p.d.w)), gid);
}

// Classify entire intervening strokes. Isolated bars, open letters and
// the divider between two enclosed counters are excluded automatically.
kernel void fxTypeBenchBridges(texture2d<half, access::read> src [[texture(0)]],
                               texture2d<half, access::write> dst [[texture(1)]],
                               texture2d<half, access::read> field [[texture(2)]],
                               constant TypeBenchParams& p [[buffer(0)]],
                               uint2 gid [[thread_position_in_grid]]) {
    bool vertical = p.i.x != 0u;
    uint line = gid.x;
    uint count = vertical ? dst.get_height() : dst.get_width();
    uint lines = vertical ? dst.get_width() : dst.get_height();
    if (gid.y != 0u || line >= lines) return;
    float origin = vertical ? p.c.x : p.c.y;
    float pitch = max(1.0f, vertical ? p.c.z : p.c.w) / max(1.0f, p.a.w);
    float u = (float(line) + 0.5f - origin) / pitch;
    float row = clamp(round(u - p.a.y), 0.0f, p.a.w - 1.0f);
    float distance = abs(u - row - p.a.y) * pitch;
    float gap = typeBenchRule(distance + 0.5f * p.a.z, 0.0f, p.a.z) * p.d.w;
    if (gap <= 0.0f) {
        for (uint k = 0u; k < count; ++k) {
            uint2 pt = typeBenchAt(k, line, vertical);
            dst.write(src.read(pt), pt);
        }
        return;
    }
    uint start = 0u;
    bool before = false;
    for (uint i = 0u; i <= count; ++i) {
        uint2 at = typeBenchAt(i, line, vertical);
        half4 pixel = half4(0);
        bool after = false;
        if (i < count) {
            pixel = src.read(at);
            if (pixel.a > 0.0h) continue;
            after = typeBenchHole(float(field.read(at).r));
        }
        if (i > start) {
            bool cut = (after && !before && p.i.y != 2u) || (before && !after && p.i.y != 1u);
            for (uint k = start; k < i; ++k) {
                uint2 pt = typeBenchAt(k, line, vertical);
                dst.write(src.read(pt) * half(cut ? 1.0f - gap : 1.0f), pt);
            }
        }
        if (i < count) dst.write(pixel, at);
        before = after;
        start = i + 1u;
    }
}
