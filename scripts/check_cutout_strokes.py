"""Replay multi-color smart correction strokes on unseen DIS5K test photos.

Run python -B scripts/check_cutout_strokes.py --remote [--held-out]
Requires Python, requests, Pillow, OpenCV, NumPy and the Swift interpreter.
The public dataset service returns JPEG previews for both images and labels.
Data stays in memory and progress identifies the selected photo in each stratum.
"""
import argparse
from io import BytesIO
import subprocess
import tempfile
from pathlib import Path

import cv2
import numpy as np
from PIL import Image
import requests

from check_smart_strokes import PREFIX, ROOT, CHECK

REVISION = "3c632dedee16afc4f9c3285d12f7413f616cecfe"
WIDTH = 65
DRIVER = CHECK[:CHECK.index("while let kind")] + """
let w = 65
while let line = readLine() {
    let args = line.split(separator: " ").map { Double($0)! }
    let subtract = args[0] == 1
    var points = [Vec2]()
    for j in stride(from: 2, to: args.count, by: 2) {
        points.append(Vec2(args[j]/Double(w), args[j+1]/Double(w)))
    }
    let source = bytes(readLine()!), truth = bytes(readLine()!), initial = bytes(readLine()!)
    for limit in [-1, 0, 90, 65] {
        CutoutEngine.limit = limit
        let st = CutoutStroke(points: points, radius: args[1]/Double(w), subtract: subtract,
                              smart: limit >= 0, localReach: true)
        var mask = initial
        CutoutEngine.applyCorrections([st], source: source, into: &mask, w: w, h: w)
        var fixed = 0, harmed = 0
        for i in truth.indices {
            precondition(subtract ? mask[i] <= initial[i] : mask[i] >= initial[i])
            if truth[i] == 127 || (mask[i] >= 128) == (initial[i] >= 128) { continue }
            if (mask[i] >= 128) == (truth[i] > 0) { fixed += 1 } else { harmed += 1 }
        }
        print(fixed, harmed)
    }
}
"""


def swift_source():
    src = (ROOT / "App/Media/VisionTools.swift").read_text(encoding="utf8")
    code = PREFIX + src[src.index("struct CutoutStroke:"):src.index("struct CutoutSettings:")]
    brush = src[src.index("    static func applyCorrections("):src.index("    /// One-channel matte")]
    # Insert a research-only neighbor check into a temporary copy. Limit 0
    # takes the default branch on every step. Never mark a rejected neighbor
    # visited, as a different adjacent pixel might legitimately reach it.
    assert brush.count("func enqueue(_ x: Int, _ y: Int)") == 1
    assert brush.count("mask[local] = 1") == 1
    brush = brush.replace("func enqueue(_ x: Int, _ y: Int)", "func enqueue(_ x: Int, _ y: Int, _ prev: Int? = nil)")
    brush = brush.replace("mask[local] = 1", """
                if limit > 0, let prev {
                    let a = prev * 4, b = (y * w + x) * 4
                    var jump = 0
                    for c in 0..<3 { jump += abs(Int(px[a+c]) - Int(px[b+c])) }
                    if jump > limit { return }
                }
                mask[local] = 1""")
    for pair in ("x + 1, y", "x - 1, y", "x, y + 1", "x, y - 1"):
        assert brush.count(f"enqueue({pair})") == 1
        brush = brush.replace(f"enqueue({pair})", f"enqueue({pair}, i)")
    return code + "enum CutoutEngine {\nstatic var limit = 0\n" + brush + "\n}\n" + DRIVER


def photo(session, split, offset):
    config = {"dataset": "nobg/DIS5K", "config": "default", "split": split, "offset": offset, "length": 25}
    response = session.get("https://datasets-server.huggingface.co/rows", params=config, timeout=25)
    response.raise_for_status()
    for record in response.json()["rows"]:
        row = record["row"]
        image = row["image"]
        if image["width"] * image["height"] > 3200000 or min(image["width"], image["height"]) < 200:
            continue
        arrays = []
        for key, mode in (("image", "RGB"), ("label", "L")):
            src = row[key]["src"]
            assert REVISION in src and src.startswith("https://datasets-server.huggingface.co/cached-assets/")
            with session.get(src, stream=True, timeout=25) as r:
                r.raise_for_status()
                data = r.raw.read(2500001)
                if len(data) > 2500000:
                    break
            with Image.open(BytesIO(data)) as im:
                assert im.size == (image["width"], image["height"])
                arrays.append(np.asarray(im.convert(mode)))
        if len(arrays) == 2:
            print(split, record["row_idx"], row["image_name"], flush=True)
            return arrays
    print("No eligible photo", split, offset, flush=True)
    return None, None


def windows(rgb, label, seed):
    rng = np.random.default_rng(seed)
    scale = min(1, 512 / max(label.shape))
    shape = tuple(round(d * scale) for d in label.shape[::-1])
    pixels = cv2.cvtColor(cv2.resize(rgb, shape, interpolation=cv2.INTER_AREA), cv2.COLOR_RGB2RGBA)
    alpha = cv2.resize(label, shape, interpolation=cv2.INTER_AREA)
    truth = np.where(alpha >= 128, 255, 0).astype("uint8")
    # Ignore ambiguous downsampled values at JPEG label boundaries.
    target = truth.copy()
    target[(alpha > 95) & (alpha < 160)] = 127
    for subtract in (0, 1):
        op = cv2.dilate if subtract else cv2.erode
        initial = op(truth, cv2.getStructuringElement(cv2.MORPH_ELLIPSE, (19, 19)))
        # Trace slightly inside the error band, then jitter the actual taps.
        track = op(truth, cv2.getStructuringElement(cv2.MORPH_ELLIPSE, (7, 7)))
        contours = cv2.findContours(track, cv2.RETR_LIST, cv2.CHAIN_APPROX_NONE)[0]
        candidates = []
        for contour in contours:
            pts = contour[:, 0]
            if len(pts) < 40:
                continue
            for j in range(0, len(pts), 10):
                x, y = pts[j].astype(int)
                if x < 32 or y < 32 or x+32 >= shape[0] or y+32 >= shape[1]:
                    continue
                path = pts[(j + np.arange(-12, 13, 4)) % len(pts)]
                changed = (truth != initial)[path[:, 1], path[:, 0]]
                if changed.sum() < 6 or np.linalg.norm(path[-1]-path[0]) < 12:
                    continue
                candidates.append((x, y, path))
        for k, n in enumerate(rng.permutation(len(candidates))[:8]):
            x, y, path = candidates[n]
            points = path - [x, y] + 32.5 + rng.normal(0, 0.8, path.shape)
            args = " ".join(str(v) for v in [subtract, 4+2*(k%2), *points.ravel()])
            row = bytearray((args + "\n").encode())
            for plane in (pixels, target, initial):
                patch = plane[y-32:y+33, x-32:x+33]
                assert patch.shape[:2] == (WIDTH, WIDTH)
                row.extend(patch.tobytes().hex().encode() + b"\n")
            yield subtract, row


def run(held):
    cv2.setNumThreads(1)
    cv2.ocl.setUseOpenCL(False)
    payload = bytearray()
    groups = []
    with requests.Session() as session:
        for group in range(1, 5):
            for offset in ((90, 190, 385, 475) if held else (30, 275)):
                photo_id = group * 1000 + offset
                rgb, label = photo(session, "DIS_TE" + str(group), offset)
                if rgb is None:
                    continue
                for subtract, row in windows(rgb, label, photo_id):
                    payload.extend(row)
                    groups.append((photo_id, subtract))
                del rgb, label
    if not groups or len(set(kind for _, kind in groups)) != 2:
        raise ValueError("Both Keep and Remove need at least one eligible stroke.")
    with tempfile.TemporaryDirectory(prefix="awi-strokes-") as folder:
        path = Path(folder) / "brush.swift"
        path.write_text(swift_source(), encoding="utf8")
        result = subprocess.run(["swift", "-O", str(path)], input=payload, stdout=subprocess.PIPE, check=True, timeout=120)
    stats = np.array([list(map(int, line.split())) for line in result.stdout.splitlines()]).reshape(len(groups), 4, 2)
    photos, subtract = np.array(groups).T
    for label, mask in [("Keep", subtract == 0), ("Remove", subtract == 1), ("Both", subtract >= 0)]:
        print(label, mask.sum(), "strokes in", len(set(photos[mask])), "photos")
        ids = np.unique(photos[mask])
        for i, name in enumerate(("Manual", "Smart", "Gate90", "Gate65")):
            totals = stats[mask, i].sum(axis=0)
            gain = stats[:, i, 0] - stats[:, i, 1] - stats[:, 1, 0] + stats[:, 1, 1]
            per_image = np.array([gain[mask & (photos == j)].sum() for j in ids])
            print(name, "fixed harmed", *totals, "net", totals[0]-totals[1], "wins losses",
                  (per_image > 0).sum(), (per_image < 0).sum(), "worst", per_image.min())
            # The pilot favored this one candidate on Keep only. Bootstrap
            # paired photograph totals, since strokes on one image overlap.
            if i == 3 and label == "Keep":
                rng = np.random.default_rng(51246)
                means = rng.choice(per_image, (10000, len(ids)), replace=True).mean(axis=1)
                print("Gate65 Keep paired net", per_image.tolist(), "95% photo bootstrap interval",
                      np.percentile(means, [2.5, 97.5]))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--remote", action="store_true", required=True)
    parser.add_argument("--held-out", action="store_true")
    run(parser.parse_args().held_out)
