"""Compare Swift Edge and Smooth Repair with hidden RGB pixels and seams.

Usage: python -B scripts/check_edge_repair.py --remote [--held-out]
       python -B scripts/check_edge_repair.py --artwork
Pass a local DAVIS 2017 train/validation 480p ZIP instead of --remote.
The editor only sees the visible one-pixel rim. Reference images identify
test locations and score predictions. They never supply hidden pixels.
"""
import argparse
from io import BytesIO
import os
from pathlib import Path
import subprocess
import tempfile
import zipfile

import cv2
import numpy as np
from PIL import Image

from check_photo_repair import metrics

DEVELOPMENT = ("bike-packing", "breakdance", "camel", "car-shadow", "dogs-jump", "gold-fish",
               "india", "judo", "lab-coat", "loading", "parkour", "pigs")
HELD_OUT = ("cat-girl", "classic-car", "color-run", "cows", "dance-twirl", "disc-jockey",
            "dog-gooses", "drone", "goat", "horsejump-low", "lindy-hop", "longboard")
GAPS = (9, 15, 21)
ARTWORK = r"""
for n in [9,15,21,24] {
    var sum = [0,0], count = 0, cases = 0, worse = 0, equal = 0
    for slope in [-1,-0.93,-0.7,-0.5,-0.3,-0.15,-0.04,0,0.1,0.23,0.4,0.63,0.8,0.98] {
        for shift in [-0.25,0.0,0.19,0.33] {
            for rotated in [false,true] {
                for oval in [false,true] {
                    let w = n+2
                    var mask = [UInt8](repeating: 0, count: w*w)
                    var image = [UInt8](repeating: 255, count: w*w*4)
                    for i in mask.indices {
                        let x = Double(i%w)-Double(w-1)*0.5, y = Double(i/w)-Double(w-1)*0.5
                        let u = rotated ? y : x, v = rotated ? x : y
                        let d = v-u*slope-shift*Double(n)
                        let value = min(1, max(0, d+0.5))
                        image[4*i] = UInt8((25 + 200*value).rounded())
                        if abs(x) < Double(n)/2 && abs(y) < Double(n)/2 && (!oval || x*x+y*y <= Double(n*n)/4) {
                            mask[i] = 255
                        }
                    }
                    var visible = image
                    for i in mask.indices where mask[i] > 0 { for c in 0..<4 { visible[4*i+c] = 0 } }
                    let a = SmoothRepair.patch(visible, mask: mask, width: w, height: w)!
                    let b = SmoothRepair.patch(visible, mask: mask, width: w, height: w, followEdge: true)!
                    var e = 0, f = 0
                    for i in mask.indices where mask[i] > 0 {
                        count += 1
                        e += abs(Int(a[4*i])-Int(image[4*i]))
                        f += abs(Int(b[4*i])-Int(image[4*i]))
                    }
                    sum[0] += e
                    sum[1] += f
                    cases += 1
                    if f > e { worse += 1 }
                    if f == e { equal += 1 }
                }
            }
        }
    }
    print(n, "error", Double(sum[0])/Double(count), Double(sum[1])/Double(count),
          "cases", cases, "worse", worse, "ties", equal)
    precondition(worse == 0 && equal == 0)
}
"""
DRIVER = r"""
func digit(_ x: UInt8) -> UInt8 { x < 58 ? x-48 : x-87 }
let hex = Array("0123456789abcdef".utf8)
while let header = readLine() {
    let w = Int(header)!
    let bytes = Array(readLine()!.utf8)
    var image = [UInt8](repeating: 0, count: w*w*4)
    var selection = [UInt8](repeating: 255, count: w*w)
    for i in selection.indices where i%w == 0 || i%w == w-1 || i/w == 0 || i/w == w-1 {
        selection[i] = 0
        image[4*i+3] = 255
        for c in 0..<3 {
            let p = i*6 + c*2
            image[4*i+c] = digit(bytes[p])*16 + digit(bytes[p+1])
        }
    }
    for edge in [false, true] {
        let patch = SmoothRepair.patch(image, mask: selection, width: w, height: w, followEdge: edge)!
        var pixels = [UInt8]()
        for i in selection.indices {
            precondition(patch[4*i+3] == selection[i])
            if selection[i] == 0 { continue }
            for c in 0..<3 {
                let b = Int(patch[4*i+c])
                pixels.append(hex[b/16])
                pixels.append(hex[b%16])
            }
        }
        print(String(decoding: pixels, as: UTF8.self))
    }
}
"""


def samples(data, held):
    for scene in (HELD_OUT if held else DEVELOPMENT):
        stem = f"480p/{scene}/{23 if held else 16:05d}"
        with Image.open(BytesIO(data.read("DAVIS/Annotations/" + stem + ".png"))) as frame:
            labels = np.array(frame)
        with Image.open(BytesIO(data.read("DAVIS/JPEGImages/" + stem + ".jpg"))) as frame:
            rgb = np.array(frame.convert("RGB"))
        mask = (labels > 0) & (labels < 255)
        fg = cv2.distanceTransform(mask.astype(np.uint8), cv2.DIST_L2, 5)
        bg = cv2.distanceTransform((~mask).astype(np.uint8), cv2.DIST_L2, 5)
        y, x = np.ogrid[:mask.shape[0], :mask.shape[1]]
        center = (y - mask.shape[0]//2)**2 + (x - mask.shape[1]//2)**2
        edge = np.where(fg == 1, -center, -np.inf)
        gray = cv2.cvtColor(rgb, cv2.COLOR_RGB2GRAY).astype(np.float32)
        smooth = cv2.GaussianBlur(gray, (19, 19), 3.5)
        strength = np.hypot(cv2.Sobel(smooth, -1, 1, 0), cv2.Sobel(smooth, -1, 0, 1))
        for score in (fg, edge, bg, strength):
            region = score[48:-47, 48:-47]
            assert np.isfinite(region.max())
            v, u = np.unravel_index(region.argmax(), region.shape)
            yield rgb[v:v+96, u:u+96].copy()


def swift_source():
    path = Path(__file__).resolve().parents[1] / "App/Draw/SmoothRepair.swift"
    swift = path.read_text(encoding="utf8")
    return swift.replace("Task.isCancelled", "false") if os.name == "nt" else swift


def replay(crops):
    rows, truth = [], []
    for image in crops:
        for gap in GAPS:
            k = gap//2 + 1
            window = image[48-k:49+k, 48-k:49+k]
            truth.append(window)
            source = window.copy()
            source[1:-1, 1:-1] = 0
            rows.extend((str(gap+2), source.tobytes().hex()))
    with tempfile.TemporaryDirectory(prefix="awi-edge-repair-") as folder:
        script = Path(folder) / "probe.swift"
        script.write_text(swift_source() + "\n" + DRIVER, encoding="utf8")
        out = subprocess.run(["swift", "-O", str(script)], input="\n".join(rows)+"\n",
                             text=True, stdout=subprocess.PIPE, timeout=90, check=True)
    results = iter(out.stdout.splitlines())
    scores = []
    for window in truth:
        n = len(window)-2
        pair = [np.frombuffer(bytes.fromhex(next(results)), np.uint8).reshape(n, n, 3) for _ in range(2)]
        scores.append([metrics(window, patch) for patch in pair])
    assert next(results, None) is None
    return np.array(scores).reshape(-1, 4, len(GAPS), 2, 2)


def report(scores):
    for j, gap in enumerate(GAPS):
        for label, group in (("all", scores), ("strong", scores[:, 3:])):
            old, new = group[:, :, j].reshape(-1, 2, 2).transpose(1, 0, 2)
            print(gap, label, len(old), "RGB/gradient mean", old.mean(axis=0), new.mean(axis=0),
                  "wins", (old > new).sum(axis=0), "losses", (old < new).sum(axis=0))
    for i, label in enumerate(("interior", "contour", "background", "strong")):
        print(label, "pooled RGB/gradient", scores[:, i].mean(axis=(0, 1)).round(3))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    location = parser.add_mutually_exclusive_group(required=True)
    location.add_argument("--remote", action="store_true")
    location.add_argument("--artwork", action="store_true")
    location.add_argument("archive", nargs="?", type=Path)
    parser.add_argument("--held-out", action="store_true")
    args = parser.parse_args()
    if args.artwork:
        subprocess.run(["swift", "-O", "-"], input=swift_source() + "\n" + ARTWORK,
                       text=True, encoding="utf8", check=True, timeout=90)
        raise SystemExit(0)
    if args.remote:
        from remotezip import RemoteZip
        data = RemoteZip("https://data.vision.ee.ethz.ch/csergi/share/davis/DAVIS-2017-trainval-480p.zip", timeout=30)
    else:
        data = zipfile.ZipFile(args.archive)
    with data:
        scores = replay(samples(data, args.held_out))
        report(scores)
        if args.held_out:
            means = scores.mean(axis=(0, 1))
            assert np.all(means[:, 1] < means[:, 0])
