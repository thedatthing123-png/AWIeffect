# Guided Box photo benchmark

Run `python3 scripts/prepare_prompt_benchmark.py` before XcodeGen on a clean checkout. The standard-library script fetches about 32 MB for both tests, checks the SHA-256 digests, retries failed requests up to three times and writes about 29 MB to `Tests/Fixtures/PromptBenchmark`. Use `--check` to verify downloads in memory without writing files. Keep this folder in the test target only, as a folder reference named `PromptBenchmark`. The app target needs the models from `scripts/prepare_mobile_subject.py`.

Run `-only-testing:AWIeffectTests/PromptBenchmarkTests/testGuidedBoxOnHeldOutPhotos` on the iOS simulator. The test logs a JSON line prefixed with `PROMPT_BENCHMARK` and saves the same report to `/tmp/awi-authoring/prompt-benchmark/metrics.json` before applying the quality checks. Archive the report without the photos. Missing fixtures, missing models and inference errors fail the test. A prompt conflict counts as a zero-IoU result.

## Coverage

Eight Open Images validation photos cover a bird on a wire, a guitar, two polar bears, a camera, a thin aircraft, a bus behind an obstruction, a cat and elephants. The first image is processed cold. Each new photo requires a fresh image embedding. Subsequent prompts on that same image use the predictor's normal cache. Milliseconds cover the synchronous prediction call, excluding image loading and scoring. Compare timings only under similar hardware and build settings.

| Group | Calls | Prompt |
| --- | ---: | --- |
| Standard | 8 | Tight subject box expanded by 5% of its width and height on each side, with one deep positive tap |
| Hard | 8 | 20% padding and one peripheral positive tap. On the three multi-instance scenes, enlarge the box to include the other instance's tap with a 3% image margin |
| Corrected | 3 | Same hard box and positive tap, plus a negative tap on the other bear, bus or elephant |

The version 1 prompts are frozen independently of model output. Boxes use half-open mask bounds clipped to the photo. Taps use pixel centers in the original top-left mask grid. The deep point maximizes Euclidean distance to background with a one-pixel background border. The peripheral point maximizes distance from the deep point in normalized image coordinates while keeping at least four mask pixels or 15% of the peak depth, whichever is greater. The negative point uses the deepest pixel in the neighboring instance after excluding the target. Ties use row-major order. The manifest names the neighboring masks for audit.

The test resizes the binary truth to the photo dimensions using nearest-neighbor sampling, checks tap labels and compares full-frame alpha at 128. Per-case scores include foreground intersection over union (IoU), precision, recall and a baseline that fills the input rectangle. Group means weight each photo equally. Corrected results include the signed change in IoU from the matching hard prompt. Keep these pairs together when comparing model revisions.

An in-memory check of the Swift scoring and prompt code with independently decoded masks yielded mean box-fill IoUs of 0.471 standard, 0.322 hard and 0.324 corrected. Perfect masks scored 1 and abstentions scored 0 on all 19 prompts. These are scorer checks. The first Core ML run supplies the model results.

The initial smoke checks require standard mean IoU at least 0.05 above box fill, four standard cases at or above 0.50, hard mean at least 0.30 and corrected mean at least 0.20. Inspect paired changes separately. Three negative taps cannot establish a general improvement. This small, deliberately varied set was held out of local training. Pretraining overlap is unknown. The annotation-derived prompts measure prompted object masks only. They cannot establish freehand accuracy, part selection, hair transparency or temporal consistency.

## Sources and credits

[Open Images validation annotations and photo metadata](https://storage.googleapis.com/openimages/web/download_v7.html) provide the instance labels and source credits. The [dataset license notes](https://storage.googleapis.com/openimages/web/factsfigures_v7.html) identify Google LLC's annotations as [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/) and list the photos under [CC BY 2.0](https://creativecommons.org/licenses/by/2.0/). The generated manifest records each original title, photographer and source link from the [validation metadata](https://storage.googleapis.com/openimages/2018_04/validation/validation-images-with-rotation.csv), plus the two license URLs. The test copies the downloaded JPEG and PNG bytes unchanged and derives prompts from the masks. Keep the photos and masks out of the repository, app and published artifacts.

## Using the model

In Remove BG choose Object or Anime, then Guided Box. Drag around a detail and select Part · SAM. Tap + inside the detail. Tap − on an unwanted area inside the box. Preview compares all three candidates against every tap. A conflicting prediction leaves the current matte unchanged. The chosen Whole, Margin or Box Only boundary and edge settings still apply. Apply Frame saves the matte and locks that frame. Subject keeps the earlier Vision workflow.

In Art Studio use Select → Rect → Find Part. Choose Canvas or This Layer, then drag with the desired part near the center. The model gets a padded crop to preserve detail on a large page. Combine selections with Add, Subtract or Intersect. Only the selection changes. Use To New Layer to lift the selected artwork.

On video a confirmed Part guide enables Earlier and Later in source time. Track up to half a second, one second or two seconds in one pass. Inspect the result before extending. The tracker moves the prompts in box coordinates. It compares each new mask with both the initial and the last accepted silhouette. A manual correction stops the pass. Two consecutive misses stop it and mark gaps for review. Stop or close before completion to drop the staged files. Tracking uses Vision and a new prediction on each accepted image. It is not real-time video segmentation.

The [MobileSAM project](https://github.com/ChaoningZhang/MobileSAM) provides the model design. The [Core ML conversion](https://huggingface.co/mlboydaisuke/MobileSAM-CoreML) by Daisuke Majima supplies the image encoder, decoder and prompt weights. The build uses a pinned 20,143,994-byte archive. Preview caches one image embedding for corrections. Model loading is local and on demand. The earlier EfficientSAM experiments used another model. Their metrics do not describe this one.

## First Apple simulator results

[Validation at 37a500c](https://github.com/thedatthing123-png/AWIeffect/actions/runs/50000774681) completed 67 tests with no failures or skips. This run predates the new part-tracking tests. The eight-image sample is too small to represent general foreground or part accuracy. The standard and hard prompts use the same images.

| Prompt | Count | Mean mask IoU | Mean box IoU | At least 0.5 mask IoU |
| --- | ---: | ---: | ---: | ---: |
| Standard | 8 | 0.8871 | 0.4708 | 8 |
| Hard | 8 | 0.6303 | 0.3220 | 5 |
| Corrected subset | 3 | 0.7176 | 0.3243 | 2 |

Compare corrections against their own hard prompts. Polar bear gained 0.0065 and bus gained 0.0727, while elephant lost 0.0572. The average gain was only 0.0073. The hardest misses were aircraft at 0.0792, guitar at 0.1138 and bus at 0.3125. Keep the original candidate available. During the model pass inspect these failures and rescore on fresh scenes before changing defaults. The corrected subset and whole hard group have different denominators.

## Choosing between masks

Choose **Object / Figure** or **Anime / Drawn**, draw a Guided Box and select **Part · SAM**. Place a positive tap and preview. If several different answers survive the taps and clipping, use **Mask 1**, **Mask 2** or **Mask 3**. Each one previews against the same frame. Discard leaves the saved matte alone. Apply commits the current mask. For a separate still, use **Copy Preview to Art Studio** before applying. On video, Track Part compares the chosen silhouette to the predictions on each new frame. A mask number has meaning only on the frame being viewed.

The preview retains one 3 × 256 × 256 float array and reconstructs one chosen full-size mask at a time. Alternative order follows the original model score. At a maximum 192 × 192 sample grid, a difference of at most 1% of the union after bounds clipping counts as a duplicate. Tracking samples a separate 48 × 48 box-relative grid and keeps both post-refinement overlap checks. See [Part tracking](PART_TRACKING.md) for scene changes and its limitations.

## Candidate training and holdout

The additional [photo manifest](../scripts/prompt_calibration.json) freezes 60 training photos and 24 held-out photos for this ranker, separate from the original eight audit images. Each additional photo has a distinct credited author. This is a split of Open Images validation data for a local experiment. The photo IDs are independent across this model's partitions. Earlier unrelated experiments also used Open Images. Photographs and source credits come from the [validation metadata](https://storage.googleapis.com/openimages/2018_04/validation/validation-images-with-rotation.csv). The recorded license is CC BY 2.0 for photos and CC BY 4.0 for [annotations](https://storage.googleapis.com/openimages/web/factsfigures_v7.html). The repository stores coordinates, credits and digests. The files prepared for the simulator are test resources only.

The comparison fits differences of IoU within a prompt, with ridge regularization toward MobileSAM's existing score. Inputs cover confidence, stability, box extent and coverage, mask density and boundary fraction. A change needs at least 0.03 predicted improvement. All prompts from one photograph remain together in five-fold validation. The eight original cases retain their independent full-size Core ML benchmark. Candidate comparisons below use a long side of 256 pixels.

Run the ONNX comparison with the dependencies in [Part edges](PART_EDGES.md) on one CPU thread. To compare the actual bundled decoder, use the simulator report from PromptBenchmarkTests instead.

    python -B scripts/collect_part_choices.py | python -B scripts/train_part_choices.py
    python -B scripts/train_part_choices.py < candidates.json

| ONNX comparison | Prompts | Default mean IoU | Fitted mean IoU | Best available given ground truth |
| --- | ---: | ---: | ---: | ---: |
| Training, out of fold | 133 | 0.8451 | 0.8426 | 0.8830 |
| Held out | 60 | 0.7685 | 0.7354 | 0.8097 |
| Original audit | 19 | 0.7524 | 0.7524 | 0.8483 |

The fit improved one held-out selection and worsened six, including two that started above 0.90. **Rejected for automatic use.** On 13 held-out prompts a different raw candidate had at least 0.05 higher IoU. This represents an opportunity for manual comparison, not guaranteed user improvement. The upper bound uses annotations unavailable to the editor. No trained ranker weights ship in the app.
