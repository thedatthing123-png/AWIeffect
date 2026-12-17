# Compositing tools

Four effects in Matte/Mask/Key read a second layer. Align it to the source and hide it from the visible stack. Start with Amount at 100% and use 0% to compare the original. Removing the link restores the input. Use matching color transforms on both passes. Color calculations use the renderer's working RGB values.

## Dual Backing Matte

Use two renders of the same subject, first over black and then over white. Apply the effect to the black render and link the white one. For other solid backings, sample First Backing and Second Backing from the corresponding plates. Widely separated colors work best. Raise Noise Floor to suppress faint background noise at the cost of some fine transparency.

Following [Smith and Blinn's triangulation matting](https://graphics.stanford.edu/courses/cs148-10-summer/docs/1996--smith_blinn--blue_screen_matting.pdf), the shader projects the observed color change onto the backing color change. This estimates transmission. Subtracting each transmitted backing and averaging the residuals recovers premultiplied foreground RGB. Transparent areas of the second plate pass the input through. Nearly identical backing colors disable the solve.

Inspect Matte shows coverage. Registration Error shows the absolute unexplained difference in each channel at 4× gain. Bright edges can indicate movement, lighting changes or different color grading. A change parallel to the backing difference can escape detection. The tool assumes both plates were composited with the same foreground and blend math.

## Palette ID Matte

Link a flat object or material ID pass to the beauty render. The default red, green and blue IDs on black follow the [MultiMatte render-pass convention](https://docs.chaosgroup.com/vray_app_sdk/doc/csharp/class_v_ray_1_1_plugins_1_1_render_channel_multi_matte.html). Set Target ID to the item to keep, then set Other ID A, Other ID B and Background ID to the remaining swatches. Use Hold Out to remove the selected item instead.

The shader solves the target's share of a four-color mixture at each pixel, including antialiased boundaries. It applies pass alpha once. For custom colors, the four RGB coordinates must form a tetrahedron with nonzero volume. Nearly coplanar palettes pass through. Unrelated colors, grading and lossy compression can corrupt IDs. This expects a color pass and does not read Cryptomatte metadata.

## Guided Matte

Link a coarse cutout using Alpha or an opaque grayscale plate using Luma. White keeps the source. Inspect Matte to judge the fit, then choose Keep or Hold Out. Start at 2 px for fine edges. Larger radii look farther for matching features. If artwork texture starts appearing in the mask, raise Regularization.

The two stages follow [He, Sun and Tang's guided filter](https://kaiminghe.github.io/publications/eccv10guidedfilter.pdf). They fit local straight source luminance to mask coverage, average the signed coefficients, then evaluate at the original pixel. Source alpha weights the fit. Luma reads the mask over black. Both stages sample a fixed 5×5 grid, dense at 2 px and native resolution, with bilinear samples at other scales. Wider gaps can miss narrow features. A noisy or unrelated guide can soften the intended edge. The effect can restrict existing alpha but cannot restore pixels missing from the source.

## Unmerge Over

Apply to a flattened Normal composite. Link its original foreground overlay and match Overlay Opacity to the amount baked into the composite. Leave it at 100% if the reference already includes that opacity. Matching position, timing and premultiplication matter.

The inverse of [source-over compositing](https://www.w3.org/TR/compositing-1/#porterduffcompositingoperators_srcover) is `under = (composite − overlay) / (1 − overlayAlpha)` for all four premultiplied channels. Division magnifies quantization and alignment errors. The default rejects transmission below 5%. Zero transmission always blocks recovery. A reference more opaque than the composite also indicates an invalid solve.

Reveal Holes clears rejected pixels. Keep Composite in Holes preserves them. Inspect Loss shows increasing overlay opacity in gray and rejected pixels in white. A fully opaque overlay permanently hides the underlying detail.

## Exposure Zebras

Find Exposure Zebras in Color & Light. Peak RGB flags single-channel peaks. Luma checks a weighted RGB average. Diagonal stripes run in opposite directions for bright and dark pixels. Highlights take precedence if thresholds overlap. The pitch scales with the layer, with a 3-pixel minimum.

The design draws on [camera zebra indicators](https://www.sony.com/electronics/support/e-mount-body-ilce-7-series/ilce-7cm2l/articles/00077788). The thresholds here are percentages of the working RGB signal, with 100% equal to 1.0. They are not calibrated IRE readings. **Disable this effect before exporting** unless the stripes are intentional.

## Validation

The following CPU reference measurements use NumPy 2.2.6, `default_rng(20261216)`, 4,096 synthetic pixels, float32 arithmetic and float16 quantization of texture inputs and outputs. Error is measured in normalized channel units. These are checks of the equations, independent of Metal execution.

| Reconstruction | Mean absolute error | Largest absolute error |
| --- | ---: | ---: |
| Dual backing alpha | 0.000111 | 0.000470 |
| Dual backing premultiplied RGB | 0.000064 | 0.000346 |
| Recomposition on a third color | 0.000080 | 0.000497 |
| Four-color target coverage | 0.000052 | 0.000567 |
| Unmerged RGBA | 0.000262 | 0.004870 |

Draw uniformly distributed alpha, straight RGB and third backing RGB, in that order. Composite over black and white. For the ID pass, normalize four independent uniform weights per pixel, apply the swatches from `testArbitraryFourColorIDMixtureRecoversCoverageAndComplement` and draw a separate uniform alpha. For Unmerge Over, reuse the first foreground as the destination, draw overlay alpha in [0, 0.9) and then draw overlay RGB. Each input composite is rounded to float16 after composition.

A second fixture uses a sharp black-to-white step at column 64 with a binary mask edge alternating between columns 63 and 65. Across 720 samples near the edge, root mean square error was 0.3162 for the raw mask, 0.2314 for two 5×5 box passes and 0.1256 for Guided Matte at its defaults. Maximum error fell from 1 to 0.2397. Mean absolute error rose slightly from 0.1000 to 0.1009 compared with the raw mask as some softness spread to nearby pixels. These synthetic results do not establish camera-footage quality.

Run `AWIeffectTests/CompLabTests` on a Metal-capable iOS destination to exercise the actual kernels, premultiplied alpha, missing links, amount animation, project parameter serialization, partial occlusion, edge guidance, palette mixtures and stripe directions. The catalog slider tests use a 16-step exposure ramp.
