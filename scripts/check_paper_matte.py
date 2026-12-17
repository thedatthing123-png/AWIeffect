"""Exercise the shipping flat-background fallback on thin moving outlines."""
from pathlib import Path
import os
import subprocess

root = Path(__file__).resolve().parents[1] / "App/Media"
swift = "\n".join((root / p).read_text(encoding="utf8") for p in ["BoxedSubject.swift", "PaperMatte.swift"])
if os.name == "nt":
    swift = swift.replace("Task.isCancelled", "false")
cases = r"""
let w = 160, h = 96
for width in [1,2,3,4] {
    var previousShape: [UInt8]?
    for shift in 0...30 {
        var pixels = [UInt8](repeating: 255, count: w*h*4)
        var truth = [UInt8](repeating: 0, count: w*h)
        let mid = 36+shift
        for y in 0..<h {
            for x in 0..<w {
                let d = abs(x-mid) + abs(y-42)
                if d <= 31 { truth[y*w+x] = 255 }
                if (d <= 31 && d > 31-width) || (x >= 112 && x < 150 && y >= 29 && y < 67) {
                    for c in 0..<3 { pixels[(y*w+x)*4+c] = 9 }
                }
            }
        }
        let pick = 42*w+mid
        let a = PaperMatte.extract(pixels, width:w, height:h, pick:pick)
        precondition(a == truth, "point")
        let b = PaperMatte.extract(pixels, width:w, height:h, box:(mid-31,11,mid+32,74))
        precondition(b == truth, "box")
        let positive = BoxedSubject.Mark(x: Double(mid)/Double(w), y: 42.0/Double(h), exclude: false)
        let negative = BoxedSubject.Mark(x: 130.0/Double(w), y: 42.0/Double(h), exclude: true)
        let conflict = BoxedSubject.Mark(x: positive.x, y: positive.y, exclude: true)
        let guide = (0,0,w,h)
        let recent = BoxedSubject.Prior(width:w, height:h, alpha:previousShape ?? truth)
        precondition(PaperMatte.extract(pixels, width:w, height:h, box:guide, prior:recent) == truth)
        var remote = [UInt8](repeating:0, count:w*h)
        for i in 0..<4*w { remote[i] = 255 }
        let unrelated = BoxedSubject.Prior(width:w, height:h, alpha:remote)
        precondition(PaperMatte.extract(pixels, width:w, height:h, box:guide, prior:unrelated) == nil)
        previousShape = truth
        precondition(PaperMatte.extract(pixels, width:w, height:h, box:guide, marks:[positive,negative]) == truth)
        precondition(PaperMatte.extract(pixels, width:w, height:h, box:guide, marks:[negative]) == truth)
        precondition(PaperMatte.extract(pixels, width:w, height:h, box:guide, marks:[positive,conflict]) == nil)
        var gesture = [UInt8](repeating:0,count:w*h)
        let before = gesture
        gesture[pick] = 128
        let c = PaperMatte.extract(pixels,width:w,height:h,touched:gesture,previous:before)
        precondition(c == truth, "brush")
        precondition(PaperMatte.extract(pixels,width:w,height:h,pick:0) == nil)
        let all = PaperMatte.extract(pixels,width:w,height:h)!
        precondition(all[pick] == 255 && all[40*w+120] == 255 && all[0] == 0)
    }
}
print("1240 checks on 124 moving frames passed")
"""
subprocess.run(["swift", "-O", "-"], input=swift + cases, text=True, encoding="utf8", check=True)
