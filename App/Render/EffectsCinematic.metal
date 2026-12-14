#include <metal_stdlib>
using namespace metal;

struct CinematicParams { float4 a; float4 b; float4 c; float4 d; uint4 i; };
constexpr sampler cinematicSampler(coord::pixel, address::clamp_to_zero, filter::linear);

static float cinematicHash(float2 p) {
    float3 h = fract(float3(p.x, p.y, p.x) * 0.1031);
    h += dot(h, h.yzx + 33.33);
    return fract((h.x + h.y) * h.z);
}

static float taperedBranch(float2 p, float2 base, float2 tip, float width) {
    float2 edge = tip - base;
    float u = saturate(dot(p - base, edge) / max(1e-5, dot(edge, edge)));
    return length(p - (base + edge * u)) - mix(width, width * 0.08, u);
}

static float4 cinematicOver(float4 front, float4 back) {
    return front + back * (1.0 - front.a);
}

kernel void fxEmberThorn(texture2d<half, access::sample> src [[texture(0)]],
                        texture2d<half, access::write> dst [[texture(1)]],
                        constant CinematicParams& p [[buffer(0)]], uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    float progress = p.b.z;
    if (progress >= 1.0) { dst.write(half4(0.0), gid); return; }
    float2 pixel = float2(gid) + 0.5;
    float2 uv = (pixel - p.a.xy) / max(p.a.zw, float2(1.0));
    float2 axis = p.b.xy, side = float2(-axis.y, axis.x);
    float2 centered = uv - 0.5;
    float span = dot(abs(axis), float2(0.5));
    float crossSpan = dot(abs(side), float2(0.5));
    float fade = smoothstep(0.0, 0.20, min(progress, 1.0 - progress));
    float along = dot(centered, side);
    float front = mix(-span - 0.025, span + 0.025, progress);
    float scallop = fade * (0.017 * sin(along * 41.0) + 0.007 * sin(along * 109.0 + progress * 13.0));
    float x = dot(centered, axis) - front - scallop;
    float aa = max(0.0008, 1.0 / max(1.0, min(p.a.z, p.a.w)));
    float field = x;
    float seed = float(p.i.x);
    if (fade > 0.0 && x > -0.035 && x < p.b.w + 0.05) {
        float cellWidth = crossSpan * 2.0 / max(3.0, p.d.x);
        float row = floor(along / cellWidth);
        for (int j = -1; j <= 1; ++j) {
            float index = row + float(j);
            float noise = cinematicHash(float2(index, seed));
            float y = (index + 0.22 + noise * 0.56) * cellWidth;
            float sideLean = cinematicHash(float2(index + 1.21, seed)) - 0.5;
            float reach = p.b.w * fade * (0.48 + noise * 0.49);
            float2 start = float2(-0.027, y);
            float2 elbow = float2(reach * 0.47, y + cellWidth * sideLean * 0.5);
            float2 tip = float2(reach, y + cellWidth * sideLean * 0.92);
            float width = min(0.026, cellWidth * (0.12 + noise * 0.15)) * fade;
            float2 pos = float2(x, along);
            float main = min(taperedBranch(pos, start, elbow, width),
                             taperedBranch(pos, elbow, tip, width * 0.50));
            float2 fork = elbow + float2(reach * 0.34, cellWidth * (sideLean >= 0.0 ? -0.39 : 0.39));
            float branch = taperedBranch(pos, elbow - float2(reach * 0.10, 0), fork, width * 0.47);
            field = min(field, min(main, branch));
        }
    }

    float smoke = exp(-max(field, 0.0) / max(aa, p.d.y * 0.052));
    float retain = smoothstep(-aa, aa, field);
    float4 out = float4(src.read(gid));
    out.rgb *= 1.0 - fade * smoke * p.d.y * 0.78;
    out *= retain;
    bool inFrame = all(uv >= 0.0) && all(uv <= 1.0);
    if (inFrame) {
        float ridge = exp(-abs(field) / max(aa, 0.006)) * fade * p.c.w;
        float wide = exp(-abs(field) / max(aa, 0.021)) * fade * p.c.w * 0.20;
        float light = saturate(ridge + wide);
        float3 ember = mix(p.c.rgb, float3(1.0, 0.92, 0.62), saturate(ridge * 0.65));
        out = cinematicOver(float4(ember * light, light), out);
        if (p.d.z > 0.0 && x < -0.015 && x > -0.34) {
            float2 grid = float2(x * 54.0 + p.d.w * 3.0, along * 68.0 - p.d.w * 4.0);
            float2 cell = floor(grid);
            float hash = cinematicHash(cell + seed);
            float2 point = fract(grid) - float2(hash, cinematicHash(cell + seed + 5.4));
            float spark = (1.0 - smoothstep(0.05, 0.22, length(point * float2(0.68, 1.5))));
            float opacity = spark * step(1.0 - p.d.z * 0.44, hash) * fade * (1.0 - smoothstep(0.05, 0.32, -x));
            out = cinematicOver(float4(ember * opacity, opacity), out);
        }
    }
    dst.write(half4(out), gid);
}

kernel void fxLiquidLensReveal(texture2d<half, access::sample> src [[texture(0)]],
                              texture2d<half, access::write> dst [[texture(1)]],
                              constant CinematicParams& p [[buffer(0)]], uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    float progress = p.b.z;
    if (progress >= 1.0) { dst.write(half4(0.0), gid); return; }
    float2 size = max(p.a.zw, float2(1.0));
    float scale = min(size.x, size.y);
    float2 pixel = float2(gid) + 0.5;
    float2 center = saturate(p.b.xy);
    float2 sphere = (pixel - (p.a.xy + center * size)) / scale;
    float farCorner = length(max(center, 1.0 - center) * size / scale);
    float radius = mix(-0.07, farCorner + 0.16, progress);
    float fade = smoothstep(0.0, 0.18, min(progress, 1.0 - progress));
    float len = length(sphere);
    float2 radial = sphere / max(len, 1e-4);
    float angle = len > 1e-4 ? atan2(sphere.y, sphere.x) : 0.0;
    float wobble = fade * (1.0 - p.d.y * 0.78);
    radius += wobble * (0.11 * sin(angle * 3.0 - progress * 6.0)
                       + 0.056 * sin(angle * 5.0 + progress * 12.0)
                       + 0.026 * sin(angle * 9.0 - progress * 13.0));
    float aa = max(0.001, 1.25 / scale);
    float d = len - radius;
    float rimWidth = max(p.b.w * fade, aa);
    if (d < -aa) { dst.write(half4(0.0), gid); return; }
    if (d > rimWidth) { dst.write(src.read(gid), gid); return; }

    float u = saturate(d / rimWidth);
    float bend = sin(u * 3.14159265) * (1.0 - u * 0.48) * p.d.x * rimWidth;
    float2 shift = radial * bend * scale;
    float4 color = float4(src.sample(cinematicSampler, pixel - shift));
    if (p.d.w > 0.0 && color.a > 0.002) {
        float4 red = float4(src.sample(cinematicSampler, pixel - shift * (1.0 + p.d.w * 0.23)));
        float4 blue = float4(src.sample(cinematicSampler, pixel - shift * (1.0 - p.d.w * 0.23)));
        color.r = red.r / max(0.002, red.a) * color.a;
        color.b = blue.b / max(0.002, blue.a) * color.a;
    }
    float2 lightDir = float2(as_type<float>(p.i.x), as_type<float>(p.i.y));
    float lit = pow(saturate(dot(radial, lightDir)), 3.5);
    float reflected = exp(-pow((u - 0.29) * 9.0, 2.0)) * (0.13 + 0.87 * lit);
    float fringe = (1.0 - smoothstep(0.0, 0.2, u)) * 0.18;
    color.rgb += (reflected + fringe) * color.a * p.c.rgb * p.c.w * p.d.z * fade;
    dst.write(half4(color * smoothstep(-aa, aa, d)), gid);
}

kernel void fxFrameShearReveal(texture2d<half, access::sample> src [[texture(0)]],
                              texture2d<half, access::write> dst [[texture(1)]],
                              constant CinematicParams& p [[buffer(0)]], uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    float progress = p.b.z;
    if (progress >= 1.0) { dst.write(half4(0.0), gid); return; }
    float2 pixel = float2(gid) + 0.5;
    float2 size = max(p.a.zw, float2(1.0));
    float2 uv = (pixel - p.a.xy) / size;
    if (any(uv < 0.0) || any(uv > 1.0)) { dst.write(half4(0.0), gid); return; }
    float2 axis = p.b.xy, side = float2(-axis.y, axis.x);
    float2 centered = uv - 0.5;
    float sideSpan = dot(abs(side), float2(0.5));
    float sidePosition = (dot(side, centered) + sideSpan) / (2.0 * sideSpan);
    float seed = float(p.i.x);
    float torn = sin(dot(centered, axis) * 120.0 + seed) * 0.075 * sin(progress * 3.14159265);
    float row = floor(clamp(sidePosition * p.b.w + torn, 0.0, p.b.w - 0.001));
    float noise = cinematicHash(float2(row, seed));
    float offset = mix((row + 0.5) / p.b.w, noise, 0.55) * p.c.y * 0.72;
    float local = saturate((progress - offset) / max(0.1, 1.0 - offset));
    float ramp = local * local * (3.0 - 2.0 * local);
    float signDir = p.i.y == 1 && fmod(row, 2.0) >= 1.0 ? -1.0 : 1.0;
    float projected = dot(centered, axis);
    float travel = ramp * dot(abs(axis), float2(1.0)) * p.c.x * signDir;
    float tension = sin(local * 3.14159265);
    float stretched = (projected - travel) / (1.0 + p.c.z * tension);
    float2 samplePixel = pixel + (stretched - projected) * axis * size;
    float2 sampleUV = (samplePixel - p.a.xy) / size;
    if (any(sampleUV < 0.0) || any(sampleUV > 1.0)) { dst.write(half4(0.0), gid); return; }
    float4 color = float4(src.sample(cinematicSampler, samplePixel));
    float2 registration = axis * size * signDir * tension * p.c.w * 0.035;
    if (p.c.w > 0.0 && color.a > 0.002) {
        float4 red = float4(src.sample(cinematicSampler, samplePixel + registration));
        float4 blue = float4(src.sample(cinematicSampler, samplePixel - registration));
        color.r = red.r / max(0.002, red.a) * color.a;
        color.b = blue.b / max(0.002, blue.a) * color.a;
    }
    dst.write(half4(color * (1.0 - smoothstep(0.85, 1.0, local))), gid);
}

kernel void fxShutterFoldReveal(texture2d<half, access::sample> src [[texture(0)]],
                               texture2d<half, access::write> dst [[texture(1)]],
                               constant CinematicParams& p [[buffer(0)]], uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    float progress = p.b.z;
    if (progress >= 1.0) { dst.write(half4(0.0), gid); return; }
    float2 size = max(p.a.zw, float2(1.0));
    float2 uv = (float2(gid) + 0.5 - p.a.xy) / size;
    if (any(uv < 0.0) || any(uv > 1.0)) { dst.write(half4(0.0), gid); return; }

    bool vertical = p.i.x != 0;
    float crossAxis = vertical ? uv.x : uv.y;
    float row = min(p.b.w - 1.0, floor(crossAxis * p.b.w));
    float delay = (p.i.y == 1 ? (p.b.w - 1.0 - row) : row) / p.b.w * p.c.x * 0.72;
    float local = smoothstep(0.0, 1.0, saturate((progress - delay) / (1.0 - delay)));
    float angle = local * 1.57079633;
    float direction = p.i.z == 1 && fmod(row, 2.0) >= 1.0 ? -1.0 : 1.0;
    float projected = (fract(crossAxis * p.b.w) - 0.5) * direction;
    // Invert the pinhole projection of the slat rotating around its center.
    float depth = sin(angle) * p.c.y;
    float width = cos(angle);
    float denominator = width - projected * depth;
    float localCross = projected / max(0.001, denominator);
    if (abs(localCross) > 0.51 || denominator <= 0.0) { dst.write(half4(0.0), gid); return; }
    float perspective = 1.0 + localCross * depth;
    float other = (vertical ? uv.y : uv.x) - 0.5;
    other = other * perspective + 0.5;
    float sourceCross = (row + 0.5 + localCross * direction) / p.b.w;
    float2 source = vertical ? float2(sourceCross, other) : float2(other, sourceCross);
    if (other < 0.0 || other > 1.0) { dst.write(half4(0.0), gid); return; }
    float4 result = float4(src.sample(cinematicSampler, p.a.xy + source * size));
    float aa = p.b.w / max(1.0, (vertical ? size.x : size.y));
    float edge = smoothstep(0.0, aa, max(0.0, 0.5 - abs(localCross)) * width);
    result.rgb *= mix(1.0, 0.23 + 0.77 * width, p.c.z);
    dst.write(half4(result * mix(1.0, edge, smoothstep(0.02, 0.23, local))), gid);
}
