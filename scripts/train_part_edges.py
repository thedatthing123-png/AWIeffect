"""Probe a small residual estimator on real MobileSAM masks. No model data is written.
Usage: python -B scripts/train_part_edges.py [--alpha]
Requires numpy, opencv-python, Pillow and onnxruntime. See docs/PART_EDGES.md.
"""
import argparse
import io
import os
from urllib.request import urlopen
from zipfile import ZipFile

for key in ("OMP_NUM_THREADS", "MKL_NUM_THREADS", "OPENBLAS_NUM_THREADS", "NUMEXPR_NUM_THREADS"):
    os.environ[key] = "1"

import cv2
import numpy as np
import onnxruntime as ort
from PIL import Image

from prepare_prompt_benchmark import CASES, PHOTOS, SHARD, SHARD_SHA, fetch

cv2.setNumThreads(1)
cv2.ocl.setUseOpenCL(False)
ROOT = ("https://huggingface.co/moonbox-dev/MobileSAM-ONNX/resolve/"
        "b9c04f7aa9855152521728def8ac956f8746ed03/fp16/")
ENC = "69e5ab89f4aa8b10350e147dc33f3b280b6dcac1c9791cf315b818ecf2c984a3"
DEC = "6d0602745ee8f93e8c57d9f660d824fbfec1cfd600b9ee8a060638e076feb266"
TRAIN = (
    "0e06a2c8ec61797b_m025dyy_0dd65587.png",  # Box
    "0411dd1941790d58_m016m2d_e4b3f55a.png",  # Skull
    "05623fae2071cf99_m01b638_20970fba.png",  # Boot
    "0d015e83e8534047_m03jbxj_00b9e343.png",  # Light switch
    "0273f487d52c16d2_m0ccs93_7d05a01a.png",  # Canary
    "0ebfc9f8629ebe88_m09ddx_8591ceba.png",  # Duck
    "0a2c6ef66896fb92_m06k2mb_163a795a.png",  # High heels
    "0d6e80678b23b16b_m071qp_c1c00f41.png",  # Squirrel
    "0483900e6425b41a_m03q5c7_eb6d00f5.png",  # Saucer
    "08ba379bdd9b7a70_m08pbxl_96199a9f.png",  # Monkey
    "0a72fef43a51c479_m02hj4_8ce104fe.png",  # Dolphin
    "02a4749df3d7a0c9_m03bj1_43f7719f.png",  # Panda
    "02bf943ecacd2d12_m0cmf2_47cd5458.png",  # Fixed-wing aircraft
    "09ca65e2cb286877_m03fwl_4b0df497.png",  # Goat
    "00ecc67a6c3a048c_m0bt9lr_df22b733.png",  # Dog
    "02c4928fc4620c87_m0f6wt_ff7e6b16.png",  # Falcon
    "0543ad6f9b0f0927_m01dwwc_b09505e2.png",  # Pancake
    "0e0924847072dd90_m07j87_b0635dfe.png",  # Tomato
    "004e21eb2e686f40_m0fszt_84f626cc.png",  # Cake
    "00ec74f564bd4425_m0h2r6_2c24a625.png",  # Van
)

EXTRA = (
    "079012bc764b139b_m08hvt4_f3696d70.png",  # Jug
    "003e1e6baff436f7_m0fm3zh_8ab77d5f.png",  # Flowerpot
    "0eda15360745effb_m078jl_840f0bdf.png",  # Snake
    "04ce0bea454a0696_m01xq0k1_62729251.png",  # Cattle
    "0230e5c5384d3507_m025nd_4a9fa475.png",  # Christmas tree
    "04c85ec551632f15_m0dbzx_a7aa2ee7.png",  # Mule
    "0b5e89a49ffe9399_m046dlr_70096f5f.png",  # Alarm clock
    "0413e3572a054332_m01lrl_1899b105.png",  # Carnivore
    "0c075370f48f10b7_m03120_308c9794.png",  # Flag
    "0d7726d7d5cd9640_m07bgp_1da0e66f.png",  # Sheep
    "0b7fa9b3bb291bd3_m0cnyhnx_b298009d.png",  # Bull
    "09c6ddd2c210450e_m01yx86_5e217129.png",  # Bronze sculpture
    "01463f5494340d3d_m09b5t_457eba0c.png",  # Chicken
    "031720efe00a754b_m015p6_5b21ebdf.png",  # Bird
)


def session(name, digest):
    opts = ort.SessionOptions()
    opts.intra_op_num_threads = opts.inter_op_num_threads = 1
    opts.enable_cpu_mem_arena = False
    opts.enable_mem_pattern = False
    opts.log_severity_level = 3
    model = fetch(ROOT + name + ".onnx", digest, 18_000_000)
    return ort.InferenceSession(model, opts, providers=["CPUExecutionProvider"])


def prompt(truth):
    binary = (truth >= 128).astype(np.uint8)
    x, y, w, h = cv2.boundingRect(binary)
    dist = cv2.distanceTransform(np.pad(binary, 1), cv2.DIST_L2, cv2.DIST_MASK_PRECISE)[1:-1, 1:-1]
    v, u = np.unravel_index(dist.argmax(), dist.shape)
    h0, w0 = truth.shape
    return np.array([[u + .5, v + .5], [x - .05*w, y - .05*h],
                     [x + 1.05*w, y + 1.05*h]], np.float32).clip((0, 0), (w0, h0))


def predict(rgb, truth, enc, dec):
    height, width = truth.shape
    scale = 1024 / max(height, width)
    w, h = int(width * scale + .5), int(height * scale + .5)
    raw = cv2.resize(rgb, (w, h), interpolation=cv2.INTER_LINEAR).astype(np.float32)
    raw -= np.array([123.675, 116.28, 103.53], np.float32)
    raw /= np.array([58.395, 57.12, 57.375], np.float32)
    tensor = np.zeros((1, 3, 1024, 1024), np.float32)
    tensor[0, :, :h, :w] = raw.transpose(2, 0, 1)
    embedding = enc.run(None, {"image": tensor})[0]
    marks = prompt(truth)
    points = (marks * [w / width, h / height]).astype(np.float32)
    scores, low = dec.run(["iou_predictions", "low_res_masks"], {
        "image_embeddings": embedding, "point_coords": points[None],
        "point_labels": np.array([[1, 2, 3]], np.float32),
        "mask_input": np.zeros((1, 1, 256, 256), np.float32),
        "has_mask_input": np.zeros(1, np.float32),
        "orig_im_size": np.array([height, width], np.float32)})
    u, v = map(int, marks[0])
    # Match the app's choice between the three non-primary masks, not the box-only token.
    for k in np.argsort(-scores[0, 1:]) + 1:
        x = (np.arange(width, dtype=np.float32) + .5) * (w / (4*width)) - .5
        y = (np.arange(height, dtype=np.float32) + .5) * (h / (4*height)) - .5
        x, y = x.clip(0, 255), y.clip(0, 255)
        ix, iy = x.astype(int), y.astype(int)
        dx, dy = x - ix.astype(np.float32), y - iy.astype(np.float32)
        row = low[0, k]
        cols = row[:, ix] * (1-dx) + row[:, np.minimum(ix+1, 255)] * dx
        logits = cols[iy] * (1-dy[:, None]) + cols[np.minimum(iy+1, 255)] * dy[:, None]
        if logits[v, u] > 0:
            mask = np.rint((.5 + .4 * logits).clip(0, 1) * 255).astype(np.uint8)
            return mask, float(scores[0, k])
    return None, 0.


def examples(names, archive):
    for name in names:
        with urlopen(PHOTOS + name[:16] + ".jpg", timeout=20) as response:
            data = response.read(2_000_001)
        assert len(data) <= 2_000_000
        with Image.open(io.BytesIO(data)) as im:
            rgb = np.asarray(im.convert("RGB"))
        with Image.open(io.BytesIO(archive.read(name))) as mask:
            truth = np.asarray(mask.resize(im.size, Image.Resampling.NEAREST).convert("L"))
        yield name[:16], rgb, truth


def alpha_examples():
    from check_soft_mattes import archive, decode
    with archive("gt") as masks, archive("input") as photos:
        for name in sorted(n for n in masks.namelist() if n.endswith(".png") and "/" not in n):
            truth = decode(masks, name, cv2.IMREAD_GRAYSCALE).astype(np.uint8)
            rgb = decode(photos, name, cv2.IMREAD_COLOR)[:, :, ::-1].astype(np.uint8)
            yield name, rgb, truth


def features(rgb, alpha):
    h, w = alpha.shape
    y, x = np.nonzero((alpha > 6) & (alpha < 249))
    a = alpha[y, x].astype(np.float32) / 255
    center = rgb[y, x].astype(np.float32)
    fields = []
    # For a foreground/background pair, project the center color onto its RGB segment.
    # Low contrast, poor reconstruction or similar endpoint alphas reduce its weight.
    for r in (1, 2, 4, 6):
        total = np.zeros_like(a)
        mass = np.zeros_like(a)
        for dx, dy in [(r, 0), (0, r), (r, r), (r, -r)]:
            x0, y0 = (x-dx).clip(0, w-1), (y-dy).clip(0, h-1)
            x1, y1 = (x+dx).clip(0, w-1), (y+dy).clip(0, h-1)
            a0 = alpha[y0, x0].astype(np.float32) / 255
            a1 = alpha[y1, x1].astype(np.float32) / 255
            p = rgb[y0, x0].astype(np.float32)
            diff = rgb[y1, x1].astype(np.float32) - p
            c = center - p
            d2 = np.square(diff).sum(axis=1)
            t = ((c*diff).sum(axis=1) / np.maximum(1, d2)).clip(0, 1)
            residual = np.square(c - t[:, None]*diff).sum(axis=1)
            quality = ((np.abs(a1-a0)-.70)/.25).clip(0, 1)
            quality *= d2/(d2+2400) * (1200/(1200+residual))
            total += quality * (a0 + (a1-a0)*t - a)
            mass += quality
        fields.append(total/np.maximum(1, mass))
    return y, x, np.stack(fields, axis=1)


def fit(samples, enc, dec):
    terms, targets = [], []
    used = 0
    for name, rgb, truth in samples:
        coarse, score = predict(rgb, truth, enc, dec)
        if score < .75:
            print("train abstain", name, score, flush=True)
            continue
        y, x, features_i = features(rgb, coarse)
        sampled = np.any(features_i != 0, axis=1)
        if not sampled.any():
            continue
        used += 1
        terms.append(features_i[sampled])
        targets.append((truth[y, x].astype(np.float32)-coarse[y, x])[sampled]/255)
    # Robust ridge regression with fixed scale and regularization.
    X = np.vstack(terms).astype(np.float64)
    Y = np.concatenate(targets).astype(np.float64)
    coeff = np.zeros(X.shape[1])
    for _ in range(8):
        weight = 1 / np.maximum(.15, np.abs(Y - X @ coeff))
        Xw = X.T * weight
        coeff = np.linalg.solve(Xw @ X + 10*np.eye(X.shape[1]), Xw @ Y)
    print("trained", used, "images", len(Y), "pixels", coeff, flush=True)
    return coeff.astype(np.float32)


def refine(rgb, alpha, score, coeff):
    if not np.isfinite(score) or score < .75:
        return alpha
    y, x, feat = features(rgb, alpha)
    delta = (feat @ coeff).clip(-.18, .18)
    pred = alpha.copy()
    pred[y, x] = np.rint(alpha[y, x]+delta*255).clip(1, 254).astype(np.uint8)
    return pred


def compare(target, before, after):
    b = before >= 128
    t = target >= 128
    p = after >= 128
    e0 = np.abs(target.astype(np.int16)-before)
    e1 = np.abs(target.astype(np.int16)-after)
    band = cv2.morphologyEx(t.astype(np.uint8), cv2.MORPH_GRADIENT, np.ones((7,7),np.uint8)).astype(bool)
    soft = (target > 12) & (target < 243)
    # Pool absolute errors by the number of pixels, but average IoU by image.
    return np.array([band.sum(),e0[band].sum(),e1[band].sum(),int((b!=t).sum()),int((p!=t).sum()),
                     soft.sum(),e0[soft].sum(),e1[soft].sum(),int((before!=after).sum()),e0.sum(),e1.sum(),
                     (b&t).sum()/(b|t).sum(),(p&t).sum()/(p|t).sum(), int((b!=p).sum())])


def report(name, rows):
    if not rows:
        return
    a = np.stack(rows)
    s = a.sum(0)
    print(name, len(rows), "band", np.round(s[1:3] / s[0], 5),
          "soft", np.round(s[6:8] / max(1, s[5]), 5),
          "errors", s[3:5].astype(int), "changes", int(s[8]), "flips", int(s[13]),
          "L1", s[9:11].astype(int), "meanIoU", np.round(a[:, 11:13].mean(0), 7),
          "win/loss", int((a[:, 10] < a[:, 9]).sum()), int((a[:, 10] > a[:, 9]).sum()), flush=True)


def evaluate(tag, samples, enc, dec, coeff):
    rows, clean, good = [], [], []
    for name, rgb, truth in samples:
        alpha, score = predict(rgb, truth, enc, dec)
        if alpha is None:
            print("conflict", name, flush=True)
            continue
        out = refine(rgb, alpha, score, coeff)
        c = compare(truth, alpha, out)
        rows.append(c)
        if c[11] >= .90:
            good.append(c)
        if tag == "alpha":
            clean.append(compare(truth, truth, refine(rgb, truth, 1., coeff)))
        print(name, round(score, 2), round(c[11], 3), int(c[10]-c[9]), int(c[4]-c[3]), flush=True)
    report(tag, rows)
    report(tag + " good", good)
    report(tag + " pristine", clean)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--alpha", action="store_true", help="Also test released alpha pairs for personal experiments")
    args = parser.parse_args()
    benchmark = [r["maskFile"] for r in CASES]
    all_names = TRAIN + EXTRA + tuple(benchmark)
    if len(set(name[:16] for name in all_names)) != len(all_names):
        raise ValueError("Photo overlap between splits")
    enc, dec = session("encoder", ENC), session("decoder", DEC)
    with ZipFile(io.BytesIO(fetch(SHARD, SHARD_SHA, 4_000_000))) as archive:
        coef = fit(examples(TRAIN, archive), enc, dec)
        evaluate("extra", examples(EXTRA, archive), enc, dec, coef)
        evaluate("benchmark", examples(benchmark, archive), enc, dec, coef)
    if args.alpha:
        evaluate("alpha", alpha_examples(), enc, dec, coef)
