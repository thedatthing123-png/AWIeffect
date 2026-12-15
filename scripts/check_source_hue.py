"""Test packed grade math, hue wrap, channel fades and premultiplied alpha.

The color code is extracted from the app's Metal source. Like the procedural
field probe, this tests float math on the host and excludes texture sampling.
"""
import colorsys
import ctypes as ct
import math
from pathlib import Path
from random import Random
import tempfile
import subprocess
import sys

from check_source_field import SHIM, compile_shared

BRIDGE = r"""
typedef float float3 __attribute__((ext_vector_type(3)));
float3 v3(float s) { return {s,s,s}; }
float3 v3(float r, float g, float b) { return {r,g,b}; }
float3 saturate(float3 v) { return {saturate(v.x),saturate(v.y),saturate(v.z)}; }
float fract(float v) {return v-__builtin_elementwise_floor(v);}
float3 fract(float3 v){return v-__builtin_elementwise_floor(v);}
float3 abs(float3 v) { return __builtin_elementwise_abs(v); }
#define float3(...) v3(__VA_ARGS__)
extern "C" void probe(float *values,float *out) {
  float4 c={values[0],values[1],values[2],values[3]};
  EffectParams p;
  p.a={values[4],values[5],values[6],0};
  p.i.x=(uint)values[7];
  float4 ranges[2]={{315,345,375,405},{values[8],values[9],values[10],0}};
  if (values[11]==0){
    float3 rgb = c.rgb/c.a;
    // HLS
  } else {
    // Ranges
    c.rgb=saturate(rgb)*c.a;
  }
  out[0]=c.r;out[1]=c.g;out[2]=c.b;out[3]=c.a;
}
"""


def build(folder):
    metal = (Path(__file__).resolve().parents[1]/"App/Render/AESourceFilters.metal").read_text(encoding="utf8")
    hls = metal.split("else if (p.i.x == 13u) {")[1].split("} else if (p.i.x == 14u)")[0]
    bands = metal.split("kernel void fxSourceHueRanges")[1]
    bands = bands[bands.index("float3 rgb ="):bands.index("dst.write(half4(float4(")]
    body = BRIDGE.replace("// HLS",hls).replace("// Ranges",bands)
    return compile_shared(folder, SHIM+body)


def run(path):
    lib=ct.CDLL(str(path))
    fn=lib.probe
    fn.argtypes=[ct.POINTER(ct.c_float)]*2
    fn.restype=None
    total=0
    worst=0.0

    def compare(mode, rgb, alpha, adjustment, expected, red=(0.,0.,0.)):
        nonlocal total, worst
        if mode == 0:
            adjustment=(adjustment[0],adjustment[2],adjustment[1])
        sample=(ct.c_float*12)(*[x*alpha for x in rgb],alpha,*adjustment,1,*red,mode)
        result=(ct.c_float*4)()
        fn(sample,result)
        assert all(math.isfinite(v) and -1e-6<=v<=alpha+1e-6 for v in result)
        error=max(abs(x-y) for x,y in zip(result,[v*alpha for v in expected]+[alpha]))
        assert error<.00001,(mode,rgb,alpha,adjustment,list(result),expected,error)
        total+=1
        worst=max(error,worst)

    rng=Random(778)
    for _ in range(2500):
        color=[rng.random() for _ in range(3)]
        h,l,s=colorsys.rgb_to_hls(*color)
        turn=rng.uniform(-1,1)
        alpha=rng.uniform(.01,1)
        for mode in [0,1]:
            compare(mode,color,alpha,(turn,0,0),colorsys.hls_to_rgb((h+turn)%1,l,s))
            compare(mode,color,alpha,(0,-1,0),[l]*3)
            compare(mode,color,alpha,(0,0,1),[1]*3)
            compare(mode,color,alpha,(0,0,-1),[0]*3)
    for i in range(-1440,1441):
        degrees=i/4
        weight=max(0,min(1,(45-abs(degrees%360-360*round(degrees%360/360)))/30))
        rgb=colorsys.hls_to_rgb((degrees/360)%1,.5,1.)
        result=colorsys.hls_to_rgb((degrees/360)%1,.5,1.-weight)
        compare(1,rgb,.5,(0,0,0),result,(0,-1,0))
    print(total,"color checks passed, largest component error",worst)


if __name__=="__main__":
    if len(sys.argv)==2:
        run(sys.argv[1])
    else:
        with tempfile.TemporaryDirectory(prefix="awi-grade-") as directory:
            subprocess.run([sys.executable,__file__,str(build(Path(directory)))],check=True)
