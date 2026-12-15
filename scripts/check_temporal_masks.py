"""Compare the app's temporal mask filter with a three-frame median.

Run with a DAVIS 2017 train/validation 480p ZIP. Files are decoded in memory.
Masks start from annotated subject instances. This tests the last cleanup
step, including loss of real motion, not Vision or object identification.
"""
from pathlib import Path
from PIL import Image
import io
import subprocess
import sys
import tempfile
import zipfile

import numpy as np

ROOT = Path(__file__).resolve().parents[1]
APP = ROOT / "App/Media/CutoutBake.swift"
DRIVER = r"""
func decode(_ text: String) -> [UInt8] {
    let chars = Array(text.utf8)
    var bytes = [UInt8](repeating:0, count:chars.count/2)
    for i in bytes.indices { bytes[i] = chars[i*2+1] == 48 ? 0 : 255 }
    return bytes
}
while let head = readLine() {
    let args = head.split(separator:" ").map { Int($0)! }
    let w=args[0], h=args[1]
    func frame() -> MatteFrame { MatteFrame(width:w,height:h,bytes:decode(readLine()!)) }
    let a=frame(), b=frame(), c=frame(), truth=frame(), valid=frame()
    let out = CutoutBake.median(a,b,c)
    var n=0, raw=0, old=0, now=0, lost=0, gained=0
    for i in truth.bytes.indices where valid.bytes[i] != 0 {
        let x=a.bytes[i],y=b.bytes[i],z=c.bytes[i],t=truth.bytes[i]
        let m=max(min(x,y),min(max(x,y),z))
        n+=1
        if t != y { raw+=1 }
        if t != m { old+=1 }
        if t != out.bytes[i] { now+=1 }
        if t != m && t == out.bytes[i] { gained+=1 }
        if t == m && t != out.bytes[i] { lost+=1 }
    }
    print(n,raw,old,now,lost,gained)
}
"""


def measure(archive, swift=APP):
    code = swift.read_text()
    preamble = code[code.index("struct MatteFrame:"):code.index("    /// Keep =")]
    median = code[code.index("    static func median("):code.index("    /// Emit both endpoints")]
    swift_code = preamble+"}\nenum CutoutBake {\n"+median+"}\n"+DRIVER
    scenes = ("bike-packing", "breakdance", "camel", "car-shadow", "dogs-jump", "gold-fish",
              "india", "judo", "lab-coat", "loading", "parkour", "pigs")
    rng = np.random.default_rng(806)
    stats = np.zeros((2,6),dtype=np.int64)
    with tempfile.TemporaryDirectory(prefix="awi-compare-") as tmp:
        path = Path(tmp)/"check.swift"
        path.write_text(swift_code,encoding="utf8")
        for scene in scenes:
            masks, valid, noisy = [], [], []
            for frame in range(8):
                with Image.open(io.BytesIO(archive.read(f"DAVIS/Annotations/480p/{scene}/{frame:05d}.png"))) as image:
                    labels=np.asarray(image)
                if not frame:
                    areas = np.bincount(labels.ravel(),minlength=256)[1:255]
                    assert areas.max()>0
                    subject = 1 + areas.argmax()
                labels=labels[::2,::2]
                valid.append(labels!=255)
                masks.append(labels==subject)
                noisy.append(masks[-1] ^ (rng.random(labels.shape)<.004))
            h,w=labels.shape
            rows=bytearray()
            for n in range(1,7):
                for samples in (masks,noisy):
                    rows.extend(f"{w} {h}\n".encode())
                    region = valid[n-1] & valid[n] & valid[n+1]
                    for arr in [*samples[n-1:n+2],masks[n],region]:
                        rows.extend(arr.tobytes().hex().encode()+b"\n")
            output=subprocess.run(["swift","-O",str(path)],input=rows,stdout=subprocess.PIPE,check=True,timeout=120)
            batch=np.array([list(map(int,line.split())) for line in output.stdout.splitlines()]).reshape(6,2,6).sum(axis=0)
            print(scene,"errors after old/New",batch[:,2:4].tolist(),flush=True)
            stats+=batch
    print("valid, raw errors, plain median errors, motion filter errors, regressions, recoveries")
    print(stats)


if __name__=="__main__":
    with zipfile.ZipFile(sys.argv[1]) as data:
        measure(data)
