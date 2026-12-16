"""Evaluate a masked hole on previously unseen pixels of real DAVIS frames.
Fetch only the selected original frames. Crops stay in memory.
"""
import argparse
from io import BytesIO
from pathlib import Path
import os
import subprocess
import zipfile
from PIL import Image
from train_prompt_ranker import REFINEMENT


def measure(archive):
    cases = []
    for scene in REFINEMENT:
        stem = f"DAVIS/JPEGImages/480p/{scene}/00004.jpg"
        with Image.open(BytesIO(archive.read(stem))) as frame:
            w, h = frame.size
            for x, y in [(w//2, h//2), (w//4, h//4), (3*w//4, 3*h//4)]:
                crop = frame.crop((x-48, y-48, x+48, y+48)).convert("RGB")
                cases.append(crop.tobytes().hex())
    base = Path(__file__).resolve().parents[1]/"App/Draw"
    swift = "\n".join((base/f).read_text(encoding="utf8") for f in ["TextureRepair.swift", "InkRepair.swift"])
    if os.name == "nt":
        swift = swift.replace('Task.isCancelled', 'false')
    swift += '\nlet examples = [\n' + ',\n'.join('"'+s+'"' for s in cases) + '\n]\n'
    swift += r"""
func nibble(_ x:UInt8) -> UInt8 { x < 58 ? x-48 : x-87 }
let w = 96
for gap in [9,21,33] {
    var ink = 0, pattern = 0, total = 0, wins = 0
    for example in examples {
        let hex = Array(example.utf8)
        var original = [UInt8](repeating: 255, count:w*w*4)
        var selection = [UInt8](repeating:0,count:w*w)
        for i in selection.indices {
            if abs(i%w-48)<=gap/2 && abs(i/w-48)<=gap/2 {selection[i]=255}
            for k in 0..<3 {
                let p = i*6 + k*2
                original[4*i+k] = nibble(hex[p])*16+nibble(hex[p+1])
            }
        }
        var pixels = original
        for i in selection.indices where selection[i]>0 {
            for k in 0..<4 {pixels[4*i+k] = 0}
        }
        let a = InkRepair.patch(pixels,mask:selection,width:w,height:w)!
        let b = TextureRepair.patch(pixels,mask:selection,width:w,height:w)!
        var da = 0, db = 0
        for i in selection.indices {
            precondition(b[4*i+3] == selection[i])
            if selection[i]==0 {continue}
            for k in 0..<3 {
                let j = i*4+k
                da += abs(Int(a[j])-Int(original[j]))
                db += abs(Int(b[j])-Int(original[j]))
                total += 1
            }
        }
        if db < da { wins += 1 }
        ink += da
        pattern += db
    }
    print(gap, "px across", examples.count, "crops; ink / texture mean absolute error",
          Double(ink)/Double(total), Double(pattern)/Double(total), "texture wins", wins)
}
"""
    subprocess.run(["swift", "-O", "-"], input=swift.encode("utf8"), check=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    source = parser.add_mutually_exclusive_group(required=True)
    source.add_argument("--remote", action="store_true")
    source.add_argument("--archive", type=Path)
    args = parser.parse_args()
    if args.remote:
        from remotezip import RemoteZip
        archive = RemoteZip("https://data.vision.ee.ethz.ch/csergi/share/davis/DAVIS-2017-trainval-480p.zip", timeout=60)
    else:
        archive = zipfile.ZipFile(args.archive)
    with archive:
        measure(archive)
