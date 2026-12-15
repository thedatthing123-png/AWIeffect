# Illustration Edges

This opt-in local alpha refiner runs after subject selection. It does not identify objects, split limbs, generate hidden artwork or replace the Vision model. Live mattes apply it before manual strokes. Auto Box bakes it when enabled. Existing saved and hand-corrected frames are never reprocessed by the toggle. Art Studio has a separate AI Ink Edges action.

## Reproduce

Run python scripts/train_matte_edges.py PATH_TO_MANIFEST_DIRECTORY with NumPy and OpenCV. The private archive contains 1,111 JPG pairs from [skytnt/anime-segmentation](https://huggingface.co/datasets/skytnt/anime-segmentation), labeled CC0-1.0 on its dataset card. Do not commit images. The trainer checks each source image against the manifest and partitions by original SHA-256 modulo five. There were 904 training and 207 evaluation images. The evaluation split informed the second design and is not a final independent benchmark.

Training uses simulated downsampling with blur at factors 2, 4, 6, 8, plus unchanged examples. The seven fitted coefficients use the original alpha and color-weighted differences in eight directions at three scales. The Swift implementation caps movement at 0.23, skips near-solid pixels, gates sharp edges and preserves the 0.5 classification. RGB sampling is bounded to 2048 pixels per side.

## Evaluation

On 99,360 sampled uncertain pixels, version one reduced mean absolute alpha error from 0.14879 to 0.07576 but raised threshold error from 3.40% to 4.07%. It was rejected. The revised fit measured 0.06555 mean error and 3.40% threshold error. The initially clean subset went from zero error to 0.00344, so the feature defaults off. These are pre-quantization Python estimates. The standalone Swift arithmetic check covered 4,352 pixel classifications.

Still required are paired real Vision masks, photographs, hair, line art, translucent materials, moving subjects, independent test data, end-to-end RGB alignment and phone timing. This model cannot correct a missing subject or foreground/background classification.
