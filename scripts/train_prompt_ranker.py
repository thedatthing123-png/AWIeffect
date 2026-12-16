"""Train a small mask ranker on DAVIS interaction traces, CPU only.

python scripts/train_prompt_ranker.py MODEL_DIR --remote
See check_prompt_masks.py for dependencies and ONNX checksums. Nothing is installed in
the app. This is a comparison against the frozen model on held-out videos, not a
claim about the quality of the iPhone's Vision segmentation. Only the simulated
editor sees the reference mask. Features and decisions use raw, untrimmed outputs.
"""
from check_prompt_masks import SCENES, session, inside, cv2, np, Image, BytesIO, Path
import argparse
import json
import zipfile

FEATURES = ("model", "stability", "area", "touches_border", "prompt_agreement",
            "tap_clearance", "continuity", "retained", "changed", "respects_intent",
            "candidate_agreement", "compactness")


def iou(a, b):
    return np.count_nonzero(a & b) / max(1, np.count_nonzero(a | b))


def features(logits, estimates, points, tags, previous):
    masks = logits > 0
    rows = []
    x, y = points[0]
    for scores, mask, est in zip(logits, masks, estimates):
        area = int(mask.sum())
        stability = (scores > 1).sum() / max(1, (scores > -1).sum())
        border = np.concatenate([mask[0], mask[-1], mask[1:-1, 0], mask[1:-1, -1]])
        agreement = np.mean([mask[py, px] == bool(tag) for (px, py), tag in zip(points, tags)])
        clearance = cv2.distanceTransform(mask.astype(np.uint8), cv2.DIST_L2, 3)[y, x]
        continuity, retained, changed, intent = 0., 0., 0., 0.
        if previous is not None:
            continuity = iou(mask, previous)
            retained = np.count_nonzero(mask & previous) / max(1, previous.sum())
            delta = int(area) - int(previous.sum())
            difference = int((mask ^ previous).sum())
            changed = difference / mask.size
            intent = (1 if tags[-1] else -1) * delta / max(1, difference)
        consensus = np.mean([iou(mask, other) for other in masks])
        perimeter = int((mask[:, 1:] ^ mask[:, :-1]).sum() + (mask[1:] ^ mask[:-1]).sum() + border.sum())
        rows.append([est, stability, area / mask.size, border.mean(), agreement,
                     min(1., clearance / max(1., np.sqrt(area))), continuity, retained, changed,
                     intent, consensus, min(1., 4 * np.pi * area / max(1, perimeter ** 2))])
    return np.array(rows, dtype=float)


def fit(examples):
    # Within-prompt differences give every interaction its own intercept. Ridge
    # regularization keeps near-identical proposals from driving large weights.
    x = np.vstack([a - a.mean(axis=0) for a, _ in examples])
    y = np.hstack([b - b.mean() for _, b in examples])
    return np.linalg.solve(x.T @ x + 0.5 * np.eye(x.shape[1]), x.T @ y)


# Reserve videos that never informed the initial exploration. Fit a separate
# response to corrections instead of assuming an eraser resembles a first tap.
EXTRA_TRAIN = ("bear", "bmx-bumps", "bus", "car-turn", "crossing", "dance-jump", "dog-agility",
               "elephant", "flamingo", "hockey", "kid-football", "koala", "lady-running", "mallard-fly",
               "motorbike", "paragliding", "sheep", "tennis")
BLIND = ("cat-girl", "classic-car", "color-run", "cows", "dance-twirl", "disc-jockey",
         "dog-gooses", "drone", "goat", "horsejump-low", "lindy-hop", "longboard",
         "lucia", "night-race", "planes-water", "rollerblade", "scooter-gray", "snowboard",
         "soapbox", "soccerball", "stroller", "train", "tuk-tuk", "walking")


# Completely separate evaluation set for the local refinement policy.
REFINEMENT = ("breakdance-flare", "dancing", "dogs-scale", "drift-straight", "drift-turn",
              "horsejump-high", "kite-walk", "mallard-water", "mbike-trick", "miami-surf",
              "motocross-bumps", "rallye", "rhino", "schoolgirls", "scooter-black", "scooter-board",
              "skate-park", "stunt", "surf", "swing", "tractor-sand", "upside-down", "varanus-cage")


def local_change(previous, proposal, points, tags):
    """Restrict edits to a touched component and preserve earlier prompts."""
    x, y = points[-1]
    keep = bool(tags[-1])
    changed = (proposal == keep) & (previous != keep)
    if not changed[y, x]:
        return previous
    _, labels = cv2.connectedComponents(changed.astype(np.uint8), connectivity=8)
    region = labels == labels[y, x]
    area = int(previous.sum())
    # A large disagreement must not let one eraser tap wipe the subject.
    limit = max(2 * area, 0.06 * region.size) if keep else 0.32 * area
    if region.sum() > limit:
        yy, xx = np.ogrid[:region.shape[0], :region.shape[1]]
        radius = max(2, min(0.085 * min(region.shape), np.sqrt(limit / np.pi)))
        region &= (xx - x)**2 + (yy - y)**2 <= radius**2
    for (px, py), label in zip(points[:-1], tags[:-1]):
        if bool(label) != keep and region[py, px]:
            return previous
    result = previous.copy()
    result[region] = keep
    return result


def evaluate(archive, root, output, separate=False, guarded=None):
    encoder, decoder = session(root, "encoder"), session(root, "decoder")
    examples, results = [], []
    training, testing = (SCENES + EXTRA_TRAIN, BLIND) if separate else (SCENES[:12], SCENES[12:])
    if guarded:
        saved = json.loads(guarded.read_text())
        training, testing = (), REFINEMENT
        assert not (set(saved['training']) | set(saved['testing'])).intersection(testing)
        weights = [np.array([row[k] for k in FEATURES]) for row in saved['weights']]
    assert not set(training).intersection(testing)
    for i, scene in enumerate(training + testing):
        train = i < len(training)
        if not guarded and i == len(training):
            if separate:
                weights = [fit([(x, y) for step, x, y in examples if bool(step) == correction])
                           for correction in (False, True)]
            else:
                shared = fit([(x, y) for step, x, y in examples])
                weights = [shared, shared]
            print("training prompts", len(examples), flush=True)
            if output:
                output.write_text(json.dumps({"training": training, "testing": testing,
                                              "weights": [dict(zip(FEATURES, w.tolist())) for w in weights]}, indent=2))
        for index in [0, 3, 7]:
            stem = f"480p/{scene}/{index:05d}"
            with Image.open(BytesIO(archive.read("DAVIS/Annotations/" + stem + ".png"))) as im:
                labels = np.array(im)
            if index == 0:
                subject = 1 + np.bincount(labels.ravel(), minlength=256)[1:255].argmax()
            truth, valid = labels == subject, labels != 255
            if not truth.any():
                continue
            with Image.open(BytesIO(archive.read("DAVIS/JPEGImages/" + stem + ".jpg"))) as im:
                pixels = np.array(im.convert("RGB"))
            emb = encoder.run(None, {"batched_images": pixels.transpose(2,0,1)[None].astype(np.float32)/255.0})[0]

            def interact(start, model):
                points, tags, prev, trace = [start], [1], None, []
                for step in range(3):
                    logits, estimates = decoder.run(["output_masks", "iou_predictions"], {
                        "image_embeddings": emb,
                        "batched_point_coords": np.array([[points]], dtype=np.float32),
                        "batched_point_labels": np.array([[tags]], dtype=np.float32),
                        "orig_im_size": np.array(truth.shape, dtype=np.int64),
                    })
                    logits, estimates = logits[0, 0], estimates[0, 0]
                    x = features(logits, estimates, points, tags, prev)
                    if model is None or (guarded and step):
                        score = estimates
                    else:
                        score = x @ model[int(step != 0)]
                        if separate and step:
                            # Keep previous taps and favor a high model confidence
                            # once the prompt is more specific than one point.
                            score = 0.5 * score + 0.5 * estimates + 2 * x[:, FEATURES.index("prompt_agreement")]
                    choice = int(np.argmax(score))
                    proposal = logits[choice] > 0
                    if guarded and step and model is not None:
                        proposal = local_change(prev, proposal, points, tags)
                    prev = proposal
                    if train:
                        scores = np.array([iou((m > 0) & valid, truth) for m in logits])
                        examples.append((step, x, scores))
                    trace.append(iou(prev & valid, truth))
                    if step == 2:
                        break
                    add, a = inside(truth & ~prev)
                    remove, b = inside(prev & valid & ~truth)
                    if max(a, b) <= 0:
                        trace.extend([trace[-1]] * (2 - step))
                        break
                    points.append(add if a >= b else remove)
                    tags.append(int(a >= b))
                return trace

            tap = inside(truth)[0]
            base = interact(tap, None)
            if train:
                # Vary the first tap within training scenes only.
                ys, xs = np.where(truth)
                j = np.random.default_rng(31*i + index).integers(len(xs))
                interact([int(xs[j]), int(ys[j])], None)
                print("train", scene, index, flush=True)
            else:
                candidate = interact(tap, weights)
                results.append([base, candidate])
                print("test", scene, index, *(round(v, 4) for v in base + candidate), flush=True)
    table = np.array(results)
    print("held out", len(table), "frames. Rows: model, ranker. Columns: tap, +1, +2")
    print("mean IoU", table.mean(axis=0))
    print("below .5", (table < .5).sum(axis=0))
    print("losses > .1 after any correction", (np.diff(table, axis=2) < -.1).any(axis=2).sum(axis=0))
    print("final wins / losses over .05", (table[:,1,2] > table[:,0,2]+.05).sum(), (table[:,1,2] < table[:,0,2]-.05).sum())


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("model_dir", type=Path)
    src = parser.add_mutually_exclusive_group(required=True)
    src.add_argument("--remote", action="store_true")
    src.add_argument("--archive", type=Path)
    parser.add_argument("--output", type=Path)
    parser.add_argument("--separate", action="store_true", help="Fit separate first-tap and correction models and use the larger split.")
    parser.add_argument("--guarded", type=Path, help="Test a saved first-tap ranker with bounded local corrections on fresh scenes.")
    args = parser.parse_args()
    if args.remote:
        from remotezip import RemoteZip
        archive = RemoteZip("https://data.vision.ee.ethz.ch/csergi/share/davis/DAVIS-2017-trainval-480p.zip", timeout=60)
    else:
        archive = zipfile.ZipFile(args.archive)
    with archive:
        evaluate(archive, args.model_dir, args.output, args.separate, args.guarded)
