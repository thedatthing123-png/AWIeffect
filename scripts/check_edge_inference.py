"""Check the app's Swift mask inference against the CPU benchmark, with no media written to disk.

python scripts/check_edge_inference.py                 # synthetic boundary and divisor probes
python scripts/check_edge_inference.py DAVIS-2017-trainval-480p.zip
"""
from pathlib import Path
import os
import subprocess
import sys
import tempfile
import zipfile

import numpy as np
import evaluate_davis_edges as davis

MODEL = Path(__file__).resolve().parents[1] / 'App/Media/IllustrationEdgeModel.swift'
DRIVER = r"""
func decode(_ text: String) -> [UInt8] {
    let chars = Array(text.utf8)
    var bytes = [UInt8](repeating:0, count:chars.count/2)
    func hex(_ byte:UInt8) -> UInt8 { byte < 58 ? byte - 48 : byte - 87 }
    for i in bytes.indices { bytes[i] = (hex(chars[2*i]) << 4) | hex(chars[2*i+1]) }
    return bytes
}
while let header = readLine() {
    let dims = header.split(separator:" ").map { Int($0)! }
    let source = decode(readLine()!)
    let rgba = decode(readLine()!)
    let expected = decode(readLine()!)
    let result = IllustrationEdgeModel.predict(source, rgba:rgba, width:dims[0], height:dims[1], divisor:dims[2], preserveSoft:dims[3] == 1)
    var changed = 0, nonidentical = 0, largest = 0
    precondition(result.count == expected.count)
    for i in result.indices {
        let delta = abs(Int(result[i])-Int(expected[i]))
        precondition((source[i] >= 128) == (result[i] >= 128))
        if source[i] <= 6 || source[i] >= 249 { precondition(source[i] == result[i]) }
        if source[i] != result[i] { changed += 1 }
        if delta != 0 { nonidentical += 1 }
        largest = max(largest,delta)
    }
    print(source.count, changed, nonidentical, largest)
}
"""


class SwiftProbe:
    def __init__(self):
        code = MODEL.read_text(encoding='utf8')
        # Leave out the CGContext image-preparation wrapper. No cancellation occurs in this test.
        code = code[code.index("enum IllustrationEdgeModel"):code.index("    static func refine(")] + code[code.index("    static func predict("):]
        if os.name == 'nt':
            code = code.replace('Task.isCancelled', 'false')
        self.swift = code + '\n' + DRIVER
        self.rows = []
        self.batch = bytearray()

    def check(self, rgb, coarse, divisor=1, preserve_soft=False):
        h,w = coarse.shape
        small = rgb[::divisor,::divisor].astype(np.uint8)
        projected = np.repeat(np.repeat(small,divisor,0),divisor,1)[:h,:w]
        rgba = np.pad(small, ((0,0),(0,0),(0,1)), constant_values=255)
        result = davis.refine(projected.astype(np.float32),coarse.astype(np.float32),preserve_soft=preserve_soft)
        y,x,_,value = result
        expected = coarse.astype(np.uint8)
        expected[y,x] = np.rint(value*255).astype(np.uint8)
        self.batch.extend(f'{w} {h} {divisor} {int(preserve_soft)}\n'.encode())
        for a in (coarse.astype(np.uint8),rgba,expected):
            self.batch.extend(a.tobytes().hex().encode()+b'\n')
        if len(self.batch) >= 24_000_000:
            self.flush()
        return result

    def flush(self):
        if not self.batch:
            return
        with tempfile.TemporaryDirectory(prefix='awi-edge-') as folder:
            code = Path(folder)/'check.swift'
            code.write_text(self.swift, encoding='utf8')
            out = subprocess.run(['swift','-O',str(code)], input=self.batch, stdout=subprocess.PIPE,
                                 timeout=180, check=True)
        for line in out.stdout.splitlines():
            self.rows.append(tuple(map(int,line.split())))
        self.batch.clear()

    def finish(self, frames):
        self.flush()
        assert len(self.rows) == frames
        n,changed,diff,_ = np.sum(self.rows,axis=0)
        peak = max(x[-1] for x in self.rows)
        print(frames,'frames,',n,'pixels,',changed,'corrected,',diff,'nonidentical, max byte error',peak)
        assert peak <= 1 and changed > 0


def synthetic():
    rng = np.random.default_rng(178)
    runner = SwiftProbe()
    for w,h in [(1,1),(1,127),(251,1),(89,73),(257,113),(2049,35),(4097,17),(8191,25)]:
        colors = rng.integers(0,256,size=(h,w,3),dtype=np.uint8)
        masks = rng.integers(0,256,size=(h,w),dtype=np.uint8)
        masks[:,::7] = np.resize([0,6,7,127,128,248,249,255],masks[:,::7].shape)
        for d in range(1,5):
            runner.check(colors,masks,d)
            runner.check(colors,masks,d,preserve_soft=True)
    runner.finish(64)


def video(archive):
    runner = SwiftProbe()
    davis.evaluate_instances(archive, probe=runner.check)
    runner.finish(72)


if __name__ == '__main__':
    synthetic()
    if len(sys.argv)>1:
        with zipfile.ZipFile(sys.argv[1]) as archive:
            video(archive)
