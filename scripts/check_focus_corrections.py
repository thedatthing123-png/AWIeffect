"""Compare focus-crop corrections against the existing guarded interaction policy.

Run with MODEL_DIR --remote (or --archive PATH). Uses the same EfficientSAM-Ti
weights and first-click ranker on both sides. No retraining on the test scenes.
The simulator supplies synthetic click locations. No ground truth enters refine().
"""
import argparse
import json
import zipfile

from train_prompt_ranker import (Path, np, cv2, Image, BytesIO, inside, iou, session,
                                 FEATURES, REFINEMENT, local_change, features)


def encode(encoder, pixels):
    return encoder.run(None, {"batched_images": pixels.transpose(2, 0, 1)[None].astype(np.float32) / 255.0})[0]


def predict(decoder, embedding, shape, points, tags):
    scores, confidence = decoder.run(["output_masks", "iou_predictions"], {
        "image_embeddings": embedding,
        "batched_point_coords": np.asarray([[points]], dtype=np.float32),
        "batched_point_labels": np.asarray([[tags]], dtype=np.float32),
        "orig_im_size": np.asarray(shape, dtype=np.int64),
    })
    return scores[0, 0], confidence[0, 0]


def refine(previous, pixels, points, tags, encoder, decoder):
    # Segment the part touched by the brush in both directions. For an eraser
    # this predicts the unwanted piece, not a replacement for the whole figure.
    h, w = previous.shape
    x, y = points[-1]
    adding = bool(tags[-1])
    side = min(h, w, max(96, int(1.25 * np.sqrt(previous.sum()))))
    left = int(np.clip(x - side // 2, 0, w - side))
    top = int(np.clip(y - side // 2, 0, h - side))
    roi = np.s_[top:top + side, left:left + side]
    prompts = [[x - left, y - top]]
    labels = [1]
    for (px, py), tag in zip(points[:-1], tags[:-1]):
        if tag != tags[-1] and left <= px < left + side and top <= py < top + side:
            prompts.append([px - left, py - top])
            labels.append(0)
    old = previous[roi]
    # If there is no opposing prompt, protect a stable interior of the retained region.
    if len(prompts) == 1 and old.any() and not adding:
        anchor, distance = inside(old)
        if distance > 4 and np.linalg.norm(np.subtract(anchor, prompts[0])) > 0.2 * side:
            prompts.append(anchor)
            labels.append(0)
    scores, confidence = predict(decoder, encode(encoder, pixels[roi]), old.shape, prompts, labels)
    for n in np.argsort(-confidence):
        if confidence[n] < .6:
            continue
        mask = scores[n] > 0
        if not mask[y-top, x-left] or any(mask[v, u] for u, v in prompts[1:]):
            continue
        # Reject crops truncated through a foreground part. Natural image edges are fine.
        if ((left and mask[:, 0].any()) or (top and mask[0].any()) or
                (left + side < w and mask[:, -1].any()) or (top + side < h and mask[-1].any())):
            continue
        delta = mask & (old != adding)
        _, cc = cv2.connectedComponents(delta.astype(np.uint8), connectivity=8)
        region = cc == cc[y - top, x - left]
        if region.sum() > max(1, previous.sum() * (.45 if adding else .18)):
            continue
        out = previous.copy()
        out[roi][region] = adding
        if all(out[py, px] == tag for (px, py), tag in zip(points, tags)):
            return out
    return previous


def run(archive, root, frames):
    enc, dec = session(root, "encoder"), session(root, "decoder")
    saved = json.loads((Path(__file__).parent / "reference/prompt-ranking.json").read_text())
    weights = np.asarray([saved["weights"][0][k] for k in FEATURES])
    assert not set(REFINEMENT).intersection(saved["training"] + saved["testing"])
    results = []
    attempts = accepted = 0
    for scene in REFINEMENT:
        for frame in frames:
            stem = f"480p/{scene}/{frame:05d}"
            if "DAVIS/Annotations/" + stem + ".png" not in archive.NameToInfo:
                print("absent", scene, frame, flush=True)
                continue
            with Image.open(BytesIO(archive.read("DAVIS/Annotations/" + stem + ".png"))) as im:
                annotation = np.array(im)
            if frame == frames[0]:
                subject = 1 + np.bincount(annotation.ravel(), minlength=256)[1:255].argmax()
            valid, truth = annotation != 255, annotation == subject
            if not truth.any():
                continue
            with Image.open(BytesIO(archive.read("DAVIS/JPEGImages/" + stem + ".jpg"))) as im:
                pixels = np.array(im.convert("RGB"))
            embedding = encode(enc, pixels)
            points, tags = [inside(truth)[0]], [1]
            logits, confidence = predict(dec, embedding, truth.shape, points, tags)
            prev = logits[np.argmax(features(logits, confidence, points, tags, None) @ weights)] > 0
            rows = []
            cache = {}
            for focus in (False, True):
                current = prev
                taps, labels = points.copy(), tags.copy()
                scores = [iou(prev & valid, truth)]
                for _ in range(2):
                    add, a = inside(truth & ~current)
                    remove, b = inside(current & valid & ~truth)
                    if max(a, b) <= 0:
                        scores.append(scores[-1])
                        continue
                    taps.append(add if a >= b else remove)
                    labels.append(int(a >= b))
                    key = tuple(map(tuple, taps)), tuple(labels)
                    if key not in cache:
                        logits, confidence = predict(dec, embedding, truth.shape, taps, labels)
                        cache[key] = logits[confidence.argmax()] > 0
                    candidate = local_change(current, cache[key], taps, labels)
                    if focus and (candidate is current or (candidate ^ current).sum() > .18 * current.sum()):
                        attempts += 1
                        patch = refine(current, pixels, taps, labels, enc, dec)
                        if patch is not current:
                            accepted += 1
                            assert not ((current & ~patch) if labels[-1] else (~current & patch)).any()
                            candidate = patch
                    current = candidate
                    scores.append(iou(current & valid, truth))
                rows.append(scores)
            results.append(rows)
            print("frame", scene, frame, *np.round(np.ravel(rows), 5), flush=True)
    arr = np.asarray(results)
    gain = arr[:, 1, -1] - arr[:, 0, -1]
    print("frames, attempts, accepted", len(results), attempts, accepted)
    print("guarded / focus IoU", arr.mean(axis=0))
    print("losses over .1", (np.diff(arr, axis=2) < -.1).any(axis=2).sum(axis=0))
    print("wins, losses over .05", (gain > .05).sum(), (gain < -.05).sum())


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("model_dir", type=Path)
    source = parser.add_mutually_exclusive_group(required=True)
    source.add_argument("--remote", action="store_true")
    source.add_argument("--archive", type=Path)
    parser.add_argument("--frames", nargs="+", type=int, default=[10, 15, 20, 25, 30, 35])
    args = parser.parse_args()
    if args.remote:
        from remotezip import RemoteZip
        archive = RemoteZip("https://data.vision.ee.ethz.ch/csergi/share/davis/DAVIS-2017-trainval-480p.zip", timeout=60)
    else:
        archive = zipfile.ZipFile(args.archive)
    with archive:
        run(archive, args.model_dir, args.frames)
