# Light Bench

The six effects work on rendered pixels. Shadow Plane can extend the silhouette. The other five preserve the source alpha. Mix at zero returns the input. Surround Spill, Bracket Fusion and Radiance Panel use a second layer, which can be hidden. A missing link leaves the incoming frame unchanged. The linked effects also work on an adjustment layer over the visible composite.

## Shadow Plane

Apply to an isolated subject. Place Contact at the foot of the artwork. Length foreshortens or stretches the projected silhouette. Lean moves its tip horizontally while keeping the contact line pinned. Tip Softness and Distance Fade increase with height above that line. Use Shadow Only on a duplicate to grade the floor shadow independently.

The shader maps each floor pixel backward onto the source matte. It samples 24 fixed disk positions and subpixel heights to integrate the growing penumbra and reduce stair steps. The browser study moves Lean across the word TALL. This is a planar projection. It cannot infer the ground slope, occluder depth or hidden parts of the subject.

[NVIDIA’s discussion of soft shadows](https://developer.download.nvidia.com/shaderlibrary/docs/shadow_PCSS.pdf) motivates treating the penumbra as a function of blocker distance.

## Surround Spill

Link the actual plate behind the foreground. A soft sample of the background outside the cutout carries its colors inward. Lighten protects brighter foreground colors. Match Color can also bring darker colors into a bright edge. Inspect Reach displays the falloff. Increase Width while checking fine contours.

The prepass multiplies linear background light by background coverage and the complement of the foreground matte. The result is blurred, normalized by the blurred coverage and resolved against the original foreground alpha. A patch hidden behind fully opaque artwork contributes no spill. A completely opaque adjustment composite has no unoccluded background to sample. Use the original cutout for that shot.

The workflow follows the foreground and background separation in [Silhouette’s Light Wrap guide](https://cdn.borisfx.com/borisfx/Documentation/silhouette-2025.5/silhouette-2025.5/Nodes-Light%20Wrap.html).

## Bracket Fusion

Align two exposures of the same shot. Link the second exposure and inspect its weight. Brighter areas in the inspection view favor the linked frame. Positive Bias increases the odds of selecting it. Latitude controls how quickly near-black and near-white values lose preference. Edge Preference rewards local contrast.

The fine-scale weight combines a Gaussian exposure score with the absolute luminance Laplacian. The prepass stores the signed RGB difference and the scalar weight together. With difference D, weight w and Gaussian filter G, the change added to the source is `w × (D − G(D)) + G(w) × G(D)`. The two bands keep fine edges separate from the broader tonal blend. The guide’s alpha controls the final contribution.

This is a two-scale treatment based on [Mertens, Kautz and Van Reeth’s exposure fusion](https://www.cs.princeton.edu/courses/archive/spring14/cos426/papers/Mertens07.pdf). It does not estimate scene radiance or register moving objects. Motion between takes can create double images.

## Illumination Split

Use Surround Radius to separate broad lighting from surface detail. Lower Light Contrast to reduce a strong illumination gradient, then adjust Detail. Middle Gray sets the pivot in linear-light percent. With both controls at 100%, Grade is neutral.

The kernel estimates broad illumination from the alpha-normalized Gaussian average of log luminance. It treats the remaining signal as detail. The Illumination and Reflectance views show those estimates. Broad changes in object color can also enter the illumination estimate. Inspect high-contrast edges for halos at large radius and contrast changes.

This is a center-surround treatment inspired by [Jobson, Rahman and Woodell’s Retinex work](https://pubmed.ncbi.nlm.nih.gov/18282940/). It uses a single log-domain surround.

## Dark Channel Dehaze

Sample Airlight from a distant patch of haze. Start with a small Patch Radius. Inspect Transmission and increase Minimum Transmission if bright objects or sky become too dark. Strength controls the estimated haze removal. Edge Refinement averages nearby estimates while giving less weight to different colors.

The shader takes a separable minimum of airlight-normalized RGB in a square neighborhood, omitting transparent pixels. A bounded 3×3 color-aware filter refines the resulting transmission before inversion. Patch radius is capped at 32 working pixels. The estimate uses the editor’s working RGB and is unreliable on broad light surfaces without a dark channel.

[He, Sun and Tang’s dark channel prior](https://people.csail.mit.edu/kaiming/cvpr09/) provides the starting point. This version exposes the airlight color and uses local refinement for interactive editing.

## Radiance Panel

Link an image with colored light sources. Slide and Lift translate its illumination across the subject. Panel Distance is measured as a percentage of the receiver’s longer side. Increase Radiance to strengthen the return or Ambient to keep more of the original light. Illumination shows the panel contribution alone. The study slides a warm and cool emitter across a photograph.

The linked layer is sampled in linear light on a 12×12 tile grid, with 64 samples per tile. The receiver and emitter are parallel planes. A tile contributes in proportion to its area times `height² / (π × distance⁴)`. Irradiance is evaluated on a field at most 224 pixels along its longer side, then interpolated across the sharp source. This assumes a diffuse receiver without an occluding scene. Small intense lights may be averaged away. It is distinct from Surround Spill because it illuminates the whole receiving surface.

The area and angle factors follow [the area-measure light transport discussion in Physically Based Rendering](https://pbr-book.org/3ed-2018/Light_Transport_III_Bidirectional_Methods/Bidirectional_Path_Tracing).

## Verification

Run `AWIeffectTests/LightBenchTests` on a Metal-capable simulator or device. The tests use synthetic half-float plates and editable studies. They check contact projection, growth of the penumbra, blocked spill, exposure odds, log-light pivot, known haze transmission, colored emitter falloff, missing and hidden links, adjustment layers, neutral Mix, alpha, save and reopen, reverse scrubbing, thumbnail rendering and in-memory PNG encoding. The tests do not measure playback speed or encode a movie.
