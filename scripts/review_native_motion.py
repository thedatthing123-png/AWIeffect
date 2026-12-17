"""Measure every original motion-review frame in the effects-a artifact.

python -B scripts/review_native_motion.py visual-review-effects-a.zip
gh api repos/OWNER/REPO/actions/artifacts/ID/zip | python3 scripts/review_native_motion.py -
Use a binary pipe or a Python subprocess on Windows. No images are extracted to disk.
"""
import argparse
import io
import re
import sys
import zipfile
from collections import defaultdict

import cv2
import numpy as np


def inspect(archive):
    groups = defaultdict(dict)
    for path in archive.namelist():
        match = re.search(r"(?:^|/)motion-review/(.+)-(\d\d)\.png$", path)
        if match:
            key, index = match[1], int(match[2])
            if index in groups[key]:
                raise ValueError("duplicate frame " + path)
            groups[key][index] = path
    if not groups:
        raise ValueError("no review frames found")
    for key, files in sorted(groups.items()):
        if sorted(files) != list(range(25)):
            raise ValueError(f"{key} has incomplete frame coverage")
        previous = None
        largest = None
        differences = []
        for index in range(25):
            image = cv2.imdecode(np.frombuffer(archive.read(files[index]), np.uint8), cv2.IMREAD_UNCHANGED)
            if (image is None or image.ndim != 3 or image.shape[-1] not in (3, 4)
                    or max(image.shape[:2]) > 320 or image.dtype != np.uint8
                    or (previous is not None and previous.shape != image.shape)):
                raise ValueError("unexpected image size in " + files[index])
            # Invisible RGB at alpha zero must not count as movement.
            if image.shape[-1] == 4:
                image = image.astype(np.int16)
                image[:, :, :3] = (image[:, :, :3].astype(np.int32) * image[:, :, 3:] + 127) // 255
            if previous is not None:
                delta = cv2.absdiff(image, previous)
                differences.append(float(delta.mean()))
                largest = delta if largest is None else np.maximum(largest, delta)
            previous = image
        yield key, max(differences), sum(v == 0 for v in differences), float(np.mean(largest.max(axis=2) >= 2))


def report(archive, expected=None):
    rows = list(inspect(archive))
    frozen = [name for name, peak, _, _ in rows if peak == 0]
    print(f"{len(rows)} scenes, {len(rows)*25} frames, {len(frozen)} frozen")
    # A deliberate hold or single-pixel repair can be correct. Flag for review
    # without requiring every creative control to cause a broad frame change.
    for key, peak, held, coverage in sorted(rows, key=lambda row: row[3]):
        if peak < 0.1 or held > 6 or coverage < 0.01:
            print(f"{key}   peak {peak:.4f}   identical pairs {held}/24   changed area {coverage:.2%}")
    if expected is not None and len(rows) != expected:
        raise ValueError(f"expected {expected} scenes, found {len(rows)}")
    if frozen:
        raise ValueError("unmoving scenes " + ", ".join(frozen))


if __name__ == "__main__":
    args = argparse.ArgumentParser(description=__doc__)
    args.add_argument("archive")
    args.add_argument("--expected", type=int)
    opts = args.parse_args()
    source = io.BytesIO(sys.stdin.buffer.read()) if opts.archive == "-" else opts.archive
    with zipfile.ZipFile(source) as file:
        report(file, opts.expected)
