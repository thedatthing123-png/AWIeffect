"""Train a lightweight selector for local add/subtract actions, offline only.

Run with MODEL_DIR --remote --output PATH. See check_prompt_masks.py for weights.
Test labels define simulated clicks and quality measurements only. No test examples
enter the fit. Every candidate preserves opposite clicks and only edits one side.
"""
from train_prompt_ranker import SCENES, EXTRA_TRAIN, BLIND, fit
from check_focus_corrections import (Path, np, cv2, Image, BytesIO, inside, iou, session,
                                     FEATURES, REFINEMENT, local_change, features,
                                     encode, predict, refine, argparse, json, zipfile)

NAMES = ("area", "log_area", "extend", "touch", "reach", "fill", "contrast",
         "compact", "support", "other_masks", "add_area", "add_contrast", "confidence",
         "focus", "focus_add", "erase", "log_old_size", "interior", "clipped", "apply")


def describe(old, new, guide, x, y, keep, masks, confidence, focused):
    change = old ^ new
    if not change.any():
        return [0.] * len(NAMES)
    yy, xx = np.where(change)
    area, scale = len(xx), max(1, old.sum())
    radius = np.sqrt(area / np.pi)
    h, w = old.shape
    boundary = change & ~cv2.erode(change.astype('uint8'), np.ones((3, 3), np.uint8)).astype(bool)
    interior = cv2.distanceTransform(change.astype('uint8'), cv2.DIST_L2, 3)[y, x]
    support = (masks[:, change] == keep).mean(axis=1)
    ratio = area / scale
    contrast = np.mean(guide[boundary]) / 255 if boundary.any() else 0
    return [ratio, np.log1p(ratio * 50), radius / min(h, w),
            np.mean((xx == 0) | (xx == w-1) | (yy == 0) | (yy == h-1)),
            np.hypot(xx-x, yy-y).mean() / radius,
            area / ((np.ptp(xx)+1)*(np.ptp(yy)+1)), contrast,
            min(1., 2 * np.pi * radius / max(1, boundary.sum())),
            support[confidence.argmax()], support.mean(), keep * ratio,
            keep * contrast, confidence.max(), focused, focused * keep,
            1-keep, np.log1p(100 * scale / old.size), interior / radius,
            float(np.any(support < .5)), 1.]


def choices(old, rgb, guide, points, tags, logits, confidence, enc, dec):
    masks = logits > 0
    preferred = local_change(old, masks[confidence.argmax()], points, tags)
    actions = [preferred]
    for candidate in [old] + [local_change(old, mask, points, tags) for mask in masks]:
        if not any(np.array_equal(candidate, a) for a in actions):
            actions.append(candidate)
    if preferred is old or (old ^ preferred).sum() > .18 * old.sum():
        patch = refine(old, rgb, points, tags, enc, dec)
        if not any(np.array_equal(patch, a) for a in actions):
            actions.append(patch)
    else:
        patch = None
    desc = np.array([describe(old, a, guide, *points[-1], tags[-1], masks, confidence,
                              a is patch) for a in actions])
    return actions, desc


def samples(archive, scenes, frames, enc, dec, first, trained=None):
    for scene in scenes:
        subject = None
        for frame in frames:
            stem = f"480p/{scene}/{frame:05d}"
            name = "DAVIS/Annotations/" + stem + ".png"
            if name not in archive.NameToInfo:
                continue
            with Image.open(BytesIO(archive.read(name))) as im:
                labels = np.array(im)
            if subject is None:
                subject = 1 + np.bincount(labels.ravel(), minlength=256)[1:255].argmax()
            valid, truth = labels != 255, labels == subject
            if not truth.any():
                continue
            with Image.open(BytesIO(archive.read("DAVIS/JPEGImages/" + stem + ".jpg"))) as im:
                rgb = np.array(im.convert("RGB"))
            grey = cv2.cvtColor(rgb, cv2.COLOR_RGB2GRAY)
            guide = cv2.morphologyEx(grey, cv2.MORPH_GRADIENT, np.ones((3, 3), np.uint8))
            embedding = encode(enc, rgb)
            init = [inside(truth)[0]]
            logit, conf = predict(dec, embedding, truth.shape, init, [1])
            mask = logit[np.argmax(features(logit, conf, init, [1], None) @ first)] > 0
            rows, examples = [], []
            for weights in ([None] if trained is None else [None, trained]):
                current, points, tags = mask, init.copy(), [1]
                scores = [iou(current & valid, truth)]
                for _ in range(2):
                    add, a = inside(truth & ~current)
                    remove, b = inside(current & valid & ~truth)
                    if max(a, b) <= 0:
                        scores.append(scores[-1])
                        continue
                    points.append(add if a >= b else remove)
                    tags.append(int(a >= b))
                    logits, conf = predict(dec, embedding, truth.shape, points, tags)
                    actions, x = choices(current, rgb, guide, points, tags, logits, conf, enc, dec)
                    pick = 0 if weights is None else (x @ weights).argmax()
                    candidate = actions[pick]
                    assert not ((current & ~candidate) if tags[-1] else (~current & candidate)).any()
                    if trained is None and len(actions) > 1:
                        y = np.array([iou(item & valid, truth) for item in actions]) - scores[-1]
                        examples.append((x, y + np.minimum(0., y)))
                    current = candidate
                    scores.append(iou(current & valid, truth))
                rows.append(scores)
            print(scene, frame, *np.round(np.ravel(rows), 5), flush=True)
            yield rows, examples


def run(archive, root, output):
    enc, dec = session(root, "encoder"), session(root, "decoder")
    saved = json.loads((Path(__file__).parent / "reference/prompt-ranking.json").read_text())
    first = np.asarray([saved["weights"][0][k] for k in FEATURES])
    train = SCENES + EXTRA_TRAIN + BLIND
    assert set(train).isdisjoint(REFINEMENT) and len(set(train)) == len(train)
    examples = []
    for _, batches in samples(archive, train, [0, 7, 14], enc, dec, first):
        examples.extend(batches)
    weights = fit(examples)
    output.write_text(json.dumps(dict(training=train, interactions=len(examples),
                                      weights=dict(zip(NAMES, weights))), indent=2))
    print("fit", len(examples), flush=True)
    rows = np.array([row for row, _ in samples(archive, REFINEMENT, range(10, 36, 5), enc, dec, first, weights)])
    print("frames", len(rows), "baseline and reranked", rows.mean(axis=0))
    print("losses over .1", (np.diff(rows, axis=2) < -.1).any(axis=2).sum(axis=0))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("model_dir", type=Path)
    source = parser.add_mutually_exclusive_group(required=True)
    source.add_argument("--remote", action="store_true")
    source.add_argument("--archive", type=Path)
    parser.add_argument("--output", required=True, type=Path)
    args = parser.parse_args()
    if args.remote:
        from remotezip import RemoteZip
        archive = RemoteZip("https://data.vision.ee.ethz.ch/csergi/share/davis/DAVIS-2017-trainval-480p.zip", timeout=60)
    else:
        archive = zipfile.ZipFile(args.archive)
    with archive:
        run(archive, args.model_dir, args.output)
