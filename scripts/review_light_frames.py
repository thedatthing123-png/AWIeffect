"""Report visual signals for the fixed LIGHT and Ignition review shots.
Pass two motion-review directories from the same fixture, before and after.
Read every original PNG. Never score contact sheets or re-encoded video.
"""
import argparse
from pathlib import Path

import cv2
import numpy as np


def read(folder, effect, frame):
    path = folder / f"awi.{effect}-{frame:02}.png"
    data = cv2.imread(str(path), cv2.IMREAD_COLOR)
    if data is None or data.shape[:2] != (320, 320):
        raise ValueError(f"Expected the 320px review shot at {path}")
    return data[:, :, ::-1].astype(np.float32)


def measures(folder):
    records = []
    for i in range(25):
        rays = read(folder, "volumetricBacklight", i)
        fire = read(folder, "ignition", i)
        # The top and bottom haze bands are free of glyphs and frame borders.
        # A bright band with no edges has low second difference. Also record
        # its range so that switching off the light cannot pass for smoothing.
        gray = rays @ np.array([.2126,.7152,.0722],dtype=np.float32)
        haze = [gray[34:108,16:-16],gray[213:285,16:-16]]
        jumps = np.concatenate([np.abs(np.diff(region,n=2,axis=ax)).ravel()
                                for region in haze for ax in (0,1)])
        spread = np.ptp(np.concatenate(haze))
        # Measure the mass of hot cream-colored pixels and preserved cool
        # source texture in the original image's bright hair. Signal only.
        hair = fire[10:104,92:278]
        clipped = (hair[:,:,0]>=248) & (hair[:,:,1]>=232) & (hair[:,:,2]>=172)
        records.append([np.percentile(jumps,99.5),spread,clipped.mean()*100,hair[:,:,1].std()])
    return np.array(records)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("before",type=Path)
    parser.add_argument("after",type=Path)
    args = parser.parse_args()
    old,new = measures(args.before), measures(args.after)
    print("Average over 25 frames                     prior   current")
    for name,x,y in zip(["Haze curvature p99.5 (8-bit levels)","Haze range (8-bit levels)",
                         "Hair in hot core color (%)","Hair green channel deviation"],
                        old.mean(axis=0),new.mean(axis=0)):
        print(f"{name:40s} {x:7.2f} {y:9.2f}")
    print("Inspect strongest remaining haze steps",np.argsort(new[:,0])[-3:][::-1].tolist())
