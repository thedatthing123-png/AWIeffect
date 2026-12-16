"""Compare the Swift tap planner with the two signed source convolution footprints."""
from pathlib import Path
import subprocess

source = Path(__file__).resolve().parents[1] / "App/Render/AMBoxFootprint.swift"
bench = r"""
var worst:Float = 0, count = 0, oldReads = 0, newReads = 0
for z in 0..<19000 {
    let span = Float(z)*0.01
    for sign: Float in [-1,1] {
        guard let taps = AMBoxFootprint.taps(span: span, direction: sign) else { continue }
        let n = Int(min(100,max(1,span)))
        var delta = [Float](repeating:0,count:210)
        func apply(_ p:Float, _ w:Float) {
            let x=p.rounded(.down)
            let j=105+Int(x)
            delta[j]+=w*(1-(p-x))
            delta[j+1]+=w*(p-x)
        }
        apply(0,1/Float(n))
        for i in 1..<n {apply(sign*span*(Float(i)/Float(n-1)-0.5),1/Float(n))}
        for t in taps {apply(t.x,-t.y)}
        worst=max(worst,delta.map{abs($0)}.reduce(0,+))
        count+=1
        if taps.count*100<n*85 && n>=8 {
            oldReads+=n
            newReads+=taps.count
        }
    }
}
print("Matched",count,"kernel footprints. Worst absolute sum:",worst,"taps for eligible spans:",oldReads,newReads)
precondition(worst<0.00001)
"""
subprocess.run(["swift", "-O", "-"], input=(source.read_text(encoding="utf8") + bench).encode(), check=True)
