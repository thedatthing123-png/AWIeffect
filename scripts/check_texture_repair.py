"""Exercise the actual Swift patch search. Masked source pixels are deliberately corrupted."""
from pathlib import Path
import os
import subprocess

source = Path(__file__).resolve().parents[1] / "App/Draw/TextureRepair.swift"
swift = source.read_text(encoding='utf8')
if os.name == 'nt':
    swift = swift.replace('Task.isCancelled', 'false')
bench = r"""
let w = 161, h = 131
var total = 0, incorrect = 0, count = 0
for period in [2,3,4,5,7,9,11,13,16,24,31] {
    for half in [3,8,11,20,27] {
        for kind in 0..<4 {
            var pixels = [UInt8](repeating:255,count:w*h*4)
            var selection = [UInt8](repeating:0,count:w*h)
            for y in 0..<h { for x in 0..<w {
                let i = y*w+x
                let a = x%period, b = y%period
                let c = kind == 0 ? (a+b)%period : (a*3+b*11)%period
                pixels[4*i] = UInt8(220*c/period)
                pixels[4*i+1] = UInt8((a*a + b*b)%197)
                pixels[4*i+2] = UInt8(255-210*b/period)
                let dx = x-w/2, dy = y-h/2
                if kind == 0 ? abs(dx)<=half && abs(dy)<=half :
                    kind == 1 ? dx*dx+dy*dy <= half*half :
                    kind == 2 ? abs(dx+dy/2)<=half && abs(dy)<=half :
                    abs(dx)<=half && abs(dy)<=half && dx*dx+dy*dy>half {
                    selection[i] = kind == 3 && dx==0 ? 92 : 255
                }
            }}
            var damaged = pixels
            for i in selection.indices where selection[i] > 0 {
                for k in 0..<4 { damaged[4*i+k] = 0 }
            }
            guard let patch = TextureRepair.patch(damaged,mask:selection,width:w,height:h) else {
                fatalError("unfilled patch at \(period) / \(half) / \(kind)")
            }
            count += 1
            for i in selection.indices {
                precondition(patch[4*i+3] == selection[i])
                var differs = false
                for k in 0..<3 {
                    let original = (Int(pixels[4*i+k])*Int(selection[i])+127)/255
                    if Int(patch[4*i+k]) != original { differs=true }
                    precondition(patch[4*i+k] <= selection[i])
                }
                if selection[i] != 0 {
                    total += 1
                    if differs { incorrect += 1 }
                }
            }
        }
    }
}
print(count, "gaps;", total, "selected pixels;", incorrect, "different")
precondition(incorrect == 0)
"""
subprocess.run(['swift', '-O', '-'], input=(swift + '\n' + bench).encode('utf8'), check=True)
