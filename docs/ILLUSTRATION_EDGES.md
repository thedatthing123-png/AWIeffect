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

## Motion and local corrections

The original motion-aware cleanup was measured with `python scripts/check_temporal_masks.py path/to/DAVIS-2017-trainval-480p.zip` and the [DAVIS dataset](https://davischallenge.org/davis2017/code.html). The checker extracts the current Swift temporal cleanup from CutoutBake. In each of 12 sequences it chooses the largest first-frame instance, halves both dimensions, discards void pixels across three frames and scores six center frames. The total is 7,418,880 valid pixels per condition. For the noisy run it flips each label independently with probability 0.004 and seed 806. The later moving-edge test below compares against this version.

| Input | Initial errors | Three-frame median | Motion-aware cleanup |
| --- | ---: | ---: | ---: |
| Clean annotations | 0 | 9,577 | 1,618 |
| Flipped masks | 29,878 | 10,980 | 3,128 |

On noisy input the new filter corrected 7,881 misses from the median and introduced 29 regressions. This measures loss of fine detail when the object moves. It does not measure automatic selection, tracking or recovery after occlusion.

New Keep and Remove gestures limit their search around the stroke. Replay mixed manual and assisted corrections in chronological order. A reopened earlier project retains the prior reach when the optional local flag is absent.

Run `python scripts/check_ink_repair.py` for parallel lines and isolated lines at varied angles and gap sizes. The smallest paired round selection improved from about 0.57 F1 to 0.924 after using the incoming line tangents. Check neighboring paper and thin parallel gaps at full size. The method fills continuing strokes inside the selection. Reconstructing unseen objects and textures needs a separate model and evaluation.

### Preserving narrow moving edges

The three-frame cleanup used to require the same two neighboring pixels to change with the center on both sides of a frame. A three-pixel-wide part moving two pixels per frame could develop a slit. Now the leading and trailing edges can support separate transitions. Each transition still needs two neighbors changing in the same direction. Isolated specks and changes supported on only one side still receive the median. This affects new Auto Box mattes. Saved pixels, live automatic masks and hand corrections keep their existing behavior.

Run `python -B scripts/check_moving_edges.py --remote --held-out` to compare both Swift implementations. Use a local DAVIS 2017 train/validation 480p ZIP instead of `--remote` if available. A shallow checkout can pass `--baseline PATH` to the CutoutBake.swift from bb355f1. The comparison uses the largest instance of frame 17 in eight clips held out of this motion experiment and scores frames 18–20. Each pixel averages a 2 × 2 annotation block. Exclude blocks with a void label in any of the three frames. Coverage approximates antialiasing. Binary masks threshold it at 128. Each condition scores 2,479,680 valid pixels with seed 50931.

| Input | Total absolute alpha error in byte levels, before → after | Improved pixels | Worse pixels | Threshold errors, before → after |
| --- | ---: | ---: | ---: | ---: |
| Binary | 217,515 → 189,210 | 111 | 0 | 853 → 742 |
| Binary with 0.4% random flips | 514,590 → 485,010 | 116 | 0 | 2,018 → 1,902 |
| Coverage | 61,723 → 47,437 | 143 | 0 | 247 → 198 |
| Coverage with 0.4% flips and ±15 jitter | 8,135,230 → 8,120,378 | 150 | 0 | 4,316 → 4,276 |
| Binary with 12% flips along the contour | 1,577,430 → 1,526,175 | 208 | 7 | 6,186 → 5,985 |
| Coverage with ±56 jitter along the contour | 885,281 → 872,358 | 158 | 15 | 3,220 → 3,175 |

The contour includes any pixel whose 3 × 3 neighborhood crosses the binary boundary. The clips improved in aggregate in all six conditions. Individual errors remain possible when nearby noise mimics motion. These are [annotated video silhouettes](https://davischallenge.org/davis2017/code.html) with synthetic corruption. They do not measure Vision detection, true hair transparency or phone performance.

## Small brush benchmark

Use scripts/check_smart_strokes.py with the DAVIS ZIP path. Append --held-out for a separate group of 12 sequences. Each group has 144 Keep and 144 Remove taps placed inside a simulated 8 px edge error. Count threshold crossings where the stroke corrects a mistake or damages a previously correct pixel. The new reach is 1.75 brush radii for Keep and 1.35 for Remove.

| Set | Tap | Corrected | Damaged | Beyond reach + 1 px |
| --- | --- | ---: | ---: | ---: |
| Development | Keep | 14,173 | 1,531 | 0 |
| Development | Remove | 10,847 | 574 | 0 |
| Held out | Keep | 13,295 | 1,145 | 0 |
| Held out | Remove | 10,256 | 527 | 0 |

The previous 2.5 radius candidate corrected 17,666 and damaged 2,559 pixels on held-out Keep taps. We chose the tighter radius for local corrections. Longer intentional strokes can cover a larger area. Tap positions came from the annotations, so these results do not estimate the success rate of freehand corrections.

### Multi-point correction on independent photographs

The two editing surfaces pass Smart strokes to `CutoutEngine.applyCorrections`. The flood in `VisionTools.swift` compares each candidate pixel with the mean color of all sampled points. A single unusual color anywhere on a long stroke can raise the allowed RGB difference from 60 to 180. We tested whether also limiting the sum of absolute RGB differences between adjacent flood pixels to 90 or 65 would protect edges. Both candidates keep the original local reach, touch seeds, painted footprint and smoothing.

Run `python -B scripts/check_cutout_strokes.py --remote` for the pilot and repeat with `--held-out` for the independent comparison. Use NumPy, Pillow, OpenCV, requests and Swift. The script inserts the experimental checks into a temporary Swift copy and replays the app's actual correction code. With the check disabled, a separate comparison against the unmodified source produced byte-identical masks on 24 synthetic gestures. No dataset or experimental gate ships with the app.

The [DIS5K test set](https://xuebinqin.github.io/dis/index.html) has four groups by shape complexity. Use the [hosted image and mask previews](https://huggingface.co/datasets/nobg/DIS5K/tree/3c632dedee16afc4f9c3285d12f7413f616cecfe) under the dataset terms. In each group take the first eligible pair within 25 rows of each requested offset. Require at least 200 px on the short side, at most 3.2 megapixels and at most 2.5 MB per preview. Pilot offsets were 30 and 275, held-out offsets 90, 190, 385 and 475. The held-out rows were 91/193/385/475, 91/194/385/478, 94/190/391/479 and 91/200/395/479 for groups 1 through 4 respectively. They include furniture, vehicles, graphics, a musical instrument, a sailboat and intricate structures. All 16 photos were separate from the pilot and the earlier DAVIS brush study.

Resize to at most 512 px on the long side. Erode or dilate the target by 9 px to simulate missing or extra coverage. Trace a contour 3 px inside that error band with seven points spaced four contour steps apart. Add independent 0.8 px standard deviation Gaussian jitter in both axes. Alternate brush radii of 4 and 6 px. For each direction, choose up to eight 65 × 65 windows per photo. One photo had no eligible Keep stroke. Ignore ambiguous grayscale labels from 96 through 159. A correction fixes an initially incorrect threshold decision at 128. Damage changes a previously correct decision. Net counts each fix as +1 and each damaged pixel as −1. Overlapping windows contribute separate trials.

| Held-out replay | Keep fixed / damaged | Remove fixed / damaged | Net across 248 strokes |
| --- | ---: | ---: | ---: |
| Manual brush | 29,499 / 3,337 | 28,615 / 6,379 | 48,398 |
| Shipping Smart brush | 43,145 / 8,210 | 36,574 / 8,846 | 62,663 |
| Adjacent difference ≤ 90 | 42,457 / 7,712 | 36,313 / 8,550 | 62,508 |
| Adjacent difference ≤ 65 | 41,730 / 7,225 | 35,958 / 8,202 | 62,261 |

Only the 65 limit on Keep improved net corrections in the eight-photo pilot, by 56 pixels. On 120 held-out Keep strokes it lost 430 net pixels. It won on three photos, tied on one and lost on eleven. The 95% percentile interval for mean paired net change was −65.67 to +9.87 pixels per contributing photo, resampling whole photographs 10,000 times with seed 51246. Across both directions the strict limit avoided 1,629 damaged pixels but gave up 2,031 fixes. Keep the current Smart behavior. The manual brush damaged fewer correct pixels when preserving a nearby edge mattered more than filling the gap.

The test isolates the correction step. It uses annotation-guided simulated gestures and compressed previews. It does not measure real finger placement, initial Vision masks, the full-frame erasure guard, temporal tracking, native-resolution hair or device speed.

## Auto Box subject choice

When the center falls on a gap or a second object, one sample is a poor indicator of the intended foreground. Auto Box in Object and Drawn now ranks detected instances by overlap with the rectangle. Its score is the sum of the bounding-box IoU and the visible-pixel IoU against the user or tracker rectangle. The [Vision label map](https://developer.apple.com/documentation/vision/vninstancemaskobservation/instancemask) is read once with its own row stride. Soft and separated parts of a selected instance survive the final crop. People mode still has a combined mask and uses connected components. Direct tap selection is unchanged.

Run `python scripts/check_boxed_subject.py --remote` with Swift, NumPy, Pillow and remotezip, or substitute the DAVIS 2017 480p zip path. The test uses labels from 72 annotated frames across 24 sequences at one third of source width and height, filters out instances smaller than 32 pixels there, and pads rows with an unrelated label.

| Box | Trials | Target at center | Target selected by Swift | Regressions |
| --- | ---: | ---: | ---: | ---: |
| 6% margin | 143 | 113 | 143 | 0 |
| Same margin, offset horizontally by 15% and vertically by 10% in two directions | 286 | 214 | 285 | 0 |

These trials evaluate label choice with ideal instance maps. A center miss could previously fall back to all subjects and some would still be recovered by flood fill. These numbers cannot predict end-to-end cutout accuracy. Test a missed subject, a soft fringe, an occluded hand and multiple overlapping people on device.

## Candidate prompt model

We evaluated the [EfficientSAM-Ti split ONNX exports](https://github.com/yformer/EfficientSAM) outside the app. Run `python scripts/check_prompt_masks.py MODEL_DIR --remote` with ONNX Runtime, OpenCV, NumPy, Pillow and remotezip. The script checks both model hashes, limits CPU inference to two threads and reads the sampled video frames in memory. Use the model files linked in its docstring.

For each sequence, follow the largest labeled subject at frame zero through frames 0, 3 and 7. Run inference independently at each frame. Score the mask with the highest predicted IoU. Annotations place the initial tap deep inside the object, corrections at the deepest missed or extra pixel, and the box with 5% padding. Ignore void pixels. These simulated prompts are more precise than a moving finger.

| Prompt | Mean IoU | Median IoU | At least 0.90 | Below 0.50 |
| --- | ---: | ---: | ---: | ---: |
| One tap | 0.387 | 0.314 | 10 | 50 |
| One correction | 0.714 | 0.820 | 27 | 16 |
| Two corrections | 0.807 | 0.883 | 34 | 6 |
| Loose box alone | 0.855 | 0.882 | 33 | 0 |

Six of 72 masks regressed after two corrections. The lab-coat clip selected an unrelated region in two frames. Median encode time on this Windows CPU was 2.11 seconds, with 53 ms for another prompt on a cached embedding. These timings give no iPhone performance guarantee. Keep this candidate out of the production IPA until it can preserve edits, target parts and recover occlusions on independent art and video. No model weights or dataset frames are committed.

## Choosing the first mask and preserving brush edits

We tested a CPU prototype using [EfficientSAM](https://github.com/yformer/EfficientSAM) and the [DAVIS train/validation archive](https://davischallenge.org/davis2017/code.html). We trained a small ranking model on top of frozen segmentation outputs. The experiment leaves the app's Vision detector and its models unchanged.

The model learns which candidate to show. It uses predicted quality, stability when the mask threshold changes, compactness, area, prompt coverage, proximity to the border and agreement with the other candidates. A paired least-squares fit estimates within-prompt quality differences. No image or reference labels enter the scoring function. The simulated editor does use the labeled subject to choose the deepest interior tap and the largest remaining error for each of two corrections. The comparison arms may therefore receive different corrections. Results measure a favorable interaction scenario, not real user taps or continuous tracking.

Each experiment samples frames 0, 3 and 7 independently. The metric is mean intersection over union. The last column counts frames with any loss greater than 0.10 between consecutive attempts. Compare only rows with the same evaluation footage.

| Split | Method | First tap | One edit | Two edits | Large regressions |
| --- | --- | ---: | ---: | ---: | ---: |
| 12 held-out clips, 36 frames | Original | .345 | .682 | .803 | 1 |
| Same clips | Shared ranker, 12 training clips | .723 | .740 | .788 | 8 |
| 24 fresh clips, 72 frames | Original | .462 | .847 | .880 | 2 |
| Same clips | Separate first and correction rankers, 42 training clips | .754 | .792 | .831 | 19 |
| 23 further clips, 69 frames | Original | .400 | .735 | .820 | 8 |
| Same clips | Frozen first ranker and local corrections | .705 | .801 | .811 | 0 |

The third prototype uses the original decoder's candidate for corrections. It only changes the connected region touched by the current tap, respects earlier labels, limits the spatial extent of large changes and never lets a subtract operation add pixels. The gain is mainly in first-tap selection and stability. On the last set it improved the final mask by more than .05 in seven frames and lost more than .05 in 17. Three final masks stayed below .50. On varanus-cage, the guard often preserved an incomplete mask through both corrections. Keep this experimental. Next compare explicit local and whole-object changes on small subjects, partial character cutouts, occlusions and difficult negative taps. Require a separately measured iPhone memory and latency budget before integration.

Run from the repository root after setting up the two checksum-verified ONNX files described in `scripts/check_prompt_masks.py`. A local DAVIS zip can replace `--remote` via `--archive FILE`. The last command can reuse the saved weights from this evaluation.

```sh
python scripts/train_prompt_ranker.py MODEL_DIR --remote
python scripts/train_prompt_ranker.py MODEL_DIR --remote --separate --output separate.json
python scripts/train_prompt_ranker.py MODEL_DIR --remote --guarded scripts/reference/prompt-ranking.json
```

## Editable ink repair on paired outlines

Curved brush boundaries cut nearby lines at different positions. Extend the protected paper gap into the tapered ends only after confirming two aligned strokes with paper on both sides. Keep the whole width of each extrapolated line plus its antialiased fringe. Give unlikely diagonal bridges a higher cost when both continuations meet paper.

| Swift replay | Extra ink before → after | Missed ink before → after | F1 before → after |
| --- | ---: | ---: | ---: |
| Original 3,888 cases | 4,382 → 4,027 | 6,203 → 6,224 | .97226 → .97311 |
| Alternate 3,888 cases | 5,982 → 5,436 | 6,189 → 6,191 | .95762 → .95944 |

Run `python scripts/check_ink_repair.py` with and without `--alternate`. The alternate group varies slopes, widths, curvature, spacing and gap sizes. Both suites assert no patch pixels outside the selection. These synthetic strokes measure line continuity and false bridges. They cannot validate semantic reconstruction of missing artwork.

### Restoring a short bend in hand-drawn ink

In Art Studio, select a small break in an outline and choose **Repair Ink**. Leave a few pixels of the intact line and light paper visible on both sides. Inspect the new layer for unwanted connections, especially at tight corners or near another stroke. Undo restores the selection and the prior layer.

The old solver rejected a pair if either measured pen slope differed from the straight connection by more than 0.18. A curved line can fail that check on both ends. A new fallback accepts opposing, roughly balanced slope differences when both widths agree within 0.8 px, the span along the main axis is at most 24 px and the fitted center stays inside the same selection. Straight matches keep priority. Cubic Hermite interpolation uses the incoming pen directions, accounting for the five-pixel measurement interval. If only one dark arc accounts for every recorded contact, its narrow footprint can replace an incorrect straight line from the preliminary fill.

Run `python -B scripts/check_drawn_repair.py --remote` with Swift, requests, OpenCV and NumPy. Add `--check` for the intermediate group or `--held-out` for the final group. A checkout without history can use `--baseline PATH` pointing to InkRepair.swift from 5e61ec4. The script takes the first 32 KiB per category from the simplified [Google Quick, Draw! dataset](https://github.com/googlecreativelab/quickdraw-dataset), keeping the traces in memory. It rasterizes the first six eligible recognized sketches per category on white paper at four times the target resolution with pen settings of 5, 8 or 11 high-resolution pixels. This uses human-drawn geometry with a simulated pen and damage.

The pilot used 48 sketches. An intermediate set of 72 prompted a check for duplicate straight strokes beneath a curve. The final 72 drawings came from 12 other categories. For each drawing, select five dark locations at least 32 px apart, seeded by the drawing ID. Remove circles with diameters 9, 15 and 21 px at each center. Replay both Swift solvers in a 65 × 65 window without the hidden pixels. Threshold grayscale below 128 for ink. Mean absolute error uses the original grayscale bytes. Both results must match the selection alpha everywhere. Replacing the blank transparent holes with white produced identical new patches.

| Final group | Ink F1 before → after | Mean byte error before → after | Extra ink before → after | Missed ink before → after |
| --- | ---: | ---: | ---: | ---: |
| 360 gaps, 9 px | .7105 → .7348 | 46.68 → 43.63 | 112 → 140 | 3,146 → 2,914 |
| 360 gaps, 15 px | .5988 → .6485 | 36.87 → 33.75 | 300 → 397 | 7,507 → 6,745 |
| 360 gaps, 21 px | .5150 → .5654 | 30.95 → 28.98 | 714 → 914 | 13,223 → 12,135 |
| All 1,080 gaps | .5794 → .6242 | 34.16 → 31.75 | 1,126 → 1,451 | 23,876 → 21,794 |

The fallback changed 75 patches. It recovered 2,082 more ink pixels and put 325 more ink pixels on paper. Mean error fell on 33 drawings, rose on one and stayed equal on 38. Resampling the 72 paired drawing averages 10,000 times with seed 15432 gave a 95% percentile interval of −3.24 to −1.63 byte levels for the change. All 12 category averages improved. The three earlier synthetic line suites produced the same summary counts as the baseline, and all 64 cropped versus full repair comparisons passed.

These are short gaps centered on known dark strokes. Many hidden pixels in junctions and longer gaps still go missing. The experiment does not establish recovery of an unseen character, a textured illustration, handwriting semantics or motion through an occlusion.

## Revising the selected region

The correction study compares a change confined to the touched component with a wider selection in the direction of the stroke. For each proposed edit, preserve previous clicks, measure agreement across decoder outputs, and constrain erasure to a third of the previous area. This experiment takes inspiration from [FocalClick's interactive correction work](https://arxiv.org/abs/2204.02574). It uses the existing frozen EfficientSAM encoder and decoder with a fitted linear ranker. The weights are stored outside the application.

Fit on 243 correction examples from 66 DAVIS clips. For each evaluation, test three later frames of the 23 remaining videos. The videos are disjoint from training but the two evaluations use the same subjects. The simulated editor chooses the deepest error pixel after each interaction. These results measure independent prompted frames. They do not measure tracking, drawing reconstruction or freehand strokes.

| Policy | Frame indices | First tap | One edit | Two edits | Frames losing over .10 IoU on an edit |
| --- | --- | ---: | ---: | ---: | ---: |
| Decoder | 10,15,20 | .414 | .797 | .797 | 12 |
| Local | 10,15,20 | .672 | .796 | .816 | 1 |
| Choose local or wider | 10,15,20 | .672 | .809 | .810 | 5 |
| Decoder | 25,30,35 | .450 | .747 | .810 | 11 |
| Local | 25,30,35 | .767 | .797 | .809 | 6 |
| Retry ignored edits only | 25,30,35 | .767 | .796 | .810 | 7 |

Keep both policies experimental. The wider choice damaged an already good vehicle selection on drift-turn frame 15 (.940 to .499) and still missed the subject behind the cage in varanus-cage frame 15. Retrying only ignored clicks gave a negligible average improvement with one additional severe loss. Next check crop-based refinement and independent hand-drawn prompts before considering deployment.

Reproduce with the dependencies from the previous section. The standalone safety check passed 1,257 erasing and 1,488 additive candidates. These checks cover prompt retention and edit direction, not accuracy.

```sh
python scripts/check_correction_safety.py
python scripts/train_prompt_ranker.py MODEL_DIR --remote --guarded scripts/reference/prompt-ranking.json --recovery --output recovery.json
python scripts/train_prompt_ranker.py MODEL_DIR --remote --guarded scripts/reference/prompt-ranking.json --rescue recovery.json
```

## Corrective clicks and local repair

The first selection uses the fixed EfficientSAM-Ti and first-click ranking weights described above. The [FocalClick paper](https://arxiv.org/abs/2204.02574) motivated retrying uncertain clicks on a crop around the correction. The experiment reuses the same encoder on that crop. It does not run the authors' network.

The selector fit used frames 0, 7 and 14 from 66 DAVIS videos and 274 cases with multiple competing actions. It ranks a connected local change, no change, alternative masks and, for large or ignored changes, a crop refinement. The training list includes the earlier experiment's BLIND group. The 23 REFINEMENT videos stayed out of this fit. They have been used for earlier comparisons, so further model selection needs a fresh set.

For each of 138 independent frames (10 through 35 in steps of five), simulate an interior tap on the target and up to two corrections at the largest errors. These clicks use the labels. Results measure interaction with ideal taps, not hand-drawn prompts or temporal tracking. Severe means a step loses more than 0.10 intersection over union (IoU).

| Decision rule | Initial IoU | First correction | Second correction | Frames with severe loss |
| --- | ---: | ---: | ---: | ---: |
| Prior guard | .70532 | .78442 | .80363 | 9 |
| Crop retry | .70532 | .77404 | .81193 | 4 |
| Fitted selector | .70532 | .80011 | .81863 | 5 |

Compared with the guard, the fitted selector gained over .05 on 11 final masks and lost over .05 on four. Drift-turn frame 30 improved from .437 to .920. Breakdance-flare frame 15 declined from .937 to .834. Five final masks remained below .50. Keep the selector weights in scripts/reference only. The Apple Vision path does not expose the same candidate logits. Verify independent artwork, hand-drawn prompts and selected-part performance before replacing it.

### Repair modes in Art Studio

Repair Ink connects linework through a small selection. Across two sets of 3,888 generated gaps, the paper check reduced false painted pixels by 411 at a cost of 30 additional misses. F1 moved from .973112 to .973796 and .959442 to .959815. Both comparisons use the same generated strokes before and after the change.

Repair Texture uses a local search inspired by [exemplar-based inpainting](https://www.microsoft.com/en-us/research/wp-content/uploads/2016/02/criminisi_tip2004.pdf). It compares a 9 × 9 neighborhood, propagates donor offsets and copies at most 5 × 5 pixels per patch. The donor must be opaque and outside the selection. The output is a separate layer with the original selection coverage. Test patterns reconstructed 227,029 selected pixels exactly across 220 gaps. This measures repeated motifs only.

On 69 crops from frame 4 of the 23 videos, average RGB byte error for the ink / texture methods was 11.90 / 13.28 at 9 px, 15.71 / 17.52 at 21 px and 17.45 / 18.59 at 33 px. Texture won 26, 20 and 25 of the comparisons respectively. Keep it an explicit option for repeated detail. Neither method can infer original art hidden behind a foreground object.

### Reproduce

Use the model directory and dependencies from the prompt model section. Remote mode reads just the requested samples from the DAVIS archive. Replace `--remote` with `--archive PATH` for a local copy.

```sh
python scripts/check_focus_corrections.py MODEL_DIR --remote
python scripts/train_correction_selector.py MODEL_DIR --remote --output candidate.json
python scripts/check_ink_repair.py
python scripts/check_ink_repair.py --alternate
python scripts/check_ink_repair.py --offsets
python scripts/check_texture_repair.py
python scripts/check_texture_photos.py --remote
python scripts/check_paper_matte.py
```

## Separate Pieces

The Art Studio command uses the selected pixels on one layer. It keeps disconnected ink, transparency and all other unselected paint intact. If faint bridges join the whole drawing or dust would exhaust the layer budget, it retries using connected cores of at least 16 pixels at alpha 64 or higher. Connected fringes follow the nearest core. Isolated flecks stay on the original layer. This command cannot identify body parts inside one opaque shape.

Run `python -B scripts/check_selection_pieces.py` to check all 65,536 four-by-four binary selections against an independent component count and an exact pixel reconstruction. An optional directory argument reads an existing illustration manifest. On the 207 held-out illustration alpha masks at a maximum edge of 720 pixels, 132 exceeded a 12-layer cap before retry. With retry, 77 split, 130 remained single, and zero exceeded the cap. The illustration measurement covers layer count only. It does not measure part identification or matte quality.

### Short gaps across parallel outlines

The offset suite uses a third set of stroke widths, slopes, spacing and curvature. In 216 paired strokes through a 13-pixel slanted ellipse, ink incorrectly drawn on paper fell from 1,046 pixels to 554, and missing ink increased from 269 to 271 pixels. The 9-pixel round cuts remain harder (569 extra, 122 missed). Only the interior of a short unsupported crossing between neutral tips can use sampled light paper. The mask boundary, actual tip pixels, transparency and well-supported lines take precedence. These are synthetic strokes. This measures short-gap repair, not the ability to reconstruct hidden anatomy.

## Adaptive response and local repair

Run `python -B scripts/train_matte_edges.py PATH_TO_MANIFEST_DIRECTORY --adaptive` to reproduce the three seven-weight responses. They share the baseline's samples. The medium-scale confidence gate falls back toward the original response on diffuse masks. Run `python -B scripts/check_edge_inference.py` for Swift versus NumPy and `python -B scripts/evaluate_davis_edges.py --remote --adaptive` for the footage comparison.

| Evaluation | Earlier response | Adaptive |
| --- | ---: | ---: |
| 99,360 uncertain samples from 207 illustrations, mean absolute alpha error | 0.065549 | 0.062553 |
| Already clean illustration samples | 0.003442 | 0.002453 |
| 3,496,274 uncertain samples from 69 DAVIS frames | 0.128997 | 0.124515 |
| Mean absolute frame-to-frame change in signed error at paired screen pixels | 0.198009 | 0.194156 |

The video experiment uses three frames per clip and simulated coarse masks at four scales. These comparisons informed tuning. Clean input can still degrade, and the gate keeps the original binary classification. This measures matte refinement, not object detection, tracking accuracy or generative inpainting. Across 1,528,224 pixels the Swift and reference implementations differed by a single byte level on 301 pixels. No classification changed.

Run `python -B scripts/check_repair_windows.py` from the repository root to compare full-image and local repairs at the center and near the boundaries. The 64 cases cover both ink and texture. Only the repair region plus context crosses the CPU boundary for paint. Selection scanning and the undo snapshot still cover the canvas.

## Soft Detail for photographic edges

Original keeps the input mask. Ink Edges is the existing illustration toggle. Soft Detail reduces the learned correction when the three-pixel neighborhood contains little evidence of a foreground/background crossing. This keeps uniform partial coverage and broad gentle transparency ramps intact. The choice affects live masks and new Auto Box passes. Saved mattes and manual edits remain separate.

Run `python -B scripts/check_soft_mattes.py` to evaluate all 27 low-resolution photographs and their continuous alpha labels in memory. The source is Rhemann et al., [A Perceptually Motivated Online Benchmark for Image Matting, CVPR 2009](https://static.alphamatting.com/datasets.html). These are the released training pairs used in personal experiments, separate from the illustration fitting set. This comparison informed the Soft Detail gate. It is not a submission against the hidden benchmark.

| Reduction before interpolation | Original error | Ink Edges | Soft Detail | Ink on partial alpha | Soft on partial alpha |
| --- | ---: | ---: | ---: | ---: | ---: |
| None | 0 | .06693 | .01584 | .07364 | .01744 |
| 2× | .06554 | .08125 | .05597 | .10768 | .06689 |
| 4× | .10652 | .07936 | .08269 | .12481 | .09386 |
| 8× | .14333 | .09002 | .13901 | .15263 | .14385 |

Error is mean absolute alpha difference on uncertain input samples. Partial means reference alpha between .05 and .95. Neither correction beats an already correct mask. Prefer Original in that case. Ink Edges performs better overall at 8× degradation. No foreground decision changed. The 64-frame Swift check covered both responses over 3,056,448 pixels with maximum disagreement of one byte level. It excludes image decoding, Vision inference and temporal stability.

### Illustration correction check

Run `python -B scripts/check_illustration_clicks.py MODEL_DIR MANIFEST_DIRECTORY`. Keep the same EfficientSAM-Ti encoder and decoder, first-tap ranker and fixed selector weights from the DAVIS experiment. Use the 207 images in the illustration validation split, with the long side capped at 768 pixels. A simulated user taps inside the silhouette and then twice in the largest remaining error regions. The annotation determines the taps and the score. It does not select a prediction.

| Selection policy | Initial overlap | After one correction | After two corrections |
| --- | ---: | ---: | ---: |
| Local change | .6131 | .7428 | .7844 |
| Learned ranking | .6131 | .7301 | .7893 |

Neither policy lost more than .10 intersection-over-union on a single correction in these 207 examples. One image per policy ended below its initial score. The learned ranker improved the second correction average but regressed after the first click. The DAVIS losses remain unresolved. Keep this candidate offline. Neither result tests body-part boundaries, tracking, or iOS Vision. The design considers [local mask refinement in FocalClick](https://openaccess.thecvf.com/content/CVPR2022/html/Chen_FocalClick_Towards_Practical_Interactive_Image_Segmentation_CVPR_2022_paper.html) and uses its own candidate filters.

## Keeping the last visible part

Run `python -B scripts/check_cutout_recovery.py --remote` with Swift, Pillow, NumPy, OpenCV and remotezip. A local [DAVIS 2017 480p ZIP](https://davischallenge.org/davis2017/code.html) can replace `--remote`. Scale the largest frame-zero label of each of 12 clips to 6, 12, 24 and 48 pixels. Center each silhouette in a 64 × 64 image with uniform color. Simulate one Smart Cut at the center at radii 2, 5, 9 and 14. The intentionally oversized brushes stress the safeguard.

Across 192 edits, the previous brush removed every pixel with at least 50% coverage in 78 cases. Cutout Studio rejected all 78 and kept the other 114 byte-identical. Repeating the edits with Invert produced the same displayed coverage. Turning Smart Edges off permits deliberate erasure. The guard protects the last visible part of a frame as measured before choke and feather. It cannot decide which of several parts the user wants to keep. It does not evaluate Vision or motion tracking.

Auto Box rejects a frame without a foreground pixel at 50% coverage. A miss leaves the previous saved matte alone. Frame Actions can copy an adjacent saved matte in either direction. Reset to Automatic applies to that source frame only. Check reverse playback, occlusion and undo with physical-device footage.

## Comparing prompt choices on real photographs

Run `python -B scripts/check_photo_prompts.py MODEL_DIR` with the checksum-verified [EfficientSAM-Ti split exports](https://huggingface.co/spaces/yunyangx/EfficientSAM/tree/main) and the ONNX dependencies above. The fixed first-click ranker came from `train_prompt_ranker.py` and `reference/prompt-ranking.json`. The 27 public low-resolution training pairs from [Rhemann et al., CVPR 2009](https://static.alphamatting.com/datasets.html) were held out of this ranker's DAVIS fit. These photographs previously informed the independent Soft Detail test. Use the data for personal experiments under the source terms. No training was done on these images.

Threshold the reference alpha at 128 for the silhouette. Simulate an interior tap at the deepest foreground pixel and, for the box conditions, add a rectangle with 5% padding. The editor then taps up to twice in the largest remaining error. Only prompt placement and scoring access the reference. All three rows use the same local add/subtract rule. The unranked first tap alone scored .1906 mean intersection over union.

| Prompt policy | Initial IoU | One correction | Two corrections | Final below .50 |
| --- | ---: | ---: | ---: | ---: |
| Ranked tap | .6085 | .7357 | .7503 | 7 |
| Box and tap initially | .9455 | .9521 | .9529 | 0 |
| Also repeat the box on corrections | .9455 | .9519 | .9529 | 0 |

No individual correction lost over .10 IoU. The box provides extra information. Repeating it gave negligible benefit. These results use precise simulated prompts on photographs with one labeled foreground. They do not establish comparable performance with freehand boxes, individual limbs or moving subjects. The app's Auto Box uses Vision instance labels and overlap. It does not run this ONNX model. A separate on-device encoder and prompt decoder would need conversion, numerical parity checks, installation and cancellation, memory and latency checks, and direct comparison with Vision before adoption.

### Whole object or one connected part

Run `python -B scripts/check_part_prompts.py MODEL_DIR --remote` with the checked EfficientSAM-Ti exports, ONNX Runtime, NumPy, OpenCV, Pillow and remotezip. A local `PartImageNet_Seg.zip` can replace `--remote`. This comparison uses [He et al.'s PartImageNet segmentation split](https://github.com/TACJu/PartImageNet) from the [authors' archive](https://huggingface.co/datasets/turkeyju/PartImageNet). The fixed DAVIS first-tap and correction weights saw none of these test examples during fitting. This does not establish the pretraining history of the base encoder.

Use the first eligible photograph from each of 16 different ImageNet classes in test archive order. Treat the annotated whole-object foreground as one silhouette. Within it, take the largest connected component of any individual part label between 1% and 40% of the foreground, with at least 256 pixels. Place one tap at the deepest interior point of the part. Both tasks start with that identical tap and identical ranked prediction. For one correction, tap the deepest missed or extra pixel according to the intended target. Both local policies see the same corrective click and retain the first tap. Full replacement instead picks the highest-confidence two-click mask satisfying both taps, keeping the original when none qualifies.

The box comparison starts over with the original tap and a target rectangle padded on every side by 10% of the longer span, with a two-pixel minimum. This gives the model more information than a single corrective click. The scale hint instead picks the largest or smallest initial candidate containing the tap with predicted confidence at least .75, falling back to the initial mask. The last row scores the best raw first-tap candidate using the answer key for diagnosis only.

| Method | Whole mean IoU | Whole failures recovered / 2 | Whole losses over .10 | Part mean IoU | Part failures recovered / 15 |
| --- | ---: | ---: | ---: | ---: | ---: |
| Ranked first tap | .7767 | — | — | .2411 | — |
| Local correction | .7848 | 0 | 0 | .2411 | 0 |
| Learned correction | .7824 | 0 | 1 | .2411 | 0 |
| Full replacement after correction | .7248 | 0 | 2 | .2411 | 0 |
| Explicit box and original tap | .8453 | 2 | 1 | .7799 | 15 |
| Whole or part scale hint | .6721 | 0 | 2 | .3458 | 2 |
| Best raw first candidate with answer key | .8281 | 1 | 0 | .6804 | 13 |

A failure starts below .50 IoU and recovers at .50 or higher. No part result lost more than .10. Box prompts improved all 16 part results. On the 15 failed starts the mean went from .2147 to .7842. On the whole-object task the box reduced one good selection from .5820 to .3254. The learned selector lost .1293 on a different whole object. As in earlier experiments the simulator encodes a cut with label 0. The [reference EfficientSAM prompt encoder](https://github.com/yformer/EfficientSAM/blob/main/efficient_sam/efficient_sam_decoder.py) provides positional information at that label without a separate learned negative-point embedding. These results cannot isolate its effect from the ranking and locality constraints.

Keep the production correction policy. Offer a box as an explicit fresh preview when the target scale is wrong. The editor needs a way to decline the proposed replacement. The sample is small, prompts are idealized, and each photo contributes two related observations. This study does not test Vision, freehand strokes, video motion or real device latency. No model, photos or annotations are included in the app.

## Smooth Repair

Select a gap up to 128 × 128 pixels surrounded by opaque paint on the active Art Studio layer. Choose Smooth Repair for gentle shading, Repair Ink for outlines, or Repair Texture for repeating motifs. Each creates an editable layer. Undo restores the previous layer and selection. Smooth solves a discrete Laplace equation with a separate starting color for each connected gap. Only the one-pixel unselected rim supplies paint. The solver checks cancellation on each sweep and stops after convergence or 320 sweeps. Selection alpha controls the output, including the feathered edge.

Run `python -B scripts/check_photo_repair.py` for the same 27 photographs and append `--davis` for frame 12 of every other clip in the 23-clip refinement group. These 12 frames differ from the earlier frame-four repair test, though the clips have appeared in prior experiments. Hide a square at the deepest foreground pixel, the foreground contour nearest the center, and the deepest background pixel within a valid crop. Evaluate the actual Swift patches against the withheld RGB bytes. The script also reports independent Jacobi interpolation and OpenCV Telea comparisons. No photo, video, runtime or model file is bundled.

| Images and gap | Ink error | Texture error | Smooth error | Smooth wins vs Ink | Ink → Smooth gradient error |
| --- | ---: | ---: | ---: | ---: | ---: |
| Photos, 9 px | 6.66 | 7.92 | 6.42 | 59/81 | 5.71 → 4.54 |
| Photos, 21 px | 9.74 | 10.14 | 9.11 | 56/81 | 6.32 → 4.49 |
| Photos, 33 px | 12.03 | 11.40 | 10.63 | 61/81 | 6.72 → 4.42 |
| Video, 9 px | 13.48 | 16.40 | 12.90 | 25/36 | 10.85 → 8.20 |
| Video, 21 px | 16.06 | 16.98 | 16.09 | 21/36 | 11.01 → 7.60 |
| Video, 33 px | 20.91 | 20.27 | 19.76 | 26/36 | 11.91 → 7.30 |

Error is mean absolute RGB byte difference. Gradient error measures horizontal and vertical first differences including the seam. Smoothing can erase genuine detail. The 21-pixel video mean favored Ink slightly and Telea gave lower RGB error on the video set. Keep Smooth optional. The tests do not demonstrate semantic reconstruction or temporal consistency.

Run `python -B scripts/check_repair_windows.py` for the 64 Ink and Texture comparisons plus seven smooth gradient sizes. Maximum channel error was two byte levels at 128 pixels. Replacing all selected paint with transparency left the output unchanged. A transparent rim was rejected. Run `python -B scripts/check_ink_repair.py` normally, with `--alternate` and with `--offsets`. Suppressing a fading outline only when both ends have paper beyond them reduced extra ink from 3,359 to 3,320, 4,554 to 4,453 and 4,193 to 4,116 pixels respectively. Misses stayed at 6,259, 6,204 and 6,296. The 9-pixel round paired subset improved from 569 to 525 extra ink pixels with 122 misses.

## Edge Repair for a short color boundary

In Art Studio, select the damaged area on one layer. Choose **Edge Repair** for a single clear boundary between two colors. Keep the selection within 24 × 24 pixels, with opaque paint around it. The result is a new editable layer. Undo brings back the original selection. Use Smooth for broad shading, Ink for narrow outlines and Texture for repeating patterns.

The [image inpainting literature](https://epubs.siam.org/doi/10.1137/S0036139900368844) treats continuity of edges as a separate concern from smooth interpolation. This implementation estimates one direction per connected gap. It sums signed RGB differences on the one-pixel rim, estimates the dominant color change and weights diffusion along its tangent. All three channels use the same direction. Weak or contradictory evidence falls back to Smooth. The original Smooth command still runs its ordinary four-neighbor solve. The solver ignores the selected pixels, respects partial selection alpha and avoids sampling separate holes across a diagonal corner.

Run `python -B scripts/check_edge_repair.py --artwork` to remove rectangular and round patches from generated antialiased color boundaries. Across 14 slopes, four offsets, two orientations, two shapes and four sizes, all 896 cases had lower mean absolute error in the changing channel. At 9, 15, 21 and 24 pixels the errors fell from 40.93, 40.06, 39.95 and 40.06 to 14.89, 14.82, 14.90 and 15.24. These examples each contain one straight boundary.

Run `python -B scripts/check_edge_repair.py --remote --held-out` with remotezip, Pillow, NumPy, OpenCV and Swift. A local [DAVIS 2017 train/validation 480p ZIP](https://davischallenge.org/davis2017/code.html) can replace `--remote`. The held-out group uses frame 23 from twelve clips separate from the frame-16 development group. On each image, test the deepest foreground, the labeled contour nearest the center, the deepest background and the strongest luminance edge after Gaussian smoothing. Location selection uses the intact image. Both Swift solvers receive only the unselected rim and the same blank gap. Gradient error includes the seam. The comparison is against Smooth and uses RGB byte levels.

| Gap | All 48 patches, RGB error | All 48 patches, gradient error | RGB wins / losses / ties | Strongest edge, RGB error | Strongest edge, RGB wins / 12 |
| --- | ---: | ---: | ---: | ---: | ---: |
| 9 px | 14.74 → 10.19 | 8.09 → 6.49 | 27 / 8 / 13 | 29.02 → 16.02 | 12 |
| 15 px | 17.95 → 14.14 | 7.33 → 6.69 | 23 / 14 / 11 | 33.60 → 22.89 | 11 |
| 21 px | 19.79 → 16.90 | 6.86 → 6.54 | 26 / 10 / 12 | 36.75 → 30.26 | 9 |

The foreground interiors had slightly worse gradient error across sizes, 3.72 → 3.79. A direction can continue the wrong feature when several edges meet, and the benefit fell as the test gap grew. The 24-pixel limit keeps the command focused on small repairs. It does not infer a hidden face, reconstruct arbitrary linework or check temporal consistency. These tests do not measure phone latency.

## Guided Box on device

Choose Object or Anime, then Guided Box on a still or video frame. Drag a box and tap **+ Subject** on one object or **− Exclude** on a distractor. Preview the result before choosing Apply Frame. Undo Tap removes the last mark and dragging a new box clears earlier marks. The preview stays in memory. Applying saves the frame, box and up to eight normalized taps. A later preview uses fresh instance labels. Applying again replaces this frame's matte, including any brush work, and project Undo restores the earlier version. A guided frame is protected from Auto Box tracking.

This is an instance selector built on the existing Vision request and plain-paper fallback. A positive tap must hit an instance inside the box. An exclusion removes that label from overlap ranking. Background hits, incompatible positives or conflicting marks decline the edit. For a detail that shares one detected instance with the subject, use the local Cut brush. People mode has one combined mask. The existing automatic modes remain available. Guided Box needs no new model or runtime.

Run `python -B scripts/check_boxed_subject.py --remote --guided` on frames 1 and 6 of 12 DAVIS clips. At one-third resolution, choose every instance of at least 32 pixels with an eligible neighbor. Draw one rectangle around it and the neighboring instance whose interior tap is nearest. Place taps at maximum distance from the label boundary. These are intentionally ambiguous boxes and idealized taps on labeled data.

| Prompt | Intended label in 64 trials |
| --- | ---: |
| Box only | 35 |
| Exclude neighbor | 61 |
| Positive tap | 64 |
| Both taps | 64 |

No negative tap selected the excluded label. All 64 conflicting tap pairs declined the edit. Run `python -B scripts/check_paper_matte.py` for 1,240 checks on 124 synthetic moving outlines, including recovery using the previous silhouette and refusal with an unrelated silhouette. These experiments isolate label choice and the flat-paper fallback. They do not measure Vision recognition, finger accuracy or temporal tracking.

## Auto Box during short tracking losses

If the chosen frame cannot be read or no foreground reaches the rectangle, Auto Box stops before writing any frames. Choose a clearer starting frame or adjust the box. A valid seed starts both directions. Locked frames keep their hand edits.

On a low-confidence track, Object and Anime compare each candidate with the last confirmed silhouette for up to seven frames. A candidate needs at least two shared pixels, 10% of the prior silhouette and 20% of its own area. The selector adds twice the silhouette intersection over union to its ordinary box score. A speculative match cannot refresh the seven-frame window. People supplies a combined mask and skips uncertain frames. Confident tracks still use the regular selection. Missing results leave prior work untouched.

Run `python -B scripts/check_tracking_recovery.py --remote` and repeat with `--held-out`. A local DAVIS 2017 train/validation 480p ZIP can replace `--remote`. This replays the Swift selector against annotated video labels at one-third resolution. Use the frame-zero rectangle expanded by 10% on each side and the frame-zero silhouette for frames 1, 4 and 7. Require at least 32 target pixels in both originals. Simulate partial occlusion by hiding either side of the target's median x coordinate. For disappearance, erase the target alone. The second group of 12 clips was held out of this recovery comparison.

| Second group | Trials | Correct, box → recovery | Wrong subject, box → recovery | Declined, box → recovery |
| --- | ---: | ---: | ---: | ---: |
| Original labels | 102 | 85 → 80 | 14 → 1 | 3 → 21 |
| Partial occlusion | 204 | 118 → 154 | 80 → 6 | 6 → 44 |
| Target absent | 102 | — | 91 → 9 | 11 → 93 |

In the first 12 clips, partial occlusion produced 164 → 180 correct choices and 34 → 8 wrong choices in 198 trials. Recovery can still switch subjects. In the second group's partial trials one formerly correct pick became wrong and fourteen became refusals. On original labels it declined eleven formerly correct picks. This tradeoff limits the feature to uncertain tracks. The experiment uses real movements with simulated label loss. It does not establish on-device Vision accuracy, confidence calibration, latency or export quality.
