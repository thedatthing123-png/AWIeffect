"""Replay PartTracker's shape and scene checks on a handful of DAVIS frames.

python -B scripts/check_part_tracking.py --remote [--stress | --held-out | --challenge]
A local DAVIS-2017-trainval-480p.zip path can replace --remote.
Requires Pillow, NumPy and Swift. Remote reads also require remotezip.
No media is extracted. This evaluates gates, not Vision or the SAM model.
"""
import argparse
from io import BytesIO
from pathlib import Path
import subprocess
import tempfile
import zipfile

import numpy as np
from PIL import Image

URL = "https://data.vision.ee.ethz.ch/csergi/share/davis/DAVIS-2017-trainval-480p.zip"
DEVELOPMENT = ("blackswan", "car-roundabout", "camel", "dance-twirl", "drift-straight", "parkour")
STRESS = ("cows", "dog", "drift-chicane", "elephant", "libby", "motocross-jump", "paragliding", "soapbox")
HELD_OUT = ("breakdance", "car-shadow", "kite-surf", "gold-fish", "bmx-trees", "tennis", "loading", "kite-walk")
CHALLENGE = ("bus", "lucia", "judo", "motocross-bumps", "train", "scooter-black")
TIMES = (14, 15, 18, 22)

DRIVER = r"""
func decode(_ line: String) -> [UInt8] {
    func digit(_ u: UInt8) -> UInt8 { u <= 57 ? u - 48 : u - 87 }
    let chars = Array(line.utf8)
    return (0..<(chars.count / 2)).map { digit(chars[2*$0]) << 4 | digit(chars[2*$0 + 1]) }
}
struct Sample {
    let clip: Int
    let shot: Gate.Shot
    let obstructed: Gate.Shot
    let mask: IndexSet
    let look: PartAppearance?
}
var samples = [Sample]()
while let line = readLine() {
    let rgba = decode(readLine()!)
    let obstructed = decode(readLine()!)
    let mask = decode(readLine()!)
    let crop = decode(readLine()!)
    let shape = IndexSet(mask.indices.filter { mask[$0] != 0 })
    let look = PartAppearance(rgba: crop) { x,y in
        let u = (2*x+1)*48/64, v = 2*y+1, i = v*48+u
        return u > 0 && u < 47 && v < 47 && mask[i] != 0 && mask[i-1] != 0 &&
            mask[i+1] != 0 && mask[i-48] != 0 && mask[i+48] != 0
    }
    samples.append(.init(clip: Int(line)!, shot: Gate.Shot(rgba: rgba),
                         obstructed: Gate.Shot(rgba: obstructed), mask: shape, look: look))
}
for i in samples.indices {
    for j in samples.indices where i != j {
        let old = samples[i], new = samples[j]
        let kind = old.clip == new.clip ? "motion" : "cut"
        func score(_ kind: String, _ mask: IndexSet, _ shot: Gate.Shot) {
            let shape = Gate.agrees(mask, with: old.mask, seed: old.mask)
            let scene = !shot.isCut(from: old.shot)
            let identity = new.look?.conflicts(last: old.look, anchor: old.look) != true
            print(kind, shape ? 1 : 0, scene ? 1 : 0, identity ? 1 : 0)
        }
        score(kind, new.mask, new.shot)
        if old.clip == new.clip {
            score("obstruction", IndexSet(new.mask.filter { $0 % 48 >= 16 }), new.obstructed)
            score("gone", [], new.shot)
        }
    }
}
"""


def samples(archive, scenes):
    for clip, scene in enumerate(scenes):
        print("reading", scene, flush=True)
        label = None
        for frame in TIMES:
            with Image.open(BytesIO(archive.read(f"DAVIS/Annotations/480p/{scene}/{frame:05d}.png"))) as im:
                labels = np.array(im)
            labels[labels == 255] = 0
            if label is None:
                counts = np.bincount(labels.ravel(), minlength=2)
                label = 1 + counts[1:].argmax()
            y, x = np.where(labels == label)
            if len(x) < 32:
                continue
            # Ideal moving box. Sample the same 48 x 48 center grid as PartTracker.
            centers = (np.arange(48) + 0.5) / 48
            rows = (y.min() + centers * (np.ptp(y) + 1)).astype(int)
            cols = (x.min() + centers * (np.ptp(x) + 1)).astype(int)
            mask = labels[np.ix_(rows, cols)] == label
            with Image.open(BytesIO(archive.read(f"DAVIS/JPEGImages/480p/{scene}/{frame:05d}.jpg"))) as im:
                image = im.convert("RGBA")
                rgba = image.resize((32, 24), Image.Resampling.LANCZOS).tobytes()
                crop = image.crop((int(x.min()), int(y.min()), int(x.max()+1), int(y.max()+1)))
                interior = crop.resize((32, 24), Image.Resampling.LANCZOS).tobytes()
                image.paste((42, 42, 42, 255), (int(x.min()), 0, int(x.min() + (np.ptp(x) + 1) / 3), im.height))
                blocked = image.resize((32, 24), Image.Resampling.LANCZOS).tobytes()
            yield f"{clip}\n{rgba.hex()}\n{blocked.hex()}\n{mask.tobytes().hex()}\n{interior.hex()}\n"


def replay(data):
    source = (Path(__file__).resolve().parents[1] / "App/Media/PartTracker.swift").read_text(encoding="utf8")
    # Foundation's IndexSet isn't available in all Swift host SDKs. Both use
    # the same cardinality and intersection operations for these indices.
    code = (Path(__file__).resolve().parents[1] / "App/Media/PartAppearance.swift").read_text(encoding="utf8")
    code += """
typealias IndexSet = [Int]
extension Array where Element == Int {
    func intersection(_ other: IndexSet) -> IndexSet {
        var j = 0
        var hits = IndexSet()
        for i in self {
            while j < other.count && other[j] < i { j += 1 }
            if j < other.count && other[j] == i { hits.append(i) }
        }
        return hits
    }
}
enum Gate {
"""
    code += source[source.index("    static func agrees("):source.index("    func run(progress:")]
    code += "}\n" + DRIVER
    with tempfile.TemporaryDirectory(prefix="awi-shot-") as folder:
        driver = Path(folder) / "test.swift"
        driver.write_text(code, encoding="utf8")
        result = subprocess.run(["swift", "-O", str(driver)], input=data, stdout=subprocess.PIPE,
                                text=True, check=True, timeout=60)
    for kind in ("motion", "obstruction", "gone", "cut"):
        pairs = [tuple(map(int, row.split()[1:])) for row in result.stdout.splitlines() if row.startswith(kind+" ")]
        shape, scene, identity = np.array(pairs).T
        print(kind, "total", len(shape), "shape accepted", shape.sum(),
              "with scene check", (shape & scene).sum(), "scene refusals", (1 - scene).sum(),
              "appearance veto alone", (1 - identity).sum(), "all gates", (shape & scene & identity).sum())
        if kind == "motion":
            assert (shape & scene & identity).sum() == (shape & scene).sum()
        if kind == "cut":
            assert (shape & scene).sum() < shape.sum()
        else:
            assert (shape & scene).sum() == shape.sum()


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    group = parser.add_mutually_exclusive_group(required=True)
    group.add_argument("--remote", action="store_true")
    group.add_argument("zip_path", nargs="?")
    split = parser.add_mutually_exclusive_group()
    split.add_argument("--held-out", action="store_true")
    split.add_argument("--stress", action="store_true")
    split.add_argument("--challenge", action="store_true")
    args = parser.parse_args()
    if args.remote:
        from remotezip import RemoteZip
        from requests import Session
        from requests.adapters import HTTPAdapter
        session = Session()
        session.mount("https://", HTTPAdapter(max_retries=2))
        archive = RemoteZip(URL, session=session, timeout=30)
    else:
        archive = zipfile.ZipFile(args.zip_path)
    with archive:
        selection = CHALLENGE if args.challenge else HELD_OUT if args.held_out else STRESS if args.stress else DEVELOPMENT
        inputs = "".join(samples(archive, selection))
    replay(inputs)
