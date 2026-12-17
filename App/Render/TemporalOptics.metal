#include <metal_stdlib>
using namespace metal;

struct TemporalOpticsParams { float4 a; float4 b; float4 c; float4 d; uint4 i; };
constexpr sampler temporalPlate(coord::pixel, address::clamp_to_edge, filter::linear);
constexpr sampler temporalLight(coord::pixel, address::clamp_to_zero, filter::linear);

static inline float temporalLuma(float3 rgb) {
    return dot(rgb, float3(0.2126f, 0.7152f, 0.0722f));
}

static inline half4 temporalResult(float4 base, float3 processed, float amount) {
    // All kernels work in premultiplied light. Keep fractional coverage bit for bit
    // and leave headroom for HDR until the normal output transform.
    float3 rgb = mix(base.rgb, processed, amount);
    return half4(half3(clamp(rgb, -65504.0f, 65504.0f)), half(base.a));
}

static inline float3 temporalHighlights(float4 sampleColor, float threshold) {
    float luminance = temporalLuma(sampleColor.rgb);
    float excess = max(0.0f, luminance - sampleColor.a * threshold);
    return sampleColor.rgb * (excess / max(luminance, 1e-5f));
}

// https://www.newport.com/n/the-grating-equation
// First orders at normal incidence. Sample the source at +/- L tan(asin(lambda/d)).
// Overlapping RGB sensitivities approximate the incident spectrum available in a plate.
kernel void fxTemporalGrating(texture2d<half, access::sample> src [[texture(0)]],
                              texture2d<half, access::write> dst [[texture(1)]],
                              constant TemporalOpticsParams& p [[buffer(0)]],
                              uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    float4 base = float4(src.read(gid));
    if (base.a <= 0) { dst.write(half4(0), gid); return; }
    float2 pixel = float2(gid) + 0.5f;
    float3 spectrum = 0, normalization = 0;
    for (int i = 0; i < 33; ++i) {
        float wavelength = 420.0f + 7.5f * float(i);
        float sine = wavelength * p.a.y;
        float2 delta = p.b.xy * (p.a.x * sine * rsqrt(1.0f - sine * sine));
        float3 response = saturate(1.0f - abs(wavelength - float3(615, 540, 460)) / float3(83, 72, 67));
        float3 pair = temporalHighlights(float4(src.sample(temporalLight, pixel + delta)), p.a.z)
                    + temporalHighlights(float4(src.sample(temporalLight, pixel - delta)), p.a.z);
        spectrum += pair * response;
        normalization += response;
    }
    float3 local = temporalHighlights(base, p.a.z);
    // The two orders borrow from the undeviated beam. Fade continuously into
    // the original at subpixel distances, including on translucent artwork.
    float3 light = spectrum * (0.5f / normalization) * base.a;
    float scatter = 0.5f * p.a.w * smoothstep(0.0f, 1.0f, p.a.x);
    dst.write(temporalResult(base, base.rgb + scatter * (light - local), p.d.w), gid);
}

// https://docs.baslerweb.com/electronic-shutter-types
// Model the scan timing, with an authored vibrating camera in place of a video
// history. Each row integrates several camera poses over its exposure window.
kernel void fxTemporalShutter(texture2d<half, access::sample> src [[texture(0)]],
                              texture2d<half, access::write> dst [[texture(1)]],
                              constant TemporalOpticsParams& p [[buffer(0)]],
                              uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    float4 base = float4(src.read(gid));
    if (base.a <= 0) { dst.write(half4(0), gid); return; }
    float2 pixel = float2(gid) + 0.5f;
    float scan = (pixel.y - p.c.y) / max(p.c.w, 1.0f) - 0.5f;
    float cycle = p.b.x + scan * p.a.z;
    float4 light = 0;
    int taps = p.a.w > 0 ? 11 : 1;
    for (int i = 0; i < taps; ++i) {
        float offset = (float(i) + 0.5f) / float(taps) - 0.5f;
        float phase = 6.283185307f * (cycle + offset * p.a.w);
        float2 q = pixel - p.d.xy - float2(p.a.x * sin(phase), 0);
        float angle = -p.a.y * cos(phase);
        float2 uv = p.d.xy + q * cos(angle) + float2(-q.y, q.x) * sin(angle);
        light += float4(src.sample(temporalPlate, uv));
    }
    // Fade back to the original over uncovered exposure intervals. A tiny
    // sliver entering a sparse foreground cannot flash a whole pixel on.
    float coverage = saturate(light.a / max(1e-5f, float(taps) * base.a));
    float3 rgb = light.rgb * (base.a / max(1e-5f, light.a));
    dst.write(temporalResult(base, rgb, p.d.w * coverage), gid);
}

// https://www.stonybrook.edu/commcms/me-eng/undergraduate/_docs/syllabus_fall2023/MEC316%20Lab%20Manual%20Fall%202023.pdf#page=83
// Stylized two-contact field, not a mechanical solver. Each softened contact
// contributes (sigma_x - sigma_y, 2*tau_xy) with its radial principal direction.
static inline float2 temporalContact(float2 v) {
    float r2 = dot(v, v) + 0.007f;
    return float2(v.x * v.x - v.y * v.y, 2.0f * v.x * v.y) * (rsqrt(r2) / r2);
}

static inline float2 temporalStressField(float2 q, float2 contact) {
    return temporalContact(q + contact) + temporalContact(q - contact);
}

kernel void fxTemporalStress(texture2d<half, access::sample> src [[texture(0)]],
                             texture2d<half, access::write> dst [[texture(1)]],
                             constant TemporalOpticsParams& p [[buffer(0)]],
                             uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    float4 base = float4(src.read(gid));
    if (base.a <= 0) { dst.write(half4(0), gid); return; }
    float unit = 1.0f / max(1.0f, min(p.c.z, p.c.w));
    float2 q = (float2(gid) + 0.5f - p.d.xy) * unit;
    float2 contact = p.a.xy * p.a.z;
    float2 tensor = temporalStressField(q, contact);
    float magnitude = length(tensor);
    float crossAxis = dot(tensor, float2(-p.b.y, p.b.x)) / max(1e-5f, magnitude);
    // White light through crossed polarizers: sin²(2 theta) sin²(pi order).
    // Estimate the footprint in fringe cycles and average unresolved colors
    // toward half transmission instead of aliasing on narrow contact bands.
    float2 dx = float2(0.5f * unit, 0), dy = float2(0, 0.5f * unit);
    float2 slope = float2(length(temporalStressField(q + dx, contact)) - length(temporalStressField(q - dx, contact)),
                          length(temporalStressField(q + dy, contact)) - length(temporalStressField(q - dy, contact)));
    float3 order = (550.0f / float3(625, 535, 455)) * (1.35f * p.a.w);
    float3 contrast = exp(-2.0f * dot(slope, slope) * order * order);
    float3 bands = 0.5f - 0.5f * contrast * cos(6.283185307f * magnitude * order);
    float3 transmitted = base.rgb * (0.12f + 0.88f * bands * crossAxis * crossAxis);
    float amount = p.d.w * smoothstep(0.0f, 0.08f, p.a.w);
    dst.write(temporalResult(base, transmitted, amount), gid);
}

// https://opticallimits.com/vintage/vintage-lens-test-helios-44m-4-58mm-f-2/
// The entrance pupil and barrel are displaced discs off axis. Map the whole
// quadrature disc into their intersection so the sample count never collapses
// in the corners. Weight by the local change of area, then normalize exposure.
kernel void fxTemporalBokeh(texture2d<half, access::sample> src [[texture(0)]],
                            texture2d<half, access::write> dst [[texture(1)]],
                            texture2d<half, access::sample> filtered [[texture(2)]],
                            constant TemporalOpticsParams& p [[buffer(0)]],
                            uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    float4 base = float4(src.read(gid));
    if (base.a <= 0) { dst.write(half4(0), gid); return; }
    float2 pixel = float2(gid) + 0.5f;
    float2 q = pixel - p.d.xy;
    float radius = length(q);
    float2 radial = radius > 1e-5f ? q / radius : float2(1, 0);
    float2 tangent = float2(-radial.y, radial.x);
    float field = 2.0f * radius / max(1.0f, min(p.c.z, p.c.w));
    float shift = 0.91f * p.a.y * smoothstep(0.0f, 1.05f, field);
    float height2 = 1.0f - shift * shift;
    float4 light = 0;
    // Keep the sequence fixed in image space. Rotating the entire sampling
    // pattern with the field would create a pinwheel artifact at the center.
    float2 direction = float2(1, 0);
    for (int i = 0; i < 56; ++i) {
        float2 disk = direction * sqrt((float(i) + 0.5f) / 56.0f);
        direction = -0.737368878f * direction + 0.675490294f * float2(-direction.y, direction.x);
        float y = dot(disk, tangent);
        float chord = sqrt(max(0.0001f, 1.0f - y * y));
        float scale = height2 * chord / (sqrt(max(0.0001f, 1.0f - height2 * y * y)) + shift);
        float2 pupil = radial * (dot(disk, radial) * scale) + tangent * (y * sqrt(height2));
        float4 tap = float4(filtered.sample(temporalPlate, pixel + p.a.x * pupil));
        float luminance = saturate(temporalLuma(tap.rgb) / max(tap.a, 1e-5f));
        light += tap * (scale * (1.0f + 6.0f * p.a.z * luminance * luminance));
    }
    float3 rgb = light.a > 1e-5f ? light.rgb * (base.a / light.a) : base.rgb;
    dst.write(temporalResult(base, rgb, p.d.w), gid);
}
