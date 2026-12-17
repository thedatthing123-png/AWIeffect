# Experimental MobileSAM border correction

**Keep out of the app.** The fit improved average edge error on fresh model output. On clean continuous alpha it altered 368,361 pixels and flipped 20,720 binary decisions. The model score could not reliably distinguish a good boundary from one needing correction. No app code, shipped weights or automatic mode changed.

## Reproduce

Use Python with NumPy, Pillow, OpenCV and ONNX Runtime. The run used ONNX Runtime 1.23.2 on CPU, one thread.

```sh
python -B scripts/train_part_edges.py
python -B scripts/train_part_edges.py --alpha
```

The second command also evaluates the 27 published low-resolution training pairs from [Rhemann et al., CVPR 2009](https://static.alphamatting.com/datasets.html) for personal experimentation under the dataset terms. These pairs were excluded from fitting. The [Open Images](https://storage.googleapis.com/openimages/web/download_v7.html) photo IDs and instance mask filenames are frozen in the script and the separate [prompt benchmark](PROMPT_BENCHMARK.md). Titles, authors and source URLs can be looked up by photo ID in the [validation records](https://storage.googleapis.com/openimages/2018_04/validation/validation-images-with-rotation.csv). [Google's license notes](https://storage.googleapis.com/openimages/web/factsfigures_v7.html) identify its annotations as CC BY 4.0 and list photos under CC BY 2.0. No media or inference graphs are saved by the script.

## Method

A hash-pinned [MobileSAM ONNX export](https://huggingface.co/moonbox-dev/MobileSAM-ONNX/tree/b9c04f7aa9855152521728def8ac956f8746ed03/fp16) supplied actual 256 × 256 logits. For each annotated instance, simulate a deep positive tap and a 5% padded bounding box. Select the highest-scoring non-primary candidate that contains the tap. Bilinearly reconstruct that candidate using the fitted image rectangle and map logits to coverage with the app's slope of 0.4. The reference implementation uses OpenCV resizing and a different conversion from the iOS Core ML model. It also derives prompts on the resized mask, so its scores are separate from the Swift prompt benchmark. All 49 held-out scenes produced a mask.

Following the [color-line sampling approach to matting](https://openaccess.thecvf.com/content_CVPR_2019/papers/Tang_Learning-Based_Sampling_for_Natural_Image_Matting_CVPR_2019_paper.pdf), project a pixel's RGB onto opposite sample pairs along four directions. Reduce each pair's influence if alpha separation is small, color contrast is low or reconstruction error is large. Fit the residual between the initial alpha and label with robust ridge regression on 85,226 supported pixels from 20 distinct Open Images photos. At radii 1, 2, 4 and 6 the fitted weights were 0.131552, −0.086932, 0.246699 and 0.847634. Only alpha from 7 through 248 can change. Limit each change to 0.18 and skip predicted scores below 0.75.

## Single-run results

Each arrow shows unmodified MobileSAM followed by the fitted correction. Band error averages absolute alpha differences in byte levels over the 7 × 7 morphological gradient of the thresholded label. IoU uses alpha ≥128 and is averaged over images. Wins and losses compare total absolute alpha error per image.

| Evaluation set | Photos | Band error | Mean IoU | Wins / losses |
| --- | ---: | ---: | ---: | ---: |
| Additional Open Images | 14 | 93.359 → 92.630 | 0.874081 → 0.874614 | 9 / 5 |
| Open Images prompt benchmark | 8 | 82.251 → 81.009 | 0.887419 → 0.888091 | 5 / 3 |
| Continuous alpha | 27 | 73.181 → 70.912 | 0.933256 → 0.934513 | 26 / 1 |
| Continuous alpha, initial IoU ≥0.90 | 24 | 69.315 → 66.612 | 0.960523 → 0.961825 | 24 / 0 |
| Pristine alpha supplied as input | 27 | 0 → 7.565 | 1 → 0.996265 | 0 / 27 |

On pixels with labeled alpha from 13 through 242, error decreased from 79.025 to 76.966 on predicted masks. The same measure rose from zero to 8.347 on pristine masks. On the three benchmark photos starting at IoU ≥0.90, all three lost absolute alpha accuracy, including the thin aircraft. The additional Christmas tree scene added 94 binary errors. The snake's raw model score was 0.98 despite an IoU of 0.368. No held-out score fell below the abstention threshold, so this experiment gives no evidence that the score gate prevents drift. These tests do not isolate individual hairs, establish temporal stability or measure on-device cost.
