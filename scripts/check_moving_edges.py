"""Compare Auto Box motion cleanup with the version at bb355f1.

Usage: python -B scripts/check_moving_edges.py --remote [--held-out]
A local DAVIS-2017-trainval-480p.zip can replace --remote. A shallow checkout
can supply --baseline PATH to the earlier CutoutBake.swift. The labels come
from real video. Coverage and edge corruption are simulated, not Vision output.
"""
import argparse
from io import BytesIO
from pathlib import Path
import subprocess
import tempfile
import zipfile

import numpy as np
from PIL import Image

ROOT = Path(__file__).resolve().parents[1]
SOURCE = "App/Media/CutoutBake.swift"
BASE = "bb355f13c03cced640b333920116a7c015585376"
DEVELOPMENT = ("bear", "bmx-bumps", "dance-jump", "dog-agility", "flamingo", "kid-football",
               "lady-running", "mallard-fly")
HELD_OUT = ("cat-girl", "color-run", "dance-twirl", "dog-gooses", "goat", "horsejump-low",
            "lindy-hop", "longboard")
CONDITIONS = ("binary", "binary flips", "coverage", "coverage jitter", "edge flips", "edge jitter")

DRIVER = r"""
func decode(_ line: String) -> [UInt8] {
    func digit(_ x: UInt8) -> UInt8 { x <= 57 ? x - 48 : x - 87 }
    let text = Array(line.utf8)
    return (0..<(text.count/2)).map { (digit(text[$0*2]) << 4) | digit(text[$0*2+1]) }
}
let dims = readLine()!.split(separator: " ").map { Int($0)! }
func frame() -> MatteFrame { .init(width: dims[0], height: dims[1], bytes: decode(readLine()!)) }
let valid = (0..<5).map { _ in frame().bytes }
let samples = (0..<6).map { _ in (0..<5).map { _ in frame() } }
for (condition, series) in samples.enumerated() {
    let clean = [0, 0, 2, 2, 0, 2][condition]
    var n = 0, prev = 0, next = 0, recovered = 0, damaged = 0, oldWrong = 0, newWrong = 0
    for f in 1...3 {
        let truth = samples[clean][f]
        let old = Previous.median(series[f-1], series[f], series[f+1])
        let now = Current.median(series[f-1], series[f], series[f+1])
        for i in truth.bytes.indices where valid[f-1][i] & valid[f][i] & valid[f+1][i] != 0 {
            let t = Int(truth.bytes[i]), x = Int(old.bytes[i]), y = Int(now.bytes[i])
            n += 1
            prev += abs(x-t)
            next += abs(y-t)
            if abs(x-t) > abs(y-t) { recovered += 1 }
            if abs(x-t) < abs(y-t) { damaged += 1 }
            if (x >= 128) != (t >= 128) { oldWrong += 1 }
            if (y >= 128) != (t >= 128) { newWrong += 1 }
        }
    }
    print(n, prev, next, recovered, damaged, oldWrong, newWrong)
}
"""


def swift_source(baseline):
    def method(code):
        return code[code.index("    static func median("):code.index("    /// Emit both endpoints")]

    app = (ROOT / SOURCE).read_text(encoding="utf8")
    old = baseline.read_text(encoding="utf8") if baseline else subprocess.check_output(
        ["git", "show", f"{BASE}:{SOURCE}"], cwd=ROOT, encoding="utf8")
    preamble = app[app.index("struct MatteFrame:"):app.index("    /// Keep =")]
    return (preamble + "}\nenum Previous {\n" + method(old) + "}\nenum Current {\n" +
            method(app) + "}\n" + DRIVER)


def records(archive, scene, start, rng):
    valid, clean = [], []
    for f in range(start, start+5):
        name = f"DAVIS/Annotations/480p/{scene}/{f:05d}.png"
        with Image.open(BytesIO(archive.read(name))) as image:
            h, w = image.height // 2, image.width // 2
            labels = np.asarray(image)[:h*2, :w*2]
        if f == start:
            counts = np.bincount(labels.ravel(), minlength=256)[1:255]
            assert counts.max() > 0
            target = counts.argmax() + 1
        valid.append((labels != 255).reshape(h, 2, w, 2).all(axis=(1, 3)).astype(np.uint8))
        area = (labels == target).reshape(h, 2, w, 2).sum(axis=(1, 3))
        clean.append((area * 63.75).round().astype(np.uint8))

    soft = np.array(clean)
    binary = (soft >= 128).astype(np.uint8) * 255
    flips = rng.random(soft.shape) < .004
    noisy = np.where(flips, 255-binary, binary)
    jitter = rng.integers(-15, 16, soft.shape, dtype=np.int16)
    feathered = np.clip(np.where(flips, 255-soft, soft) + jitter, 0, 255).astype(np.uint8)
    boundary = np.zeros_like(binary, dtype=bool)
    extended = np.pad(binary, ((0, 0), (1, 1), (1, 1)), mode="edge")
    for dy in range(3):
        for dx in range(3):
            boundary |= extended[:, dy:dy+h, dx:dx+w] != binary
    noisy_edge = np.where(boundary & (rng.random(soft.shape) < .12), 255-binary, binary)
    variation = rng.integers(-56, 57, soft.shape, dtype=np.int16)
    soft_edge = np.clip(soft + variation * boundary, 0, 255).astype(np.uint8)

    batch = bytearray(f"{w} {h}\n".encode())
    for series in (valid, binary, noisy, soft, feathered, noisy_edge, soft_edge):
        for arr in series:
            batch.extend(arr.tobytes().hex().encode() + b"\n")
    return batch


def run(archive, held_out, baseline):
    scenes, start = (HELD_OUT, 17) if held_out else (DEVELOPMENT, 10)
    rng = np.random.default_rng(50931)
    total = np.zeros((len(CONDITIONS), 7), dtype=np.int64)
    with tempfile.TemporaryDirectory(prefix="awi-motion-edges-") as tmp:
        script = Path(tmp) / "test.swift"
        script.write_text(swift_source(baseline), encoding="utf8")
        for scene in scenes:
            out = subprocess.run(["swift", "-O", str(script)], input=records(archive, scene, start, rng),
                                 stdout=subprocess.PIPE, timeout=90, check=True)
            scores = np.array([list(map(int, line.split())) for line in out.stdout.splitlines()])
            assert scores.shape == total.shape
            total += scores
            print(scene, "alpha error reduction", (scores[:, 1]-scores[:, 2]).tolist(), flush=True)
    print("valid, old error, new error, improved, worsened, old threshold errors, new threshold errors")
    for condition, row in zip(CONDITIONS, total):
        print(condition, row.tolist())
    assert np.all(total[:, 2] < total[:, 1])
    assert np.all(total[:, 6] <= total[:, 5])


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    location = parser.add_mutually_exclusive_group(required=True)
    location.add_argument("--remote", action="store_true")
    location.add_argument("archive", nargs="?", type=Path)
    parser.add_argument("--held-out", action="store_true")
    parser.add_argument("--baseline", type=Path)
    args = parser.parse_args()
    if args.remote:
        from remotezip import RemoteZip
        data = RemoteZip("https://data.vision.ee.ethz.ch/csergi/share/davis/DAVIS-2017-trainval-480p.zip", timeout=30)
    else:
        data = zipfile.ZipFile(args.archive)
    with data:
        run(data, args.held_out, args.baseline)
