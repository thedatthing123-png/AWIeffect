"""Compare box-guided corrections on held-out photographs without fitting weights.

python -B scripts/check_photo_prompts.py MODEL_DIR
Use the two verified ONNX files from check_prompt_masks.py. See check_soft_mattes.py
for the Alpha Matting dataset citation and personal experimentation terms.
Annotations only determine the user's prompts and the final metrics.
"""
import argparse
import json
from pathlib import Path

from check_focus_corrections import (
    FEATURES, cv2, encode, features, inside, iou, local_change, np, predict, session,
)
from check_soft_mattes import archive, decode


def corrections(embedding, dec, current, truth, tap, box):
    points, tags = [tap], [1]
    trace = [iou(current, truth)]
    for _ in range(2):
        add, a = inside(truth & ~current)
        cut, b = inside(current & ~truth)
        if max(a, b) > 0:
            points.append(add if a >= b else cut)
            tags.append(int(a >= b))
            # Box corners are decoder prompts, never positive brush clicks.
            logits, scores = predict(dec, embedding, truth.shape, box + points,
                                     ([2, 3] if box else []) + tags)
            candidate = local_change(current, logits[scores.argmax()] > 0, points, tags)
            assert not ((current & ~candidate) if tags[-1] else (candidate & ~current)).any()
            assert all(candidate[y, x] == tag for (x, y), tag in zip(points[:-1], tags[:-1])
                       if current[y, x] == tag)
            current = candidate
        trace.append(iou(current, truth))
    return trace


def compare(rgb, truth, enc, dec, first):
    embedding = encode(enc, rgb)
    tap = inside(truth)[0]
    logits, scores = predict(dec, embedding, truth.shape, [tap], [1])
    raw = logits[scores.argmax()] > 0
    ranked = logits[(features(logits, scores, [tap], [1], None) @ first).argmax()] > 0
    ranked[tap[1], tap[0]] = True
    h, w = truth.shape
    y, x = np.where(truth)
    pad = max(2, round(.05 * max(np.ptp(x), np.ptp(y))))
    box = [[max(0, x.min()-pad), max(0, y.min()-pad)],
           [min(w-1, x.max()+pad), min(h-1, y.max()+pad)]]
    logits, scores = predict(dec, embedding, truth.shape, box + [tap], [2, 3, 1])
    boxed = logits[scores.argmax()] > 0
    boxed[tap[1], tap[0]] = True
    return [iou(raw, truth)], [
        corrections(embedding, dec, ranked, truth, tap, []),
        corrections(embedding, dec, boxed, truth, tap, []),
        corrections(embedding, dec, boxed, truth, tap, box),
    ]


def main(root):
    enc, dec = session(root, "encoder"), session(root, "decoder")
    saved = json.loads((Path(__file__).parent / "reference/prompt-ranking.json").read_text())
    first = np.array([saved["weights"][0][key] for key in FEATURES])
    base, rows = [], []
    with archive("gt") as masks, archive("input") as photos:
        names = sorted(n for n in masks.namelist() if n.endswith(".png") and "/" not in n)
        assert len(names) == 27
        for name in names:
            color = decode(photos, name, cv2.IMREAD_COLOR).astype(np.uint8)
            rgb = cv2.cvtColor(color, cv2.COLOR_BGR2RGB)
            target = decode(masks, name, cv2.IMREAD_GRAYSCALE) >= 128
            assert rgb.shape[:2] == target.shape and target.any() and not target.all()
            raw, data = compare(rgb, target, enc, dec, first)
            base.extend(raw)
            rows.append(data)
            print(name, *np.round(np.ravel(data), 4), flush=True)
    results = np.asarray(rows)
    print("Unranked tap", np.mean(base))
    for label, samples in zip(("ranked tap", "box initially", "box throughout"), results.transpose(1, 0, 2)):
        print(label, "mean IoU", samples.mean(axis=0), "largest drop > .10",
              (np.diff(samples, axis=1) < -.1).any(axis=1).sum(), "final < .50", (samples[:, -1] < .5).sum())
    delta = results[:, 2, -1] - results[:, 1, -1]
    print("Retaining box vs dropping it, gains and losses > .05", (delta > .05).sum(), (delta < -.05).sum())


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("model_dir", type=Path)
    main(parser.parse_args().model_dir)
