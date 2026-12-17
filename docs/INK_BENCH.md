# Scanned ink and print cleanup

These four effects work on an existing image, rasterized title or precomposition. Each browser demonstration uses a separate editable study. Its artwork and animated Mix control stay in the browser. Mix at 0% bypasses the effect. At full strength, transparent source pixels stay transparent.

## Ink Separation

Use this when a blue pencil or another colored guide shows underneath finished ink. In Matte/Mask/Key choose **Ink Separation**. Sample bare paper and an isolated dense mark of each pigment from the same scan. Start with Ink Only over a colored backing, switch to Draft Only to check the separation, or choose Ink on Paper to reconstruct a clean page. Increase Density for weak lines and raise Ignore Faint Marks to clear residual haze.

[ImageJ's Colour Deconvolution](https://imagej.net/plugins/colour-deconvolution) describes the subtractive pigment model. The effect converts the three sampled RGB colors into two optical density vectors relative to the paper. The CPU computes a projection that retains the selected pigment and rejects the other. A single GPU pass estimates its strength, including at crossings. Calibration ignores swatch alpha. The transparent outputs multiply the recovered strength by the original source alpha.

Nearly identical density directions or a pigment indistinguishable from paper leave the input unchanged. Use samples with different hues. Two shades of neutral gray cannot identify two pigments. Clipping, highlights, opaque paint over a draft and extra colors can invalidate this model. A sample already hidden by opaque paint cannot be restored.

## Adaptive Ink

In Stylize, use **Adaptive Ink** on linework photographed under uneven lighting. Adjust Radius to encompass strokes plus surrounding paper. Raise Paper Rejection for weak stains or lower it when faint ink disappears. Edge Softness sets the transition around the cutoff. Inspect Threshold displays the cutoff map. Transparent Ink gives a layer ready for coloring.

The [Sauvola threshold](https://scikit-image.org/docs/stable/api/skimage.filters.html#skimage.filters.threshold_sauvola) uses local mean and standard deviation. The implementation weights both moments by source alpha and uses a normalized dynamic range of 0.5. A minimum cutoff of 0.16 protects deep black fills. Two separable passes sample a 9 × 9 neighborhood, dense at 4 px radius and native scale. Larger radii sample more sparsely. Broad midtone fills can lose their interiors, especially if the entire sample window lies inside one fill.

## Screen Removal

For printed pages, [Epson's scanning guide](https://files.support.epson.com/pdf/ex10kg/ex10kgu1.pdf#page=35) discusses descreening, and the [Descreen user guide](https://descreen.net/eng/help/descreen60/home/main.htm) describes measuring dot spacing and angle. Zoom in on the scan and measure center to center between neighboring dots. Enter that distance in layer pixels and align Grid Angle with a row of dots. Raise Edge Protection around type. Reduce it if variations in the original print prevent adjacent cells from matching.

This effect measures agreement one repeat away on both grid axes, then estimates the mean of a rotated two-dimensional cell with alpha-weighted bilinear samples. The averaging cell shifts inward at the image boundary. When just one repeat crosses a stroke, a half-period test along both axes distinguishes an isolated dot or hole from a continuous ink stem. The sampling grid grows with dot spacing up to 8 × 8 samples. At high protection, mismatched neighbors retain the original pixel. A preview with a dot period below two texture pixels bypasses the process.

The method assumes a regular square screen. Several CMYK angles, irregular dots, coarse low-resolution previews and moiré already baked into a scan can leave residual texture. Inspect at full resolution before deciding how much cleanup to apply.

## Ink Gap Repair

For a scanned outline, set **Maximum Gap** just above the break and **Stroke Width** near the pen width. Set Dark Ink Below between the darkness of the ink and the paper. Enable Mark Repairs to see joins in orange. Disable it before export.

[Clip Studio Paint's line correction tools](https://help.clip-studio.com/en-us/manual_en/180_layers/Vector_layers.htm) include a way to connect nearby vector endpoints. This raster operation instead looks for two dark tips on opposite sides of a light pixel. Each needs dark continuation behind it and light paper on both flanks. The shortest supported pair supplies an interpolated repair color. Horizontal, vertical and the two diagonal axes are checked with at most eight search steps in each direction.

Use this on ink over visible paper before making a transparent plate. It does not add alpha in empty regions. Shallow angles and curves may need a manual stroke. Deliberate short openings in lettering and dashed lines can also be joined. Review the marked changes and restrict the effect to the intended area.

## Checks

Run `AWIeffectTests/InkBenchTests` on a Metal-capable iOS destination. The eight tests cover calibration, overlapping pigments, shaded paper, half-alpha pixels, dot reconstruction, preservation of type, narrow gaps, isolated dots, parallel lines, animation, registry wiring and reopening editable browser examples. The catalog tests use the same editable studies to exercise numeric controls.

Independent CPU checks of the equations gave the following results. These are synthetic measurements before iOS rendering.

| Fixture | Result |
| --- | --- |
| 4,096 two-pigment mixtures | Mean absolute coefficient error of 0.0000625 for ink and 0.000265 for blue pencil |
| 29,760 scan samples | Adaptive Ink made 0 threshold errors. A single optimal 8-bit cutoff made 1,016 |
| Regular dot cells | Exact cell means at 4, 6, 8, 10, 12 and 16 px in the aligned reference calculation. At 24 px the worst RMS residual across the tested fills was 0.0233 |
| Straight broken strokes and paired isolated dots | All 42 eligible gap pixels repaired. No changes to 246 pixels between unsupported dots or across overlong gaps |

For the pigment test, sample two independent uniform coefficients with NumPy `default_rng(45121)`, raise the default RGB samples to the respective powers and multiply. Round the texture to float16 and measure the recovered projection before floor and density controls. For the scan, use a 256 × 128 paper ramp of 0.36 + 0.59x/255. Subtract 0.24 + 0.08x/255 from every sixteenth row starting at row 8. Use radius 4 and default rejection, round the horizontal moments to float16 and exclude the outer four pixels.

For the screen test, repeat a centered black disk of radius `period × sqrt(fill / π)` on white with fills 0.10, 0.25, 0.40, 0.55 and 0.75. Compare all phases within the cell against the actual discrete mean. For gap repair, use one-pixel black strokes on white along each supported axis, remove one through eight consecutive pixels, and repeat using only the two adjacent endpoints. Use default controls. These fixtures check a known model and leave real scans, oblique marks and phone performance for device review.
