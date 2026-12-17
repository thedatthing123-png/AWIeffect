# Spatial Bench

These five effects use an additional image to describe the scene. Add a pass as a layer or precomposition, align it with the shot, then hide it. On the artwork or an adjustment layer, add the effect and choose the hidden layer in **Depth Map**, **Normal Map** or **Velocity Map**. The browser's NEAR / AND / FAR study demonstrates the relationship using a separate guide for each effect.

The renderer samples the linked pass in composition space at the current time. Keep it free of color grading, lighting and display transforms that change data values. Use the working RGB values described below. Missing links and transparent guide regions leave the source alone. Amount mixes the finished result with the incoming premultiplied image. Zero bypasses processing. No guide is copied into an applied effect from the browser demo.

## Depth Holdout

Place a title over a live-action shot. Link a matching grayscale depth pass on the title, with white for the foreground and black for the distance. Use **Black Is Near** for the opposite convention. Move **Insert Depth** toward 100% to bring the title forward. Set **Depth Across** and **Depth Down** to vary its depth across the width and height. The insert depth applies at the center of the underlying layer, even when earlier effects added padding.

**Depth Feather** softens the transition in depth units. Inspect Occlusion shows the fraction removed by the scene. The effect compares a plane against four subpixel depth samples, using guide alpha as confidence. This is a single-insert variant of the depth comparisons in [Blender's Z Combine node](https://docs.blender.org/manual/en/4.2/compositing/types/color/mix/z_combine.html). It does not merge two arbitrary 3D scenes.

## Depth Defocus

Place the effect on an adjustment layer over a shot with a registered depth pass. Keyframe **Focus Depth** between the foreground and background values. **Sharp Half-Width** protects a band on both sides of the focus value. Lower **Edge Tolerance** to reject colors across depth discontinuities. Increase it when an unsteady or quantized pass breaks up an otherwise smooth surface.

The controls follow the grayscale depth workflow described in [Blender's Defocus guide](https://docs.blender.org/manual/en/latest/compositing/types/filter/blur/defocus.html). Here the depth difference drives two separable Gaussian passes. Each checks the original depth before accepting a color sample. The filter preserves the artwork's matte. It cannot reveal geometry hidden behind a defocused foreground, and does not simulate shaped iris highlights. Radius is capped at 16 texture pixels per axis. The second pass needs one temporary texture.

## Relief Parallax

Link a height or relative inverse-depth pass. Set **Fixed Depth** to the subject's value and animate **Travel** from -16 to 16 px. Bright surfaces move in the chosen direction and darker ones move oppositely relative to that plane. Positive angles turn clockwise on screen.

The effect traces a view ray through the height field and resolves the first crossing using a linear search followed by five refinements. [GPU Gems 2 describes the intersection problem and relief mapping search](https://developer.nvidia.com/gpugems/gpugems2/part-i-geometric-complexity/chapter-8-pixel-displacement-mapping-distance-functions). Travel is capped at 64 texture pixels. Prefer modest moves. Very narrow ridges can fall between search positions. A single image contains no hidden background or side walls, and the source silhouette stays fixed.

## Normal Selector

Use a normal image encoded as three channels from zero to one. A forward-facing normal is RGB (0.5, 0.5, 1). Positive X points right, positive Y points up and positive Z points toward the viewer. **Invert Green** switches Y conventions. **Tilt** measures the angle away from the viewer. **Azimuth** starts on the right and turns toward positive Y.

To isolate a surface for grading, duplicate the artwork and grade the copy. Choose Keep Faces and steer the selector on that copy. Set **Cone Half-Angle** to include more orientations and **Angular Feather** to soften the boundary. Hold Out produces the complementary cut. Inspect Matte displays the weight. The selector normalizes a decoded vector and compares its dot product with the chosen axis, as in [Blender's Normal node](https://docs.blender.org/manual/en/3.1/compositing/types/vector/normal.html). An invalid neutral vector leaves the pixel unchanged. The direction is in the pass's coordinate system.

## Velocity Pass Blur

Encode two signed velocity components in red and green. Mid-gray means still. Full red means positive X and full green means positive Y, downward by default. For a scale of 32 px per frame, RGB (0.75, 0.5, 0) describes 16 px of rightward motion per frame. A 180-degree shutter integrates 8 px. **Exposure Offset** shifts the center of that interval. Zero centers it on the current image. Raise **Motion Isolation** to reduce streaks from adjoining moving objects.

This follows the speed-pass workflow of [Blender's Vector Blur node](https://docs.blender.org/manual/en/3.1/compositing/types/filter/vector_blur.html). Supply a normalized two-channel image in this encoding. Raw four-channel renderer vectors require conversion. The filter samples 32 times over a straight path capped at 32 texture pixels. It preserves source alpha and does not estimate missing velocity, curved trajectories or occluded surfaces.

## Checks

Run SpatialBenchTests on an Apple target with Metal. The tests exercise off-center depth planes, partial guides, defocus across discontinuities, competing ray intersections, normal conventions, velocity centroids, motion isolation, missing or hidden references, adjustment layers, keyframes and reverse seeking. Inspect color management and alignment with your own animated passes at delivery size. Device timings and comparisons with reference renders require separate qualification.
