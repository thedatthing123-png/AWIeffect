"""Independent stress test of IllustrationEdgeModel on DAVIS 2017 480p.
Usage: python scripts/evaluate_davis_edges.py path/to/DAVIS-2017-trainval-480p.zip
Simulates low-resolution alpha. Cannot assess subject detection or temporal tracking.
"""
from pathlib import Path
from PIL import Image
import io
import sys
import zipfile

import cv2
import numpy as np

cv2.setNumThreads(1)
weights = np.fromstring((Path(__file__).resolve().parents[1] / "App/Media/IllustrationEdgeModel.swift")
                        .read_text().split("weights: [Float] = [")[1].split("]")[0], sep=",")
assert len(weights) == 7


def score(rgb, truth, factor):
    h, w = truth.shape
    coarse = cv2.resize(truth, (w // factor, h // factor), interpolation=cv2.INTER_AREA)
    coarse = cv2.resize(coarse, (w, h), interpolation=cv2.INTER_LINEAR)
    coarse = cv2.GaussianBlur(coarse, (5, 5), 0.9).round().clip(0, 255)
    y, x = np.nonzero((coarse > 6) & (coarse < 249))
    base = coarse[y, x] / 255
    colors = rgb[y, x]
    lo, hi = base.copy(), base.copy()
    prediction = weights[0] * (2 * base - 1)
    for i, r in enumerate((1, 3, 6)):
        near, far, mass = [np.zeros_like(base) for _ in range(3)]
        for dx, dy in [(r, 0), (-r, 0), (0, r), (0, -r), (r, r), (-r, -r), (-r, r), (r, -r)]:
            xx, yy = (x + dx).clip(0, w - 1), (y + dy).clip(0, h - 1)
            a = coarse[yy, xx] / 255
            if i == 0:
                lo, hi = np.minimum(lo, a), np.maximum(hi, a)
            affinity = 2400 / (2400 + np.square(rgb[yy, xx] - colors).sum(axis=1))
            mass += affinity
            near += affinity * (a - base)
            far += (1 - affinity) * (a - base)
        prediction += weights[2*i+1] * near / (1 + mass) + weights[2*i+2] * far / (9 - mass)
    gate = ((0.65 - hi + lo) / 0.32).clip(0, 1)
    value = base + (4 * gate * prediction * base * (1-base)).clip(-0.23, 0.23)
    value = np.where(base >= .5, np.maximum(128/255, value), np.minimum(127/255, value))
    value = np.where(abs(value-base)*255 >= 1, (255*value).round().clip(0, 255)/255, base)
    target = truth[y, x] / 255
    return np.array([len(x), abs(base-target).sum(), abs(value-target).sum(),
                     np.count_nonzero((base >= .5) != (value >= .5))])


def evaluate(archive):
    total = np.zeros(4)
    for scene in ('bear', 'blackswan', 'bmx-trees', 'car-roundabout', 'dance-twirl',
                  'dog', 'drift-straight', 'kite-surf', 'motocross-jump', 'paragliding-launch'):
        values = np.zeros(4)
        for frame in range(4):
            name = f'480p/{scene}/{frame:05d}'
            image = archive.read(f'DAVIS/JPEGImages/{name}.jpg')
            rgb = cv2.imdecode(np.frombuffer(image, np.uint8), cv2.IMREAD_COLOR).astype(np.float32)
            with Image.open(io.BytesIO(archive.read(f'DAVIS/Annotations/{name}.png'))) as mask:
                truth = (np.asarray(mask) > 0).astype(np.float32) * 255
            assert rgb.shape[:2] == truth.shape
            for factor in (2, 4, 8):
                values += score(rgb, truth, factor)
        total += values
        print(scene, values[1:3]/values[0], flush=True)
    print('samples, MAE before/after, classification flips',total[0],total[1:3]/total[0],total[3])
    assert total[3] == 0 and total[2] < total[1]


if __name__ == '__main__':
    with zipfile.ZipFile(sys.argv[1]) as data:
        evaluate(data)
