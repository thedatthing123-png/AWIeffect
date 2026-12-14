#include <metal_stdlib>
using namespace metal;

struct ElementalParams { float4 a; float4 b; float4 c; float4 d; uint4 i; };
constexpr sampler elementalSampler(coord::pixel, address::clamp_to_zero, filter::linear);

static float4 elementalOver(float4 front, float4 back) {
    return front + back * (1.0 - front.a);
}

static float elementalHash(float2 cell) {
    float3 p = fract(float3(cell.x, cell.y, cell.x) * 0.1031);
    p += dot(p, p.yzx + 33.33);
    return fract((p.x + p.y) * p.z);
}

kernel void fxBacklightScatter(texture2d<half, access::sample> src [[texture(0)]],
                               texture2d<half, access::write> dst [[texture(1)]],
                               constant ElementalParams& p [[buffer(0)]], uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    const float2 pixel = float2(gid) + 0.5;
    const float4 source = float4(src.read(gid));
    const float2 size = max(p.a.zw, float2(1));
    const float2 uv = (pixel - p.a.xy) / size;
    const float2 light = p.a.xy + p.b.xy * size;
    const float2 ray = light - pixel;
    const float distance = length((uv - p.b.xy) * size / max(size.x, size.y));
    const float cloud = exp(-pow(distance / max(p.b.z, 0.01), 1.65) * p.b.w);
    if (cloud < 0.003 || (source.a == 0.0 && p.d.w == 0.0)) { dst.write(half4(source), gid); return; }
    float transmission = 1.0;
    if (p.d.z > 0) {
        float blocked = 0.0;
        for (uint i = 1; i <= 12; ++i) {
            const float u = float(i) / 13.0;
            blocked += float(src.sample(elementalSampler, pixel + ray * u).a) * (0.65 + u * 0.7);
        }
        transmission = exp(-blocked * p.d.z * 0.48);
    }
    const float edgeStep = max(1.0, min(size.x, size.y) * 0.014);
    const float2 direction = ray / max(1.0, length(ray));
    const float nearAlpha = float(src.sample(elementalSampler, pixel + direction * edgeStep).a);
    const float farAlpha = float(src.sample(elementalSampler, pixel + direction * edgeStep * 2.3).a);
    const float rim = clamp(source.a - mix(nearAlpha, farAlpha, 0.35), 0.0, 1.0) * p.d.y;
    const float strength = cloud * p.c.w;
    float4 result = source;
    result.rgb += p.c.rgb * strength * (rim * 0.85 + p.d.x * transmission * source.a * 0.12);
    if (p.d.w > 0) {
        const float air = saturate(strength * p.d.x * transmission * 0.68);
        result = elementalOver(result, float4(p.c.rgb * air, air));
    }
    dst.write(half4(result), gid);
}

kernel void fxWaterlineReveal(texture2d<half, access::sample> src [[texture(0)]],
                              texture2d<half, access::write> dst [[texture(1)]],
                              constant ElementalParams& p [[buffer(0)]], uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    if (p.b.z >= 1.0) { dst.write(half4(0), gid); return; }
    const float2 pixel = float2(gid) + 0.5;
    const float2 axis = p.b.xy;
    const float2 tangent = float2(-axis.y, axis.x);
    const float2 size = max(p.a.zw, float2(1));
    const float2 uv = (pixel - p.a.xy) / size - 0.5;
    const float extent = max(0.5, dot(abs(axis), float2(0.5)));
    const float endFade = smoothstep(0.0, 0.12, min(p.b.z, 1 - p.b.z));
    const float along = dot(uv, tangent);
    const float phase = p.d.z + p.b.z * 12;
    const float waves = sin(along * 24.0 - phase) * 0.67 + sin(along * 59.0 + phase * 1.3) * 0.33;
    const float offset = waves * p.d.y * p.b.w * 0.55 * endFade;
    const float line = mix(-extent, extent, p.b.z) + offset;
    const float dist = dot(uv, axis) - line;
    const float band = p.b.w * endFade;
    const float aa = max(0.002, 1.2 / min(size.x, size.y));
    const float remain = smoothstep(-aa, aa, dist);
    const float water = (1 - smoothstep(0.0, max(aa, band), dist)) * remain;
    const float delta = water * p.d.x * band * (waves * 0.37 + cos(along * 11 + phase) * 0.25);
    float4 color = float4(src.sample(elementalSampler, pixel + (axis + tangent * 0.33) * delta * size));
    const float caustic = pow(saturate(0.5 + 0.5 * sin(along * 74 + cos(dist * 180 + phase) * 1.8)), 5.0);
    color.rgb = mix(color.rgb, p.c.rgb * color.a, water * p.c.a * 0.28);
    color.rgb += color.a * water * caustic * float3(0.27, 0.46, 0.42);
    const float foam = exp(-abs(dist) / max(aa, band * 0.12)) * p.d.w * (0.65 + 0.35 * waves) * endFade;
    color.rgb += color.a * foam * float3(0.62, 0.77, 0.72);
    dst.write(half4(color * remain), gid);
}

kernel void fxLeafGustReveal(texture2d<half, access::sample> src [[texture(0)]],
                             texture2d<half, access::write> dst [[texture(1)]],
                             constant ElementalParams& p [[buffer(0)]], uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    if (p.b.z >= 1.0) { dst.write(half4(0), gid); return; }
    const float2 pixel = float2(gid) + 0.5;
    const float2 size = max(p.a.zw, float2(1));
    const float2 uv = (pixel - p.a.xy) / size;
    const float2 axis = p.b.xy;
    const float2 tangent = float2(-axis.y, axis.x);
    const float span = max(1.0, dot(abs(axis), float2(1)));
    const float endFade = smoothstep(0.0, 0.17, min(p.b.z, 1 - p.b.z));
    const float drift = dot(uv - 0.5, axis) - mix(-0.5, 0.5, p.b.z) * span;
    const float tip = drift + sin(dot(uv, tangent) * 18 + p.b.z * 9) * 0.041 * endFade;
    float4 result = float4(src.read(gid)) * smoothstep(-0.025, 0.026, tip);
    if (abs(drift) > 0.29 || any(uv < 0.0) || any(uv > 1.0)) { dst.write(half4(result), gid); return; }

    const float2 work = (pixel - p.a.xy) / min(size.x, size.y);
    const float2 field = float2(dot(work, axis), dot(work, tangent));
    const float cells = mix(10.0, 26.0, p.c.w);
    const float2 grid = (field - float2(p.b.z * 1.7, 0.0)) * cells;
    const float2 base = floor(grid);
    for (int y = -1; y <= 1; ++y) {
        for (int x = -1; x <= 1; ++x) {
            const float2 cell = base + float2(x, y);
            const float2 seed = cell + float(p.i.x) * 4.967;
            const float random = elementalHash(seed);
            if (random > 0.38 + p.c.w * 0.62) continue;
            const float tick = p.b.z * 14 + p.b.w + random * 39;
            const float2 center = cell + float2(elementalHash(seed + 11.3), elementalHash(seed + 71.1)) * 0.92;
            const float2 delta = grid - center + float2(cos(tick), sin(tick)) * 0.18;
            const float angle = random * 6.283 + sin(tick * 0.67) * 1.4;
            const float2 basis = float2(cos(angle), sin(angle));
            const float spanScale = mix(0.55, 1.15, p.d.w) * mix(0.7, 1.15, random);
            const float across = max(0.36, abs(cos(tick * 0.8)));
            const float2 leaf = float2(dot(delta, basis), dot(delta, float2(-basis.y, basis.x)) / across) / spanScale;
            const float u = saturate(leaf.x * 1.15 + 0.5);
            const float outline = min(min(leaf.x + 0.435, 0.435 - leaf.x),
                                      sin(u * 3.14159) * (0.19 + 0.025 * cos(leaf.x * 42)) - abs(leaf.y));
            const float shape = smoothstep(-0.035, 0.02, outline);
            if (shape <= 0.001) continue;
            const float spine = (1 - smoothstep(0.0, 0.028, abs(leaf.y))) * 0.26;
            const float ribs = pow(saturate(cos((leaf.x - abs(leaf.y) * 0.82) * 55)), 9.0) * 0.13;
            const float alpha = shape * endFade * (1 - smoothstep(0.105, 0.28, abs(drift)));
            const float light = mix(0.62, 1.15, across) + spine + ribs - leaf.y * 0.4;
            const float3 color = mix(p.c.rgb, p.d.rgb, u * 0.74 + random * 0.26) * light;
            result = elementalOver(float4(color * alpha, alpha), result);
        }
    }
    dst.write(half4(result), gid);
}
