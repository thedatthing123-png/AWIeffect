"""Compare decoded SDR frames from a reference editor and a matching AWIeffect export.

Usage: python scripts/compare_exports.py reference.mov app.mov [--tolerance 0] [--report path.json]
Requires ffprobe, ffmpeg and numpy. Inputs are straight alpha, same raster, color tags and timeline.
Exit 0 only when every displayed pixel and alpha are within tolerance on both black and white.
"""
import argparse
from fractions import Fraction
import json
from pathlib import Path
import subprocess
import sys

import numpy as np


def probe(path):
    fields = ("width,height,sample_aspect_ratio,color_space,color_range,color_transfer,"
              "color_primaries,time_base,pix_fmt,avg_frame_rate")
    output = subprocess.check_output([
        "ffprobe", "-v", "error", "-select_streams", "v:0",
        "-show_entries", f"stream={fields}:stream_side_data=rotation:frame=best_effort_timestamp,duration",
        "-of", "json", str(path)])
    info = json.loads(output)
    if not info.get("streams") or not info.get("frames"):
        raise ValueError(f"No decoded video frames in {path}")
    stream = info["streams"][0]
    if stream.get("color_transfer") in {"smpte2084", "arib-std-b67"}:
        raise ValueError("HDR needs a separate linear-light comparison")
    base = Fraction(stream["time_base"])
    frames = info["frames"]
    times = [int(f["best_effort_timestamp"]) * base for f in frames]
    duration = int(frames[-1].get("duration", 0)) * base
    return stream, times, duration


def compare_timeline(a, b):
    sa, ta, da = a
    sb, tb, db = b
    for key in ("width", "height", "sample_aspect_ratio", "side_data_list", "color_space",
                "color_range", "color_transfer", "color_primaries"):
        if sa.get(key) != sb.get(key):
            raise ValueError(f"Different {key}: {sa.get(key)} / {sb.get(key)}")
    if len(ta) != len(tb):
        raise ValueError(f"Frame counts differ: {len(ta)} / {len(tb)}")
    for index, (aa, bb) in enumerate(zip(ta, tb)):
        if abs(aa-bb) > Fraction(1,1000):
            raise ValueError(f"Frame {index} timestamps differ: {float(aa)} / {float(bb)}")
    if not da or not db:
        raise ValueError("Missing final frame duration")
    if abs(ta[-1]+da-tb[-1]-db) > Fraction(1,1000):
        raise ValueError(f"Final presentation ends differ: {float(ta[-1]+da)} / {float(tb[-1]+db)}")


def decode(path):
    return subprocess.Popen([
        "ffmpeg", "-nostdin", "-loglevel", "error", "-xerror", "-threads", "2", "-noautorotate",
        "-i", str(path), "-map", "0:v:0", "-fps_mode", "passthrough", "-pix_fmt", "rgba",
        "-threads", "1", "-f", "rawvideo", "-"], stdout=subprocess.PIPE)


def errors(left, right):
    # Compare displayed color over both extremes. Ignore hidden RGB on zero alpha.
    a = left.astype(np.int32)
    b = right.astype(np.int32)
    alpha = a[:,:,3:] - b[:,:,3:]
    black = a[:,:,:3]*a[:,:,3:] - b[:,:,:3]*b[:,:,3:]
    white = black - alpha*255
    displayed = (np.maximum(np.abs(black), np.abs(white)).max(axis=2) + 254) // 255
    return np.maximum(displayed, np.abs(alpha[:,:,0]))


def compare(path_a, path_b, tolerance):
    meta_a, meta_b = probe(path_a), probe(path_b)
    compare_timeline(meta_a, meta_b)
    stream, times, duration = meta_a
    w, h = stream["width"], stream["height"]
    frames = []
    with decode(path_a) as a, decode(path_b) as b:
        try:
            for index, time in enumerate(times):
                bad = peak = total = 0
                worst = (0,0)
                # Bound temporary math buffers independently of shot duration.
                for y in range(0, h, 96):
                    rows = min(96, h-y)
                    def read(proc):
                        raw = proc.stdout.read(w*rows*4)
                        if len(raw) != w*rows*4:
                            raise ValueError(f"Truncated frame {index}")
                        return np.frombuffer(raw, np.uint8).reshape(rows,w,4)
                    delta = errors(read(a), read(b))
                    total += int(delta.sum())
                    bad += int(np.count_nonzero(delta > tolerance))
                    high = int(delta.max())
                    if high > peak:
                        j, i = np.unravel_index(delta.argmax(), delta.shape)
                        worst = (int(i), y+int(j))
                        peak = high
                frames.append(dict(index=index, seconds=float(time), over=bad, peak=peak,
                                   mean=total/(w*h), xy=worst if peak else None))
            if a.stdout.read(1) or b.stdout.read(1):
                raise ValueError("More frames than reported")
            if a.wait() or b.wait():
                raise ValueError("Decoder error")
        finally:
            for proc in (a,b):
                if proc.poll() is None:
                    proc.kill()
    summary = dict(size=[w,h], frames=len(times), end=float(times[-1]+duration), tolerance=tolerance,
                   failing_frames=sum(row["over"]>0 for row in frames),
                   differing_pixels=sum(row["over"] for row in frames),
                   worst=max(frames,key=lambda row:(row["peak"],row["over"])))
    return dict(summary=summary, reference=stream, candidate=meta_b[0], frames=frames)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("reference", type=Path)
    parser.add_argument("candidate", type=Path)
    parser.add_argument("--report", type=Path)
    parser.add_argument("--tolerance", type=int, default=0)
    args = parser.parse_args()
    if not 0 <= args.tolerance <= 255:
        parser.error("tolerance must be 0 to 255")
    result = compare(args.reference, args.candidate, args.tolerance)
    if args.report:
        with args.report.open("x",encoding="utf8") as file:
            json.dump(result,file,indent=2)
    print(json.dumps(result["summary"]))
    sys.exit(1 if result["summary"]["failing_frames"] else 0)
