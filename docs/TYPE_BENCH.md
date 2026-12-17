# Type Bench

These five effects operate on a layer’s rendered pixels. Keep the lettering live so the font, weight, wording and tracking stay editable. An isolated logo, vector shape or transparent precomposition works too. Apply the effects before glows, shadows and backgrounds when the original silhouette matters. Amount at zero passes the input through unchanged.

## Type Envelope

Use Bow to lift the center of a headline. Raise Cap Lift independently to enlarge the middle letters while holding the baseline in place. Flag moves the two shoulders in opposite directions. Vertical layout turns the calculation onto the other axis.

The two rails use a pinned parabola and a cubic wave. The renderer maps backward through the space between the rails. A minimum scale of one quarter prevents crossing, and compressed columns use up to four samples. The rails follow the original layer box, so crop excess transparent space when precise alignment matters. The preview changes Bow on the word WAVE.

[Adobe’s envelope workflow](https://helpx.adobe.com/au/illustrator/desktop/manage-objects/reshape-transform-objects/distort-objects-with-envelopes.html) informed the independent shaping of editable artwork. This implementation works on rasterized coverage and does not change glyph outlines.

## Broad Nib

Turn Nib Angle to move the weight between upright strokes and crossbars. Weight sets the half-length of the pen in layer pixels. Thickness sets the short side as a percentage of the long side. Use a negative weight to thin an over-heavy mark. Very thin details may disappear during thinning.

Two perpendicular line passes form an oriented rectangular pen. Each pass compares alpha, taking the strongest sample for growth or the weakest for thinning. New coverage takes color from the winning sample and existing opaque color stays fixed. Each half-axis uses at most 40 taps. The preview turns the nib across a serif Aa.

The operator uses the structuring-element principle in [OpenCV’s dilation and erosion tutorial](https://docs.opencv.org/4.13.0/db/df6/tutorial_erosion_dilatation.html).

## Inline Lettering

Start with a heavy face. Increase Inset to move a line inward from each contour. Knockout cuts transparent channels, Color Inlay paints inside the original alpha and Lines Only isolates the rules. Raise Second Width to add a parallel line after Rule Gap. The preview moves the inset on GO.

The same alpha-distance field used by Contour Retreat measures both the outer contour and the inside of a counter. The pass stops propagation beyond the furthest visible rule and performs one final local refinement. Distance is approximate on very large plates where the field uses larger cells. A rule beyond the middle of a thin stroke disappears. This is an inset contour treatment, so it does not infer a font designer’s handwritten centerline.

The design draws on [Monotype’s inline terminology](https://www.monotype.com/resources/expertise/typography-terms-and-definitions) and [Rong and Tan’s jump-flood algorithm](https://www.comp.nus.edu.sg/~tants/jfa/i3d06.pdf).

## Counter Fill

A counter is the enclosed space inside a letter such as O. Choose Behind Artwork for a contrasting fill. Choose Counters Only on a duplicate to animate the colored shapes independently. The original edge’s remaining coverage supplies antialiasing. The preview fades the colored interiors of POP in and out.

## Stencil Bridges

Position a horizontal or vertical cut through a counter. The effect removes only the stroke between that counter and the exterior. Cut Side selects either wall or both. Repeats distributes rows evenly across the layer. Position moves each cut within its own interval. For a B or 8, start with two repeats, then adjust Position until both openings line up. A cut crossing the open part of C leaves it alone. The preview slides through two O forms.

This is a graphic treatment. Inspect the result before physical fabrication because one Position setting cannot guarantee a support for every irregular counter. [Microsoft’s Stencil typeface description](https://learn.microsoft.com/en-us/typography/font-list/stencil) explains the relationship between cuts and enclosed letter shapes.

### How closed spaces are detected

Both counter effects classify pixels by Alpha Threshold. Reduce the threshold when the lettering itself is translucent. They identify open background from the frame boundary, following the principle of [binary hole filling](https://docs.scipy.org/doc/scipy/reference/generated/scipy.ndimage.binary_fill_holes.html). A pair of single-channel eight-bit textures holds the search state. Each alternating sweep crosses an entire unobstructed row or column segment. Diagonal contact alone does not open a hole.

Open Paths sets a fixed budget of 4, 8 or 16 sweeps. Curved is the default. Use Complex for winding openings. A path needing more turns than the sweep budget may be classified as closed. Soft glows, compression residue, strokes narrower than the preview grid or nearly transparent artwork can change the detected topology. The final stencil cut follows continuous nonzero source coverage so a soft halo can also join nearby strokes. Check the clean cutout at delivery size.

## Testing

Run `AWIeffectTests/TypeBenchTests` on a Metal-capable simulator or device. The suite exercises the shader library, half-float alpha and color, asymmetric padding, preview scale, both warp axes, pen angle and thinning, inner and outer rules, an open C beside a closed O and an isolated bar, one-sided stencil cuts, saved animation keys, reverse scrubbing, thumbnail renders and in-memory PNG encoding. Movie export and fabrication are outside these tests.
