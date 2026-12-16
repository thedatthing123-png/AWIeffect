"""Replay Auto Box with DAVIS instance labels as a stand-in for Vision.
Usage as for check_prompt_masks.py but only supply a DAVIS zip or --remote.
This evaluates instance selection, not Apple's foreground detector.
"""
from io import BytesIO
from pathlib import Path
import subprocess
import sys
import tempfile
import zipfile

import numpy as np
from PIL import Image

ROOT = Path(__file__).resolve().parents[1]
DRIVER = """
while let line = readLine() {
    let fields = line.split(separator:" ").map { Int($0)! }
    let w = fields[0], h = fields[1]
    let raw = Array(readLine()!.utf8)
    func d(_ c:UInt8)->UInt8 {c > 96 ? c-87 : c-48}
    var bytes = [UInt8](repeating: 255, count: (w+3)*h)
    for y in 0..<h { for x in 0..<w {
        let p = (y*w+x)*2
        bytes[y*(w+3)+x] = (d(raw[p])<<4) | d(raw[p+1])
    } }
    for _ in 0..<fields[2] {
        let f = readLine()!.split(separator:" ").map { Int($0)! }
        let result = bytes.withUnsafeBufferPointer {
            BoxedSubject.select($0, width:w, height:h, stride:w+3, left:f[0], top:f[1], right:f[2], bottom:f[3])
        }
        print(result ?? 0)
    }
}
"""


def evaluate(archive):
    scenes = ("bike-packing", "breakdance", "camel", "car-shadow", "dogs-jump", "gold-fish",
              "india", "judo", "lab-coat", "loading", "parkour", "pigs", "blackswan", "bmx-trees",
              "boat", "boxing-fisheye", "car-roundabout", "dog", "drift-chicane", "hike", "kite-surf",
              "libby", "motocross-jump", "paragliding-launch")
    frames, trials = [], []
    for scene in scenes:
        for f in (0,3,7):
            with Image.open(BytesIO(archive.read(f"DAVIS/Annotations/480p/{scene}/{f:05d}.png"))) as image:
                labels = np.array(image.resize((image.width//3,image.height//3), Image.Resampling.NEAREST))
            labels[labels == 255] = 0
            h,w = labels.shape
            boxes = []
            for subject in np.unique(labels):
                if not subject:
                    continue
                y,x = np.where(labels == subject)
                if x.size < 32:
                    continue
                bw,bh = int(np.ptp(x)+1), int(np.ptp(y)+1)
                for case,dx,dy in (("loose",0,0),("drift",.15,-.1),("drift",-.15,.1)):
                    left = max(0, round(x.min() + (dx-.06)*bw))
                    right = min(w, round(x.max()+1 + (dx+.06)*bw))
                    top = max(0, round(y.min() + (dy-.06)*bh))
                    bottom = min(h, round(y.max()+1 + (dy+.06)*bh))
                    boxes.append(f"{left} {top} {right} {bottom}")
                    center = labels[(top+bottom)//2,(left+right)//2]
                    trials.append((case,subject,center))
            frames.extend([f"{w} {h} {len(boxes)}", labels.tobytes().hex(), *boxes])
    code = (ROOT/"App/Media/BoxedSubject.swift").read_text(encoding="utf8")
    if sys.platform == "win32":
        # The Windows Swift interpreter does not link the concurrency runtime.
        code = code.replace("Task.isCancelled", "false")
    with tempfile.TemporaryDirectory(prefix="awi-box-") as tmp:
        path = Path(tmp)/"box.swift"
        path.write_text(code+DRIVER, encoding="utf8")
        out = subprocess.run(["swift","-O",str(path)],input="\n".join(frames)+"\n",capture_output=True,text=True)
        if out.returncode:
            raise RuntimeError(out.stderr)
    ids = [int(s) for s in out.stdout.splitlines()]
    assert len(ids) == len(trials)
    for case in ("loose","drift"):
        rows = [(subject==center,subject==chosen,center==0) for (kind,subject,center),chosen in zip(trials,ids) if case==kind]
        old,new,empty = np.array(rows).T
        print(case,len(rows),"center hits",old.sum(),"empty centers",empty.sum(),"selected",new.sum(),
              "improved",(new & ~old).sum(),"regressed",(old & ~new).sum())


if __name__ == "__main__":
    if sys.argv[1] == "--remote":
        from remotezip import RemoteZip
        archive = RemoteZip("https://data.vision.ee.ethz.ch/csergi/share/davis/DAVIS-2017-trainval-480p.zip",timeout=30)
    else:
        archive = zipfile.ZipFile(sys.argv[1])
    with archive:
        evaluate(archive)
