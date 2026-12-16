"""Verify island ownership. Optional argument is a local illustration manifest directory.
Reads alpha from existing fixtures. No images or test archives are created.
"""
import argparse
import json
import os
from pathlib import Path
import subprocess
import tempfile

parser = argparse.ArgumentParser()
parser.add_argument("root", type=Path, nargs="?")
args = parser.parse_args()
swift = (Path(__file__).resolve().parents[1]/"App/Draw/SelectionPieces.swift").read_text(encoding="utf8")
flags = ["swift", "-O"]
if os.name == "nt":
    # Windows JIT lacks the concurrency and CRT stack-cookie symbols. This
    # applies to this local synchronous arithmetic harness only.
    swift = swift.replace("Task.isCancelled", "false")
    flags.extend(["-Xfrontend", "-disable-stack-protector"])

cases = r"""
var n = 0
for raw in 0..<65536 {
 var src = [UInt8](repeating: 0,count:64), mask = [UInt8](repeating:0,count:16)
 var expected = 0
 for i in 0..<16 where raw & (1 << i) != 0 {
  let a = UInt8(i*16+1)
  src[i*4+3] = a
  src[i*4] = a
  mask[i] = a
  expected |= (1 << i)
 }
 var groups = 0
 while expected != 0 {
  let start = expected.trailingZeroBitCount
  expected ^= 1 << start
  groups+=1
  var queue = [start]
  while let p = queue.popLast() {
   for q in 0..<16 where ((1 << q) & expected != 0) && abs(p%4 - q%4) <= 1 && abs(p/4 - q/4) <= 1 {
    expected ^= (1 << q); queue.append(q)
   }
  }
 }
 if let plan = try? SelectionPieces.plan(src,mask:mask,width:4,height:4,maxPieces:16) {
  precondition(plan.count == groups && groups > 1)
  var merged = [UInt8](repeating:0,count:64)
  for i in 0..<plan.count {
   let pixels = plan.pixels(for:i, source:src)
   for j in pixels.indices {merged[j] += pixels[j]}
  }
  precondition(merged == src)
 } else {precondition(groups <= 1)}
 n += 1
}
print("Verified", n, "masks")

"""

if not args.root:
    subprocess.run(flags + ["-"], input=(swift + cases).encode(), check=True)
else:
    import cv2
    import numpy as np
    cv2.setNumThreads(1)
    bench = r"""
    var total = 0, over = 0, split = 0, single = 0
    while let header = readLine() {
        let parts = header.split(separator: " ").compactMap { Int($0) }
        let w = parts[0], h = parts[1]
        var mask = [UInt8]()
        mask.reserveCapacity(w*h)
        while mask.count < w*h, let line = readLine() {
            for c in line.utf8 where c >= 65 && c <= 67 {
                mask.append(c == 65 ? 0 : (c == 66 ? 23 : 255))
            }
        }
        precondition(mask.count == w*h)
        var src = [UInt8](repeating: 0, count: w*h*4)
        for i in mask.indices { src[i*4+3] = mask[i] }
        do {
            let result = try SelectionPieces.plan(src, mask: mask, width:w, height:h, maxPieces:12)
            precondition(result.labels.count == mask.count && result.labels.allSatisfy { Int($0) < result.count })
            split += 1
        } catch SelectionPieces.Problem.noSplit { single += 1 }
        catch SelectionPieces.Problem.tooMany { over += 1 }
        catch { fatalError("Unexpected partition error") }
        total += 1
    }
    print("Illustrations", total, "split", split, "single", single, "over budget", over)
    """
    records = json.loads((args.root/"manifest.json").read_text())["records"]
    with tempfile.TemporaryDirectory(prefix="awi-island-check-") as tmp:
        source = Path(tmp)/"main.swift"
        source.write_text(swift + "\n" + bench, encoding="utf8")
        with subprocess.Popen(flags + [str(source)], stdin=subprocess.PIPE) as process:
            raw = 0
            for record in records:
                if int(record["sha256"], 16) % 5:
                    continue
                m = cv2.imread(str(args.root/record["mask"]), 0)
                h, w = m.shape
                # Fit the same canvas budget for all inputs. At 720 px on the
                # long edge the app can provision at least 12 output layers.
                if max(w,h) > 720:
                    ratio = 720/max(w,h)
                    m = cv2.resize(m,(round(w*ratio),round(h*ratio)),interpolation=cv2.INTER_AREA)
                    h,w = m.shape
                raw += cv2.connectedComponents((m > 0).astype(np.uint8))[0] - 1 > 12
                # Exactly the three threshold classes used to partition a Select Layer mask.
                payload = np.where(m==0,65,np.where(m<64,66,67)).astype(np.uint8).tobytes()
                process.stdin.write(f"{w} {h}\n".encode())
                for offset in range(0,len(payload),8192):
                    process.stdin.write(payload[offset:offset+8192]+b"\n")
            process.stdin.close()
            if process.wait():
                raise SystemExit(process.returncode)
            print("Over budget without grouping", raw)
