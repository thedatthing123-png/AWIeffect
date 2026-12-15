# Illustration Edges

This opt-in local alpha refiner runs after subject selection. It does not identify objects, split limbs, generate hidden artwork or replace the Vision model. Live mattes apply it before manual strokes. Auto Box bakes it when enabled. Existing saved and hand-corrected frames are never reprocessed by the toggle. Art Studio has a separate AI Ink Edges action.

## Reproduce

Run python scripts/train_matte_edges.py PATH_TO_MANIFEST_DIRECTORY with NumPy and OpenCV. The private archive contains 1,111 JPG pairs from [skytnt/anime-segmentation](https://huggingface.co/datasets/skytnt/anime-segmentation), labeled CC0-1.0 on its dataset card. Do not commit images. The trainer checks each source image against the manifest and partitions by original SHA-256 modulo five. There were 904 training and 207 evaluation images. The evaluation split informed the second design and is not a final independent benchmark.

Training uses simulated downsampling with blur at factors 2, 4, 6, 8, plus unchanged examples. The seven fitted coefficients use the original alpha and color-weighted differences in eight directions at three scales. The Swift implementation caps movement at 0.23, skips near-solid pixels, gates sharp edges and preserves the 0.5 classification. RGB sampling is bounded to 2048 pixels per side.

## Evaluation

On 99,360 sampled uncertain pixels, version one reduced mean absolute alpha error from 0.14879 to 0.07576 but raised threshold error from 3.40% to 4.07%. It was rejected. The revised fit measured 0.06555 mean error and 3.40% threshold error. The initially clean subset went from zero error to 0.00344, so the feature defaults off. These are pre-quantization Python estimates. The standalone Swift arithmetic check covered 4,352 pixel classifications.

Still required are paired real Vision masks, photographs, hair, line art, translucent materials, moving subjects, independent test data, end-to-end RGB alignment and phone timing. This model cannot correct a missing subject or foreground/background classification.

## Independent video frame check

Run `python scripts/evaluate_davis_edges.py path/to/DAVIS-2017-trainval-480p.zip` using the
[DAVIS 2017 train/validation set](https://davischallenge.org/davis2017/code.html)
(Pont-Tuset et al., *The 2017 DAVIS Challenge on Video Object Segmentation*).
The script uses the first four frames of ten sequences covering people, animals, moving vehicles
and sports. It combines foreground instances and downsamples the reference masks by 2, 4 and 8,
resizes them back and blurs them to simulate uncertain edges. The model weights stayed fixed.

Across 1,682,517 uncertain pixel samples the mean absolute alpha error went from 0.22707
to 0.14349, a 36.8% reduction. All ten sequences improved. No pixel crossed the foreground
classification threshold. These are estimates from the CPU replica of the correction applied
to simulated alpha errors. They measure neither Vision subject detection nor temporal consistency.
The evaluation read ZIP ranges in memory. No DAVIS frames were saved in the repository.

## Moving objects with nearby distractors

Run `python scripts/evaluate_davis_edges.py DAVIS-2017-trainval-480p.zip --instances`
using the [DAVIS 2017 train and validation archive](https://davischallenge.org/davis2017/code.html).
Hold the first frame's largest foreground ID for six consecutive frames on each of
12 sequences. Exclude void labels. Seed GrabCut separately on each frame with a
nine-pixel band around the annotated contour, then soften the result before applying
the unchanged edge weights. This isolates correction of an existing mask.

| Lower is better | Input | Corrected |
| --- | ---: | ---: |
| Mean absolute alpha error on 501,147 uncertain pixels | 0.30125 | 0.23932 |
| Mean absolute change in signed error on 599,593 paired samples | 0.28924 | 0.24513 |
| Wrong binary labels on all valid pixels | 244,316 | 244,316 |

All 12 sequences improved on both continuous measures. Car-shadow showed the
smallest improvement in alpha error. The second measure uses screen coordinates
and the union of adjacent edge bands across 60 pairs. It includes subject motion.
It cannot certify tracking or flicker suppression. No pixel crossed 50% coverage,
so the model cannot recover a missed region or undo selection of a wrong subject.
Measure those failures separately with actual iPhone predictions and corrections.
The evaluation streamed archive ranges into memory and kept no media files.

### Checking the benchmark against Swift

Run `python scripts/check_edge_inference.py` with the optional DAVIS ZIP path.
The driver compiles the app's Swift predict function without the Core Graphics
wrapper. Windows omits the cancellation probe. Synthetic and video probes check
both the classification boundary and preservation of confident pixels.

| Probe | Pixels | Changed by Swift | Different from Python | Maximum byte difference |
| --- | ---: | ---: | ---: | ---: |
| 32 synthetic masks including divisors 1 through 4 | 1,528,224 | 102,895 | 288 | 1 |
| 72 DAVIS frames | 29,675,520 | 494,815 | 437 | 1 |

The synthetic cases include one-pixel dimensions, widths up to 8191, and both
sides of the cutoffs. The two implementations agreed on the binary label of
every sample. These checks omit image decoding, mask selection and tracking.
