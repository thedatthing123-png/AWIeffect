"""Run the production Swift mask curve search and split coverage math without UIKit.
Only the Double channel sampler and platform hypot are supplied by this harness.
"""
from pathlib import Path
import subprocess

app = Path(__file__).resolve().parents[1] / "App"
keyframes = (app/"Model/Keyframes.swift").read_text(encoding="utf8")
paths = (app/"Model/Paths.swift").read_text(encoding="utf8")
editing = (app/"UI/MaskEditing.swift").read_text(encoding="utf8")
source = keyframes[keyframes.index("protocol Interpolatable"):keyframes.index("/// Straight")]
source += paths[paths.index("struct PathVertex"):paths.index("    /// Flattens")] + "}\n"
source += "func hypot(_ x: Double, _ y: Double) -> Double { (x*x+y*y).squareRoot() }\n"
source += editing[editing.index("extension BezierPath"):editing.index("    /// Splits segment")]
source += editing[editing.index("    func nearestSegment("):editing.index("// MARK: - Editor state")]
source += """
struct Sample {
    let number: Double
    func value(at: Double) -> Double { number }
}
struct Mask {
    let feather: Sample
    let expansion: Sample
    let outsideFeatherStore: Sample?
"""
source += paths[paths.index("    func coverageBand("):paths.index("    var opacity = Animated(100.0)")] + "}\n"
source += r"""
for width in [10.0, 2000.0, 8160.0] {
    let path = BezierPath(vertices: [
        PathVertex(point: Vec2(0,0), outTangent: Vec2(0, width*0.9)),
        PathVertex(point: Vec2(width,0), inTangent: Vec2(-width*0.3, -width*0.2))
    ], closed:false)
    for i in 0...256 {
        let t = Double(i)/256
        let target = path.point(onSegment: 0, t: t)!
        let hit = path.nearestSegment(to: target, map: { $0 })!
        precondition(hit.2 < 0.025)
    }
}
var cases = 0
for a in stride(from: 0, through: 400, by: 5) {
    for b in stride(from: 0, through: 400, by: 5) {
        let inside = Double(a), outside = Double(b)
        let m = Mask(feather:Sample(number:2*inside), expansion:Sample(number:-22),
                     outsideFeatherStore:Sample(number:2*outside))
        let band = m.coverageBand(at: 0)
        precondition(band.shift - band.width/2 == -22 - inside)
        precondition(band.shift + band.width/2 == -22 + outside)
        cases += 1
    }
    let legacy = Mask(feather:Sample(number:Double(a)), expansion:Sample(number:13), outsideFeatherStore:nil)
    let band = legacy.coverageBand(at: 0)
    precondition(band.width == Double(a) && band.shift == 13)
}
print("771 Bezier hit checks,",cases,"split and 81 legacy mask widths passed")
"""
subprocess.run(["swift","-O","-"],input=source,text=True,encoding="utf8",check=True)
