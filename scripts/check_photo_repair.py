"""Replay Swift repair on unseen pixels in the 27 Alpha Matting photographs.

python -B scripts/check_photo_repair.py
python -B scripts/check_photo_repair.py --davis
See check_soft_mattes.py for source, attribution and terms. No fitting or
model downloads. Pixel and first-difference error both use RGB byte units.
"""
import argparse
import os
from pathlib import Path
import subprocess
import tempfile

import cv2
import numpy as np

from check_soft_mattes import archive, decode

cv2.setNumThreads(1)
ROOT = Path(__file__).resolve().parents[1]
GAPS = (9, 21, 33)
DRIVER = r"""
func digit(_ x:UInt8) -> UInt8 { x < 58 ? x-48 : x-87 }
let hex = Array("0123456789abcdef".utf8)
while let line = readLine() {
    let bytes = Array(line.utf8)
    let w = 96
    var image = [UInt8](repeating: 255, count: w*w*4)
    for i in 0..<(w*w) { for c in 0..<3 {
        let p = i*6 + c*2
        image[4*i+c] = digit(bytes[p])*16 + digit(bytes[p+1])
    } }
    for gap in [9,21,33] {
        var selection = [UInt8](repeating: 0, count: w*w)
        var input = image
        for i in selection.indices where abs(i%w-48) <= gap/2 && abs(i/w-48) <= gap/2 {
            selection[i] = 255
            for c in 0..<4 { input[4*i+c] = 0 }
        }
        let ink = InkRepair.patch(input, mask: selection, width: w, height: w)!
        let texture = TextureRepair.patch(input, mask: selection, width: w, height: w)!
        let smooth = SmoothRepair.patch(input, mask: selection, width: w, height: w)!
        for result in [ink,texture,smooth] {
            var pixels = [UInt8]()
            for i in selection.indices {
                precondition(result[4*i+3] == selection[i])
                if selection[i] == 0 { continue }
                for c in 0..<3 {
                    let b = Int(result[4*i+c])
                    pixels.append(hex[b/16]); pixels.append(hex[b%16])
                }
            }
            print(String(decoding: pixels, as: UTF8.self))
        }
    }
}
"""


def pairs(davis):
    if davis:
        from io import BytesIO
        from PIL import Image
        from remotezip import RemoteZip
        from train_prompt_ranker import REFINEMENT
        with RemoteZip("https://data.vision.ee.ethz.ch/csergi/share/davis/DAVIS-2017-trainval-480p.zip", timeout=30) as data:
            for scene in REFINEMENT[::2]:
                stem = f"480p/{scene}/00012"
                with Image.open(BytesIO(data.read("DAVIS/Annotations/" + stem + ".png"))) as frame:
                    labels = np.array(frame)
                with Image.open(BytesIO(data.read("DAVIS/JPEGImages/" + stem + ".jpg"))) as frame:
                    rgb = np.array(frame.convert("RGB"))
                yield rgb, (labels > 0) & (labels < 255)
        return
    with archive("input") as photos, archive("gt") as masks:
        names = sorted(n for n in masks.namelist() if n.endswith(".png") and "/" not in n)
        assert len(names) == 27
        for name in names:
            image = decode(photos, name, cv2.IMREAD_COLOR).astype(np.uint8)[:, :, ::-1]
            truth = decode(masks, name, cv2.IMREAD_GRAYSCALE) >= 128
            yield image, truth


def crops(davis):
    for image, truth in pairs(davis):
        # One interior, one edge, and one background hole. Keep the full
        # 96px square of original pixels around each center.
        foreground = cv2.distanceTransform(truth.astype(np.uint8), cv2.DIST_L2, 5)
        background = cv2.distanceTransform((~truth).astype(np.uint8), cv2.DIST_L2, 5)
        y, x = np.ogrid[:truth.shape[0], :truth.shape[1]]
        center = (y-truth.shape[0]//2)**2 + (x-truth.shape[1]//2)**2
        edge = np.where(foreground == 1, -center, -np.inf)
        for score in (foreground, edge, background):
            region = score[48:-47, 48:-47]
            assert np.isfinite(region.max())
            v, u = np.unravel_index(region.argmax(), region.shape)
            yield image[v:v+96, u:u+96].copy()


def replay(samples):
    swift = "\n".join((ROOT / f"App/Draw/{name}Repair.swift").read_text(encoding="utf8")
                      for name in ("Ink", "Texture", "Smooth"))
    if os.name == "nt":
        swift = swift.replace("Task.isCancelled", "false")
    with tempfile.TemporaryDirectory(prefix="awi-photo-") as tmp:
        code = Path(tmp)/"probe.swift"
        code.write_text(swift + "\n" + DRIVER, encoding="utf8")
        rows = "".join(s.tobytes().hex() + "\n" for s in samples)
        out = subprocess.run(["swift", "-O", str(code)], input=rows, text=True, stdout=subprocess.PIPE,
                             timeout=180, check=True)
    return iter(out.stdout.splitlines())


def harmonic(image):
    # Discrete Laplace interpolation, initialized only from the visible rim.
    a = image.astype(np.float32)
    rim = np.concatenate((a[0], a[-1], a[1:-1, 0], a[1:-1, -1]))
    a[1:-1, 1:-1] = rim.mean(axis=0)
    for _ in range(6*len(a)):
        a[1:-1, 1:-1] = .25 * (a[:-2, 1:-1] + a[2:, 1:-1] + a[1:-1, :-2] + a[1:-1, 2:])
    return a[1:-1, 1:-1].round()


def metrics(truth, patch):
    # Include the seam across the boundary. Restrict comparisons to edges
    # with at least one hidden pixel so known paper cannot dilute the score.
    error = np.zeros(truth.shape, dtype=np.float32)
    error[1:-1, 1:-1] = patch.astype(np.float32)-truth[1:-1, 1:-1]
    dx = np.diff(error[1:-1], axis=1)
    dy = np.diff(error[:, 1:-1], axis=0)
    return [np.abs(error[1:-1, 1:-1]).mean(), .5*(np.abs(dx).mean()+np.abs(dy).mean())]


def run(davis):
    samples = list(crops(davis))
    lines = replay(samples)
    results = {gap: [] for gap in GAPS}
    for crop in samples:
        for gap in GAPS:
            k = gap//2 + 1
            truth = crop[48-k:49+k, 48-k:49+k]
            hidden = np.zeros(crop.shape[:2], np.uint8)
            hidden[49-k:48+k, 49-k:48+k] = 255
            source = crop.copy()
            source[hidden > 0] = 0
            patches = [np.frombuffer(bytes.fromhex(next(lines)), np.uint8).reshape(gap, gap, 3) for _ in range(3)]
            patches.append(harmonic(source[48-k:49+k, 48-k:49+k]))
            patches.append(cv2.inpaint(source, hidden, 3, cv2.INPAINT_TELEA)[49-k:48+k, 49-k:48+k])
            results[gap].append([metrics(truth, p) for p in patches])
    assert next(lines, None) is None
    for gap, rows in results.items():
        data = np.asarray(rows)
        print(gap, len(rows), "RGB and gradient MAE")
        for name, scores in zip(("Ink", "Texture", "Smooth", "Jacobi", "Telea"), data.transpose(1, 0, 2)):
            print(name, scores.mean(axis=0), "wins vs ink", (scores < data[:, 0]).sum(axis=0),
                  "interior, contour, background", scores.reshape(-1, 3, 2).mean(axis=0).astype(float).round(3).tolist())


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--davis", action="store_true")
    run(parser.parse_args().davis)
