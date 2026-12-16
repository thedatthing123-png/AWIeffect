"""Evaluate an interactive candidate with repeatable prompts, separately from the iOS app.

python scripts/check_prompt_masks.py model_dir DAVIS-2017-trainval-480p.zip
Use --remote in place of the zip to read only the sampled frames via HTTP range requests.
Dependencies: onnxruntime, numpy, opencv-python, Pillow, remotezip (optional).
Download the split ONNX exports from https://huggingface.co/spaces/yunyangx/EfficientSAM/tree/main .
This script never chooses a candidate using ground truth. Oracle prompts are upper bounds.
"""
import os
for key in ("OPENBLAS_NUM_THREADS", "MKL_NUM_THREADS", "OMP_NUM_THREADS"):
    os.environ[key] = "1"

from io import BytesIO
import hashlib
from pathlib import Path
import sys
import time
import zipfile

import cv2
import numpy as np
from PIL import Image

cv2.setNumThreads(1)
SCENES = ("bike-packing", "breakdance", "camel", "car-shadow", "dogs-jump", "gold-fish",
          "india", "judo", "lab-coat", "loading", "parkour", "pigs", "blackswan", "bmx-trees",
          "boat", "boxing-fisheye", "car-roundabout", "dog", "drift-chicane", "hike", "kite-surf",
          "libby", "motocross-jump", "paragliding-launch")
CHECKSUMS = {
    "encoder": "84ed466ffcc5c1f8d08409bc34a23bb364ab2c15e402cb12d4335a42be0e0951",
    "decoder": "a62f8fa5ea080447c0689418d69e58f1e83e0b7adf9c142e2bd9bcc8045c0b11",
}


def session(root, part):
    import onnxruntime as ort
    path = root / f"efficientsam_ti_{part}.onnx"
    if hashlib.sha256(path.read_bytes()).hexdigest() != CHECKSUMS[part]:
        raise ValueError(f"Unexpected model file {path}")
    options = ort.SessionOptions()
    options.intra_op_num_threads = 2
    options.inter_op_num_threads = 1
    options.add_session_config_entry("session.intra_op.allow_spinning", "0")
    return ort.InferenceSession(str(path), options, providers=["CPUExecutionProvider"])


def inside(mask):
    distance = cv2.distanceTransform(mask.astype(np.uint8), cv2.DIST_L2, 5)
    y, x = np.unravel_index(distance.argmax(), mask.shape)
    return [int(x), int(y)], float(distance[y,x])


def evaluate(archive, root, scenes=SCENES):
    encoder, decoder = session(root, "encoder"), session(root, "decoder")
    elapsed = [[], []]
    results = []
    for scene in scenes:
        for index in [0, 3, 7]:
            stem = f"480p/{scene}/{index:05d}"
            with Image.open(BytesIO(archive.read("DAVIS/Annotations/"+stem+".png"))) as im:
                labels = np.array(im)
            with Image.open(BytesIO(archive.read("DAVIS/JPEGImages/"+stem+".jpg"))) as im:
                pixels = np.array(im.convert("RGB"))
            if index == 0:
                subject = 1 + np.bincount(labels.ravel(), minlength=256)[1:255].argmax()
            truth, valid = labels == subject, labels != 255
            if not truth.any():
                continue
            h, w = truth.shape
            t = time.perf_counter()
            features = encoder.run(None, {"batched_images": pixels.transpose(2,0,1)[None].astype(np.float32)/255.0})[0]
            elapsed[0].append(time.perf_counter()-t)

            def infer(points, tags):
                t = time.perf_counter()
                masks, estimates = decoder.run(["output_masks", "iou_predictions"], {
                    "image_embeddings": features,
                    "batched_point_coords": np.array([[points]], dtype=np.float32),
                    "batched_point_labels": np.array([[tags]], dtype=np.float32),
                    "orig_im_size": np.array([h,w], dtype=np.int64),
                })
                elapsed[1].append(time.perf_counter()-t)
                chosen = int(estimates[0,0].argmax())
                prediction = (masks[0,0,chosen] > 0) & valid
                overlap = np.count_nonzero(truth & prediction) / np.count_nonzero(truth | prediction)
                return prediction, overlap

            points, tags = [inside(truth)[0]], [1]
            mask, first = infer(points, tags)
            scores = [first]
            for _ in range(2):
                keep, r1 = inside(truth & ~mask)
                remove, r2 = inside(mask & ~truth)
                if max(r1, r2) > 0:
                    points.append(keep if r1 >= r2 else remove)
                    tags.append(int(r1 >= r2))
                    mask, score = infer(points, tags)
                    scores.append(score)
                else:
                    scores.append(scores[-1])
            ys, xs = np.where(truth)
            # A loose box, expanded by 5 percent of the longer side.
            pad = max(2, round(max(np.ptp(xs),np.ptp(ys)) * 0.05))
            box = [[max(0, xs.min()-pad), max(0, ys.min()-pad)],
                   [min(w-1, xs.max()+pad), min(h-1, ys.max()+pad)]]
            _, boxed = infer(box, [2,3])
            scores.append(boxed)
            results.append(scores)
            print(scene, index, *(f"{x:.4f}" for x in scores), flush=True)
    table = np.array(results)
    print("frames", len(table), "columns: tap, +1 correction, +2 corrections, loose box")
    print("mean IoU", table.mean(axis=0), "median", np.median(table,axis=0))
    print("over .9", (table >= .9).sum(axis=0), "under .5", (table < .5).sum(axis=0))
    print("worse after 2 corrections", (table[:,2] < table[:,0]).sum())
    print("median CPU seconds, encode / decode", *(np.median(row) for row in elapsed))


if __name__ == "__main__":
    if sys.argv[2] == "--remote":
        from remotezip import RemoteZip
        archive = RemoteZip("https://data.vision.ee.ethz.ch/csergi/share/davis/DAVIS-2017-trainval-480p.zip", timeout=30)
    else:
        archive = zipfile.ZipFile(sys.argv[2])
    with archive:
        evaluate(archive, Path(sys.argv[1]))
