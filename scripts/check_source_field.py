"""Probe the actual procedural field independently of Apple's GPU toolchain.

The shim supplies scalar math and vector operations. It never loads project
input. This verifies displacement math, not filtering, presentation or AE parity.
Requires Python 3, Clang and (on Windows x64) lld-link.
"""
from pathlib import Path
import ctypes as ct
import math
import os
import subprocess
import tempfile
import sys

SHIM = r"""
#if defined(_WIN32)
extern "C" { int _fltused = 0; }
#endif
typedef unsigned int uint;
typedef float float2 __attribute__((ext_vector_type(2)));
typedef float float4 __attribute__((ext_vector_type(4)));
typedef int int2 __attribute__((ext_vector_type(2)));
typedef uint uint2 __attribute__((ext_vector_type(2)));
typedef uint uint4 __attribute__((ext_vector_type(4)));
struct EffectParams {float4 a,b,c,d; uint4 i;};
#define constant const
#define M_PI_F 3.14159265358979323846f
template<class T, class U> T as_type(U x) { return __builtin_bit_cast(T,x); }
template<class T> T mix(T a,T b,float w) {return a+(b-a)*w;}
template<class T> T min(T x,T y){return __builtin_elementwise_min(x,y);}
template<class T> T max(T x,T y){return __builtin_elementwise_max(x,y);}
template<class T> T clamp(T x,T low,T high){return min(high,max(low,x));}
float saturate(float x){return clamp(x,0.f,1.f);}
float dot(float2 a,float2 b){return a.x*b.x+a.y*b.y;}
float2 floor(float2 x){return __builtin_elementwise_floor(x);}
float2 fract(float2 x){return x-floor(x);}
float abs(float x){return __builtin_fabsf(x);}
float rsqrt(float x){return 1.f/__builtin_sqrtf(x);}
float smoothstep(float a,float b,float x){float t=saturate((x-a)/(b-a));return t*t*(3-2*t);}
float2 smoothstep(float2 a,float2 b,float2 x){return {smoothstep(a.x,b.x,x.x),smoothstep(a.y,b.y,x.y)};}
float2 v2(float a,float b){return {a,b};}
float2 v2(float a){return {a,a};}
float4 v4(uint4 x){return __builtin_convertvector(x,float4);}
int2 i2(float2 x){return __builtin_convertvector(x,int2);}
int2 i2(int x,int y){return {x,y};}
uint4 u4(uint a,uint b,uint c,uint d){return {a,b,c,d};}
float (*cosine)(float), (*sine)(float);
#define cos(x) cosine(x)
#define sin(x) sine(x)
#define float2(...) v2(__VA_ARGS__)
#define float4(...) v4(__VA_ARGS__)
#define int2(...) i2(__VA_ARGS__)
#define uint4(...) u4(__VA_ARGS__)
"""
CALL = r"""
extern "C" void probe(float *p, float *q, float (*c)(float), float (*s)(float)) {
    cosine=c; sine=s;
    EffectParams v;
    v.a={p[2],p[3],p[4],p[5]};
    v.b={.5f,.5f,p[6],p[7]};
    v.c={0.f,0.f,p[8],p[9]};
    v.i={(uint)p[10],(uint)p[11],0u,0u};
    float2 f=awiTurbField(v2(p[0],p[1]),v);
    q[0]=f.x; q[1]=f.y;
}
"""


def compile_field(folder):
    source = (Path(__file__).resolve().parents[1]/"App/Render/AESourceFilters.metal").read_text()
    field = source[source.index("static float4 awiTurbCell"):source.index("kernel void fxSourceTurbulence")]
    return compile_shared(folder, SHIM+field+CALL)


def compile_shared(folder, code):
    path = folder/"probe.cpp"
    path.write_text(code,encoding="utf8")
    lib = folder/("field.dll" if os.name == "nt" else "field.so")
    cmd = ["clang++", "-O2", "-std=c++17", "-fno-math-errno", str(path)]
    if os.name == "nt":
        subprocess.run(cmd + ["-msse4.1", "-c", "-o", str(folder/"field.obj")], check=True)
        subprocess.run(["lld-link", "/dll", "/noentry", "/nodefaultlib", "/export:probe",
                        "/out:"+str(lib), str(folder/"field.obj")], check=True)
    else:
        subprocess.run(cmd + ["-shared", "-fPIC", "-o", str(lib)], check=True)
    return lib


def run(path):
    fn = ct.CDLL(str(path)).probe
    unary = ct.CFUNCTYPE(ct.c_float, ct.c_float)
    c, s = unary(math.cos), unary(math.sin)
    fn.argtypes = [ct.POINTER(ct.c_float), ct.POINTER(ct.c_float), unary, unary]
    fn.restype = None
    output = (ct.c_float * 2)()
    checks = 0

    def evaluate(x, y, mode, pin=0, phase=.17, amount=45, w=1920, h=1080, freq=100, detail=3.5):
        nonlocal checks
        params = (ct.c_float*12)(x, y, amount, freq, detail, phase, 2, 643, w, h, mode, pin)
        fn(params, output, c, s)
        checks += 1
        v = tuple(output)
        assert math.hypot(*v) <= abs(amount) + .001, (v, list(params))
        if mode == 6:
            assert v[0] == 0
        if mode == 7:
            assert v[1] == 0
        return v

    signatures = set()
    max_jump = 0
    for mode in range(9):
        signature = []
        for x in range(2,1920,41):
            for y in range(22,1080,59):
                v = evaluate(x,y,mode)
                signature.append(v)
                assert v == evaluate(x,y,mode)
                assert math.dist(v, tuple(-a for a in evaluate(x,y,mode,amount=-45))) < .0001
                half = evaluate(.5*x,.5*y,mode,amount=22.5,w=960,h=540,freq=50)
                assert math.dist(v, tuple(a*2 for a in half)) < .001
                max_jump = max(max_jump, math.dist(evaluate(x,y,mode,phase=0),evaluate(x,y,mode,phase=1.999999)))
                if mode == 8:
                    assert v[0] == evaluate(x+1,y,mode)[0]
                    assert v[1] == evaluate(x,y+1,mode)[1]
        signatures.add(tuple(signature))
        for pin in range(1,15):
            number = pin if pin<=7 else pin-7
            for x,y,edge,coord in [(.5,101,4,0),(1919.5,403,5,0),(315,.5,6,1),(776,1079.5,7,1)]:
                if number in [1,edge,3-coord]:
                    v = evaluate(x,y,mode,pin)
                    assert v[coord] == 0 and (pin<=7 or v == (0,0)), (mode,pin,v)
        for d in [1, 1.25, 5.25, 10]:
            for scale in [2,13,1000]:
                for phase in [-10, .25, .333, 20]:
                    evaluate(20,51,mode,phase=phase,freq=scale,detail=d)
    assert len(signatures) == 9 and max_jump < .05, (len(signatures),max_jump)
    print(f"{checks} field samples, {len(signatures)} distinct modes. Max seam displacement {max_jump:.6f} px.")


if __name__ == "__main__":
    if len(sys.argv) == 2:
        run(sys.argv[1])
    else:
        with tempfile.TemporaryDirectory() as folder:
            library = compile_field(Path(folder))
            subprocess.run([sys.executable, __file__, str(library)], check=True)
