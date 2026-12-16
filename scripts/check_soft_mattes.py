"""Check original and degraded continuous-alpha photographs. No files are extracted.

Source: Rhemann et al., A Perceptually Motivated Online Benchmark for Image
Matting, CVPR 2009. https://static.alphamatting.com/datasets.html
Use for personal experimentation under the source dataset terms. These are
the published training images, not the hidden benchmark or training inputs
to IllustrationEdgeModel.
"""
import io
from urllib.request import urlopen
from zipfile import ZipFile

import cv2
import numpy as np

from evaluate_davis_edges import refine


def archive(kind):
    url = f"https://static.alphamatting.com/downloads/Datasets/{kind}_training_lowres.zip"
    with urlopen(url, timeout=45) as response:
        data = response.read(32 * 1024 * 1024 + 1)
    if len(data) > 32 * 1024 * 1024:
        raise ValueError("Unexpected archive size")
    return ZipFile(io.BytesIO(data))


def decode(bundle, name, mode):
    if bundle.getinfo(name).file_size > 8 * 1024 * 1024:
        raise ValueError(name)
    pixels = cv2.imdecode(np.frombuffer(bundle.read(name), np.uint8), mode)
    if pixels is None or max(pixels.shape) > 2048:
        raise ValueError(name)
    return pixels.astype(np.float32)


def compare(rgb, truth, scale):
    h, w = truth.shape
    coarse = truth
    if scale > 1:
        low = cv2.resize(truth, (w // scale, h // scale), interpolation=cv2.INTER_AREA)
        coarse = cv2.resize(low, (w, h), interpolation=cv2.INTER_LINEAR).round()
    y, x, base, old = refine(rgb, coarse, baseline=True)
    _, _, _, new = refine(rgb, coarse)
    _, _, _, fine = refine(rgb, coarse, preserve_soft=True)
    target = truth[y, x] / 255.
    error = np.abs(np.stack([base, old, new, fine]) - target)
    soft = (target > 0.05) & (target < 0.95)
    flips = np.count_nonzero((base >= .5) != (fine >= .5))
    return np.r_[len(x), error.sum(axis=1), soft.sum(), error[:, soft].sum(axis=1), flips]


if __name__ == "__main__":
    with archive("gt") as masks, archive("input") as photos:
        names = sorted(name for name in masks.namelist() if name.endswith(".png") and "/" not in name)
        if len(names) != 27:
            raise ValueError("Unexpected file count")
        results = {scale: [] for scale in (1, 2, 4, 8)}
        for name in names:
            rgb = decode(photos, name, cv2.IMREAD_COLOR)
            truth = decode(masks, name, cv2.IMREAD_GRAYSCALE)
            assert rgb.shape[:2] == truth.shape
            for scale, rows in results.items():
                rows.append(compare(rgb, truth, scale))
        for scale, rows in results.items():
            n = np.sum(rows, axis=0)
            print(scale, "x", int(n[0]), "input / prior / ink / soft", n[1:5] / n[0],
                  "partial only", int(n[5]), n[6:10] / n[5],
                  "soft wins vs ink", sum(int(r[4] < r[3]) for r in rows), "classification changes", int(n[10]))
            if n[10]:
                raise AssertionError("Changed an existing foreground decision")
