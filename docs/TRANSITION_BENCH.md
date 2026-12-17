# Transition Bench

Put the outgoing shot above the incoming shot and overlap their durations. Apply one transition to the upper layer. Key **Progress** from 0 to 100 over the overlap. **Exit** starts with the original layer and ends with transparency. **Enter** reverses that motion. Use Linear when the keyframes already supply the easing. A held Progress freezes the effect while the source footage continues.

For a multi-layer handoff, put the outgoing title, footage and adjustment layer inside the same precomposition. Apply the transition to the adjustment there and keep the incoming plate underneath the precomposition in the parent. An adjustment always processes the accumulated image beneath it, including any backing in the same composition.

## Focus Handoff

Set Lens Center on the feature that should pull the viewer into the cut. Turn Focus Axis across the shot and change the sign of Plane Tilt to switch which side goes soft first. Raise Focus Overlap for a more simultaneous pull. Aperture Squeeze narrows the blur horizontally. Lens Breathing changes the scale around the chosen center.

The shader approximates a tilted plane in reciprocal depth. Each pixel gets a local defocus phase and a [circle of confusion](https://developer.nvidia.com/gpugems/gpugems3/part-iv-image-effects/chapter-28-practical-post-process-depth-field). It integrates 32 deterministic samples over an elliptical pupil, including alpha. A low-pass copy reduces gaps between taps while the sharp source remains available. This is an authored focus sweep with no measured depth or occlusion reconstruction.

## Film Pulldown

Align Transport Direction with motion across the cut. Registration Hold keeps the print still before the sprocket engages. Zero Exposure During Pull gives a crisp frame advance. Open the shutter to reveal streaks. Add a small amount of Gate Rock and Side Play to let a print slip sideways during the pull.

The transfer curve follows the engagement arc of a four-slot [Geneva drive in a film projector](https://ico-assets-live.s3.eu-west-1.amazonaws.com/wp-content/uploads/2020/10/27080201/ICO_Online-Guide_Film-Projection_FINAL.pdf#page=14). Travel starts and ends at zero speed. The open shutter deliberately exposes the movement a projector would normally hide. Up to 21 exposure samples integrate changing translation and rotation. At high speeds a short directional filter fills the gaps. Very fast movement over thin details can still alias.

## Dye Washout

Increase the cyan and yellow fade rates and keep magenta low for a print that fades toward pink. Match all three rates for a neutral wash on grayscale material. Density Hold keeps dark ink visible while the clear carrier releases. Film Base Fade sets how fast that carrier disappears.

The model draws on [Image Permanence Institute examples of chromogenic dye fade](https://www.filmcare.org/vd_dyefade.php) and the [Beer–Lambert relationship](https://goldbook.iupac.org/terms/view/B00626). The three display channels approximate print transmittance. The shader reduces each optical density independently and derives coverage from the remaining absorption. It is a stylized RGB approximation of dye depletion.

## Vortex Wake

Place Wake Midpoint on the feature to bend. Eddy Separation controls the distance between the two rolling edges. Reverse Circulation to invert the direction of the curl. Set Image Carry to zero for a flowing matte over stationary type, or increase it to drag the picture with the wake.

The velocity field combines [two counter-rotating vortices](https://fluid.dtu.dk/-/media/a92a0af374f84f8baf0b69f62c6aa651.pdf#page=37) with finite cores. The shader uses 12 midpoint steps to [trace the flow backward](https://developer.nvidia.com/gpugems/gpugems3/part-v-physics-simulation/chapter-30-real-time-simulation-and-rendering-3d-fluids) from the chosen progress. It samples the current image once. The result requires no simulation history and retraces the same path when scrubbed backward.

## Checks

Run TransitionBenchTests on a Metal-capable simulator or device. The tests cover the gate travel curve and shutter response, lens timing and light spread, color density, opposite wake directions, held progress, reverse easing, partial alpha, padded artwork, nested adjustment layers and still export after reopening. EffectTests.testMotionReviewFrames exercises the browser animation. Check motion and GPU time on a phone at the intended resolution, especially wide defocus and long film exposures.
