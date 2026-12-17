"""Run actual Swift line repair on synthetic single and parallel strokes.
Usage: python scripts/check_ink_repair.py [path_to_InkRepair.swift]
Only the Windows JIT lacks concurrency symbols. These tests never request cancellation.
"""
import os
from pathlib import Path
import subprocess
import argparse

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('source', nargs='?', type=Path)
parser.add_argument('--alternate', action='store_true', help='Use the second set of widths, slopes, gaps and curvature')
parser.add_argument('--offsets', action='store_true', help='Independent narrow parallel cuts, changed curvature and widths')
args = parser.parse_args()
source = args.source or Path(__file__).resolve().parents[1] / "App/Draw/InkRepair.swift"
swift = source.read_text(encoding='utf8')
if os.name == 'nt':
    swift = swift.replace('Task.isCancelled', 'false')
bench = f'let alternate = {str(args.alternate or args.offsets).lower()}\nlet offsets = {str(args.offsets).lower()}' + r"""
func test(_ slope:Double,_ steep:Bool,_ gap:Int,_ thickness:Double, _ phase:Double, _ paired:Bool, _ shape:Int) -> [Int] {
 let oval=shape==2
 let spacing = offsets ? (oval ? 4.8 : 4.7) : alternate ? (oval ? 6.0 : 3.5) : (oval ? 5.0 : 4.0)
 let w=97,mid=48,count=w*w
 var image=[UInt8](repeating:255,count:count*4), mask=[UInt8](repeating:0,count:count)
 var truth=[UInt8](repeating:255,count:count)
 for y in 0..<w { for x in 0..<w {
  let i=y*w+x, u = (steep ? y : x)-mid, v=(steep ? x : y)-mid
  let curvature = offsets ? -0.0017 : alternate ? -0.0013 : 0.0009
  let e=Double(v)-slope*Double(u)-phase + (oval ? curvature*Double(u*u) : 0)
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
 let (name,baseGaps,slopes,baseWidths,positions)=probe
 let gaps = offsets ? [[4,6,9], [4,8,12], [6,8,12]][shape] : alternate ? [[4,6,9], [5,9,13], [7,10,13]][shape] : baseGaps
 let widths = offsets && shape == 2 ? [1.07,1.49,2.38] : alternate ? (shape == 2 ? [1.45,1.75,2.1] : [1.2,1.65,2.45]) : baseWidths
 print(name)
 for paired in [false,true] {
  for gap in gaps {
   var hits=0,fp=0,miss=0,n=0
   for original in slopes {
    let slope = offsets ? original*0.973+0.012 : alternate ? original*0.983-0.007 : original
    for thick in widths { for phase in positions { for steep in [false,true] {
     let t=test(slope,steep,gap,thick,phase,paired,shape)
     hits+=t[0];fp+=t[1];miss+=t[2];n+=1
    }}}
   }
   let score=Double(2*hits)/Double(2*hits+fp+miss)
   if offsets && paired && shape == 2 && gap == 6 {
       precondition(fp < 650 && miss < 310, "A short slanted cut joined independent outlines or erased the ends")
   }
   if offsets && paired && shape == 1 && gap == 4 {
       precondition(fp < 540 && miss <= 122, "A round cut extended a fading outline into the paper")
   }
   print("pairs",paired,"gap",2*gap+1,"cases",n,"hits",hits,"false",fp,"missed",miss,"F1",score)
  }
 }
}
"""
subprocess.run(['swift', '-O', '-'], input=(swift + '\n' + bench).encode('utf8'), check=True)
