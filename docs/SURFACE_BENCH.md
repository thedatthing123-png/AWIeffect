# Surface Bench

These five native effects derive their appearance from the current layer or visible image on an adjustment layer. They need no external texture, model, depth map or asset download. All preserve the incoming alpha. Use Mix to compare with the untreated image. The browser studies animate one control on a disposable copy, leaving the applied effect unkeyed.

## Jacquard Weave

Try Satin on a portrait with a warm warp and blue weft. Turn Light Angle to shift the reflection from one set of yarns to the other. Fabric Angle rotates the cloth, while Yarn Spacing sets its scale in layer pixels. Lower Source Color to let the two chosen dyes dominate.

Plain alternates every crossing. Twill alternates two over and two under. The five-end satin advances by two ends between rows. Source brightness reverses which yarn is on top. A rounded cross section supplies shading and a directional highlight for each yarn. The kernel samples four points per pixel and fades toward average face coverage below a resolvable thread spacing. This is a flat weave model. It does not simulate fabric folds or individual fibers.

The treatment of crossing threads and angle-dependent reflections draws on [Sadeghi and colleagues’ microcylinder cloth model](https://sadeghi.com/A-Practical-Microcylinder-Appearance-Model-for-Cloth-Rendering/).

## Guilloché

Apply to a colored shape or logo. Position the spindle, set Groove Spacing and raise Rosette Swing. The integer Lobes setting closes the pattern at a full revolution. Twist advances the cutter phase with radius. Animate Light Angle to move reflections while leaving the engraved pattern attached to the layer.

The kernel computes a radial groove phase with sinusoidal modulation. Its analytic gradient determines the reflection direction and the number of cycles per pixel. Fine-cut shading fades out as the phase approaches the sampling limit. The spindle center falls back to the original surface. Broader directional reflections can remain visible after individual grooves merge.

The design is informed by [Patek Philippe’s explanation of straight-line and rose-engine engraving](https://www.patek.com/en/manufacture/artisans-of-time/guillochage). The lighting is an artistic metal finish without an environment map.

## Wax Diffusion

Use a source with adjacent bright and dark regions. Raise Scatter Radius to carry light into the darker material. Warmth increases red transport relative to blue. Set Warmth to zero for neutral scatter. Increase Detail to restore the unscattered component.

The source is decoded to linear light before filtering. A narrow Gaussian at 22% of Scatter Radius and a broad Gaussian at the full radius are divided by their own filtered alpha. Their channel weights and the local component sum to one. A flat-colored cutout therefore stays flat up to its transparent edge. The original full-resolution alpha is always used for output.

Each diffusion working image is capped at 2.25 million samples by power-of-two area averaging, including partial last cells. At high resolutions, very small radii fade toward the source to limit blur from that reduction. The profile is stylized. A single frame cannot recover the true thickness or material under the visible surface. [GPU Gems 3, chapter 14](https://developer.nvidia.com/gpugems/gpugems3/part-iii-rendering/chapter-14-advanced-techniques-realistic-real-time-skin) describes Gaussian mixtures for approximating diffusion profiles.

## Raking Shadows

Precompose pale lettering over darker stock and apply this effect to the precomposition. Choose Light for raised lettering or Dark for dark raised marks. Lower Elevation to lengthen the cast shadow. Change Light Size to move from a sharp edge to softer occlusion. Alpha works when the artwork has different degrees of coverage. A uniform solid silhouette has no lower receiving surface inside it.

Each pixel searches toward the light for the steepest intervening rise. That horizon blocks part or all of a finite angular light. The effect darkens covered receiving pixels only. Reach is limited to 256 working pixels, with 28 samples in Standard and 64 in Fine. Use Fine when a narrow ridge casts a long shadow. Sparse rays can skip very thin features.

[Fast Soft Self-Shadowing on Dynamic Height Fields](https://www.microsoft.com/en-us/research/publication/fast-soft-self-shadowing-dynamic-height-fields/) describes the horizon principle. This pass uses a bounded one-direction search in the existing source texture.

## Pigment Glaze

Choose two opaque pigment colors. Balance shifts which tones receive each pigment. Use Deposit to favor shadows or highlights. Animate Thickness to build the coating, or lower Mix for an ordinary dissolve with the original. The two controls produce different results.

The model treats each pigment swatch as the reflectance of a thick coating. It converts each linear RGB channel into an absorption-to-scattering ratio, mixes those ratios according to the source tone, then evaluates a finite two-flux layer over the source reflectance. A swatch’s alpha scales deposited thickness. Zero thickness passes through. A unit-thick, nonabsorbing white layer over black reflects half of the incident linear light.

The approach follows [Kubelka–Munk coating theory](https://en.wikipedia.org/wiki/Kubelka%E2%80%93Munk_theory). The effect assumes equal scattering coefficients and uses three RGB samples. It is an artistic approximation with no spectral paint calibration.

## Verification

Run `AWIeffectTests/SurfaceBenchTests` on a Metal-capable simulator or device. The suite checks pipeline availability, animated studies at thumbnail and still sizes, save and reopen, reverse scrubbing, in-memory PNG encoding, alpha and Mix behavior, padding and weave phase, the spindle center, diffusion color and energy, shadow direction, and coating thickness. The tests substitute a repeatable high-contrast plate for the owner-selected photograph. They do not run a movie export or measure GPU frame time.
