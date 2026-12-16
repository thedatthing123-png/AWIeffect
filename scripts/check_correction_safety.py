"""Probe monotonic edits and retention of earlier clicks in mask proposals."""
from train_prompt_ranker import alternatives, FEATURES, np


def audit():
    random = np.random.default_rng(964)
    tested = [0, 0]
    for add in (0, 1):
        for _ in range(500):
            previous = random.random((59, 91)) > random.uniform(.02, .98)
            points = [(3, 5), (12, 24), (36, 48)]
            labels = [1, 0, add]
            previous[5, 3], previous[24, 12], previous[48, 36] = True, False, not add
            scores = random.normal(size=(3, *previous.shape))
            scores[0, 48, 36] = 1 if add else -1
            scores[1] = 1 if add else -1
            choices, rows = alternatives(previous, scores, points, labels,
                                         np.zeros((3, len(FEATURES))))
            assert len(choices) == len(rows)
            for mask in choices:
                assert all(mask[y, x] == label for (x, y), label in zip(points, labels))
                if add:
                    assert not (previous & ~mask).any()
                else:
                    assert not (mask & ~previous).any()
                    assert mask.sum() >= 2 * previous.sum() / 3
                tested[add] += 1
    assert min(tested) > 300
    print("Safety probes, erase and add:", tested)


if __name__ == "__main__":
    audit()
