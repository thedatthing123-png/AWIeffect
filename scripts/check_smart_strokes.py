"""Replay seeded keep/remove taps on real DAVIS contours with the app's Swift brush.

Usage: python scripts/check_smart_strokes.py DAVIS-2017-trainval-480p.zip
Requires NumPy, OpenCV and the Swift command line tools. No images are written.
"""
from pathlib import Path
import subprocess
import sys
import tempfile
import zipfile

import cv2
import numpy as np

ROOT = Path(__file__).resolve().parents[1]
PREFIX = """
struct Vec2: Equatable, Hashable, Codable {
 var x:Double; var y:Double
 init(_ x:Double,_ y:Double) { self.x=x;self.y=y }
}
func hypot(_ a:Double,_ b:Double)->Double {return (a*a+b*b).squareRoot()}
"""
CHECK = """
func bytes(_ line: String) -> [UInt8] {
    func digit(_ c: UInt8) -> UInt8 { c >= 97 ? c - 87 : c - 48 }
    let source = Array(line.utf8)
    return (0..<(source.count / 2)).map { (digit(source[2*$0]) << 4) | digit(source[2*$0+1]) }
}
while let kind = readLine() {
    let sub = kind == "1", px = bytes(readLine()!), truth = bytes(readLine()!), initial = bytes(readLine()!)
    let w = 65, radius = 5.0
    for mode in 0...2 {
        let stroke = CutoutStroke(points:[Vec2(0.5,0.5)],radius:radius/Double(w),subtract:sub,
                                  smart:mode != 0,localReach:mode == 2)
        var mask = initial
        CutoutEngine.applyCorrections([stroke],source:px,into:&mask,w:w,h:w)
        var fixed = 0, harmed = 0, distant = 0
        for i in truth.indices where truth[i] != 127 {
            if (mask[i] >= 128) == (initial[i] >= 128) { continue }
            if mask[i] >= 128 && truth[i] > 0 || mask[i] < 128 && truth[i] == 0 { fixed+=1 }
            else { harmed+=1 }
            if hypot(Double(i%w-32),Double(i/w-32)) > radius * (sub ? 1.35 : 1.75) + 1 { distant+=1 }
        }
        print(fixed,harmed,distant)
    }
}
"""


def check(archive):
    from PIL import Image
    from io import BytesIO
    src = (ROOT/'App/Media/VisionTools.swift').read_text(encoding='utf8')
    code = PREFIX + src[src.index("struct CutoutStroke:"):src.index("struct CutoutSettings:")]
    code += "enum CutoutEngine {\n" + src[src.index("    static func applyCorrections("):src.index("    /// One-channel matte")] + "\n}\n" + CHECK
    rows = bytearray()
    cases = []
    rng = np.random.default_rng(211)
    kernel = cv2.getStructuringElement(cv2.MORPH_ELLIPSE, (17,17))
    scenes = ("bike-packing", "breakdance", "camel", "car-shadow", "dogs-jump", "gold-fish",
              "india", "judo", "lab-coat", "loading", "parkour", "pigs")
    if "--held-out" in sys.argv:
        scenes = ("blackswan","bmx-trees","boat","boxing-fisheye","car-roundabout","dog",
                  "drift-chicane","hike","kite-surf","libby","motocross-jump","paragliding-launch")
    for scene in scenes:
        for index in [0,3,7]:
            stem = f"480p/{scene}/{index:05d}"
            with Image.open(BytesIO(archive.read("DAVIS/Annotations/"+stem+".png"))) as image:
                labels = np.array(image)
            with Image.open(BytesIO(archive.read("DAVIS/JPEGImages/"+stem+".jpg"))) as image:
                pixels = np.array(image.convert("RGBA"))
            if not index:
                subject = 1+np.bincount(labels.ravel(),minlength=256)[1:255].argmax()
            truth = ((labels==subject)*255).astype(np.uint8)
            for remove in [0,1]:
                initial = (cv2.dilate if remove else cv2.erode)(truth, kernel)
                band = (truth != initial) & (labels != 255)
                dist = cv2.distanceTransform(band.astype('uint8'),cv2.DIST_L2,5)
                ys,xs = np.where(dist[32:-32,32:-32] >= 3)
                if len(ys)==0:
                    continue
                for i in rng.choice(len(ys), min(len(ys),4),replace=False):
                    window=np.s_[ys[i]:ys[i]+65,xs[i]:xs[i]+65]
                    target=truth[window].copy()
                    target[labels[window]==255]=127
                    cases.append(remove)
                    rows.extend(f"{remove}\n".encode())
                    for plane in (pixels[window], target,initial[window]):
                        rows.extend(plane.tobytes().hex().encode()+b"\n")
        print(scene,len(cases),flush=True)
    with tempfile.TemporaryDirectory(prefix="awi-brush-") as d:
        path = Path(d)/"probe.swift"
        path.write_text(code,encoding="utf8")
        output=subprocess.run(["swift","-O",str(path)],input=rows,stdout=subprocess.PIPE,check=True,timeout=120)
    results=np.array([list(map(int,line.split())) for line in output.stdout.splitlines()]).reshape(len(cases),3,3)
    for i,kind in enumerate(["Keep","Remove"]):
        tests = results[np.array(cases)==i]
        print(kind,len(tests),"fixed, harmed, outside local radius plus one pixel")
        for name,stats in zip(["plain","legacy","local"],tests.sum(axis=0)):
            print(name,*stats)
        assert len(tests)>0 and tests[:,2,2].sum()==0
        assert tests[:,2,1].sum() <= tests[:,1,1].sum()


if __name__ == "__main__":
    with zipfile.ZipFile(sys.argv[1]) as data:
        check(data)
