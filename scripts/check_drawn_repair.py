"""Replay the app's Ink Repair on occluded Quick Draw sketches.

Use python -B scripts/check_drawn_repair.py --remote [--held-out].
Only a short range of simplified vectors per class is streamed. No media files.
See https://github.com/googlecreativelab/quickdraw-dataset for attribution.
Requires OpenCV, NumPy, requests and Swift. --check uses the interim group.
"""
import argparse
import json
import os
from pathlib import Path
import subprocess
import tempfile
from urllib.parse import quote

import cv2
import numpy as np
import requests

ROOT = Path(__file__).resolve().parents[1]
DEVELOPMENT = ("airplane", "bicycle", "butterfly", "cactus", "fish", "guitar", "tree", "umbrella")
CHECK = ("apple", "bee", "bridge", "camera", "cat", "castle", "flower", "helicopter",
        "ladder", "lighthouse", "sailboat", "violin")
HELD = ("bird", "chair", "dog", "duck", "eye", "fan", "key", "leaf", "mountain", "piano", "scissors", "snail")
DRIVER = r"""
let width = 65
func bytes(_ line: String) -> [UInt8] {
    func d(_ x: UInt8) -> UInt8 { x < 58 ? x-48 : x-87 }
    let raw = Array(line.utf8)
    return (0..<(raw.count/2)).map { (d(raw[$0*2])<<4) | d(raw[$0*2+1]) }
}
while let line = readLine() {
    let known = bytes(line)
    let n = width*width
    precondition(known.count == n)
    var image = [UInt8](repeating: 255, count: n*4)
    for j in known.indices { for c in 0..<3 { image[j*4+c] = known[j] } }
    for radius in [4,7,10] {
        var mask = [UInt8](repeating:0,count:n), source = image
        var hidden = [Int]()
        for y in (32-radius)...(32+radius) {
            for x in (32-radius)...(32+radius) {
                let dx=x-32, dy=y-32
                if dx*dx+dy*dy > radius*radius { continue }
                let j=y*width+x
                mask[j]=255
                hidden.append(j)
                for c in 0..<4 { source[4*j+c]=0 }
            }
        }
        let baseline = ReferenceRepair.patch(source,mask:mask,width:width,height:width)!
        let result = InkRepair.patch(source,mask:mask,width:width,height:width)!
        var white = source
        for j in hidden { for c in 0..<4 { white[4*j+c] = 255 } }
        precondition(InkRepair.patch(white,mask:mask,width:width,height:width)! == result)
        for patch in [baseline, result] {
            for j in known.indices { precondition(patch[4*j+3] == mask[j]) }
            var tp = 0, fp = 0, missed = 0, error = 0
            for j in hidden {
                if known[j]<128 {
                    if patch[4*j]<128 { tp += 1 } else { missed += 1 }
                } else if patch[4*j]<128 { fp += 1 }
                error += abs(Int(patch[4*j])-Int(known[j]))
            }
            print(tp,fp,missed,error,hidden.count,patch == baseline ? 0 : 1)
        }
    }
}
"""


def probe(baseline):
    file = "App/Draw/InkRepair.swift"
    if baseline is not None:
        before = baseline.read_text(encoding="utf8")
    else:
        before = subprocess.check_output(["git", "show", f"5e61ec4:{file}"], cwd=ROOT, text=True)
    old = before.replace("InkRepair", "ReferenceRepair")
    current = (ROOT / file).read_text(encoding="utf8")
    source = old + "\n" + current + "\n" + DRIVER
    # No cancellation is requested during deterministic replay.
    return source.replace("Task.isCancelled", "false") if os.name == "nt" else source


def crops(session, word, count):
    url = "https://storage.googleapis.com/quickdraw_dataset/full/simplified/" + quote(word) + ".ndjson"
    with session.get(url, headers={"Range": "bytes=0-32767"}, stream=True, timeout=20) as response:
        response.raise_for_status()
        if response.status_code != 206:
            raise ValueError("The server did not return a byte range")
        lines = response.raw.read(32768).splitlines()[:-1]
    used = 0
    for line in lines:
        item = json.loads(line)
        if not item["recognized"]:
            continue
        seed = int(item["key_id"]) % (2**32)
        rng = np.random.default_rng(seed)
        image = np.full((320*4, 320*4), 255, np.uint8)
        pen = (5, 8, 11)[used % 3]
        for xs, ys in item["drawing"]:
            vertices = (np.array([xs, ys], np.int32).T + 32)*4+2
            cv2.polylines(image, [vertices], False, 0, pen, cv2.LINE_AA)
        gray = cv2.resize(image, (320,320), interpolation=cv2.INTER_AREA)
        points = np.argwhere(gray < 96)
        centers = []
        for index in rng.permutation(len(points)):
            y,x = map(int, points[index])
            if min(x,y) < 32 or max(x,y) >= 288 or any((x-a)**2+(y-b)**2 < 32**2 for a,b in centers):
                continue
            centers.append((x,y))
            if len(centers)==5:
                break
        if len(centers) != 5:
            continue
        for x,y in centers:
            yield gray[y-32:y+33,x-32:x+33]
        used += 1
        if used == count:
            return
    raise ValueError(f"Too few sketches in {word}")


def run(words, baseline):
    cv2.setNumThreads(1)
    cv2.ocl.setUseOpenCL(False)
    count = 6
    rows = []
    code = probe(baseline)
    with requests.Session() as session:
        for word in words:
            rows.extend(im.tobytes().hex() for im in crops(session, word, count))
            print(word,len(rows),flush=True)
    with tempfile.TemporaryDirectory(prefix="awi-drawn-") as root:
        path = Path(root) / "drawn.swift"
        path.write_text(code, encoding="utf8")
        out = subprocess.run(["swift", "-O", str(path)], input="\n".join(rows)+"\n",
                             text=True, stdout=subprocess.PIPE, timeout=180, check=True)
    stats = np.array([list(map(int, line.split())) for line in out.stdout.splitlines()])
    stats = stats.reshape(len(words), count, 5, 3, 2, 6)
    for j, label in enumerate(("9px", "15px", "21px", "pooled")):
        trials = stats[:,:, :, j:j+1] if j<3 else stats
        print(label)
        for m, method in enumerate(("baseline", "current")):
            v = trials[...,m,:]
            tp, fp, miss, err, total, changed = v.sum(axis=(0,1,2,3))
            paired = (v[...,3] - trials[...,0,3]).sum(axis=(1,2,3))
            print(method, "hits extra missed",tp,fp,miss,"F1",round(2*tp/(2*tp+fp+miss),5),
                  "MAE",round(err/total,3),"changed",changed,
                  "class wins/losses", (paired<0).sum(), (paired>0).sum())
    # Three overlaps on the same center are related. Pair by drawing, not pixel.
    error = stats[...,1,3] - stats[...,0,3]
    draw_mae = (error.sum(axis=(2,3)) / stats[...,0,4].sum(axis=(2,3))).ravel()
    print("drawing MAE wins/losses", (draw_mae < 0).sum(), (draw_mae > 0).sum())
    means = np.random.default_rng(15432).choice(draw_mae,(10000,len(draw_mae))).mean(axis=1)
    print("mean paired MAE difference", draw_mae.mean(), "95% bootstrap", np.percentile(means,[2.5,97.5]))
    for i, word in enumerate(words):
        counts = stats[i].sum(axis=(0,1,2))
        print(word, "delta hits,extra,missed,error",*(counts[1]-counts[0])[:4])


if __name__=="__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--remote",action="store_true",required=True)
    group = parser.add_mutually_exclusive_group()
    group.add_argument("--held-out", action="store_true")
    group.add_argument("--check", action="store_true", help="Use the intermediate comparison group")
    parser.add_argument("--baseline", type=Path, help="InkRepair.swift from 5e61ec4 for shallow checkouts")
    args = parser.parse_args()
    run(HELD if args.held_out else CHECK if args.check else DEVELOPMENT, args.baseline)
