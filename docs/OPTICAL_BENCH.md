# Optical Bench

Use an adjustment layer to work on an entire shot. On individual layers these effects preserve the incoming alpha, including thin strokes and partially transparent edges. Keyframe the controls to move the optics. Mix at zero bypasses the effect. Each frame uses the current image and controls without playback history.

## Panini Projection

Try rectilinear wide-angle footage of a room with columns. Set **Horizontal FOV** to the source lens angle, put **Horizon Height** on the vanishing line and animate **Compression** from 0 to 100%. Check that vertical columns stay straight. Raise **Straighten Horizontals** to flatten curved floor and ceiling lines.

At 100% compression the projection distance parameter equals one. The mapping fits the original width and crops vertically. Straightening blends the vertical scale toward an even scale across the frame. A five-sample filter follows the local stretch at the sides. Very wide fields of view can still soften fine details.

This implementation inverts the half-angle form of the [Panini projection](https://dev.epicgames.com/documentation/en-us/unreal-engine/panini-projection-in-unreal-engine). For equirectangular material, select a perspective view first.

## Stereo Anaglyph

Use left and right views packed into an image at the intended output aspect ratio. **Side by Side** expects two half-width views. **Over Under** expects two half-height views. The first view is the left eye unless **Swap Eyes** is on.

Align corresponding features vertically. Adjust **Convergence** until the subject's red and cyan contours coincide on screen. Both adjustments use decoded layer pixels and move the eyes equal distances in opposite directions. Positive convergence moves the red image right. Each view samples only its own side of the seam.

At zero **Red Eye Balance**, red comes from the left view and green and blue from the right. At 100% the red channel uses 70% of left green and 30% of left blue, following the [optimized anaglyph method illustrated by MIT](https://fpga.mit.edu/videos/2011/team06/report.pdf#page=12). [Adobe's 3D Glasses guide](https://helpx.adobe.com/after-effects/desktop/apply-effects-and-animation-presets/list-of-effects/perspective-effects.html) describes convergence and vertical alignment. The browser demo uses two copies of the same image to show alignment. Depth requires different source viewpoints.

## Field Astigmatism

Place **Optical Center** on a subject and try a plate with small lights near the corners. Key **Line Focus** from -100% to 100%. The spots stretch radially, pass through a round intermediate shape, then follow the tangent to the field. **Corner Radius** sets the maximum half-length at half the image diagonal from the optical center.

The elliptical footprint grows with squared image height and saturates at the corner radius, following the field dependence described in the University of Arizona's [optical aberration notes](https://wp.optics.arizona.edu/jgreivenkamp/wp-content/uploads/sites/11/2018/12/201-202-25-Aberrations.pdf#page=33). Twenty-eight fixed, symmetric pupil samples avoid frame-to-frame jitter. A soft prefilter reduces separated lobes at large radii. The render radius is capped at 48 texture pixels, with at most 3 texture pixels of prefilter sigma.

## Focus Breathing

Set **Subject Distance** to 1.2 m, **Focal Length** to 70 mm and **F-Number** to 2.8. Animate **Focus Distance** from 0.32 m through 1.2 m to 1.6 m. At 1.2 m the original framing and sharpness return. **Framing Compensation** at 100% removes the size change and retains defocus. Move **Optical Center** to pin the zoom to a detail.

The model uses a 36 mm horizontal film gate and a unit-focusing thin lens. The ratio of two image distances gives the change in scale. The aperture diameter times the absolute departure of that ratio from one gives the sensor blur diameter. The [thin-lens diagram and derivation in GPU Gems](https://developer.nvidia.com/gpugems/gpugems3/part-iv-image-effects/chapter-28-practical-post-process-depth-field) explain the circle of confusion.

The renderer matches the disk's second moment with a Gaussian, capped at 24 source pixels or 36 texture pixels of sigma, whichever is smaller. Zooming out extends the nearest edge sample. The effect assumes one subject distance across a layer and cannot recover detail already lost to blur.

## Validation

Run OpticalBenchTests with Metal. They cover fractional padding, projection coordinates, straight verticals, both stereo layouts, eye swaps, seam isolation, density scaling, radial and tangential focus, lens magnification, aperture, edge coverage, Mix bypass and reverse seeks after serialization. The registry tests also exercise adjustment layers, numeric controls and animated browser previews. Inspect wide-angle and packed stereo footage at delivery resolution before judging a production setup.
