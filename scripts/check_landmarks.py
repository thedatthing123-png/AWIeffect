"""Probe the exact Landmark Morph coordinate code with Clang (no Metal filtering).
Run python scripts/check_landmarks.py. No media or device frameworks needed.
"""
import ctypes as ct
import math
from pathlib import Path
import subprocess
import sys
import tempfile

from check_source_field import SHIM, compile_shared

WRAPPER = r"""
float length(float2 v) {return __builtin_sqrtf(dot(v,v));}
float4 v4(float a,float b,float c,float d) { return {a,b,c,d}; }
extern "C" void probe(float *v, float *out) {
    EffectParams p;
    p.a = {v[2], 0.f, v[3], v[4]};
    p.b = {0.f, 0.f, v[5], v[6]};
    p.c = {v[7], v[8], 0.f, 0.f};
    p.i = {(uint)v[9],0u,0u,0u};
    float4 pairs[8];
    for (uint i=0;i<min(8u,p.i.x);i++) {
        const float* k = v + 10 + i*4;
        pairs[i] = {k[0],k[1],k[2],k[3]};
    }
    float2 xy = {v[0],v[1]};
    // FIELD
    for (int i=0;i<4;i++) out[i]=coords[i];
}
"""


def run(lib):
    probe = ct.CDLL(lib).probe
    probe.argtypes = [ct.POINTER(ct.c_float)] * 2
    probe.restype = None
    samples = 0
    worst = 0.

    def sample(x, y, t, bend, edge, w, h, pins, fit=1.):
        nonlocal samples
        params = [x, y, t, bend, edge, w, h, min(w, h)*1.5, fit, len(pins)]
        params += [v for pair in pins for v in pair]
        result = (ct.c_float * 4)()
        probe((ct.c_float * len(params))(*params), result)
        assert all(math.isfinite(v) for v in result)
        samples += 1
        return tuple(result)

    for w, h in [(360, 360), (1920, 1080), (2160, 3840), (3840, 2160)]:
        d = min(w, h)
        cx, cy = w/2, h/2
        for angle in [-0.65, 0., 0.32, 1.0]:
            def pair(x, y):
                dx, dy = x*d, y*d
                a, b = math.cos(angle)*1.2, math.sin(angle)*1.2
                return (cx+dx, cy+dy, cx+a*dx-b*dy+0.05*d, cy+b*dx+a*dy-0.05*d)
            pins = [pair(x, y) for x in (-.17, .17) for y in (-.17, .17)]
            for frame in range(61):
                t = frame/60
                for (x,y,u,v) in pins:
                    bend = .42
                    k = 2*t*(1-t)*bend
                    pos = (x+t*(u-x)-k*(v-y), y+t*(v-y)+k*(u-x))
                    hit = sample(*pos, t, bend, .8, w, h, pins)
                    worst = max(worst, math.dist(hit, (x,y,u,v)))
                for px, py in [(0,0), (.04,.06), (-.06,.02)]:
                    a,b,c,e = pair(px,py)
                    coord = (a+(c-a)*t, b+(e-b)*t)
                    result = sample(*coord, t, 0, 0, w, h, pins)
                    assert math.dist(result, (a,b,c,e)) < .003*d
                for x,y in [(.5,.5), (cx,cy), (w-.5,h-.5)]:
                    assert sample(x,y,t,0,1,w,h,[(x,y,x,y)]*8) == (x,y,x,y)
                    sample(x,y,t,.8,1,w,h,[(0,0,w,h),(w,h,0,0)]*4)
    assert worst < .01, worst
    print(f"{samples} samples, worst control-point coordinate error {worst:.6f} px")


if __name__ == "__main__":
    if len(sys.argv) == 2:
        run(sys.argv[1])
    else:
        shader = (Path(__file__).resolve().parents[1] / "App/Render/LandmarkMorph.metal").read_text()
        field = shader[shader.index("    float reach"):shader.index("    float4 a, b;")]
        with tempfile.TemporaryDirectory() as tmp:
            lib = compile_shared(Path(tmp), SHIM + WRAPPER.replace("// FIELD", field))
            subprocess.run([sys.executable, __file__, str(lib)], check=True)
