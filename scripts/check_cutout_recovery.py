"""Exercise the actual Swift Smart Cut guard at several subject/brush scales.

Use a DAVIS 2017 480p archive or --remote. Read labels only, in memory.
The flat source deliberately removes colour cues. This is an erasure stress
test, not a test of recognition, object tracking or scene segmentation.
"""
from io import BytesIO
from pathlib import Path
import subprocess
import sys
import tempfile
import zipfile

import numpy as np
from PIL import Image

from check_smart_strokes import PREFIX, ROOT

DRIVER = """
var total = 0, erased = 0, unchanged = 0, protected = 0
let n = 64
let pixels = [UInt8](repeating: 255, count: n*n*4)
while let line = readLine() {
    let mask = line.utf8.map { UInt8($0 == 49 ? 255 : 0) }
    precondition(mask.count == n*n)
    let original = MatteFrame(width: n, height: n, bytes: mask)
    let inverse = MatteFrame(width: n, height: n, bytes: mask.map { 255 - $0 })
    for size in [2,5,9,14] {
        let cut = CutoutStroke(points: [Vec2(0.5,0.5)], radius: Double(size)/Double(n),
                               subtract: true, smart: true, localReach: true)
        var prior = mask
        CutoutEngine.applyCorrections([cut], source: pixels, into: &prior, w: n, h: n)
        let result = original.corrected(cut, source: pixels, inverted: false, protectSubject: true)
        let reversed = inverse.corrected(cut, source: pixels, inverted: true, protectSubject: true)
        total += 1
        if !prior.contains(where: { $0 >= 128 }) { erased += 1 }
        if let result, let reversed {
            precondition(result.bytes == prior && result.containsSubject())
            precondition(reversed.bytes.map { 255 - $0 } == result.bytes)
            unchanged += 1
        } else {
            precondition(result == nil && reversed == nil && original.containsSubject())
            protected += 1
        }
    }
}
precondition(erased == protected && erased > 0 && unchanged > 0)
print(total, "trials,", protected, "full erasures prevented,", unchanged, "other edits byte-identical")
"""


def run(archive):
    scenes = ("blackswan", "bmx-trees", "boat", "boxing-fisheye", "car-roundabout", "dog",
              "drift-chicane", "hike", "kite-surf", "libby", "motocross-jump", "paragliding-launch")
    rows = []
    for scene in scenes:
        path = f"DAVIS/Annotations/480p/{scene}/00000.png"
        with Image.open(BytesIO(archive.read(path))) as image:
            labels = np.asarray(image)
        subject = 1 + np.bincount(labels.ravel(), minlength=256)[1:255].argmax()
        mask = Image.fromarray((labels == subject).astype(np.uint8))
        mask = mask.crop(mask.getbbox())
        for size in (6, 12, 24, 48):
            small = mask.copy()
            small.thumbnail((size, size), Image.Resampling.NEAREST)
            sample = Image.new("L", (64, 64))
            sample.paste(small, ((64-small.width)//2, (64-small.height)//2))
            assert sample.getbbox()
            rows.append(bytes(x+48 for x in sample.tobytes()))

    src = (ROOT/"App/Media/VisionTools.swift").read_text(encoding="utf8")
    matte = (ROOT/"App/Media/CutoutBake.swift").read_text(encoding="utf8")
    code = PREFIX + src[src.index("struct CutoutStroke:"):src.index("struct CutoutSettings:")]
    code += "enum CutoutEngine {\n" + src[src.index("    static func applyCorrections("):src.index("    /// One-channel matte")] + "}\n"
    code += matte[matte.index("struct MatteFrame:"):matte.index("    /// Alpha image")] + "}\n" + DRIVER
    with tempfile.TemporaryDirectory(prefix="awi-recovery-") as tmp:
        probe = Path(tmp)/"probe.swift"
        probe.write_text(code, encoding="utf8")
        subprocess.run(["swift", "-O", str(probe)], input=b"\n".join(rows)+b"\n", check=True, timeout=90)


if __name__ == "__main__":
    if sys.argv[1] == "--remote":
        from remotezip import RemoteZip
        data = RemoteZip("https://data.vision.ee.ethz.ch/csergi/share/davis/DAVIS-2017-trainval-480p.zip", timeout=30)
    else:
        data = zipfile.ZipFile(sys.argv[1])
    with data:
        run(data)
