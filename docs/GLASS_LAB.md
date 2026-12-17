# Glass Lab

Place the effect on an adjustment layer over a finished shot to see the optics across the frame. On an isolated layer, the incoming alpha stays fixed. This lets a reflection move inside lettering without extending the letters or filling gaps between strokes. All five effects stop at their current settings until a control is keyframed.

## Glass Fissure

Place Start and End on opposite sides of a subject, raise Bend to curve the fault, and animate Growth from 0 to 100%. Refraction separates the two faces across the curve. Face Slip moves them along the tangent. Stress Band controls how quickly the image returns to its original position away from the fault. Set Edge Light to zero for an unlit seam.

This uses a local displacement field, a technique also described in [Adobe's displacement map guide](https://helpx.adobe.com/be_en/after-effects/desktop/apply-effects-and-animation-presets/list-of-effects/distort-effects.html). The field here comes from one quadratic curve. Its coordinates stay fixed as the tip advances. Stacking two fissures lets the artist place a branch exactly. This is a drawn fault with no particle simulation or generated debris.

## Dove Prism

Use asymmetric type or a face. Turn Prism Angle from 0 to 45 degrees and watch the inverted subject turn 90 degrees. The cut aperture rotates with the mount. Length and width are percentages of the shorter layer dimension. Edge Feather blends the inverted inset into the surrounding image.

The image reverses across one axis in the rotating prism frame, matching the two-to-one image rotation demonstrated in [Thorlabs' Dove prism experiment, page 6](https://media.thorlabs.com/globalassets/family-pages/sharedassets/d/do/dove_prism_lab_fact.pdf?v=1116102609#page=6). The cut aperture is an artistic mask. The model assumes a collimated view.

## Calcite Displacer

Start with Optical Delay at 0 nm. Animate Analyzer Angle from 0 to 90 degrees to transfer a detail from the ordinary beam to the displaced beam, then continue to 180 degrees to bring it back. Rotate Walk-Off Direction to steer the second image. Optical Delay adds complementary color to the two images. At 45 degrees the beams have equal intensity regardless of delay.

The model combines a [birefringent beam displacer](https://www.rp-photonics.com/birefringence.html) with a 45-degree retarder and an analyzer. With zero delay the weights follow [Malus's law](https://openstax.org/books/university-physics-volume-3/pages/1-7-polarization). With delay, the [wave plate phase](https://www.thorlabs.com/catalogpages/obsolete/2019/WPMH05M-355.pdf#page=2) is evaluated at 630, 540 and 460 nm. The weights sum to one per channel. Beam separation is authored in pixels. The RGB approximation does not recover the polarization or spectrum of the original footage.

## Axicon Halo

Choose a dark shot with small, bright practical lights. Start with a 14-degree base angle. Animate Screen Distance from 32 to 150 px to expand the rings. Increase Ring Softness to blend their rims, or raise Light Threshold to keep broad midtones out of the light pass.

The [Edmund Optics axicon calculator](https://www.edmundoptics.com/knowledge-center/tech-tools/axicon/) describes the relationship between cone angle, fan angle and ring size. Here the radius is the screen distance multiplied by the tangent of the refracted half-angle, using an index of 1.52. Brightness is an additive stylization. The source remains visible inside the ring.

## Lens Coma

Place Optical Center on the part of a shot that should stay sharp. Move Corner Tail through zero to reverse the direction of the outer streaks. Halving Pupil Diameter quarters the modeled tail length. Test with points of light at the center and edges.

The footprint follows the pupil gradient of the primary coma term in [Wyant and Creath's wavefront aberration reference](https://wp.optics.arizona.edu/jcwyant/wp-content/uploads/sites/13/2016/08/03-BasicAberrations_and_Optical_Testing.pdf). The field direction determines the long axis of each comet. Fixed pupil samples and a soft prefilter approximate the footprint in screen space.

## Implementation and checks

- Fissure, Dove and Calcite each encode one pass with at most two displaced samples per output pixel. Axicon thresholds a light buffer at full to quarter linear resolution, filters it, and samples 32 directions. Coma takes 24 pupil samples. The Gaussian filters use the existing texture pool, capped at 6 px sigma for Axicon and 4 px for Coma.
- Coordinates use the source rectangle including fractional offsets inside a padded texture. Pixel distances follow render density. Each kernel preserves the incoming matte. Missing samples fall back to the original artwork. The halo adds light only under existing coverage. RGB uses the host effect pipeline's working values and may retain highlight headroom.
- Run `GlassLabTests` on a Metal-capable test destination. The tests check growth, prism orientation, polarization transfer, ring radius, off-axis tails, thin mattes, disabled mixes and backward seeks after effect settings are encoded and decoded.
- Preview fast motion at delivery scale. The shaped blur and halo use bounded sampling, so very large radii can soften fine detail. Device timing and a visual comparison with reference footage require an Apple build.
