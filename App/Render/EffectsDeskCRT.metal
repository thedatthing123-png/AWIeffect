#include <metal_stdlib>
using namespace metal;

struct DeskCRTParams { float4 rect; float4 camera; float4 cabinet; float4 desk; uint4 options; };
constexpr sampler crtScreenSampler(coord::pixel, address::clamp_to_zero, filter::linear);
constant float3 crtCenter = float3(0.0, 0.96, 0.0);
constant float2 crtGlassCenter = float2(-0.075, 0.055);
constant float2 crtGlassHalf = float2(0.82, 0.597);

static float crtRoundedBox(float3 p, float3 halfSize, float radius) {
    float3 q = abs(p) - halfSize + radius;
    return length(max(q, 0.0)) + min(max(q.x, max(q.y, q.z)), 0.0) - radius;
}

static float crtRoundedRect(float2 p, float2 halfSize, float radius) {
    float2 q = abs(p) - halfSize + radius;
    return length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - radius;
}

static float crtGlassHeight(float2 xy) {
    float2 curved = xy / crtGlassHalf;
    return 0.626 - 0.058 * dot(curved, curved);
}

// Local geometry and material index. The bezel cuts out a well so the tube
// stays behind the rim at an oblique angle. The screen bulges through that well.
static float2 crtModel(float3 p) {
    float taper = 1.0 - 0.14 * saturate((-p.z + 0.21) / 0.82);
    float shell = crtRoundedBox(p, float3(1.09 * taper, 0.80 * taper, 0.60), 0.15);
    shell = max(shell, -crtRoundedBox(p - float3(crtGlassCenter, 0.64),
                                      float3(0.861, 0.638, 0.19), 0.112));
    float2 g = p.xy - crtGlassCenter;
    float wall = crtRoundedRect(g, crtGlassHalf, 0.122);
    float glass = max(wall, max(p.z - crtGlassHeight(g), 0.444 - p.z));
    float foot = crtRoundedBox(p - float3(0.0, -0.838, -0.07),
                               float3(0.91, 0.121, 0.49), 0.055);
    float knob = crtRoundedBox(p - float3(0.934, -0.43, 0.594),
                               float3(0.069, 0.063, 0.052), 0.026);
    float button = crtRoundedBox(p - float3(0.935, -0.27, 0.592),
                                 float3(0.039, 0.046, 0.028), 0.012);
    float2 result = float2(shell, 1.0);
    if (glass < result.x) result = float2(glass, 2.0);
    if (foot < result.x) result = float2(foot, 3.0);
    if (min(knob, button) < result.x) result = float2(min(knob, button), 4.0);
    return result;
}

static float2 crtBoxInterval(float3 origin, float3 ray) {
    float3 dir = select(float3(-1.0), float3(1.0), ray >= 0.0) * max(abs(ray), 0.00001);
    float3 nearFar = float3(1.10, 1.01, 0.66);
    float3 center = float3(0.0, -0.10, 0.0);
    float3 first = (center - nearFar - origin) / dir;
    float3 last = (center + nearFar - origin) / dir;
    float3 nearT = min(first, last), farT = max(first, last);
    return float2(max(nearT.x, max(nearT.y, nearT.z)), min(farT.x, min(farT.y, farT.z)));
}

static float2 crtTrace(float3 origin, float3 dir, float rayLimit, float epsilon) {
    float2 interval = crtBoxInterval(origin, dir);
    float t = max(0.0, interval.x);
    float end = min(rayLimit, interval.y);
    for (int i = 0; i < 48 && t < end; ++i) {
        float2 sample = crtModel(origin + dir * t);
        if (sample.x < epsilon) return float2(t, sample.y);
        t += max(epsilon, sample.x * 0.80);
    }
    return float2(rayLimit, 0.0);
}

static float crtDeskShadow(float3 origin, float3 light) {
    float3 local = origin - crtCenter + float3(0.0, 0.018, 0.0);
    float2 interval = crtBoxInterval(local, light);
    float t = max(0.04, interval.x - 0.23);
    float limit = min(interval.y + 0.32, 4.0);
    float shade = 1.0;
    for (int i = 0; i < 22 && t < limit; ++i) {
        float d = crtModel(local + t * light).x;
        shade = min(shade, 8.0 * d / t);
        if (shade <= 0.0) return 0.0;
        t += clamp(d * 0.8, 0.045, 0.30);
    }
    return saturate(shade);
}

static float3 crtNormal(float3 p) {
    const float e = 0.002;
    const float3 x = float3(e, 0.0, 0.0), y = x.yxz, z = x.yzx;
    float3 n = float3(crtModel(p + x).x - crtModel(p - x).x,
                      crtModel(p + y).x - crtModel(p - y).x,
                      crtModel(p + z).x - crtModel(p - z).x);
    return n / max(1e-7, length(n));
}

static float3 crtMaterial(float3 color, float3 normal, float3 ray, float3 light, float key, float roughness) {
    float nDotL = saturate(dot(normal, light));
    float3 halfVector = normalize(light - ray + float3(0.0001));
    float nDotH = saturate(dot(normal, halfVector));
    float fresnel = 0.04 + 0.96 * pow(1.0 - saturate(dot(normal, -ray)), 5.0);
    float3 warm = float3(1.0, 0.92, 0.78);
    float3 fill = float3(0.48, 0.54, 0.63) * (0.22 + 0.16 * saturate(normal.y));
    float specular = pow(nDotH, mix(116.0, 8.0, roughness)) * fresnel * nDotL;
    return color * (fill + warm * nDotL * key * 0.84) + warm * specular * key * 0.64;
}

kernel void fxDeskCRTScene(texture2d<half, access::sample> src [[texture(0)]],
                           texture2d<half, access::write> dst [[texture(1)]],
                           constant DeskCRTParams& p [[buffer(0)]], uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    float2 pixel = float2(gid) + 0.5;
    float2 size = max(p.rect.zw, float2(1.0));
    float2 uv = (pixel - p.rect.xy) / size;
    if (any(uv < 0.0) || any(uv > 1.0)) { dst.write(half4(0.0), gid); return; }
    float2 ndc = (uv - 0.5) * 2.0 * float2(1.0, -1.0) * size / min(size.x, size.y);
    float orbit = p.camera.x, elevation = p.camera.y;
    float3 target = float3(0.0, 0.98, 0.0);
    float3 cameraOffset = float3(sin(orbit) * cos(elevation), sin(elevation), cos(orbit) * cos(elevation));
    float3 origin = target + cameraOffset * p.camera.z;
    float3 right = float3(cos(orbit), 0.0, -sin(orbit));
    float3 up = cross(right, -cameraOffset);
    float3 ray = normalize(-cameraOffset + p.camera.w * (ndc.x * right + ndc.y * up));
    float3 light = normalize(float3(sin(p.desk.w), 1.06, cos(p.desk.w)));
    float deskHit = ray.y < -0.0001 ? -origin.y / ray.y : 1000.0;
    float epsilon = clamp(p.camera.z * p.camera.w / min(size.x, size.y) * 0.26, 0.00055, 0.005);
    float2 hit = crtTrace(origin - crtCenter, ray, deskHit, epsilon);
    bool transparent = (p.options.w & 1u) != 0u;
    float3 color;

    if (hit.y == 0.0) {
        if (transparent) { dst.write(half4(0.0), gid); return; }
        float floorDistance = min(18.0, deskHit);
        float3 deskAt = origin + ray * floorDistance;
        float distant = smoothstep(4.0, 12.0, floorDistance);
        float shadow = deskHit < 10.0 ? crtDeskShadow(deskAt, light) : 1.0;
        float contact = smoothstep(0.42, 1.32, length(deskAt.xz * float2(0.7, 1.15)));
        float softGrain = 0.97 + 0.03 * sin(deskAt.z * 117.0 + sin(deskAt.x * 5.0) * 1.8);
        float3 surface = p.desk.rgb * softGrain * (0.16 + contact * 0.19 + shadow * light.y * p.cabinet.w * 0.61);
        float3 room = float3(0.044, 0.051, 0.063) * (0.80 + smoothstep(-0.32, 0.48, ray.y) * 0.2);
        color = mix(surface, room, distant);
    } else {
        float3 at = origin - crtCenter + ray * hit.x;
        float3 normal = crtNormal(at);
        if (hit.y == 2.0 && at.z > 0.445) {
            float2 face = (at.xy - crtGlassCenter) / crtGlassHalf;
            float2 image = face * float2(0.5, -0.5);
            float imageAspect = size.x / size.y;
            float tubeAspect = crtGlassHalf.x / crtGlassHalf.y;
            bool fill = (p.options.w & 2u) != 0u;
            float scale = imageAspect / tubeAspect;
            image *= fill ? float2(min(1.0, 1.0 / scale), min(1.0, scale))
                          : float2(max(1.0, 1.0 / scale), max(1.0, scale));
            image += 0.5;
            float4 content = float4(0.0);
            if (all(image >= 0.0) && all(image <= 1.0)) {
                content = float4(src.sample(crtScreenSampler, p.rect.xy + image * size));
            }
            float brightness = as_type<float>(p.options.x);
            float scanlines = as_type<float>(p.options.y);
            float reflectivity = as_type<float>(p.options.z);
            float edge = 1.0 - 0.21 * smoothstep(0.08, 1.4, dot(face, face));
            float scan = 1.0 - scanlines * 0.47 * smoothstep(350.0, 630.0, min(size.x, size.y))
                                  * (0.5 + cos(image.y * 1281.77) * 0.5);
            float fresnel = 0.045 + pow(1.0 - saturate(dot(normal, -ray)), 4.0) * 0.40;
            float3 reflected = reflect(ray, normal);
            float softbox = pow(saturate(dot(reflected, light)), 18.0);
            float3 glass = float3(0.018, 0.027, 0.029)
                + reflectivity * (float3(0.48, 0.64, 0.73) * fresnel + float3(1.0, 0.92, 0.78) * softbox * p.cabinet.w * 0.31);
            color = glass + content.rgb * brightness * scan * edge;
        } else {
            float3 material = p.cabinet.rgb;
            float roughness = 0.54;
            if (hit.y == 3.0) { material *= 0.36; roughness = 0.74; }
            if (hit.y == 4.0) { material = float3(0.11, 0.105, 0.095); roughness = 0.28; }
            if (hit.y == 1.0) {
                float cavity = crtRoundedRect(at.xy - crtGlassCenter, float2(0.897, 0.674), 0.13);
                if (at.z > 0.42 && cavity < 0.0) material *= 0.36;
                // Cut-looking vent slots on the sides and top, recessed seam, and a front badge.
                float side = max(abs(normal.x), normal.y);
                float cell = abs(fract((at.z + 0.54) * 17.0) - 0.5);
                float vent = (1.0 - smoothstep(0.14, 0.34, cell))
                    * smoothstep(-0.59, -0.51, at.z) * (1.0 - smoothstep(0.15, 0.19, at.z))
                    * (1.0 - smoothstep(0.39, 0.48, abs(at.y - 0.18)));
                material *= 1.0 - vent * smoothstep(0.50, 0.94, side) * 0.71;
                material *= 1.0 - exp(-abs(at.z - 0.387) * 410.0) * 0.21 * (1.0 - max(0.0, normal.z));
                float badge = crtRoundedRect(at.xy - float2(-0.02, -0.675), float2(0.252, 0.027), 0.012);
                if (normal.z > 0.90 && badge < 0.0) material = mix(material, float3(0.14, 0.13, 0.11), 0.92);
            }
            color = crtMaterial(material, normal, ray, light, p.cabinet.w, roughness);
            if (at.z >= 0.57 && length(at.xy - float2(0.93, -0.56)) < 0.018) {
                color += float3(0.57, 0.26, 0.07) * min(1.0, as_type<float>(p.options.x));
            }
        }
    }
    dst.write(half4(half3(color), 1.0h), gid);
}
