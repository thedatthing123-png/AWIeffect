"""Probe the two supplied private ink portraits by hash, without storing images.
Run with the folder containing 2-Photo-2.jpg and 4-Photo-4.jpg.
This is a landmark check, not a hand-labeled pixel score.
"""
from pathlib import Path
import os
import hashlib
import subprocess
import sys
import tempfile

import cv2
import numpy as np
from check_edge_inference import DRIVER

images = {
    2: ("a4508e37a227faa6e7cbd303780bcaa10f3e58e2cf011599770b38fc17e724c0",
        [(364, 271), (350, 305), (373, 361), (370, 214), (324, 148), (392, 516), (287, 713)],
        [(2, 2), (706, 621), (710, 681), (56, 315), (590, 47), (502, 296)]),
    4: ("1cd37886dd5096ce386a4d91df9947e1dbf5ee970a400f8045486b1f62de0851",
        [(612, 449), (612, 571), (622, 781), (858, 523), (695, 270), (247, 1039),
         (630, 1132), (797, 1130), (402, 1120), (838, 1184), (504, 1171)],
        [(20, 20), (1180, 13), (1131, 715), (154, 921), (58, 526), (1080, 603)])
}

root = Path(__file__).resolve().parents[1] / "App/Media"
swift = "\n".join((root / name).read_text(encoding="utf8") for name in ["BoxedSubject.swift", "PaperMatte.swift"])
if os.name == "nt":
    swift = swift.replace("Task.isCancelled", "false")
swift += "\n" + DRIVER.split("while let header")[0] + r"""
while let header = readLine() {
    let dims = header.split(separator:" ").map { Int($0)! }
    let w = dims[0], h = dims[1], pixels = decode(readLine()!)
    let prior = PaperMatte.extract(pixels, width: w, height: h)
    for point in [-1, dims[2]] {
        guard let inferred = PaperMatte.extract(pixels, width: w, height: h,
                                                pick: point == -1 ? nil : point, inkScan: true) else {
            print("no result")
            continue
        }
        let checks = dims.dropFirst(2).map { String(inferred[$0]) }.joined(separator:" ")
        print(prior == nil ? 0 : 1, inferred.filter { $0 >= 128 }.count, checks)
    }
}
"""
data = bytearray()
for n, (sha, keep, clear) in images.items():
    path = Path(sys.argv[1]) / f"{n}-Photo-{n}.jpg"
    assert hashlib.sha256(path.read_bytes()).hexdigest() == sha
    rgba = cv2.cvtColor(cv2.imread(str(path)), cv2.COLOR_BGR2RGBA)
    h,w,_ = rgba.shape
    header = [w, h, *[y*w+x for x,y in keep + clear]]
    data.extend((" ".join(map(str,header)) + "\n" + rgba.tobytes().hex() + "\n").encode("ascii"))
with tempfile.TemporaryDirectory(prefix='awi-ink-') as folder:
    file = Path(folder)/'check.swift'
    file.write_text(swift, encoding='utf8')
    rows = subprocess.run(['swift','-O',str(file)], input=data, stdout=subprocess.PIPE,
                          timeout=180, check=True).stdout.decode('ascii').splitlines()
assert len(rows) == 4
for row,(n,(_,keep,clear)) in zip(rows, [entry for entry in images.items() for _ in range(2)]):
    print(n, row)
    old, size, *values = map(int,row.split())
    assert old == 0 and size > 0
    assert [v >= 128 for v in values] == [True]*len(keep)+[False]*len(clear)
