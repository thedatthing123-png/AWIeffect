"""Fit a seven-feature residual to differences in IoU between tap-safe masks.

Pass candidates.json from the simulator to stdin, or use collect_part_choices.py.
The 60 training photos are split by ID during cross validation. All prompts from
each ID stay together. The fixed model and margin never use test labels.
"""
import json
import sys
import os
from collections import defaultdict
from itertools import combinations

os.environ["OPENBLAS_NUM_THREADS"] = "1"
import numpy as np


def fit(groups):
    # A weak prior toward the original score prevents large weights on
    # near-identical hypotheses. Only differences within one prompt are fitted.
    prior = np.eye(7)[0]
    gram = np.eye(7)
    rhs = prior.copy()
    for rows in groups:
        for a, b in combinations(rows, 2):
            delta = np.array(a["values"]) - b["values"]
            scale = 2 / (len(rows)*(len(rows)-1))
            gram += scale * np.outer(delta, delta)
            rhs += scale * delta * (a["iou"] - b["iou"])
    return np.linalg.solve(gram, rhs)


def compare(rows, weights):
    if rows[0]["index"] == -1:
        return np.zeros(3)
    xs = np.stack([r["values"] for r in rows])
    old = int(xs[:, 0].argmax())
    predicted = xs @ weights
    new = int(predicted.argmax())
    if predicted[new]-predicted[old] < .03:
        new = old
    return np.array([rows[old]["iou"], rows[new]["iou"], max(r["iou"] for r in rows)])


def summary(tag, results):
    values = np.stack(results)
    diff = values[:, 1] - values[:, 0]
    print(tag, len(values), "model, fit, oracle", values.mean(axis=0).round(5),
          "wins, losses", int((diff > 0).sum()), int((diff < 0).sum()),
          "worst", round(float(diff.min()), 5),
          "clean losses", int(((values[:, 0] >= .9) & (diff < 0)).sum()),
          "alternatives gaining 5+ points", int(((values[:, 2]-values[:, 0]) >= .05).sum()))


def train(data):
    groups = defaultdict(list)
    ids = {}
    for r in data:
        key = (r['id'], r['group'])
        if ids.setdefault(r['id'], r['split']) != r['split']:
            raise ValueError('photo leakage')
        if r['index'] >= 0 and (len(r['values']) != 7 or not np.isfinite(r['values']).all()):
            raise ValueError('invalid input')
        groups[key].append(r)
    train = sorted(i for i in ids if ids[i] == 'train')
    assert len(train) == 60 and len(ids) == 92 and list(ids.values()).count('holdout') == 24
    assert len(groups) == 212 and all(len(set(r['index'] for r in rows)) == len(rows)
                                      for rows in groups.values())
    folds = []
    for fold in range(5):
        val = set(train[fold::5])
        coeff = fit(v for (i, _), v in groups.items() if i in train and i not in val)
        folds.extend(compare(v, coeff) for (i, _), v in groups.items() if i in val)
    summary("training out-of-fold", folds)
    weights = fit(v for (i, _), v in groups.items() if i in train)
    print('weights', weights.tolist())
    for split in ('holdout', 'audit'):
        results = [(g, compare(rows, weights)) for (i,g), rows in groups.items() if ids[i] == split]
        summary(split, [v for _,v in results])
        for g in ('standard', 'hard', 'corrected'):
            summary('  ' + g, [v for k,v in results if k == g])


if __name__ == '__main__':
    train(json.load(sys.stdin))
