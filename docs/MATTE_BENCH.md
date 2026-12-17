# Matte Bench

All six effects run on the current frame in Keying. Amount blends the result with the incoming premultiplied pixels, and zero bypasses rendering. The first three effects use the layer picker. Align that layer in the shot before hiding it. A missing or differently sized reference leaves the input unchanged. The browser examples keep their editable title, shapes, guide precomps and effect settings inside a disposable project.

## Choosing an operation

| Effect | Use it for | Controls and limits |
| --- | --- | --- |
| Matte Boolean | Cut a title out of a badge, intersect an existing key with a holdout or assemble two antialiased fragments. | Choose Subtract, Intersect, Union or Exclusive. Select the linked layer's alpha or premultiplied luma. View Matte shows coverage. Independent assumes unrelated coverage, Nested assumes aligned edges and Adjacent assumes the least possible overlap. |
| Trimap Resolve | Isolate fine borders where a rough outline would lose hair or glass. | Link an opaque grayscale guide. Paint white inside, black outside and middle gray only where uncertain. Set Sampling Reach wide enough to find both sides. Known Endpoints sets the tolerance near black and white. Inspect Confidence before raising Restore Edge Color. |
| Recover Light Pass | Extract flare, glints or type originally blended over a known clean plate. | Choose the original Screen or Add operation in the original color space. Set a noise floor and minimum headroom. Choose Black Plate for recompositing with the same blend. The transparent result uses the strongest recovered channel for coverage. White Screen channels and clipped detail are unrecoverable. |
| Core and Fringe | Grade a solid interior while leaving delicate border detail separate. | Duplicate the cutout. Put Fringe above Core with Normal blend, 100% opacity and identical width and threshold controls. Matte views are for inspection. Fine structures smaller than the width remain in the fringe. |
| Alpha Registration | Align a shifted alpha pass while leaving foreground textures fixed. | Move Alpha X and Y accept fractional pixels. Linear samples smoothly. Cubic gives a sharper contour. Inspect Changes marks gain in green and loss in red. Newly covered empty pixels borrow the shifted edge color because their own RGB is unavailable. |
| Matte Distance Field | Create a grayscale guide for a reveal, displacement or edge treatment. | Put a silhouette on a larger transparent precomp for room outside it. Set the alpha contour and distance range. Signed uses middle gray at the boundary and white inside. Interior and Exterior measure distance only on the corresponding side. The output is opaque. |

## Implementation notes

- [Compositing and Blending Level 1](https://www.w3.org/TR/compositing-1/) supplies the source-over and Screen equations. For coverage A and B, joint coverage lies between max(0, A+B−1) and min(A,B). Matte Boolean uses those bounds or A×B. Union gives priority to the source on shared coverage. Core and Fringe solves fringe alpha as (A−core)/(1−core), with a zero fringe for an opaque core. Reusing the same straight RGB on both outputs preserves premultiplication upon recomposition.
- [Natural image matting by sampling](https://openaccess.thecvf.com/content_CVPR_2019/papers/Tang_Learning-Based_Sampling_for_Natural_Image_Matting_CVPR_2019_paper.pdf) motivates the trimap color fit. Up to four samples on each of eight rays locate known nearby colors. Projection onto their RGB line estimates coverage. Poor contrast, a missing endpoint or a large reconstruction residual favors the guide. The fit does not infer the subject when the guide is wrong.
- The [jump flooding algorithm](https://www.comp.nus.edu.sg/~tants/jfa.html) propagates fractional threshold crossings. The existing `fxSpatialContourJump` runs with one pixel per cell and one extra unit-distance pass. Two reusable RG16Float textures store relative offsets, eight temporary bytes per pixel combined. An invalid seed saturates to maximum distance on its current side. There are no implied contours beyond the input frame. This is an approximate Euclidean distance transform with a rendered-radius cap of 192 pixels.
- Every other effect uses a single GPU pass. Trimap reach and fringe width cap at 128 and 64 rendered pixels respectively. No temporal state or external media is required.

## Verification

Run `AWIeffectTests/MatteBenchTests` with Metal. Tests cover all overlap models, trimap recovery and ambiguity, clipped Screen channels, reconstruction from both cutout copies, registration at half resolution, signed-distance thresholds, invalid seeds, missing links, zero Amount and editable preview projects after save and reverse scrubbing.

Independent CPU checks used float16 round trips, a seed of 739 and 100,000 random coverage pairs. All twelve Boolean combinations stayed inside the valid coverage bounds. Across five core thresholds, worst absolute reconstruction error was 0.000669. Reapplying the recovered Screen pass over a backing capped at 0.9 had a maximum channel error of 0.000244. These checks measure the equations independently of the GPU.

A simulated half-float field gave exact planar distances for a quarter-pixel crossing at the 192-pixel range cap on 8192 × 1, 1 × 8192, 128 × 80, 80 × 128 and 981 × 73 arrays. Constant fields saturated correctly in both directions. On an antialiased circle with a 39.2-pixel radius and fractional center, 8,870 pixels within the 18-pixel range had mean absolute error 0.036 pixels and maximum error 0.284 pixels against analytic distance.
