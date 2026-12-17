"""Replay short losses of the tracker against DAVIS instance annotations.

Usage: python -B scripts/check_tracking_recovery.py --remote [--held-out]
Or pass a local DAVIS 2017 480p ZIP path. The tracker box is deliberately
stale. Labels are ground truth, not detections. No images are extracted.
"""
from io import BytesIO
from pathlib import Path
import subprocess
import sys
import tempfile
import zipfile

import numpy as np
from PIL import Image

DEVELOPMENT = ("bike-packing", "dogs-jump", "gold-fish", "india", "judo", "lab-coat",
               "loading", "pigs", "bmx-trees", "boat", "boxing-fisheye", "paragliding-launch")
HELD_OUT = ("breakdance-flare", "dogs-scale", "horsejump-high", "kite-walk", "mbike-trick",
            "miami-surf", "motocross-bumps", "schoolgirls", "scooter-black", "scooter-board",
            "skate-park", "surf")
DRIVER = r"""
func bytes(_ line: String) -> [UInt8] {
    func d(_ x:UInt8) -> UInt8 { x < 58 ? x-48 : x-87 }
    let raw = Array(line.utf8)
    return (0..<(raw.count/2)).map { (d(raw[$0*2])<<4) | d(raw[$0*2+1]) }
}
while let line = readLine() {
    let f = line.split(separator:" ").map { Int($0)! }
    let w = f[0], h = f[1]
    let prior = BoxedSubject.Prior(width:w, height:h, alpha:bytes(readLine()!))
    for _ in 0..<4 {
        let current = bytes(readLine()!)
        func picked(_ old:BoxedSubject.Prior?) -> Int {
            current.withUnsafeBufferPointer {
                BoxedSubject.select($0, width:w, height:h, stride:w, left:f[2], top:f[3],
                                    right:f[4], bottom:f[5], prior:old) ?? 0
            }
        }
        print(picked(nil), picked(prior))
    }
}
"""


def frame(archive, scene, index):
    with Image.open(BytesIO(archive.read(f"DAVIS/Annotations/480p/{scene}/{index:05d}.png"))) as im:
        labels = np.array(im.resize((im.width//3, im.height//3), Image.Resampling.NEAREST))
    labels[labels == 255] = 0
    return labels


def run(archive, scenes):
    rows, truth = [], []
    for scene in scenes:
        old = frame(archive, scene, 0)
        h, w = old.shape
        for index in (1, 4, 7):
            current = frame(archive, scene, index)
            for label in np.unique(old):
                if not label:
                    continue
                y, x = np.where(old == label)
                v, u = np.where(current == label)
                if min(x.size, u.size) < 32:
                    continue
                dx, dy = round(.1*np.ptp(x)), round(.1*np.ptp(y))
                bounds = (max(0, x.min()-dx), max(0, y.min()-dy), min(w, x.max()+1+dx), min(h, y.max()+1+dy))
                rows.append(" ".join(map(str, (w, h, *bounds))))
                rows.append(((old == label).astype(np.uint8)*255).tobytes().hex())
                # Remove either half behind an unlabelled obstruction. A
                # complete miss leaves only competing objects in the frame.
                left = current.copy()
                right = current.copy()
                absent = current.copy()
                midpoint = np.median(u)
                left[v[u < midpoint], u[u < midpoint]] = 0
                right[v[u > midpoint], u[u > midpoint]] = 0
                absent[v, u] = 0
                for labels in (current, left, right, absent):
                    rows.append(labels.tobytes().hex())
                truth.append(int(label))
    code = (Path(__file__).resolve().parents[1]/"App/Media/BoxedSubject.swift").read_text(encoding="utf8")
    if sys.platform == "win32":
        code = code.replace("Task.isCancelled", "false")
    with tempfile.TemporaryDirectory(prefix="awi-occlusion-") as folder:
        path = Path(folder)/"track.swift"
        path.write_text(code+"\n"+DRIVER, encoding="utf8")
        out = subprocess.run(["swift", "-O", str(path)], input="\n".join(rows)+"\n",
                             text=True, stdout=subprocess.PIPE, check=True, timeout=90)
    result = np.array([list(map(int, line.split())) for line in out.stdout.splitlines()]).reshape(len(truth), 4, 2)
    for name, labels in (("unoccluded", result[:, :1]), ("partial", result[:, 1:3]), ("absent", result[:, 3:])):
        good = labels == np.array(truth)[:, None, None]
        bad = (labels != 0) & ~good
        print(name, good[:, :, 0].size, "correct", good.sum(axis=(0, 1)), "wrong", bad.sum(axis=(0, 1)),
              "declined", (labels == 0).sum(axis=(0, 1)))
        print("formerly correct now wrong", (bad[:, :, 1] & good[:, :, 0]).sum(),
              "formerly correct now declined", ((labels[:, :, 1] == 0) & good[:, :, 0]).sum())
        if name == "partial":
            assert good[:, :, 1].sum() > good[:, :, 0].sum()
        assert bad[:, :, 1].sum() < bad[:, :, 0].sum()


if __name__ == "__main__":
    if sys.argv[1] == "--remote":
        from remotezip import RemoteZip
        data = RemoteZip("https://data.vision.ee.ethz.ch/csergi/share/davis/DAVIS-2017-trainval-480p.zip", timeout=30)
    else:
        data = zipfile.ZipFile(sys.argv[1])
    with data:
        run(data, HELD_OUT if "--held-out" in sys.argv else DEVELOPMENT)
