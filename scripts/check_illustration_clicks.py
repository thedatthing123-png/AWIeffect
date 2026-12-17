"""Measure the offline DAVIS selectors on the separate illustration validation split.

python -B scripts/check_illustration_clicks.py MODEL_DIR MANIFEST_DIRECTORY
Use the verified EfficientSAM-Ti exports described in check_prompt_masks.py.
Reference masks generate simulated user taps and scores only. Results for
whole silhouettes do not measure part boundaries or temporal tracking.
"""
import argparse
import hashlib
import json
from pathlib import Path

from train_correction_selector import (
    NAMES, FEATURES, choices, cv2, encode, features, inside, iou, np, predict, session,
)


def compare(rgb, target, enc, dec, first, selector):
    guide = cv2.morphologyEx(cv2.cvtColor(rgb, cv2.COLOR_RGB2GRAY),
                             cv2.MORPH_GRADIENT, np.ones((3, 3), np.uint8))
    embedding = encode(enc, rgb)
    start = inside(target)[0]
    logits, scores = predict(dec, embedding, target.shape, [start], [1])
    initial = logits[np.argmax(features(logits, scores, [start], [1], None) @ first)] > 0
    # A tap must at least retain its own pixel in this simulation.
    initial[start[1], start[0]] = True
    result = []
    for learned in (False, True):
        current, points, tags = initial, [start], [1]
        trace = [iou(current, target)]
        for _ in range(2):
            add, a = inside(target & ~current)
            erase, b = inside(current & ~target)
            if max(a, b) > 0:
                points.append(add if a >= b else erase)
                tags.append(int(a >= b))
                logits, scores = predict(dec, embedding, target.shape, points, tags)
                masks, descriptors = choices(current, rgb, guide, points, tags, logits, scores, enc, dec)
                picked = masks[np.argmax(descriptors @ selector) if learned else 0]
                assert not ((current & ~picked) if tags[-1] else (picked & ~current)).any()
                assert all(picked[y, x] == v for (x, y), v in zip(points[:-1], tags[:-1])
                           if current[y, x] == v)
                current = picked
            trace.append(iou(current, target))
        result.append(trace)
    return np.array(result)


def audit(root, data, count):
    enc, dec = session(root, "encoder"), session(root, "decoder")
    ref = Path(__file__).parent / "reference"
    first = json.loads((ref / "prompt-ranking.json").read_text())["weights"][0]
    selector = json.loads((ref / "correction-selector.json").read_text())["weights"]
    records = json.loads((data / "manifest.json").read_text())["records"]
    rows = []
    for item in records:
        if int(item["sha256"], 16) % 5:
            continue
        image = data / item["image"]
        assert hashlib.sha256(image.read_bytes()).hexdigest() == item["sha256"]
        rgb = cv2.cvtColor(cv2.imread(str(image)), cv2.COLOR_BGR2RGB)
        mask = cv2.imread(str(data / item["mask"]), 0)
        assert mask.shape == rgb.shape[:2]
        scale = min(1, 768 / max(mask.shape))
        dims = tuple(round(d * scale) for d in mask.shape[::-1])
        rgb = cv2.resize(rgb, dims, interpolation=cv2.INTER_AREA)
        target = cv2.resize(mask, dims, interpolation=cv2.INTER_AREA) >= 128
        assert target.any() and not target.all()
        rows.append(compare(rgb, target, enc, dec, np.array([first[k] for k in FEATURES]),
                            np.array([selector[k] for k in NAMES])))
        if len(rows) % 25 == 0:
            print("Completed", len(rows), flush=True)
        if count and len(rows) >= count:
            break
    rows = np.array(rows)
    print("Frames", len(rows), "baseline then reranked", rows.mean(axis=0))
    print("Any single click losing >0.10 IoU", (np.diff(rows, axis=2) < -.1).any(axis=2).sum(axis=0))
    print("Worse than first tap after both edits", (rows[:, :, -1] < rows[:, :, 0]).sum(axis=0))


if __name__ == "__main__":
    args = argparse.ArgumentParser(description=__doc__)
    args.add_argument("model_dir", type=Path)
    args.add_argument("dataset", type=Path)
    args.add_argument("--limit", type=int)
    opts = args.parse_args()
    audit(opts.model_dir, opts.dataset, opts.limit)
