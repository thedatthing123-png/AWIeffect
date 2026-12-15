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
func test(_ slope:Double,_ steep:Bool,_ gap:Int,_ thickness:Double, _ phase:Double, _ paired:Bool, _ circular:Bool) -> [Int] {
 let w=97,mid=48,count=w*w
 var image=[UInt8](repeating:255,count:count*4), mask=[UInt8](repeating:0,count:count)
 var truth=[UInt8](repeating:255,count:count)
 for y in 0..<w { for x in 0..<w {
  let i=y*w+x, u = (steep ? y : x)-mid, v=(steep ? x : y)-mid
  let e=Double(v)-slope*Double(u)-phase
  let delta=paired ? min(abs(e+4),abs(e-4)) : abs(e)
  let a=max(0.0,min(1.0,thickness/2+0.5-delta))
  truth[i]=UInt8((255.0*(1-a)).rounded())
  if circular ? u*u+v*v<=gap*gap : (abs(u)<=gap && abs(v)<=gap+10) { mask[i]=255 }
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
for circular in [false,true] {
print(circular ? "Round" : "Rectangular")
for paired in [false,true] {
 for gap in (circular ? [6,10,16] : [3,7,12]) {
 var hits=0,fp=0,miss=0,n=0
 for slope in (circular ? [-0.97,-0.84,-0.55,-0.38,-0.07,0.06,0.26,0.38,0.49,0.63,0.75,0.88] : [-0.92,-0.6,-0.33,-0.18,0.0,0.1,0.28,0.42,0.5,0.71,0.86,1.0]) {
  for thick in [1.0,2.0,3.0] { for phase in (circular ? [0.13,0.41,0.81] : [0.0,0.25,0.68]) { for steep in [false,true] {
   let t=test(slope,steep,gap,thick,phase,paired,circular)
   hits+=t[0];fp+=t[1];miss+=t[2];n+=1
  }}}
 }
 print("pairs",paired,"gap",2*gap+1,"cases",n,"hits",hits,"false",fp,"missed",miss,"F1",Double(2*hits)/Double(2*hits+fp+miss))
 }
}
}
"""
subprocess.run(['swift', '-O', '-'], input=(swift + '\n' + bench).encode('utf8'), check=True)
