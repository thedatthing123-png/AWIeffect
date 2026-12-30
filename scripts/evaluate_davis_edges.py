"""Independent stress test of IllustrationEdgeModel on DAVIS 2017 480p.
Usage: python scripts/evaluate_davis_edges.py path/to/DAVIS-2017-trainval-480p.zip
Add --instances for separately seeded moving subjects. Cannot assess subject detection or temporal tracking.
"""
from pathlib import Path
from PIL import Image
import io
import sys
import zipfile

import cv2
import numpy as np

cv2.setNumThreads(1)
weights = np.fromstring((Path(__file__).resolve().parents[1] / "App/Media/IllustrationEdgeModel.swift")
                        .read_text().split("weights: [Float] = [")[1].split("]")[0], sep=",")
assert len(weights) == 7
adaptive = np.fromstring((Path(__file__).resolve().parents[1] / "App/Media/IllustrationEdgeModel.swift")
                         .read_text().split("adaptive: [Float] = [")[1].split("]")[0], sep=",")
bank = np.vstack((weights, adaptive.reshape(3,7)))
ink_residual = np.fromstring((Path(__file__).resolve().parents[1] / "App/Media/IllustrationEdgeModel.swift")
                             .read_text().split("residual: [Float] = [")[1].split("]")[0], sep=",")
assert len(ink_residual) == 15


def score(rgb, truth, factor):
    h, w = truth.shape
    coarse = cv2.resize(truth, (w // factor, h // factor), interpolation=cv2.INTER_AREA)
    coarse = cv2.resize(coarse, (w, h), interpolation=cv2.INTER_LINEAR)
    coarse = cv2.GaussianBlur(coarse, (5, 5), 0.9).round().clip(0, 255)
    y, x, base, value = refine(rgb, coarse)
    target = truth[y, x] / 255
    return np.array([len(x), abs(base-target).sum(), abs(value-target).sum(),
                     np.count_nonzero((base >= .5) != (value >= .5))])


def refine(rgb, coarse, *, baseline=False, preserve_soft=False, collect=False, residual=ink_residual):
    h, w = coarse.shape
    y, x = np.nonzero((coarse > 6) & (coarse < 249))
    base = coarse[y, x] / 255
    colors = rgb[y, x]
    lo, hi = base.copy(), base.copy()
    midlo, midhi = base.copy(), base.copy()
    stats = []
    prediction = bank[:,0,None] * (2 * base - 1)
    for i, r in enumerate((1, 3, 6)):
        near, far, mass = [np.zeros_like(base) for _ in range(3)]
        for dx, dy in [(r, 0), (-r, 0), (0, r), (0, -r), (r, r), (-r, -r), (-r, r), (r, -r)]:
            xx, yy = (x + dx).clip(0, w - 1), (y + dy).clip(0, h - 1)
            a = coarse[yy, xx] / 255
            if i == 1:
                midlo, midhi = np.minimum(midlo,a), np.maximum(midhi,a)
            if i == 0:
                lo, hi = np.minimum(lo, a), np.maximum(hi, a)
            affinity = 2400 / (2400 + np.square(rgb[yy, xx] - colors).sum(axis=1))
            mass += affinity
            near += affinity * (a - base)
            far += (1 - affinity) * (a - base)
        if i == 0:
            contrast = 1 - mass / 8
        stats.extend((near / (1 + mass), far / (9 - mass)))
        prediction += bank[:,2*i+1,None] * near / (1 + mass) + bank[:,2*i+2,None] * far / (9 - mass)
    close = ((hi-lo-.13)/.36).clip(0,1)
    medium = ((midhi-midlo-.36)/.50).clip(0,1)
    trust = ((midhi-midlo-.51)/.25).clip(0,1)
    soft = prediction[1]*(1-medium) + prediction[2]*medium
    detail = soft*(1-close) + prediction[3]*close
    prediction = prediction[0] if baseline else prediction[0]*(1-trust) + detail*trust
    gate = ((0.65 - hi + lo) / 0.32).clip(0, 1)
    support = ((midhi-midlo-.53)/.32).clip(0,1) if preserve_soft else 1.
    if not baseline and not preserve_soft and (collect or residual is not None):
        signed = 2 * base - 1
        wide = signed * np.abs(signed)
        features = np.stack([signed, signed*close, signed*medium, signed*trust, wide,
                             wide*close, wide*medium, wide*trust, signed*contrast, *stats], axis=1)
        edge = 4 * gate * base * (1 - base)
        if collect:
            return y, x, base, prediction, features, edge
        prediction += (features @ residual).clip(-0.10, 0.10)
    value = base + support * (4 * gate * prediction * base * (1-base)).clip(-0.23, 0.23)
    value = np.where(base >= .5, np.maximum(128/255, value), np.minimum(127/255, value))
    value = np.where(abs(value-base)*255 >= 1, (255*value).round().clip(0, 255)/255, base)
    return y, x, base, value


def evaluate(archive):
    total = np.zeros(4)
    for scene in ('bear', 'blackswan', 'bmx-trees', 'car-roundabout', 'dance-twirl',
                  'dog', 'drift-straight', 'kite-surf', 'motocross-jump', 'paragliding-launch'):
        values = np.zeros(4)
        for frame in range(4):
            name = f'480p/{scene}/{frame:05d}'
            image = archive.read(f'DAVIS/JPEGImages/{name}.jpg')
            rgb = cv2.imdecode(np.frombuffer(image, np.uint8), cv2.IMREAD_COLOR).astype(np.float32)
            with Image.open(io.BytesIO(archive.read(f'DAVIS/Annotations/{name}.png'))) as mask:
                truth = (np.asarray(mask) > 0).astype(np.float32) * 255
            assert rgb.shape[:2] == truth.shape
            for factor in (2, 4, 8):
                values += score(rgb, truth, factor)
        total += values
        print(scene, values[1:3]/values[0], flush=True)
    print('samples, MAE before/after, classification flips',total[0],total[1:3]/total[0],total[3])
    assert total[3] == 0 and total[2] < total[1]



def evaluate_instances(archive, count=6, probe=refine):
    """Probe a single selected instance through motion, with other subjects left out.
    Use a 9px uncertain band to seed GrabCut and soften the resulting segmentation.
    Ignore DAVIS void labels. Measure residual change in screen space, not flow.
    """
    cv2.setRNGSeed(913)
    results = np.zeros(10)
    for scene in ('bike-packing', 'breakdance', 'camel', 'car-shadow', 'dogs-jump',
                  'gold-fish', 'india', 'judo', 'lab-coat', 'loading', 'parkour', 'pigs'):
        prev = None
        selected = None
        values = np.zeros_like(results)
        for frame in range(count):
            suffix = f'480p/{scene}/{frame:05d}'
            image = archive.read(f'DAVIS/JPEGImages/{suffix}.jpg')
            rgb = cv2.imdecode(np.frombuffer(image, np.uint8), cv2.IMREAD_COLOR)
            with Image.open(io.BytesIO(archive.read(f'DAVIS/Annotations/{suffix}.png'))) as mask:
                labels = np.asarray(mask)
            if selected is None:
                areas = np.bincount(labels.ravel(), minlength=256)[1:255]
                assert areas.max() > 0
                selected = int(areas.argmax()+1)
            valid = labels != 255
            truth = (labels == selected).astype('uint8')
            core = cv2.erode(truth, np.ones((19,19), np.uint8))
            if not core.any():
                prev = None
                continue
            outer = cv2.dilate(truth, np.ones((19,19), np.uint8))
            seed = np.where(core, cv2.GC_FGD, np.where(outer, cv2.GC_PR_BGD, cv2.GC_BGD)).astype('uint8')
            cv2.grabCut(rgb, seed, None, None, None, 2, cv2.GC_INIT_WITH_MASK)
            coarse = cv2.GaussianBlur((seed & 1).astype(np.float32)*255, (9,9), 1.65).round()
            y,x,_,refined = probe(rgb.astype(np.float32),coarse)
            before = coarse.astype(np.float64)/255
            after = before.copy()
            after[y,x] = refined
            edge = (coarse>6) & (coarse<249) & valid
            errors = np.stack([before-truth,after-truth])
            values[0] += 1
            values[1] += edge.sum()
            values[2:4] += np.abs(errors[:,edge]).sum(axis=1)
            values[4] += np.count_nonzero((before>=.5)!=(after>=.5))
            values[5] += np.count_nonzero(((before>=.5)!=truth) & valid)
            values[6] += np.count_nonzero(((after>=.5)!=truth) & valid)
            if prev is not None:
                e, band, ok = prev
                union = (edge|band)&ok&valid
                values[7] += union.sum()
                values[8:10] += np.abs(errors[:,union]-e[:,union]).sum(axis=1)
            prev = errors,edge,valid
        print(scene, int(values[0]), 'MAE',values[2:4]/max(1,values[1]),
              'delta', values[8:10]/max(1,values[7]), flush=True)
        results += values
    print('totals',results,'MAE',results[2:4]/results[1],'delta',results[8:10]/results[7])
    assert results[4] == 0 and results[5] == results[6] and results[0] == 12 * count


def compare_adaptive(archive):
    """Compare old and new responses on the same simulated coarse input.
    The subjects were used for prior comparisons, not fitting the edge model.
    """
    from train_prompt_ranker import REFINEMENT
    totals = np.zeros((4, 6))
    for scene in REFINEMENT:
        previous = [None] * 4
        for frame in (5, 6, 7):
            name = f"480p/{scene}/{frame:05d}"
            data = archive.read(f'DAVIS/JPEGImages/{name}.jpg')
            rgb = cv2.imdecode(np.frombuffer(data, np.uint8), cv2.IMREAD_COLOR).astype(np.float32)
            with Image.open(io.BytesIO(archive.read(f'DAVIS/Annotations/{name}.png'))) as mask:
                labels = np.asarray(mask)
            valid = labels != 255
            truth = ((labels > 0) & valid).astype(np.float32)
            h, w = truth.shape
            for i, factor in enumerate((2, 4, 6, 8)):
                low = cv2.resize(truth*255, (w//factor, h//factor), interpolation=cv2.INTER_AREA)
                coarse = cv2.GaussianBlur(cv2.resize(low, (w,h)), (5,5), .9).round()
                y, x, base, old = refine(rgb, coarse, baseline=True)
                updated = refine(rgb, coarse)[3]
                assert ((old >= .5) == (updated >= .5)).all()
                errors = np.zeros((2,h,w), dtype=np.float32)
                errors[:,y,x] = np.array([old,updated]) - truth[y,x]
                edge = (coarse > 6) & (coarse < 249) & valid
                totals[i,0] += edge.sum()
                totals[i,1:3] += abs(errors[:,edge]).sum(axis=1)
                if previous[i] is not None:
                    old_errors, old_mask = previous[i]
                    overlap = edge & old_mask
                    totals[i,3] += overlap.sum()
                    totals[i,4:] += abs(errors[:,overlap] - old_errors[:,overlap]).sum(axis=1)
                previous[i] = errors, edge
        print(scene, flush=True)
    for factor, row in zip((2,4,6,8,'all'), [*totals, totals.sum(axis=0)]):
        print(factor, 'samples', int(row[0]), 'MAE', row[1:3]/row[0], 'delta', row[4:]/row[3])
    assert (totals[:,2] < totals[:,1]).all() and (totals[:,5] < totals[:,4]).all()


if __name__ == '__main__':
    if sys.argv[1] == '--remote':
        from remotezip import RemoteZip
        source = RemoteZip("https://data.vision.ee.ethz.ch/csergi/share/davis/DAVIS-2017-trainval-480p.zip", timeout=60)
    else:
        source = zipfile.ZipFile(sys.argv[1])
    with source as data:
        if '--adaptive' in sys.argv:
            compare_adaptive(data)
        elif '--instances' in sys.argv:
            evaluate_instances(data)
        else:
            evaluate(data)
