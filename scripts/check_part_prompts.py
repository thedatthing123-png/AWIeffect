"""Compare frozen DAVIS rankers on whole objects and smaller parts.

python -B scripts/check_part_prompts.py MODEL_DIR --remote
A local PartImageNet_Seg.zip can replace --remote. The two tasks get the
same first tap and the same first prediction. Labels determine the simulated
user's target, clicks and rectangle, never a candidate choice. No fitting.
"""
import argparse
from io import BytesIO
import json
from pathlib import Path
import zipfile

from PIL import Image
from train_correction_selector import (
    NAMES, FEATURES, choices, cv2, encode, features, inside, iou, np, predict, session,
)

URL = ("https://huggingface.co/datasets/turkeyju/PartImageNet/resolve/"
       "cfa2edf3cf5ffbede2bd1fc934edca0aba99f042/PartImageNet_Seg.zip")
METHODS = ("first", "local", "selector", "replace", "box", "scale", "first oracle")


def targets(data, count):
    """One example per synset in archive order. Choose a single connected part."""
    classes = set()
    for path in data.namelist():
        if not path.startswith("PartImageNet/images/test/") or not path.endswith(".JPEG"):
            continue
        name = Path(path).stem
        synset = name.split("_")[0]
        if synset in classes:
            continue
        with Image.open(BytesIO(data.read(f"PartImageNet/annotations/test/{name}.png"))) as im:
            parts = np.array(im)
        with Image.open(BytesIO(data.read(f"PartImageNet/annotations/test_whole/{name}.png"))) as im:
            labels = np.array(im)
        assert parts.shape == labels.shape and parts.ndim == 2
        assert labels.max() <= 158 and parts.max() <= 40
        whole = labels != 158
        area = whole.sum()
        if not area or whole.all():
            continue
        best, part = 0, None
        for tag in np.unique(parts[whole]):
            if tag == 40:
                continue
            n, cc, stats, _ = cv2.connectedComponentsWithStats(((parts == tag) & whole).astype(np.uint8))
            for index in range(1, n):
                size = stats[index, cv2.CC_STAT_AREA]
                if max(256, .01 * area) <= size <= .4 * area and size > best:
                    best, part = size, cc == index
        if part is None:
            continue
        with Image.open(BytesIO(data.read(path))) as im:
            rgb = np.array(im.convert("RGB"))
        assert rgb.shape[:2] == whole.shape
        classes.add(synset)
        yield name, rgb, whole, part
        if len(classes) == count:
            return
    raise ValueError("Not enough eligible objects")


def prompts(mask):
    y, x = np.where(mask)
    h, w = mask.shape
    pad = max(2, round(.1 * max(np.ptp(x), np.ptp(y))))
    return [[max(0, x.min()-pad), max(0, y.min()-pad)],
            [min(w-1, x.max()+pad), min(h-1, y.max()+pad)]]


def compare(rgb, whole, part, enc, dec, first, selector):
    guide = cv2.morphologyEx(cv2.cvtColor(rgb, cv2.COLOR_RGB2GRAY), cv2.MORPH_GRADIENT,
                             np.ones((3, 3), np.uint8))
    embedding = encode(enc, rgb)
    tap = inside(part)[0]
    x, y = tap
    logits, conf = predict(dec, embedding, whole.shape, [tap], [1])
    ranked = features(logits, conf, [tap], [1], None) @ first
    initial = logits[ranked.argmax()] > 0
    initial[y, x] = True
    # An explicit "part" or "whole" hint, independent of the target area.
    eligible = [mask for mask, score in zip(logits > 0, conf) if mask[y, x] and score >= .75]
    rows = []
    for kind, target in enumerate((whole, part)):
        scale = (min if kind else max)(eligible, key=np.count_nonzero, default=initial)
        add, a = inside(target & ~initial)
        cut, b = inside(initial & ~target)
        local = learned = replacement = initial
        if max(a, b) > 0:
            points = [tap, add if a >= b else cut]
            tags = [1, int(a >= b)]
            corrected, scores = predict(dec, embedding, target.shape, points, tags)
            actions, descriptors = choices(initial, rgb, guide, points, tags, corrected, scores, enc, dec)
            local, learned = actions[0], actions[(descriptors @ selector).argmax()]
            for changed in (local, learned):
                assert changed[y, x]
                assert not ((initial & ~changed) if tags[-1] else (changed & ~initial)).any()
            # Compare a user-approved full replacement using the same two
            # clicks. Never apply this destructive alternative automatically.
            for k in np.argsort(-scores):
                mask = corrected[k] > 0
                if all(mask[v, u] == tag for (u, v), tag in zip(points, tags)):
                    replacement = mask
                    break
        boxed, scores = predict(dec, embedding, target.shape, prompts(target) + [tap], [2, 3, 1])
        chosen = boxed[scores.argmax()] > 0
        chosen[y, x] = True
        metrics = [iou(m, target) for m in (initial, local, learned, replacement, chosen, scale)]
        # A diagnostic upper bound only. Never used to pick a prediction.
        metrics.append(max(iou(m, target) for m in logits > 0))
        rows.append(metrics)
    return np.array(rows)


def run(cases, enc, dec):
    ref = Path(__file__).parent / "reference"
    first = json.loads((ref / "prompt-ranking.json").read_text())["weights"][0]
    selector = json.loads((ref / "correction-selector.json").read_text())["weights"]
    weights = np.array([first[k] for k in FEATURES]), np.array([selector[k] for k in NAMES])
    results = []
    for name, rgb, whole, part in cases:
        values = compare(rgb, whole, part, enc, dec, *weights)
        print(name, *values.ravel().round(4), flush=True)
        results.append(values)
    for label, rows in zip(("whole", "part"), np.array(results).transpose(1, 0, 2)):
        failed = rows[:, 0] < .5
        print(label, len(rows), "failed first", failed.sum())
        for method, scores in zip(METHODS, rows.T):
            print(method, "IoU", round(scores.mean(), 4), "recovered to .50", (scores[failed] >= .5).sum(),
                  "loss > .10", (scores < rows[:, 0] - .10).sum(),
                  "mean on failures", round(scores[failed].mean(), 4) if failed.any() else None)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("model_dir", type=Path)
    source = parser.add_mutually_exclusive_group(required=True)
    source.add_argument("--remote", action="store_true")
    source.add_argument("archive", type=Path, nargs="?")
    parser.add_argument("--limit", type=int, choices=range(1, 33), default=16)
    args = parser.parse_args()
    if args.remote:
        from remotezip import RemoteZip
        archive = RemoteZip(URL, timeout=45)
    else:
        archive = zipfile.ZipFile(args.archive)
    with archive:
        cases = list(targets(archive, args.limit))
    del archive
    run(cases, session(args.model_dir, "encoder"), session(args.model_dir, "decoder"))
