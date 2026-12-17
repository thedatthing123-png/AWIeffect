"""Prepare the Open Images validation subset for PromptBenchmarkTests. No image dependencies."""
import argparse
import hashlib
import http.client
import io
import json
from pathlib import Path
import struct
import sys
import time
import urllib.request
from zipfile import ZipFile


OUTPUT = Path(__file__).resolve().parents[1] / "Tests" / "Fixtures" / "PromptBenchmark"
SHARD = "https://storage.googleapis.com/openimages/v5/validation-masks/validation-masks-0.zip"
SHARD_SHA = "12681fae2608032d3b9c09d3beb1ee35de21706db125ab4784baa22677817de3"
PHOTOS = "https://open-images-dataset.s3.amazonaws.com/validation/"


def sample(category, mask, photo_sha, mask_sha, photo_size, mask_size, bounds, deep, hard,
           negative, distractor, title, author, url):
    return dict(id=mask[:16], category=category, maskFile=mask, photoSHA256=photo_sha,
                maskSHA256=mask_sha, photoSize=photo_size, maskSize=mask_size, bounds=bounds,
                deep=deep, hard=hard, negative=negative, distractor=distractor,
                credit=dict(title=title, author=author, source=url))


# Frozen mask-space prompts. See docs/PROMPT_BENCHMARK.md for the sampling rule.
CASES = [
    sample("Magpie", "013a1c3dd211f9e7_m012074_683486a9.png",
           "674c8c2f33a3368a160eac5af5aa0cac8af1f5d3335b3132e8bd449ffd60ba48",
           "e59ae9a7b0175f25883b040e25c00bcae404ee1ad53795c690a3436c0ef12a19",
           [1024,683], [1600,1067], [832,46,1438,1027], [1098,435], [1400,985],
           None, None,
           "MAG - Mud Lark", "Melody Ayres-Griffiths", "https://www.flickr.com/photos/melodyayresgriffiths/8082170426"),
    sample("Guitar", "0eedb1a0d3b8ddae_m0342h_eef309e7.png",
           "7ff74ec3ac3364fce9f4937cf4e97492141fd0eec01c646bc8ac2f72e7c311f0",
           "4c75d8f8d870e05b8f0a6b6daeebcd7fb29b54b75603fc7296f9e6e1625dec13",
           [1024,681], [1024,681], [134,77,933,601], [685,260], [176,583],
           None, None,
           "DSC_0207", "steve lodefink", "https://www.flickr.com/photos/lodefink/4806460169"),
    sample("Polar bear", "01439d37d272cf17_m0633h_e540afa2.png",
           "6b086067d9f2e7d8a159be5ef47172e4181bdc06ee4af285f555eb003e084d30",
           "a29bf395893e234b26c5223fd15e81c645b7c4342043983d739927da107e57de",
           [1024,684], [1525,1018], [0,269,666,1018], [291,608], [43,974],
           [1254,499], "01439d37d272cf17_m0633h_04a7db50.png",
           "Da Bears", "Russ", "https://www.flickr.com/photos/89119745@N00/7647574936"),
    sample("Camera", "0b06b1b0df30c863_m0dv5r_65231067.png",
           "f9393508af37750aff9f150cf8318c1e7b55c0ea9648b4c9d3bb191878f8f67e",
           "3ebef2736584f6fb168e7981dea5f8da53d4e2ba25f9c94503636b7424197749",
           [1024,680], [1024,680], [413,129,911,538], [669,353], [564,161],
           None, None,
           "Fuji X100 \"macro\" mode; @ f/2", "Soe  Lin", "https://www.flickr.com/photos/soelin/5822988534"),
    sample("Aircraft", "0843d84adc71896e_m0k5j_f9824944.png",
           "c53c592c74e20d9d349778339eb3a558207c36ac9ab871aa969ee2ffa5046c90",
           "b44ae177cbd7842f77302ccd3b29840ae16ca49e1d3529394b01237a8a30e9f4",
           [1024,545], [1600,850], [79,162,1373,743], [1160,311], [120,717],
           None, None,
           "Thunder Of Niagara 2011", "Ken Mist", "https://www.flickr.com/photos/eyeno/6136218275"),
    sample("Bus", "002f8241bd829022_m01bjv_1ca49bc0.png",
           "ff98eb319e886f808d6b823f013ea4ced9bf790142304fb8b09aa9c0e26c654f",
           "0b4c43bf02e8dc190fde7e4db6b0692e991beecd32e948e39352b58183391735",
           [1024,768], [640,480], [344,166,582,480], [439,234], [540,470],
           [245,324], "002f8241bd829022_m01bjv_cbeb5811.png",
           "Aug02_005", "Joel Dueck", "https://www.flickr.com/photos/otherjoel/987060274"),
    sample("Cat", "0d63660f48902dc5_m01yrx_d08f41b6.png",
           "44f253e977d13abd94a6c5c9aa1589cc922931010b864f3e77f6816ed346a943",
           "a3f89f42633768becce2506776211453ad66d4780ef95d38bb1f02214dacbba2",
           [741,1024], [724,1000], [27,246,724,1000], [406,554], [91,916],
           None, None,
           "Qualé?!?", "Mayla Patrícia", "https://www.flickr.com/photos/maylapatricia/412652687"),
    sample("Elephant", "0032257bf3cd56d0_m0bwd_0j_735acb4e.png",
           "b99fbe6c0f8dc4ae5c5c4dbd5e21178af23b4e7fdf90e440b95a6fa742f7a92d",
           "bad2089695da937253c027efbf0aa01818b7bdcaf650679723a7c28ea7b7e237",
           [1024,768], [1600,1200], [196,213,1519,1200], [518,437], [1268,1103],
           [109,533], "0032257bf3cd56d0_m0bwd_0j_8d4f7e06.png",
           "Untitled", "joaquin uy", "https://www.flickr.com/photos/wakxy/5219758675/"),
]


def verify(data, digest, name):
    if hashlib.sha256(data).hexdigest() != digest:
        raise ValueError(f"Checksum mismatch for {name}")


def fetch(url, digest, limit):
    request = urllib.request.Request(url, headers={"User-Agent": "AWIeffect-PromptBenchmark/1"})
    for attempt in range(4):
        try:
            with urllib.request.urlopen(request, timeout=20) as response:
                data = response.read(limit + 1)
            if len(data) > limit:
                raise ValueError(f"Oversized download from {url}")
            verify(data, digest, url)
            return data
        except (http.client.HTTPException, OSError, ValueError) as exc:
            if attempt == 3:
                raise
            print(f"Retrying {url} after {exc}", file=sys.stderr, flush=True)
            time.sleep(2 ** attempt)


def prepare(check):
    shard = fetch(SHARD, SHARD_SHA, 4_000_000)
    transferred = len(shard)
    assets = {}
    from concurrent.futures import ThreadPoolExecutor
    extra = json.loads(Path(__file__).with_name("prompt_calibration.json").read_text(encoding="utf-8"))
    rows = CASES + extra
    if len(set(r["id"] for r in rows)) != len(rows):
        raise ValueError("Photo overlap across selection splits")

    def download(row):
        return fetch(PHOTOS + row["id"] + ".jpg", row["photoSHA256"], 2_000_000)

    with ZipFile(io.BytesIO(shard)) as masks, ThreadPoolExecutor(max_workers=4) as pool:
        for row, photo in zip(rows, pool.map(download, rows)):
            name = row["id"]
            transferred += len(photo)
            mask = masks.read(row["maskFile"])
            verify(mask, row["maskSHA256"], row["maskFile"])
            w, h = row["maskSize"]
            if struct.unpack(">II", mask[16:24]) != (w, h) or max(w, h, *row["photoSize"]) > 2048:
                raise ValueError(f"Unexpected image sizes for {name}")
            x0, y0, x1, y1 = row["bounds"]
            if not (0 <= x0 < x1 <= w and 0 <= y0 < y1 <= h):
                raise ValueError(f"Invalid bounds for {name}")
            for point in [row["deep"], row["hard"], row["negative"]]:
                if point and not (0 <= point[0] < w and 0 <= point[1] < h):
                    raise ValueError(f"Invalid point for {name}")
            assets[name + ".jpg"] = photo
            assets[name + ".png"] = mask

    manifest = dict(version=1, cases=CASES, calibration=extra, photoBaseURL=PHOTOS, annotationArchive=SHARD,
                    annotationSHA256=SHARD_SHA, annotationCredit="Google Open Images",
                    photoLicense="https://creativecommons.org/licenses/by/2.0/",
                    annotationLicense="https://creativecommons.org/licenses/by/4.0/")
    assets["benchmark.json"] = (json.dumps(manifest, indent=2, sort_keys=True) + "\n").encode()
    if not check:
        OUTPUT.mkdir(parents=True, exist_ok=True)
        for name, data in assets.items():
            (OUTPUT / name).write_bytes(data)
    mode = "Verified in memory" if check else f"Prepared {OUTPUT}"
    print(f"{mode}: {len(rows)} photos, {transferred} source bytes, {sum(map(len, assets.values()))} fixture bytes")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--check", action="store_true", help="Verify sources in memory without writing fixtures")
    prepare(parser.parse_args().check)
