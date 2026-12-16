"""Fit a local alpha correction to simulated coarse masks. Run with the archived
skytnt/anime-segmentation manifest (CC0-1.0 dataset card). No image is bundled.
Holdout is partitioned by original image hash before perturbation.
"""
import os
for key in ("OPENBLAS_NUM_THREADS", "MKL_NUM_THREADS", "OMP_NUM_THREADS"):
    os.environ[key] = "1"
import argparse
import hashlib
import json
from pathlib import Path
import cv2
import numpy as np

cv2.setNumThreads(1)
parser = argparse.ArgumentParser()
parser.add_argument("root", type=Path)
parser.add_argument("--adaptive", action="store_true", help="Fit separate soft, medium and hard edge responses")
args = parser.parse_args()
records = json.loads((args.root / "manifest.json").read_text())["records"]
offsets = [(x*r, y*r) for r in (1, 3, 6) for x,y in
           [(1,0),(-1,0),(0,1),(0,-1),(1,1),(-1,-1),(1,-1),(-1,1)]]

def sample(record, index):
    image = args.root / record["image"]
    assert hashlib.sha256(image.read_bytes()).hexdigest() == record["sha256"]
    rgb = cv2.imread(str(image))
    mask = cv2.imread(str(args.root / record["mask"]), 0)
    h,w = mask.shape
    assert rgb.shape[:2] == mask.shape
    scale = min(1, 576/max(w,h))
    w,h = round(w*scale),round(h*scale)
    rgb = cv2.resize(rgb,(w,h),interpolation=cv2.INTER_AREA).astype(np.float32)
    truth = cv2.resize(mask,(w,h),interpolation=cv2.INTER_AREA).astype(np.float32)/255
    rng = np.random.default_rng(index+874)
    # Include already good masks to penalize over-sharpening.
    ratio = [1,2,4,6,8][index % 5]
    coarse = cv2.resize(truth,(max(1,w//ratio),max(1,h//ratio)),interpolation=cv2.INTER_AREA)
    coarse = cv2.resize(coarse,(w,h),interpolation=cv2.INTER_LINEAR)
    if ratio > 1:
        coarse = cv2.GaussianBlur(coarse,(5,5),0.9)
    yy,xx = np.nonzero((coarse > 0.025) & (coarse < 0.975))
    if not len(xx): return
    subset = rng.choice(len(xx),min(len(xx),480),replace=False)
    yy,xx = yy[subset],xx[subset]
    base = coarse[yy,xx]
    color = rgb[yy,xx]
    features = [2*base-1]
    low,high = base.copy(),base.copy()
    mid_low,mid_high = base.copy(),base.copy()
    for start in range(0,24,8):
        same = np.zeros_like(base)
        different = np.zeros_like(base)
        mass = np.zeros_like(base)
        for dx,dy in offsets[start:start+8]:
            y,x = np.clip(yy+dy,0,h-1),np.clip(xx+dx,0,w-1)
            if start==8:
                mid_low,mid_high=np.minimum(mid_low,coarse[y,x]),np.maximum(mid_high,coarse[y,x])
            if start==0:
                low,high=np.minimum(low,coarse[y,x]),np.maximum(high,coarse[y,x])
            distance = np.square(rgb[y,x]-color).sum(axis=1)
            affinity = 1/(1+distance/2400)
            mass += affinity
            same += affinity*(coarse[y,x]-base)
            different += (1-affinity)*(coarse[y,x]-base)
        features.extend([same/(mass+1),different/(9-mass)])
    gate = np.clip((0.65-(high-low))/0.32,0,1)
    return np.stack(features,axis=1)*gate[:,None],base,truth[yy,xx],ratio,high-low,mid_high-mid_low

train, test = [], []
for i,record in enumerate(records):
    part = sample(record, i)
    if part is not None:
        (test if int(record["sha256"],16)%5 == 0 else train).append(part)
    if i%200 == 0: print(i,flush=True)

def pack(rows):
    x,b,y = [np.concatenate([row[i] for row in rows]).astype(np.float64) for i in range(3)]
    # Mid-alpha pixels can change most. Lock high confidence foreground/background.
    x *= (4*b*(1-b))[:,None]
    if args.adaptive:
        # Reuse the extrema from the same two rings sampled by Swift.
        close = np.concatenate([row[4] for row in rows]).astype(np.float64)
        medium = np.concatenate([row[5] for row in rows]).astype(np.float64)
        u = np.clip((close-.13)/.36,0,1)[:,None]
        v = np.clip((medium-.36)/.5,0,1)[:,None]
        x = np.hstack((x*(1-u)*(1-v), x*(1-u)*v, x*u))
    return x,b,y

x,b,y = pack(train)
weights = np.zeros(x.shape[1])
# Give already clean edges extra weight so that the model can abstain.
importance = np.concatenate([np.full(len(r[1]), 5. if r[3] == 1 else 1.) for r in train])
for _ in range(10 if args.adaptive else 16):
    loss = np.maximum(np.abs(x@weights+b-y),0.05)
    wx = x.T * (importance/loss) if args.adaptive else x.T/loss
    weights = np.linalg.solve(wx@x + 8*np.eye(x.shape[1]),wx@(y-b))
print("coefficients", list(map(float,weights)))
print("train/test images",len(train),len(test))
for scale in (0,1,2,4,6,8):
    x,b,y = pack([p for p in test if scale==0 or p[3]==scale])
    delta = x @ weights
    if args.adaptive:
        from evaluate_davis_edges import weights as original
        previous = x @ np.tile(original, 3)
        mid = np.concatenate([r[5] for r in test if scale==0 or r[3]==scale]).astype(np.float64)
        trust = np.clip((mid-.51)/.25,0,1)
        delta = previous + (delta-previous)*trust
    prediction = np.clip(b+np.clip(delta,-0.23,0.23),0,1)
    prediction = np.where(b>=0.5,np.maximum(prediction,128/255),np.minimum(prediction,127/255))
    prediction = np.where(np.abs(prediction-b)<1/255,b,prediction)
    if args.adaptive:
        prediction = np.where(prediction == b, b, np.round(prediction*255)/255)
    print("factor",scale,"count",len(b),"before/after MAE",np.abs(b-y).mean(),np.abs(prediction-y).mean(),
          "before/after threshold error",np.mean((b>=0.5)!=(y>=0.5)),np.mean((prediction>=0.5)!=(y>=0.5)))
