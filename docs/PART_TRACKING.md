# Guided Box video tracking

Start Track Part from a confirmed part in Cutout Studio. The tracker follows the selected box in source time, moves the taps with it and compares each new silhouette with the previous accepted mask and the anchor. A pass stops before the next manual key in either direction. Skipped frames stay unchanged and are flagged for review. After two consecutive misses the pass stops. Confirm the target in the new shot before starting again.

## Scene cuts

Two unrelated subjects can have nearly identical silhouettes inside their respective boxes. Before Vision or the part predictor sees a new frame, the tracker now compares a 32 × 24 sRGB thumbnail against the **last accepted frame**. It declines a frame only when both conditions hold.

- The two 64-bin RGB histograms share less than half their pixel mass.
- Mean absolute change across corresponding RGB channels exceeds 48 on the 0–255 scale.

An isolated flash leaves the original reference available for recovery. The first rejected frame of a new shot cannot validate the second one. Camera movement can change many pixels while keeping the palette stable. A slight exposure change can move a flat region between palette bins while changing pixel values very little.

## Reproduction

Use Python with Pillow, NumPy and Swift on the path. Remote runs also use remotezip for byte ranges from the [DAVIS 2017 train/validation archive](https://davischallenge.org/davis2017/code.html). Replace `--remote` with the local 480p ZIP path if available.

```text
python -B scripts/check_part_tracking.py --remote
python -B scripts/check_part_tracking.py --remote --stress
python -B scripts/check_part_tracking.py --remote --held-out
```

The script samples frames 14, 15, 18 and 22 in each clip and uses the largest annotated instance on frame 14. Each pair uses the first member as both the seed and previous mask. The target's true moving rectangle supplies a 48 × 48 silhouette. All ordered pairs of different frames within a clip represent motion in either direction. A second condition places a dark, full-height obstruction over the left third of the second box and removes that portion of its silhouette. A missing target has an empty mask. Pairing frames from different clips simulates a hard cut. Counts are correlated pairs, not independent clips.

The script runs the Swift overlap and scene decisions from `PartTracker.swift`. It substitutes sorted, unique indices for Foundation's IndexSet and uses Pillow to resize frames. The app uses Core Graphics. There are no recorded Vision boxes or MobileSAM predictions in this evaluation.

## Measured decisions

Each entry shows accepted pairs before and after the scene check, followed by total pairs. Fewer accepted cross-clip matches are better.

| Split | Motion | Partial obstruction | Missing target | Cross-clip matches |
| --- | --- | --- | --- | --- |
| Development, 6 clips | 64 → 64 / 72 | 60 → 60 / 72 | 0 → 0 / 72 | 226 → 180 / 480 |
| Stress, 8 clips | 88 → 88 / 96 | 77 → 77 / 96 | 0 → 0 / 96 | 376 → 178 / 896 |
| Held out, 8 more clips | 74 → 74 / 96 | 59 → 59 / 96 | 0 → 0 / 96 | 144 → 46 / 896 |

A more aggressive 70% histogram overlap threshold with 44 levels of mean change rejected four accepted motion pairs on the motocross jump in the stress group. The original conservative thresholds were restored before testing the final eight clips. They blocked 98 of 144 previously accepted cross-clip pairs there. Similar shots can still pass. A sudden lighting change, a fast camera move or a large obstruction could also trigger a false refusal.

Run `PartTrackerTests` on an Apple test host to check thumbnail generation, predictor calls across a cut, flash recovery, forward and reverse manual keys, and cleanup. The replay cannot establish on-device accuracy, recovery of a hidden subject, long-track identity, performance or memory use.
