"""Run actual Swift line repair on synthetic single and parallel strokes.
Usage: python scripts/check_ink_repair.py [path_to_InkRepair.swift]
Only the Windows JIT lacks concurrency symbols. These tests never request cancellation.
"""
import os
from pathlib import Path
import subprocess
import sys

source = Path(sys.argv[1]) if len(sys.argv) > 1 else Path(__file__).resolve().parents[1] / "App/Draw/InkRepair.swift"
swift = source.read_text(encoding='utf8')
if os.name == 'nt':
    swift = swift.replace('Task.isCancelled', 'false')
bench = r"""
func test(_ slope:Double,_ steep:Bool,_ gap:Int,_ thickness:Double, _ phase:Double, _ paired:Bool, _ shape:Int) -> [Int] {
 let oval=shape==2
 let spacing = oval ? 5.0 : 4.0
 let w=97,mid=48,count=w*w
 var image=[UInt8](repeating:255,count:count*4), mask=[UInt8](repeating:0,count:count)
 var truth=[UInt8](repeating:255,count:count)
 for y in 0..<w { for x in 0..<w {
  let i=y*w+x, u = (steep ? y : x)-mid, v=(steep ? x : y)-mid
  let e=Double(v)-slope*Double(u)-phase + (oval ? 0.0009*Double(u*u) : 0)
  let delta=paired ? min(abs(e+spacing),abs(e-spacing)) : abs(e)
  let a=max(0.0,min(1.0,thickness/2+0.5-delta))
  truth[i]=UInt8((255.0*(1-a)).rounded())
  let inside: Bool
  switch shape {
  case 2: inside = 4*u*u+7*v*v+3*u*v<=4*gap*gap
  case 1: inside = u*u+v*v<=gap*gap
  default: inside = abs(u)<=gap && abs(v)<=gap+10
  }
  if inside { mask[i]=255 }
  else { for c in 0..<3 {image[i*4+c]=truth[i]} }
 }}
 let patch=InkRepair.patch(image,mask:mask,width:w,height:w)!
 var tp=0,fp=0,miss=0
 for i in 0..<count {
  if mask[i]==0 {precondition(patch[4*i+3]==0);continue}
  let a=truth[i]<128, b=patch[i*4]<128 && patch[i*4+3]>0
  if a && b {tp+=1} else if a {miss+=1} else if b {fp+=1}
 }
 return [tp,fp,miss]
}
let probes: [(String,[Int],[Double],[Double],[Double])] = [
 ("Rectangular", [3,7,12], [-0.92,-0.6,-0.33,-0.18,0.0,0.1,0.28,0.42,0.5,0.71,0.86,1.0], [1,2,3], [0,0.25,0.68]),
 ("Round", [6,10,16], [-0.97,-0.84,-0.55,-0.38,-0.07,0.06,0.26,0.38,0.49,0.63,0.75,0.88], [1,2,3], [0.13,0.41,0.81]),
 ("Tilted ellipse", [8,11,15], [-0.94,-0.81,-0.73,-0.64,-0.32,-0.04,0.15,0.30,0.47,0.57,0.78,0.96], [1.33,1.85,2.65], [0.22,0.57,0.91])
]
for (shape,probe) in probes.enumerated() {
 let (name,gaps,slopes,widths,positions)=probe
 print(name)
 for paired in [false,true] {
  for gap in gaps {
   var hits=0,fp=0,miss=0,n=0
   for slope in slopes {
    for thick in widths { for phase in positions { for steep in [false,true] {
     let t=test(slope,steep,gap,thick,phase,paired,shape)
     hits+=t[0];fp+=t[1];miss+=t[2];n+=1
    }}}
   }
   let score=Double(2*hits)/Double(2*hits+fp+miss)
   print("pairs",paired,"gap",2*gap+1,"cases",n,"hits",hits,"false",fp,"missed",miss,"F1",score)
  }
 }
}
"""
subprocess.run(['swift', '-O', '-'], input=(swift + '\n' + bench).encode('utf8'), check=True)
