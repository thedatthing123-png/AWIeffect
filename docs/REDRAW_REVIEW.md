# Edge Repair behind a moving cutout

For a small area exposed by moving a foreground layer, select the missing paint on the layer underneath. Use Edge Repair where one visible color boundary continues across the gap. Keep an opaque rim on every side and the selection within 24 x 24 pixels. Check the added repair layer against the source before keeping it. Use Ink Repair for narrow outlines and Smooth Repair for continuous tones.

## What changed

A tall selection crossing a horizontal seam has many contacts along its sides and few on its ends. Normalizing by the full perimeter could suppress a clear edge. A 7 x 23 test gap over a 15-to-255 step returned 119 and 151 at the center on either side of the seam. The revised Swift solver returned 37 and 233 in both orientations.

The extra confidence estimate is local to each connected gap. It needs at least four exposed contacts per end and at least twice as many contacts along the other axis. The two end colors must explain at least 90% of the variation at those contacts. The solver rejects excessive end contrast relative to the full rim, which can indicate a gradual ramp. It still uses the existing edge direction, strength cap, opaque rim, cancellation checks and iteration limits. No extra image buffers or learned weights are required.

## Replay results

The comparison uses the previous Edge Repair implementation saved before this change. Error is mean absolute RGB byte error per window. Seam error averages absolute first-difference error on pairs that cross the mask. Only hidden pixels contribute to the RGB score.

| Sample | Windows | RGB before / after | Seam before / after | Improved / tied / worse |
| --- | ---: | ---: | ---: | ---: |
| Flat paint | 36 | 0 / 0 | 0 / 0 | 0 / 36 / 0 |
| Affine gradients | 36 | 0 / 0 | 0 / 0 | 0 / 36 / 0 |
| Two-color cel under a moving selection | 288 | 9.808 / 3.281 | 4.822 / 1.493 | 288 / 0 / 0 |
| Strong photo details | 108 | 16.631 / 13.680 | 9.824 / 8.414 | 67 / 37 / 4 |
| Fixed photo locations | 108 | 8.927 / 8.616 | 5.998 / 5.796 | 16 / 88 / 4 |

The cel probe moves a rectangular or rounded forearm-shaped mask across a fixed image in three positions. Mean absolute disagreement on common hidden pixels fell from 4.237 to 1.416 across 192 adjacent pose pairs. This measures consistency on overlapping windows. It does not measure video tracking or motion estimation.

Photo probes use 27 published training photographs from the [Alpha Matting benchmark](https://static.alphamatting.com/datasets.html) under its dataset terms. These are new window placements on previously studied photos. The script selects two orientations and two widths at a strong directional gradient and at a fixed one-third position. Eight windows worsened. Check detailed texture manually.

A separate original eye illustration covers 18 gaps across the lids, iris, eyebrow and corner. The unchanged Ink Repair recovered 111 dark pixels, added 34 and missed 164 at a threshold of 128, for F1 of 0.5286. Missing junctions and fine internal features still need hand correction.

All 594 cases excluded the hidden source paint before sending data to Swift. Replacing the gaps with opaque white yielded identical patches, including with partial mask coverage. Patches were zero outside the selection and respected premultiplied alpha. Existing tests also passed 64 full versus cropped comparisons and 896 square or round edge probes.

## Reproduce

Run from the repository root with Swift and NumPy. The default command compares against Smooth Repair. Supply a saved pre-change SmoothRepair.swift to reproduce the before-and-after comparison. The optional photo check uses OpenCV and reads the source archive into memory.

    python -B scripts/check_redraw_repair.py
    python -B scripts/check_redraw_repair.py --photos --baseline PATH_TO_PREVIOUS_SMOOTHREPAIR_SWIFT
    python -B scripts/check_edge_repair.py --artwork
    python -B scripts/check_repair_windows.py

The Windows replay uses the app solver with cancellation disabled for the Swift interpreter. Run DrawnInkRepairTests in Xcode and review a real on-device edit, Undo, save, reopen and export separately.
