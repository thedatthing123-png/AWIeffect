# Cutout and tracking evidence

These tests exercise the shipped Swift pixel or decision code on Windows. They do not measure iPhone UI latency, Vision or SAM detection quality, full video tracking, or the accuracy of hidden artwork reconstruction.

## Ink edge fit

The existing local archive is [skytnt/anime-segmentation](https://huggingface.co/datasets/skytnt/anime-segmentation), archive hash e4c8abf4a978c7cabb48eed5be9d6dfeab6b4fe070705713ae20216e77d7211d. The recorded train/validation labels and the old training script's SHA-256 rule disagree for 335 of 1,111 images. This fit requires both to agree for training or final scoring. All source hashes are distinct. There is no artist identifier for a stronger artist-disjoint split.

* 734 training images, 201,671 sampled pixels. The small regression shares the existing 24 color taps and adds a bounded correction to partial alpha. Soft Detail and Original bypass it.
* 165 development images, 42 final images, 170 excluded. The same coefficients were used for every final test. No new images or training files ship.
* Compare the previous adaptive output against the new Ink Edges output on the same partially covered pixels, using the paired mask at a maximum side of 480 px. Tests simulate coarse inputs by reducing and then enlarging the supplied masks. Scale 1 uses the supplied mask itself. Lower mean absolute error is better.

| Scale | Partial alpha samples | Previous MAE | New MAE | Better / worse / tied images |
|---|---:|---:|---:|---:|
| 1 | 132,886 | .0037832 | .0032270 | 32 / 8 / 2 |
| 2 | 463,081 | .0734310 | .0708650 | 33 / 9 / 0 |
| 4 | 689,638 | .0657932 | .0604714 | 39 / 3 / 0 |
| 6 | 922,267 | .0776936 | .0719078 | 39 / 3 / 0 |
| 8 | 1,156,464 | .0891635 | .0806436 | 42 / 0 / 0 |

The binary foreground boundary is unchanged by design. These improvements concern fractional coverage only. At 2×, 9 of 42 examples regressed. The original input remains selectable. The Swift/NumPy parity test exercised 3,056,448 samples across 64 generated frames. It found 529 differing bytes, all within one level, and zero classification changes.

## Cropped paper portraits

Both supplied manga portraits previously failed the strict flat-rim test. An opt-in scan route checks for neutral, strongly bimodal ink and paper, floods the open exterior and protects a white garment bounded at the lower crop. The original generic fallback remains strict. The new route passed all 60 foreground/background landmark probes across two source images, each with a whole-image and a tapped selection. This is a targeted regression check on known images. The pre-existing paper suite also passed all 1,240 checks on 124 generated frames.

## Part identity

[The DAVIS 2017 benchmark](https://davischallenge.org/davis2017/code.html) was read by range requests, with four annotated frames per clip and no extracted files. Each comparison uses the ground-truth subject bounding box and shape. The appearance veto uses only selected interior samples. A first candidate rejected zero mismatched pairs, so the next candidate also considers coincident brightness and contrast shifts. These four groups were evaluated for both candidates. They are regression data, not a fresh blind result.

| Group | Clips | Within-shot passes before → after | Cross-shot false accepts before → after |
|---|---:|---:|---:|
| Development | 6 | 64 → 64 / 72 | 180 → 156 / 480 |
| Held-out file list | 8 | 74 → 74 / 96 | 46 → 8 / 896 |
| Stress | 8 | 88 → 88 / 96 | 178 → 140 / 896 |
| Challenge | 6 | 72 → 72 / 72 | 300 → 278 / 480 |

In total the added veto reduced false accepts from 704 to 582 of 2,752 cross-shot pairs. Existing silhouette and scene checks accepted 298 of 336 within-shot pairs. The added gate rejected none of those 298. A similarly lit or similarly colored replacement can still pass, especially in the challenge set. The obstruction probe exercises shape clipping and the existing global scene gate with the original appearance reference. It does not measure color estimation under occlusion.

## Reproduce

Use Python, NumPy, OpenCV, Pillow and Swift. The DAVIS route also needs requests and remotezip, or supply a local archive instead of --remote. The first two portrait probes use the original private folder with names and precise hashes specified by the test. No personal media is committed.

```
python -B scripts/fit_ink_residual.py <existing-anime-archive-folder> --final
python -B scripts/check_edge_inference.py
python -B scripts/check_paper_matte.py
python -B scripts/check_ink_portraits.py <supplied-portrait-folder>
python -B scripts/check_part_tracking.py --remote
python -B scripts/check_part_tracking.py --remote --held-out
python -B scripts/check_part_tracking.py --remote --stress
python -B scripts/check_part_tracking.py --remote --challenge
```
