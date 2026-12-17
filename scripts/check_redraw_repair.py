"""Check real Swift repairs through a moving occlusion and narrow photo windows.

Run with python -B scripts/check_redraw_repair.py [--photos] [--baseline path/to/SmoothRepair.swift].
Without a snapshot, Smooth Repair is the comparison for Edge Repair. --photos
uses the same in-memory Alpha Matting source and terms as check_photo_repair.
"""
import argparse
import os
from pathlib import Path
import subprocess
import tempfile

import numpy as np

ROOT = Path(__file__).resolve().parents[1]
DRIVER = r"""
func parse(_ text: Substring) -> [UInt8] {
    let s = Array(text.utf8)
    func digit(_ x: UInt8) -> UInt8 { x < 58 ? x-48 : x-87 }
    return (0..<s.count/2).map { digit(s[2*$0])*16 + digit(s[2*$0+1]) }
}
let alphabet = Array("0123456789abcdef".utf8)
while let line = readLine() {
    let fields = line.split(separator: " ")
    let w = Int(fields[0])!, h = Int(fields[1])!, ink = fields[2] == "ink"
    let mask = parse(fields[3]), paint = parse(fields[4])
    let region = RepairRegion.enclosing(mask, width: w, height: h, mode: ink ? .ink : .edge)!
    let local = region.croppedMask(mask, stride: w)
    let rw = region.width, rh = region.height
    func address(_ j: Int) -> Int { (region.y+j/rw)*w + region.x+j%rw }
    var input = [UInt8](repeating: 0, count: rw*rh*4)
    for j in local.indices where local[j] == 0 {
        for c in 0..<3 { input[4*j+c] = paint[3*address(j)+c] }
        input[4*j+3] = 255
    }
    func solve(_ source: [UInt8], _ selection: [UInt8], _ old: Bool) -> [UInt8] {
        if ink { return InkRepair.patch(source, mask: selection, width: rw, height: rh)! }
        if old { return REFERENCE }
        return SmoothRepair.patch(source, mask: selection, width: rw, height: rh, followEdge: true)!
    }
    let patch = solve(input, local, false)
    var white = input, feather = local
    for j in local.indices where local[j] != 0 {
        for c in 0..<4 { white[4*j+c] = 255 }
        if j%3 != 0 { feather[j] = 97 }
    }
    precondition(solve(white, local, false) == patch)
    let soft = solve(input, feather, false)
    precondition(solve(white, feather, false) == soft)
    for j in local.indices {
        precondition(patch[4*j+3] == local[j] && soft[4*j+3] == feather[j])
        for k in 0..<3 {
            let a = patch[4*j+k], b = soft[4*j+k]
            precondition(a <= local[j] && b <= feather[j])
            precondition(abs(Int(b) - (Int(a)*Int(feather[j])+127)/255) <= 1)
        }
    }
    let pair = ink ? [patch] : [solve(input, local, true), patch]
    for result in pair {
        var out = [UInt8]()
        for j in local.indices where local[j] > 0 {
            for c in 0..<3 {
                let value = Int(result[4*j+c])
                out.append(alphabet[value/16]); out.append(alphabet[value%16])
            }
        }
        print(String(decoding: out, as: UTF8.self))
    }
}
"""


def source(baseline):
    path = ROOT / "App/Draw"
    code = "\n".join((path / f"{name}.swift").read_text(encoding="utf8")
                     for name in ("RepairRegion", "InkRepair", "SmoothRepair"))
    if baseline:
        code += "\n" + baseline.read_text(encoding="utf8").replace("SmoothRepair", "PreviousRepair")
    solver = "PreviousRepair" if baseline else "SmoothRepair"
    reference = f"{solver}.patch(source, mask: selection, width: rw, height: rh, followEdge: {str(bool(baseline)).lower()})!"
    code += "\n" + DRIVER.replace("REFERENCE", reference)
    return code.replace("Task.isCancelled", "false") if os.name == "nt" else code


def artwork():
    y, x = np.mgrid[-19:20, -19:20]
    flat = np.broadcast_to([220, 60, 90], (*x.shape, 3)).astype(np.uint8)
    plane = np.stack([114+2*x, 126-3*y, 100+x+y], axis=2).astype(np.uint8)
    for half in (2, 3, 4):
        for rounded in (False, True):
            for u, v in ((x, y), (y, x)):
                for offset in (-3, 0, 3):
                    # A forearm-shaped selection in three positions over a fixed cel.
                    mask = (abs(u-offset) <= half) & (abs(v) <= 11)
                    if rounded:
                        mask &= (u-offset)**2 + np.maximum(0, abs(v)-11+half)**2 <= half**2
                    yield "flat", flat, mask
                    yield "plane", plane, mask
                    for slope in (0, -.46, .24, .73):
                        for shift in (-2.25, .5):
                            coverage = np.clip(v-u*slope-shift+.5, 0, 1)
                            art = np.array([29, 54, 96]) + coverage[:, :, None]*[195, 95, 4]
                            yield "sleeve", art.round().astype(np.uint8), mask

    # Original eye study with two curved lids, iris and thin eyebrow.
    y, x = np.mgrid[-44:45, -44:45]
    top, bottom = -.016*(26**2-x*x), .011*(26**2-x*x)
    arcs = np.minimum(abs(y-top)-.6, abs(y-bottom)-.3)
    rim = abs(np.hypot(x-2, y+2)-7)-.35
    brow = abs(y+18-.01*x*x)-.45
    ink = np.minimum(np.where(abs(x) <= 26, arcs, 50), np.where(abs(x) <= 20, brow, 50))
    ink = np.minimum(np.minimum(ink, rim), np.hypot(x-2, y+2)-3)
    image = np.repeat((np.clip(ink+.5, 0, 1)*255).round().astype(np.uint8)[:, :, None], 3, axis=2)
    for cx, cy in ((-12,-8), (11,-9), (4,7), (-7,-18), (0,-9), (24,-1)):
        for r in (3, 5, 8):
            yield "ink", image, (x-cx)**2+(y-cy)**2 <= r*r


def photos():
    import cv2
    from check_soft_mattes import archive, decode
    cv2.setNumThreads(1)
    cv2.ocl.setUseOpenCL(False)
    y, x = np.mgrid[-19:20, -19:20]
    with archive("input") as bundle:
        for name in sorted(n for n in bundle.namelist() if n.endswith(".png") and "/" not in n):
            rgb = decode(bundle, name, cv2.IMREAD_COLOR).astype(np.uint8)[:, :, ::-1]
            gray = cv2.cvtColor(rgb, cv2.COLOR_RGB2GRAY).astype(np.float32)
            field = cv2.GaussianBlur(gray, (13, 13), 2.5)
            for dx, dy, u, v in ((0, 1, x, y), (1, 0, y, x)):
                score = abs(cv2.Sobel(field, -1, dx, dy))[24:-24, 24:-24]
                j, i = np.unravel_index(score.argmax(), score.shape)
                for label, row, col in (("detail", j+24, i+24), ("fixed", len(rgb)//3, rgb.shape[1]//3)):
                    patch = rgb[row-19:row+20, col-19:col+20].copy()
                    for half in (2, 4):
                        yield label, patch, (abs(u) <= half) & (abs(v) <= 11)


def measure(rgb, mask, prediction):
    error = np.zeros_like(rgb, dtype=np.float32)
    error[mask] = prediction.astype(np.float32)-rgb[mask]
    seams = []
    for axis in (0, 1):
        touches = np.diff(mask.astype(int), axis=axis) != 0
        seams.append(np.abs(np.diff(error, axis=axis)[touches]))
    return np.array([abs(error[mask]).mean(), np.concatenate(seams).mean()])


def run(baseline, with_photos):
    cases = list(artwork())
    if with_photos:
        cases.extend(photos())
    rows = [f"{m.shape[1]} {m.shape[0]} {tag} {(m.astype(np.uint8)*255).tobytes().hex()} {np.where(m[:, :, None], np.uint8(0), rgb).tobytes().hex()}"
            for tag, rgb, m in cases]
    with tempfile.TemporaryDirectory(prefix="awi-redraw-") as folder:
        probe = Path(folder)/"probe.swift"
        probe.write_text(source(baseline), encoding="utf8")
        result = subprocess.run(["swift", "-O", str(probe)], input="\n".join(rows)+"\n", text=True,
                                stdout=subprocess.PIPE, check=True, timeout=120)
    lines = iter(result.stdout.splitlines())
    scores, counts = {}, np.zeros(3, dtype=int)
    previous, drift = {}, []
    for tag, rgb, mask in cases:
        def take():
            return np.frombuffer(bytes.fromhex(next(lines)), np.uint8).reshape(-1, 3)
        if tag == "ink":
            a, b = rgb[mask][:, 0] < 128, take()[:, 0] < 128
            counts += [(a & b).sum(), (~a & b).sum(), (a & ~b).sum()]
            continue
        old, new = take(), take()
        if tag in ("flat", "plane"):
            assert np.array_equal(new, rgb[mask])
        if tag == "sleeve":
            # Compare the same paint in overlapping parts of successive poses.
            key = rgb.tobytes()
            restored = []
            for patch in (old, new):
                frame = rgb.copy()
                frame[mask] = patch
                restored.append(frame)
            pose = 1
            if key in previous:
                pose, prev_mask, prev = previous[key]
                pose += 1
                shared = prev_mask & mask
                if shared.any():
                    drift.append([abs(a[shared].astype(int)-b[shared]).mean() for a, b in zip(prev, restored)])
            if pose == 3:
                del previous[key]
            else:
                previous[key] = pose, mask, restored
        scores.setdefault(tag, []).append([measure(rgb, mask, old), measure(rgb, mask, new)])
    assert next(lines, None) is None
    print("Comparison:", "snapshot" if baseline else "Smooth Repair", "vs Edge Repair")
    for tag, pairs in scores.items():
        pairs = np.asarray(pairs)
        older, newer = pairs.mean(axis=0)
        d = pairs[:, 1, 0]-pairs[:, 0, 0]
        print(tag, len(pairs), "RGB / seam MAE", older.round(3), newer.round(3),
              "wins / ties / losses", (d<0).sum(), (d==0).sum(), (d>0).sum())
        if tag == "sleeve":
            assert newer[0] < 12 and newer[1] < 8
        if tag in ("detail", "fixed") and baseline:
            assert (newer <= older).all()
    assert not previous and len(drift) == 192
    print("overlap drift", len(drift), np.mean(drift, axis=0).round(3))
    tp, fp, fn = counts
    assert 2*tp/(2*tp+fp+fn) >= .5
    print("eye: hits / extra / missed", counts, "F1", round(2*tp/(2*tp+fp+fn), 4))
    print(len(cases), "window, hidden-pixel and premultiplied-alpha checks passed")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--baseline", type=Path)
    parser.add_argument("--photos", action="store_true")
    args = parser.parse_args()
    run(args.baseline, args.photos)
