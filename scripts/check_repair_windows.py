"""Compare cropped and full-image repairs at boundaries and in the interior. Run from repo root."""
from pathlib import Path
import subprocess
s='\n'.join(Path('App/Draw/'+p+'.swift').read_text(encoding='utf8') for p in ('InkRepair','TextureRepair','SmoothRepair','RepairRegion')).replace('Task.isCancelled','false')
s+=r"""
func verify(_ x:Int,_ y:Int,_ texture:Bool,_ gap:Int) {
 let w=611,h=483
 var a=[UInt8](repeating:255,count:w*h*4), sel=[UInt8](repeating:0,count:w*h)
 for j in 0..<h {
  for i in 0..<w {
   let u=j*w+i
   let slope=(i-x)/3
   let line = abs(y+slope-j)<2 || abs(y+slope+6-j)<2
   let color=texture ? UInt8((j%5)*18+(i%13)*11) : UInt8(line ? 0 : 255)
   for k in 0..<3 {a[4*u+k]=color}
   let d=(j-y)*(j-y)+(i-x)*(i-x)
   if d<=gap*gap { sel[u]=(d==gap*gap ? 126 : 255) }
  }
 }
 guard let r=RepairRegion.enclosing(sel,width:w,height:h,mode:texture ? .texture : .ink) else {fatalError()}
 var b=[UInt8]()
 for j in r.y..<(r.y+r.height) {
  let k=4*(j*w+r.x)
  b.append(contentsOf:a[k..<(k+4*r.width)])
 }
 func solve(_ data:[UInt8],_ mask:[UInt8],_ width:Int,_ height:Int)->[UInt8]? {
  texture ? TextureRepair.patch(data,mask:mask,width:width,height:height) : InkRepair.patch(data,mask:mask,width:width,height:height)
 }
 let full=solve(a,sel,w,h)
 let local=solve(b,r.croppedMask(sel,stride:w),r.width,r.height)
 precondition((full==nil)==(local==nil))
 guard let full,let local else {return}
 for j in 0..<r.height {
  let k=4*((j+r.y)*w+r.x)
  let l=4*j*r.width
  precondition(full[k..<(k+4*r.width)].elementsEqual(local[l..<(l+4*r.width)]))
 }
}
var count=0
for texture in [false,true] {
 for g in [3,7,13,19] {
  for (x,y) in [(4,80),(240,8),(23,455),(308,276),(555,400),(565,78),(420,178),(349,269)] {
   verify(x,y,texture,g)
   count+=1
  }
 }
}
print(count,"windowed versus original repair comparisons passed")
for side in [1,3,9,21,33,64,128] {
    let w = side+2
    var source = [UInt8](repeating: 255, count: w*w*4)
    var mask = [UInt8](repeating: 0, count: w*w)
    for i in mask.indices {
        let x = i%w, y = i/w
        source[4*i] = UInt8(x)
        source[4*i+1] = UInt8(y)
        if x>0 && x<w-1 && y>0 && y<w-1 { mask[i] = x == 1 ? 97 : 255 }
    }
    let output = SmoothRepair.patch(source, mask: mask, width: w, height: w)!
    var maxError = 0
    for i in mask.indices {
        precondition(output[4*i+3] == mask[i])
        for c in 0..<3 {
            let expected = (Int(source[4*i+c])*Int(mask[i])+127)/255
            maxError = max(maxError, abs(Int(output[4*i+c])-expected))
        }
        if mask[i] > 0 { for c in 0..<4 { source[4*i+c] = 0 } }
    }
    precondition(SmoothRepair.patch(source, mask: mask, width: w, height: w) == output)
    source[7] = 254
    precondition(SmoothRepair.patch(source, mask: mask, width: w, height: w) == nil)
    precondition(maxError <= 2)
    print("Smooth gradient side", side, "max channel error", maxError)
}
"""
subprocess.run(['swift','-O','-'],input=s.encode('utf8'),check=True)
