"""Evaluate temporal rejection thresholds on local videos without storing frames.

This is a CPU approximation of the optional temporal stage alone. The resized
input provides the reference, then we add synthetic noise. Normalized linear
RGB, a simplified shot guard and no hardware scaling. Not an iOS benchmark.
"""
import sys

import cv2
import numpy as np


def evaluate(path):
    cap = cv2.VideoCapture(path)
    rng = np.random.default_rng(3218)
    cuts = (0.12, 0.095, 0.08, 0.065)
    totals = np.zeros((len(cuts), 6))
    count = 0
    kernel = cv2.getStructuringElement(cv2.MORPH_ELLIPSE, (3, 3))
    while True:
        ok, frame = cap.read()
        if not ok:
            break
        rgb = cv2.resize(frame, (192, 320), interpolation=cv2.INTER_AREA).astype(np.float32) / 255
        clean = np.power(rgb, 2.2)
        noisy = np.clip(clean + rng.normal(0, 0.016, clean.shape).astype(np.float32), 0, 1)
        if count:
            delta = np.abs(clean - previous)
            change = delta.max(2)
            moving, still = change > 0.12, change < 0.003
            distance = cv2.dilate(np.abs(noisy - last).max(2), kernel)
            baseline = np.square(noisy - clean).mean(2)
            for i, cutoff in enumerate(cuts):
                mask = np.clip((cutoff - distance) / (cutoff - 0.03), 0, 1) * 0.5
                if delta.mean() > 0.15:
                    mask *= 0
                enhanced = noisy + (last - noisy) * mask[:, :, None]
                residual = np.square(enhanced - clean).mean(2)
                totals[i] += [baseline[still].sum(), residual[still].sum(), still.sum(),
                              baseline[moving].sum(), residual[moving].sum(), moving.sum()]
        previous, last = clean, noisy
        count += 1
    cap.release()
    if count < 2:
        raise ValueError("Expected a readable movie with multiple frames")
    print(count, "frames. Still / moving pixel counts", totals[0, [2, 5]])
    for cutoff, row in zip(cuts, totals):
        ratios = [np.sqrt(row[j + 1] / row[j]) if row[j] else None for j in (0, 3)]
        print(cutoff, "still / moving RMSE relative to noisy input", ratios)


if __name__ == "__main__":
    cv2.setNumThreads(1)
    if not sys.argv[1:]:
        raise SystemExit("Pass one or more local video paths")
    for source in sys.argv[1:]:
        evaluate(source)
