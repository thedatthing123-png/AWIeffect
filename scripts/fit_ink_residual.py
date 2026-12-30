"""Bounded ink-edge residual. No new images or model files are stored.

Run with the existing skytnt/anime-segmentation archive prepared by the project.
The archive split labels can differ from train_matte_edges.py's actual hash split.
Train only on their intersection. Hold out all hash-validation images, keeping
the intersection with the archive validation label as the final evaluation.
This tests correction of simulated low-resolution mattes, not subject detection.
"""
import os
for key in ("OPENBLAS_NUM_THREADS", "MKL_NUM_THREADS", "OMP_NUM_THREADS"):
    os.environ[key] = "1"
import argparse
from pathlib import Path
import hashlib
import json
import numpy as np
import cv2
from evaluate_davis_edges import refine, ink_residual

cv2.setNumThreads(1)


def split(row):
    if int(row["sha256"], 16) % 5 == 0:
        return "test" if row["split"] == "validation" else "dev"
    return "train" if row["split"] == "train" else "exclude"


def image(root, row):
    photo = root / row["image"]
    assert hashlib.sha256(photo.read_bytes()).hexdigest() == row["sha256"]
    rgb = cv2.imread(str(photo))
    truth = cv2.imread(str(root / row["mask"]), 0)
    h, w = truth.shape
    assert (h, w) == rgb.shape[:2]
    s = min(1., 480 / max(w, h))
    size = round(w*s), round(h*s)
    return (cv2.resize(rgb, size, interpolation=cv2.INTER_AREA).astype(np.float32),
            cv2.resize(truth, size, interpolation=cv2.INTER_AREA).astype(np.float32))


def sample(rgb, truth, ratio):
    h, w = truth.shape
    if ratio == 1:
        coarse = truth
    else:
        tiny = cv2.resize(truth, (max(1, w//ratio), max(1, h//ratio)), interpolation=cv2.INTER_AREA)
        coarse = cv2.resize(tiny, (w, h), interpolation=cv2.INTER_LINEAR)
        coarse = cv2.GaussianBlur(coarse, (5, 5), 0.9).round()
    y, x, base, pred, features, edge = refine(rgb, coarse, collect=True)
    return base, pred, features, edge, truth[y,x]/255.


def fit(root, rows):
    cases = []
    for i, row in enumerate(rows):
        rgb, truth = image(root, row)
        ratio = [1,2,4,6,8][i % 5]
        base, pred, features, edge, target = sample(rgb, truth, ratio)
        selected = np.flatnonzero((edge > .004) & (np.abs(pred*edge) < .23))
        take = np.random.default_rng(i+71).choice(selected, min(320, len(selected)), replace=False)
        x = features[take] * edge[take, None]
        residual = (target-base-pred*edge)[take]
        cases.append(np.column_stack((x, residual, np.full(len(take), 4 if ratio == 1 else 1))))
    packed = np.concatenate(cases)
    x, y, importance = packed[:, :-2], packed[:, -2], packed[:, -1]
    coef = np.zeros(x.shape[1])
    for _ in range(12):
        penalty = np.maximum(np.abs(x @ coef - y), .025)
        wt = x.T * (importance / penalty)
        coef = np.linalg.solve(wt @ x + 20*np.eye(x.shape[1]), wt @ y)
    print("training samples", len(y), "coefficients", list(map(float, coef)), flush=True)
    return coef


def score(root, rows, coef):
    scales = (1,2,4,6,8)
    results = {scale: np.zeros(6) for scale in scales}
    for row in rows:
        rgb, truth = image(root, row)
        for scale in scales:
            base, pred, features, edge, target = sample(rgb, truth, scale)
            def output(prediction):
                value = base + (prediction*edge).clip(-.23, .23)
                value = np.where(base >= .5, np.maximum(128/255, value), np.minimum(127/255, value))
                value = np.where(abs(value-base)*255 >= 1, (255*value).round().clip(0,255)/255, base)
                assert np.all((value >= .5) == (base >= .5))
                return value
            old = np.abs(output(pred)-target).sum()
            new = np.abs(output(pred+(features@coef).clip(-.10,.10))-target).sum()
            results[scale] += [len(base), old, new, int(new<old), int(new>old), int(new==old)]
    for scale, (pixels, old, new, wins, losses, ties) in results.items():
        print(scale, int(pixels), round(old/pixels, 7), round(new/pixels, 7),
              "win loss tie", int(wins), int(losses), int(ties), flush=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("root", type=Path)
    parser.add_argument("--final", action="store_true")
    args = parser.parse_args()
    records = json.loads((args.root/"manifest.json").read_text())["records"]
    assert len(set(r["sha256"] for r in records)) == len(records)
    sets = {s: [r for r in records if split(r)==s] for s in ("train","dev","test","exclude")}
    print("image counts", {k:len(v) for k,v in sets.items()}, flush=True)
    coeff = fit(args.root, sets["train"])
    if args.final:
        np.testing.assert_allclose(coeff, ink_residual, atol=1e-5)
        coeff = ink_residual
    score(args.root, sets["test" if args.final else "dev"], coeff)
