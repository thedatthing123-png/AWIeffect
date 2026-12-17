#include <metal_stdlib>
using namespace metal;

struct SignalLabParams { float4 a; float4 b; float4 c; float4 d; uint4 i; };
constexpr sampler signalLabLinear(coord::pixel, address::clamp_to_zero, filter::linear);

static inline float3 signalLabColor(float4 tap, float3 fallback) {
    return tap.a > 1e-5f ? tap.rgb / tap.a : fallback;
}

static inline half4 signalLabWrite(float4 base, float3 decoded, float amount) {
    // Keep negative and over-range intermediates in the half-float working space.
    float3 rgb = mix(base.rgb, decoded * base.a, amount);
    return half4(half3(clamp(rgb, -65504.0f, 65504.0f)), half(base.a));
}

static inline float3 signalLabY(float3 color) {
    return float3(dot(color, float3(0.2126f, 0.7152f, 0.0722f)));
}

static inline uint signalLabHash(uint value) {
    value ^= value >> 16;
    value *= 0x7feb352du;
    value ^= value >> 15;
    value *= 0x846ca68bu;
    return value ^ (value >> 16);
}

static inline uint signalLabKey(uint block, uint row, uint tick, uint seed) {
    return signalLabHash(block * 0x9e3779b9u + row * 0x85ebca6bu + tick * 0xc2b2ae35u + seed);
}

static inline float signalLabChance(uint key) { return float(key >> 8) * (1.0f / 16777216.0f); }

// A thread owns one disjoint resynchronization interval on one scanline. The
// encoder tracks its own reconstruction. Missing difference packets leave the
// decoder biased until the next absolute sample. Transparent gaps also reset it.
kernel void fxSignalPredictor(texture2d<half, access::read> src [[texture(0)]],
                              texture2d<half, access::write> dst [[texture(1)]],
                              constant SignalLabParams& p [[buffer(0)]],
                              uint2 gid [[thread_position_in_grid]]) {
    if (gid.y >= dst.get_height()) return;
    int interval = int(p.i.x);
    int origin = int(round(p.c.x));
    int first = origin % interval;
    if (first > 0) first -= interval;
    int begin = first + int(gid.x) * interval;
    int width = int(dst.get_width());
    if (begin >= width) return;
    int end = min(width, begin + interval);
    uint group = uint((begin - origin) / interval);
    uint row = uint(int(floor((float(gid.y) + 0.5f - p.c.y) / p.a.w)));
    float3 encoded = 0, decoded = 0;
    bool reset = true, dropped = false;
    int previous = -1;
    float stepSize = p.a.x / p.a.y;
    for (int x = max(0, begin); x < end; ++x) {
        uint2 index = uint2(uint(x), gid.y);
        float4 base = float4(src.read(index));
        if (base.a <= 1e-5f) {
            reset = true;
            dst.write(half4(base), index);
            continue;
        }
        float3 value = base.rgb / base.a;
        if (reset) {
            encoded = decoded = value;
            reset = false;
        } else {
            int packet = (x - begin) * 4 / interval;
            if (packet != previous) {
                uint key = signalLabKey(4u * group + uint(packet), row, p.i.z, p.i.w);
                dropped = signalLabChance(key) < p.a.z;
                previous = packet;
            }
            float3 residual = clamp(value - encoded, -p.a.x, p.a.x);
            float3 quantized = round(residual / stepSize) * stepSize;
            encoded += quantized;
            if (!dropped) decoded += quantized;
        }
        dst.write(signalLabWrite(base, decoded, p.d.w), index);
    }
}

// Each site measures exactly one component of the original RGGB mosaic.
static inline float signalLabSite(texture2d<half, access::sample> src, float2 origin, float pitch,
                                  int2 site, float3 fallback) {
    float2 point = origin + float2(site) * pitch;
    float3 color = signalLabColor(float4(src.sample(signalLabLinear, point)), fallback);
    return color[(site.x & 1) + (site.y & 1)];
}

// Bilinear interpolation in the coordinates of each color lattice. The
// green checkerboard uses basis (1,1),(1,-1), so all green samples contribute.
static inline float signalLabPlane(texture2d<half, access::sample> src, float2 origin, float pitch,
                                   float2 pos, int2 offset, bool green, float3 fallback) {
    float2 relative = pos - float2(offset);
    float2 grid = green ? float2(relative.x + relative.y, relative.x - relative.y) * 0.5f
                        : relative * 0.5f;
    int2 u = green ? int2(1, 1) : int2(2, 0);
    int2 v = green ? int2(1, -1) : int2(0, 2);
    int2 cell = int2(floor(grid));
    int2 corner = offset + u * cell.x + v * cell.y;
    float2 t = fract(grid);
    float a = signalLabSite(src, origin, pitch, corner, fallback);
    float b = signalLabSite(src, origin, pitch, corner + u, fallback);
    float c = signalLabSite(src, origin, pitch, corner + v, fallback);
    float d = signalLabSite(src, origin, pitch, corner + u + v, fallback);
    return mix(mix(a, b, t.x), mix(c, d, t.x), t.y);
}

kernel void fxSignalBayer(texture2d<half, access::sample> src [[texture(0)]],
                          texture2d<half, access::write> dst [[texture(1)]],
                          constant SignalLabParams& p [[buffer(0)]],
                          uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    float4 base = float4(src.read(gid));
    if (base.a <= 1e-5f) { dst.write(half4(base), gid); return; }
    float3 value = base.rgb / base.a;
    float2 origin = p.c.xy + (0.5f + p.a.zw) * p.a.x;
    float2 pos = (float2(gid) + 0.5f - origin) / p.a.x;
    int2 offset = int2(p.i.xy);
    float3 rgb;
    rgb.r = signalLabPlane(src, origin, p.a.x, pos, offset, false, value);
    rgb.g = signalLabPlane(src, origin, p.a.x, pos, offset + int2(1, 0), true, value);
    rgb.b = signalLabPlane(src, origin, p.a.x, pos, offset + 1, false, value);
    // Scale only the color error introduced by the mosaic, leaving flat
    // patches unchanged when the decoder matches the sensor.
    float3 delta = rgb - value;
    rgb += (p.a.y - 1.0f) * (delta - signalLabY(delta));
    dst.write(signalLabWrite(base, rgb, p.d.w), gid);
}

static inline uint signalLabReverse(uint lane, uint bits) {
    uint result = 0;
    for (uint i = 0; i < bits; ++i) result = (result << 1) | ((lane >> i) & 1u);
    return result;
}

kernel void fxSignalInterleave(texture2d<half, access::read> src [[texture(0)]],
                               texture2d<half, access::write> dst [[texture(1)]],
                               constant SignalLabParams& p [[buffer(0)]],
                               uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    half4 raw = src.read(gid);
    bool columns = p.a.z > 0;
    int origin = int(round(columns ? p.c.x : p.c.y));
    int extent = int(round(columns ? p.c.z : p.c.w));
    int position = int(columns ? gid.x : gid.y) - origin;
    int line = int(p.a.x);
    uint count = 1u << p.i.x;
    int size = line * int(count);
    int packet = position / size;
    int start = packet * size;
    int limit = int(columns ? dst.get_width() : dst.get_height());
    uint key = signalLabKey(uint(packet), 0, p.i.z, p.i.w);
    if (raw.a <= 1e-5h || position < 0 || start + size > extent ||
        origin + start < 0 || origin + start + size > limit || signalLabChance(key) >= p.a.y) {
        dst.write(raw, gid);
        return;
    }
    uint lane = uint((position - start) / line);
    uint scramble = key & (count - 1u);
    uint other = p.i.y == 0 ? signalLabReverse(lane ^ scramble, p.i.x)
                            : signalLabReverse(lane, p.i.x) ^ scramble;
    uint address = uint(origin + start + int(other) * line + position % line);
    uint2 point = columns ? uint2(address, gid.y) : uint2(gid.x, address);
    half4 tap = src.read(point);
    if (raw.a == tap.a && p.d.w == 1) { dst.write(tap, gid); return; }
    float4 base = float4(raw);
    float3 color = signalLabColor(float4(tap), base.rgb / base.a);
    dst.write(signalLabWrite(base, color, p.d.w), gid);
}

kernel void fxSignalBandStop(texture2d<half, access::sample> src [[texture(0)]],
                             texture2d<half, access::write> dst [[texture(1)]],
                             constant SignalLabParams& p [[buffer(0)]],
                             constant float4* weights [[buffer(1)]],
                             uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    float4 base = float4(src.read(gid));
    if (base.a <= 1e-5f) { dst.write(half4(base), gid); return; }
    float3 value = base.rgb / base.a;
    float3 band = 0;
    float2 point = float2(gid) + 0.5f;
    for (uint i = 0; i < p.i.x; ++i) {
        float2 offset = p.a.xy * float(i + 1);
        float3 l = signalLabColor(float4(src.sample(signalLabLinear, point - offset)), value);
        float3 r = signalLabColor(float4(src.sample(signalLabLinear, point + offset)), value);
        band += weights[i].x * (l + r - 2.0f * value);
    }
    if (p.i.y == 1) band = signalLabY(band);
    if (p.i.y == 2) band -= signalLabY(band);
    dst.write(signalLabWrite(base, value + p.a.z * band, p.d.w), gid);
}

kernel void fxSignalBitplane(texture2d<half, access::sample> src [[texture(0)]],
                             texture2d<half, access::write> dst [[texture(1)]],
                             constant SignalLabParams& p [[buffer(0)]],
                             uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    float4 base = float4(src.read(gid));
    if (base.a <= 1e-5f) { dst.write(half4(base), gid); return; }
    float3 value = base.rgb / base.a;
    float2 point = float2(gid) + 0.5f - p.a.xy;
    float3 donor = signalLabColor(float4(src.sample(signalLabLinear, point)), value);
    uint3 original = uint3(round(saturate(value) * 255.0f));
    uint3 shifted = uint3(round(saturate(donor) * 255.0f));
    uint3 mask = uint3(p.i.x);
    if (p.i.y != 0) {
        mask = uint3(0);
        mask[p.i.y - 1u] = p.i.x;
    }
    // Apply just the code difference. Untouched bits, sub-code precision
    // and any over-range component survive the eight-bit operation.
    float3 delta = float3(shifted & mask) - float3(original & mask);
    dst.write(signalLabWrite(base, value + delta / 255.0f, p.d.w), gid);
}
