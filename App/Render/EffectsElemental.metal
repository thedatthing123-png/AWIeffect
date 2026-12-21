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

// Integrate optical depth before the exponential. Fixed ray steps produce
// concentric copies of the same obstruction. Stratify the taps and reconstruct
// only visibility at reduced resolution; the actual contour stays full size.
kernel void fxBacklightDensity(texture2d<half, access::sample> src [[texture(0)]],
                               texture2d<half, access::write> dst [[texture(1)]],
                               constant ElementalParams& p [[buffer(0)]], uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    float2 pixel = (float2(gid)+.5f)*float2(src.get_width(),src.get_height())/float2(dst.get_width(),dst.get_height());
    float2 ray = p.a.xy+p.b.xy*p.a.zw-pixel;
    float density = 0.f;
    // Stable offsets on the pixel grid avoid temporal fizz when the light moves.
    float phase = fract(52.982f*fract(dot(float2(gid),float2(.06711056f,.00583715f))));
    for (uint i=0;i<40;i++) {
        float u = (float(i)+fract(phase+float(i)*.618034f))/40.f;
        float coverage = float(src.sample(elementalSampler,pixel+ray*u).a);
        density += coverage*(.65f+.70f*u);
    }
    dst.write(half4(half(density/40.f),0,0,0),gid);
}

kernel void fxBacklightScatter(texture2d<half, access::sample> src [[texture(0)]],
                               texture2d<half, access::write> dst [[texture(1)]],
                               texture2d<half, access::sample> density [[texture(2)]],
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
    if (p.d.z > 0 && p.d.x > 0) {
        constexpr sampler smp(coord::normalized,address::clamp_to_edge,filter::linear);
        float2 at = pixel/float2(src.get_width(),src.get_height());
        float2 stepUV = .64f/float2(density.get_width(),density.get_height());
        float2 crossStep = stepUV*float2(1.f,-1.f);
        float sum = float(density.sample(smp,at).r)*.36f;
        sum += .16f*(float(density.sample(smp,at+stepUV).r)+float(density.sample(smp,at-stepUV).r));
        sum += .16f*(float(density.sample(smp,at+crossStep).r)+float(density.sample(smp,at-crossStep).r));
        // Reconstruct along the light ray so a narrow gap is not widened sideways.
        float2 radial = (ray / max(length(ray),1.0)) / float2(density.get_width(),density.get_height());
        float along = (float(density.sample(smp,at+radial*1.35).r) +
                       float(density.sample(smp,at-radial*1.35).r)) * 0.5;
        sum = mix(sum,along,0.30 * (1 - smoothstep(0.02,0.18,abs(along-sum))));
        transmission = exp(-sum*p.d.z*5.76f);
    }
    const float edgeStep = max(1.0, min(size.x, size.y) * 0.014);
    const float2 direction = ray / max(1.0, length(ray));
    const float nearAlpha = float(src.sample(elementalSampler, pixel + direction * edgeStep).a);
    const float farAlpha = float(src.sample(elementalSampler, pixel + direction * edgeStep * 2.3).a);
    const float middle = float(src.sample(elementalSampler, pixel + direction * edgeStep * 1.55).a);
    const float inside = float(src.sample(elementalSampler, pixel + direction * edgeStep * 0.48).a);
    const float rim = clamp(source.a - (inside * 0.30 + nearAlpha * 0.35 + middle * 0.23 + farAlpha * 0.12), 0.0, 1.0) * p.d.y;
    const float strength = cloud * p.c.w;
    float4 result = source;
    result.rgb += p.c.rgb * strength * (rim * 0.85 + p.d.x * transmission * source.a * 0.12);
    if (p.d.w > 0) {
        const float air = saturate(strength * p.d.x * transmission * 0.68);
        result = elementalOver(result, float4(p.c.rgb * air, air));
    }
    dst.write(half4(result), gid);
}

// Smooth lattice noise. Wave height and foam share a material coordinate.
static float fluidNoise(float2 q) {
    float2 f = fract(q), a = floor(q);
    f = f*f*(3.f-2.f*f);
    return mix(mix(elementalHash(a),elementalHash(a+float2(1,0)),f.x),
               mix(elementalHash(a+float2(0,1)),elementalHash(a+1.f),f.x),f.y);
}

static float4 rollingFront(texture2d<half,access::sample> src, float2 pixel, constant ElementalParams& p) {
    float2 size = max(p.a.zw,float2(1)), axis = p.b.xy, side = float2(-axis.y,axis.x);
    float2 rel = pixel-p.a.xy-size*.5f;
    float span = max(1.f,dot(abs(axis),size)), unit = min(size.x,size.y);
    float progress = p.b.z, t = p.d.z + progress*8.f;
    float height = dot(rel,axis)/span + .5f-progress;
    float fade = smoothstep(0.f,.16f,min(progress,1.f-progress));
    float band = max(2.f,p.b.w*unit);
    if (height*span > band*1.7f) return float4(src.read(uint2(pixel)));
    if (height*span < -band*.7f) return float4(0);
    float u = dot(rel,side)/unit;
    float a = u*9.f-t, b = u*21.f+1.3f*t+.8f*sin(a);
    float n = fluidNoise(float2(u*16.f,t*.65f))-.5f;
    float swell = .36f*sin(a)+.17f*sin(b)+.19f*n;
    float d = height*span - band*fade*p.d.y*swell;
    float keep = smoothstep(-.85f,.85f,d);
    if (keep<=0.f) return float4(0);
    if (d>=band) return float4(src.read(uint2(pixel)));
    float x = d/band, wet = fade*(1.f-smoothstep(.02f,1.f,x));
    float2 q = float2(u*24.f-t, x*3.4f-t*.7f);
    float ripple = fluidNoise(q + float2(n*3.f,sin(b)));
    float wave = x*8.f-1.8f*ripple + .6f*cos(b)-t;
    float slope = .52f*cos(a)+.33f*cos(b)+.35f*(ripple-.5f);
    float lens = (1.f-2.f*smoothstep(0.f,.44f,x))*.52f+.25f*cos(wave);
    float2 bend = (axis*lens+side*slope*.52f)*wet*p.d.x*band;
    float4 c = float4(src.sample(elementalSampler,pixel+bend));
    float3 tint = p.c.rgb;
    float fresnel = pow(saturate(1.f-x),5.f);
    float caustic = pow(saturate(.5f+.5f*sin(wave+2.3f*ripple)),9.f);
    float foamField = fluidNoise(q*3.5f+float2(0,t))*.6f+.4f*ripple;
    float foam = smoothstep(.26f,.58f,foamField-x*2.8f)*p.d.w;
    float glint = pow(saturate(1.f-abs(lens-.25f)),8.f)*(.25f+.75f*ripple);
    c.rgb *= mix(float3(1),.55f+.45f*tint,wet*p.c.a);
    c.rgb += c.a*wet*((.14f*caustic+.2f*fresnel)*tint + .45f*glint + .65f*foam);
    return c*keep;
}

kernel void fxWaterlineReveal(texture2d<half, access::sample> src [[texture(0)]],
                              texture2d<half, access::write> dst [[texture(1)]],
                              constant ElementalParams& p [[buffer(0)]], uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    if (p.b.z >= 1.0) { dst.write(half4(0), gid); return; }
    const float2 pixel = float2(gid) + 0.5;
    if (p.i.y != 0u) { dst.write(half4(rollingFront(src,pixel,p)),gid); return; }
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

// Three planes advect at different speeds. Project each folded blade about
// its midrib. The ripple moves from stem to tip as the leaf rolls in the wind.
static float4 canopy(float4 result, float2 field, float drift, float fade,
                     float shortSide, constant ElementalParams& p) {
    for (int plane=0;plane<3;plane++) {
        float z = float(plane)*.5f;
        float cells = mix(15.f,3.45f,z)*mix(1.42f,.74f,p.d.w);
        float time = p.b.z*(.92f+.64f*z);
        float2 grid = (field-float2(time,.085f*sin(time*5.f+z*3.f)))*cells;
        grid.y += .24f*sin(grid.x*.83f+time*3.f);
        float2 anchor = floor(grid);
        for(int j=-1;j<=1;j++) for(int k=-1;k<=1;k++) {
            float2 id = anchor+float2(k,j);
            float2 key = id+float2(float(p.i.x)*3.13f,14.f*z);
            float r = elementalHash(key);
            if (r > .22f+.77f*p.c.w) continue;
            float v = elementalHash(key+51.23f);
            float tick = p.b.w+p.b.z*(7.f+6.f*v)+r*31.7f;
            float2 d = grid-id-.5f;
            if (dot(d,d)>1.38f) continue;
            d -= .42f*(float2(v,elementalHash(key+8.f))-.5f)+.16f*float2(cos(tick),sin(tick));
            float angle = v*4.7f + sin(tick*.7f)*1.3f;
            float2 along = float2(cos(angle),sin(angle));
            float scale = .58f+.55f*elementalHash(key+3.2f);
            float u = dot(d,along)/scale+.5f;
            if (u<-.11f || u>1.04f) continue;
            float roll = cos(tick+u*.82f);
            float bend = (.09f+.06f*sin(tick))*sin(u*3.14159f);
            float y = dot(d,float2(-along.y,along.x))/scale-bend;
            float width = .23f*pow(max(0.f,sin(3.14159f*saturate(u))),.8f)*(1.23f-.53f*u);
            float facing = .18f+.82f*abs(roll);
            width *= facing * (1.f+.056f*sin(58.f*u+sign(y)*.7f));
            float aa = max(.001f,cells*(.65f+z*z*.73f)/(scale*shortSide));
            float edge = min(min(u,1.f-u),width-abs(y));
            float stem = min(min(u+.085f,-u),.008f-abs(y));
            float shape = smoothstep(-aa,aa,max(edge,stem));
            if (shape<=.001f) continue;
            float rib = 1.f-smoothstep(0.f,max(.008f,aa),abs(y));
            float veins = pow(saturate(cos((u-abs(y)*.93f)*45.f)),12.f);
            float fold = smoothstep(-.02f,.02f,y)-.5f;
            float light = .67f+.32f*roll+fold*.35f+.23f*rib+.09f*veins;
            float3 albedo = mix(p.c.rgb,p.d.rgb,saturate(.14f+.63f*u+.34f*(v-.5f)));
            float3 rgb = albedo*light + p.d.rgb*.35f*pow(saturate(1.f-abs(roll)),3.f);
            float alpha = shape*fade*(1.f-smoothstep(.1f,.34f,abs(drift)))*(.65f+.35f*z);
            result = elementalOver(float4(rgb*alpha,alpha),result);
        }
    }
    return result;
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
    if (p.i.y != 0u) {
        if (abs(drift)<.34f && all(uv>=0.f) && all(uv<=1.f)) {
            float shortSide = min(size.x,size.y);
            float2 work = (pixel-p.a.xy)/shortSide;
            result = canopy(result,float2(dot(work,axis),dot(work,tangent)),drift,endFade,shortSide,p);
        }
        dst.write(half4(result),gid); return;
    }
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

// A gobo is a slide in the light path. Project it in local pixels so padded
// glow buffers and non-square layers preserve the optical angle.
kernel void fxProjectedLight(texture2d<half,access::read> src [[texture(0)]],
                             texture2d<half,access::write> dst [[texture(1)]],
                             texture2d<half,access::sample> slide [[texture(2)]],
                             constant ElementalParams& p [[buffer(0)]], uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    float4 c = float4(src.read(gid));
    if (c.a < .0001f) { dst.write(half4(c),gid); return; }
    float2 size = max(p.a.zw,float2(1));
    float unit = min(size.x,size.y);
    float2 offset = float2(gid)+.5f-p.a.xy-p.b.xy*size;
    float2 rot = float2(dot(offset,p.b.zw),dot(offset,float2(-p.b.w,p.b.z)));
    float perspective = max(.12f,1.f + rot.x*p.c.y/unit);
    float scale = max(.01f,p.c.x*perspective);
    float2 q = rot/scale;
    float radius = max(.01f,p.c.w*unit);
    float envelope = exp(-1.4f*dot(rot,rot)/(radius*radius));
    float blur = max(.55f,p.c.z*perspective)/scale;
    float transmission;
    if (p.i.x == 0u) {
        // Analytic penumbra across the slats and the vertical support.
        float pitch = max(1.f,.135f*unit);
        float distance = abs(fract(q.y/pitch+.5f)-.5f)*pitch;
        float slat = 1.f-smoothstep(.27f*pitch-blur,.27f*pitch+blur,distance);
        float rail = smoothstep(.014f*unit-blur,.014f*unit+blur,abs(q.x+.23f*unit));
        transmission = mix(slat,.54f,smoothstep(.28f,1.f,blur/pitch))*rail;
    } else {
        float2 uv = p.a.xy+size*.5f+q;
        const float3 luma = float3(.2126f,.7152f,.0722f);
        transmission = dot(float3(slide.sample(elementalSampler,uv).rgb),luma);
        if (p.c.z > .01f) {
            float2 spoke = float2(1,0);
            for(int k=0;k<12;k++) {
                float2 d = spoke*blur*sqrt((float(k)+.5f)/12.f);
                transmission += dot(float3(slide.sample(elementalSampler,uv+d).rgb),luma);
                spoke = float2(-.737369f*spoke.x-.67549f*spoke.y,.67549f*spoke.x-.737369f*spoke.y);
            }
            transmission /= 13.f;
        }
    }
    transmission = saturate(transmission);
    float gate = (p.i.y == 0u ? transmission : 1.f-transmission)*envelope;
    float3 base = saturate(c.rgb/c.a);
    float3 shaded = base*exp2(-.5f*as_type<float>(p.i.w)*(1.f-gate));
    float3 gain = (exp2(.5f*as_type<float>(p.i.z))-1.f)*gate*p.d.rgb;
    // A soft highlight shoulder keeps faces readable and preserves black ink.
    float3 lit = shaded*(1.f+gain)/(1.f+shaded*gain);
    c.rgb += (lit-base)*c.a*p.d.w;
    dst.write(half4(c),gid);
}

// Backtrace a curved streamline through the source rather than overlaying
// flame sprites. Absolute time makes every frame independently scrubbable.
kernel void fxIgnitionHeat(texture2d<half,access::sample> src [[texture(0)]],
                           texture2d<half,access::write> dst [[texture(1)]],
                           constant ElementalParams& p [[buffer(0)]], uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    float2 size = float2(src.get_width(),src.get_height());
    float2 pixel = (float2(gid)+.5f)*size/float2(dst.get_width(),dst.get_height());
    float2 axis = p.a.xy, side = float2(-axis.y,axis.x);
    float height = max(1.f,p.a.z), time = p.a.w;
    float2 local = (pixel-size*.5f)/max(16.f,height);
    float2 q = float2(dot(local,side),dot(local,axis));
    float2 flow = float2(q.x-.35f*time*p.b.y,q.y-time);
    float curl = fluidNoise(flow*float2(3.8f,2.2f)+.4f*time)-.5f;
    float fold = fluidNoise(flow*float2(8.1f,4.1f)+curl*1.9f)-.5f;
    float fine = fluidNoise(flow*float2(21.f,9.f)+fold*2.1f+time*.8f)-.5f;
    float drift = p.b.z*(curl*.60f+fold*.22f+fine*.064f);
    float lift = clamp(.68f+p.b.z*(fold*.81f+fine*.29f+curl*.23f),.24f,1.f);
    float accumulated = 0.f, peak = 0.f;
    float last = p.i.x == 1u ? float(src.sample(elementalSampler,pixel+axis*max(1.f,.025f*height)).a) : 0.f;
    for (int k=0;k<18;k++) {
        float u = float(k)/17.f;
        float t = u*(.38f+.62f*u)*lift;
        float bend = t*(p.b.y*.72f*t+drift*(1.55f-t)+fold*p.b.z*t*.35f);
        float2 point = pixel-height*(axis*t+side*bend);
        float4 tap = float4(src.sample(elementalSampler,point));
        float fuel = dot(tap.rgb,float3(.2126f,.7152f,.0722f));
        if (p.i.x == 1u) fuel = max(0.f,tap.a-last);
        if (p.i.x == 2u) fuel = tap.a;
        last = tap.a;
        float gate = smoothstep(max(0.f,p.b.x-.16f),p.b.x+.12f,fuel);
        float contribution = gate*(1.f-u)*(1.f-u);
        peak = max(peak,contribution);
        accumulated += contribution;
    }
    float temperature = (peak*.77f+min(.38f,accumulated*.087f))*p.b.w;
    float energy = max(0.f,temperature*(1.f+p.b.z*(fold*.55f+fine*.34f)));
    float opacity = smoothstep(.038f,.32f,energy);
    float4 pigment = mix(p.c,p.d,smoothstep(.18f,1.04f,energy));
    float a = opacity*pigment.a;
    dst.write(half4(float4(pigment.rgb*a,a)),gid);
}

kernel void fxIgnitionPrint(texture2d<half,access::read> src [[texture(0)]],
                            texture2d<half,access::write> dst [[texture(1)]],
                            texture2d<half,access::sample> fire [[texture(2)]],
                            texture2d<half,access::sample> glow [[texture(3)]],
                            constant ElementalParams& p [[buffer(0)]], uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    constexpr sampler smp(coord::normalized,address::clamp_to_zero,filter::linear);
    float2 uv = (float2(gid)+.5f)/float2(dst.get_width(),dst.get_height());
    float4 base = float4(src.read(gid));
    float4 flame = float4(fire.sample(smp,uv));
    float4 mist = float4(glow.sample(smp,uv));
    // Preserve internal texture in the fuel. Bright paper, sky and hair
    // should feed the plume without turning into one opaque white paint fill.
    if (p.i.x == 0u) {
        float luminance = dot(base.rgb,float3(.2126f,.7152f,.0722f));
        float holdout = smoothstep(max(0.f,p.b.x-.22f),p.b.x+.07f,luminance);
        float protection = float(p.i.y >> 1u)/1000.f;
        flame *= 1.f-protection*holdout;
        mist *= 1.f-protection*holdout*.85f;
    }
    float4 c = (p.i.y & 1u) ? elementalOver(base,flame) : elementalOver(flame,base);
    float spill = as_type<float>(p.i.z);
    float4 bloom = 1.f-exp(-mist*spill);
    c += (1.f-saturate(c))*bloom;
    dst.write(half4(mix(base,c,as_type<float>(p.i.w))),gid);
}
