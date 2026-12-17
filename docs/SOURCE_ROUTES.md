# Source effect coverage

Reimport the original file to exercise new renderer bindings. An existing project with a saved unavailable slot retains its old behavior. Duplicate any edited project before comparing a fresh import. The project file supplies controls and timing. A match name alone cannot provide a missing plug-in.

Run `python scripts/audit_source_routes.py` at the repository root. Add `--json` to see per-file counts, unavailable IDs and XML parameter names with no mapped control. The scanner counts stored instances in every composition once, including hidden entries. It reads AEP effect parades independently of the app parser and compares identifiers with the Swift registries. A matching route can still have unsupported property values, timing or pixels.

## Snapshot including nested folders and drawn curves

| Files | Route | Instances |
| --- | --- | ---: |
| 24 AEP | AE effect or controller implementation | 851 |
| | No implementation for an ADBE ID | 1 |
| | Other unresolved IDs | 84 |
| 3 XML | Bundled fragment | 346 |
| | Host or layer control path | 204 |
| | Custom Black Bars, approximate | 2 |

One project accounts for 917 of the 936 AE entries. The sample cannot predict general compatibility. There are 58 registered AE match names and 50 appear in these files. Count audio and controllers separately from image effects. Third-party entries include Twitch, BCC, Keylight and Deep Glow. Preserve the source data when a renderer is missing.

## What the counts cover

The 851 include 33 controls and 32 audio effects. A control contributes its keyed value to another property and has no visible output of its own. AEP records describe an effect and its parameters. They do not normally contain a copy of its renderer. XML can address a shader in the bundled reference catalog or a host operation. Appearance still requires matching coordinates, timing, color and sampling.

- [Expression controls](https://helpx.adobe.com/after-effects/desktop/work-with-expressions/expression-controls/expression-controls.html) support Slider, Checkbox, Color, Point, 3D Point and Angle. Reference a control by its saved instance name, source ID or stack index. Read the value on this layer or a named controller layer at the current time. Duplicate names resolve to the first supported match. The snapshot precedes expression evaluation. 3D Point exposes the layer-relative point and a separate Z track scaled to the layer height. Verify nondefault depth against a reference export. Layer Control resolves a one-based source slot to a stable project identity and follows changes to layer order. None and deleted links return null. The real fixture contains an unassigned control. Verify populated binary references and chained expressions separately.
- [Transform and Turbulent Displace](https://helpx.adobe.com/after-effects/desktop/apply-effects-and-animation-presets/list-of-effects/distort-effects.html) use the source fields, including scale linking, anchor, skew axis, sampling, pinning and evolution. The built-in wiggle controller supplies frequency and pixel amplitude. This uses deterministic local noise. Noise, displacement fields, sampling, motion blur and trajectories still need visual comparisons.
- [Bevel Alpha](https://helpx.adobe.com/after-effects/using/perspective-effects.html) uses the alpha contour and a directional derivative. Check the cutouts in an O against the outside edges. [Color Balance (HLS)](https://helpx.adobe.com/after-effects/using/color-correction-effects.html) has separate Hue, Lightness and Saturation values. Check hue wrap, grays, alpha and the zero adjustment.
- Curves reads five 256-entry tables from the live 1644-byte v1 record. The factory table is different. Draw and restore channels separately. Compare the order of channel and composite operations, intermediate precision and alpha against exported frames. Unknown formats and multiple records stay unavailable.
- All 13 Lumetri Color instances in the sample use the source field suffixes. [Basic correction](https://helpx.adobe.com/premiere/desktop/correct-color/color-correction-fundamentals/basic-color-correction-options.html), Creative fade, sharpening, vibrance, both saturation controls and Vignette have an approximate SDR renderer. Active switches gate the three groups. LUTs, custom curves, wheels, split toning, HDR and secondary keys are retained without rendering. The ordering of the descriptor list differs from the saved field numbers.
- [Lens Flare](https://helpx.adobe.com/after-effects/desktop/apply-effects-and-animation-presets/list-of-effects/generate-effects.html) reads the layer-relative centre, brightness, three lens options and original mix. Its three optical profiles are local approximations. Compare highlight shape, reflections and color against source frames before treating an imported shot as matched.
- [Set Matte](https://helpx.adobe.com/after-effects/desktop/apply-effects-and-animation-presets/list-of-effects/channel-effects.html) resolves a source layer after all slots are known. The ten channel names, alpha default and enabled stretch, composite and premultiply flags were checked against [the property writes sample](https://github.com/forticheprod/py-aep/tree/main/samples/models/property). Check a hidden, translated layer with unequal dimensions. The reference samples the centered plate before transform. Render-order overrides and animated source swapping still need coverage.
- [Keylight](https://thefoundry.s3.amazonaws.com/downloads/Keylight1.2v8_AECS3.pdf#page=30) stores an ARGB screen sample, gain and balance. The approximation compares the dominant channel to a weighted combination of the other two. Check hair against green and blue, including fractional alpha. Screen Pre-blur changes the sampled colors. Screen Softness filters the clipped matte. Bias, masks and color correction groups remain stored only.
- [Twitch](https://www.videocopilot.net/products/twitch/) synchronizes operators. The local compatible renderer samples a seeded burst clock shared across Slide, Blur, Light, Scale and Color. It keeps the amount curve and phase across seeks. Timing of random events, transfer modes, lens blur and edge behavior differ. Time jumps and advanced overrides remain stored only.
- The one remaining unresolved ADBE instance in these samples is FreePin3. Other IDs account for another 84 entries.

### Source-specific additions

- Warp reads 15 menu choices in source order, including FishEye at source index 12, both axes, signed bend and the two distortion amounts. Compare the inward and outward edges against original AE exports. The inverse fields are analytical approximations.
- [Detail-preserving Upscale](https://helpx.adobe.com/after-effects/desktop/apply-effects-and-animation-presets/list-of-effects/detail-preserving-upscale-effect.html) uses the descriptor slots for Scale, Reduce Noise, Detail and Alpha. The app uses bounded cubic reconstruction, edge-aware smoothing and a separate alpha choice. The Fit to Comp buttons in the source are commands rather than saved tracks. Compare small typography, saturated edges and transparent artwork at non-integer scale factors.
- [Bass & Treble and Reverb](https://helpx.adobe.com/after-effects/using/audio-effects.html) use signed tone controls and six room controls from the AEP descriptors. The shared audio timeline decodes relinked clips to stereo, applies the enabled source effects in order, then processes the layer mix. Each room has its own [feedback delay network](https://www.dsprelated.com/freebooks/pasp/Feedback_Delay_Networks_FDN.html). Compare an impulse, a voice and music against the source. The tone response, room model and retimed delay lengths need listening comparisons. Only clips with sound entering the audio timeline can be processed.
- Both custom Black Bars slots in the XML fixture use the same three size keys between Tile and Chroma Key. The source supplies no renderer. Interpret Size as a percentage of layer height at each edge and preserve alpha. Compare to an original export before relying on these units. The app keeps this route marked approximate.
- Hue/Saturation stores 45 signed values in an aRbp record beside the parameter list. The fixture yuta_edit.aep has six instances at root level and five in subfolders. Check signed values, multi-turn hue, the red interval across zero, selective edits and switching channels. Multiple or unrecognized packed records stay unavailable. Dispatch counts cannot detect unsupported record layouts.
- A previous version of the scanner skipped Sfdr folders and reported 845 slots. The importer already traversed them. The figures here include 91 more instances from those folders.

## Comparisons

1. In an AEP, scrub Motion Tile before and after a displacement. Check the tile center in layer coordinates, width and height in percent, alternating mirror phase and transparent padding. Recheck after copying to a differently sized layer.
2. Use a white plate with four animated points. Check the color near each point, drag a point outside the frame, then overlap two stops. Popup value 5 is Multiply. It includes a separator before Add. The gradient weighting and dither need reference frames. Compare None with Normal on semitransparent artwork.
3. Stack two Linear Color Keys. Key Colors removes a range and Keep Colors restores detail from the input to that consecutive group of keys. An intervening warp starts a new group. Test RGB, hue wrapping at red, chroma and matte view with a soft edge.
4. Try Minimax with one channel followed by horizontal alpha erosion. Check the other channels, direction, boundary setting and the order of opening and closing. Compare against both straight and premultiplied input.
5. In XML, animate a Copy Background layer over artwork with empty margins. The underlying image should stay in place as the mask moves. Change the fill and add Soft Glow with Outer Glow enabled. Check a frame with zero alpha. Compare a nested composition and a fresh paste.
6. Scrub Blink forward and backward around its half cycle. Move a fade to another clip length and compare the last frame. Verify that a disabled drawing trim leaves the enabled trim intact. Change the hue, saturation or bias of an animated tint independently.
7. Compare original and rendered frames with the same footage and fonts. Check disabled steps, preserved settings, relinking, reverse scrubs, preview and export. Log each visual difference independently of the dispatch counts.

For the intended controls see Adobe's [Generate effects](https://helpx.adobe.com/after-effects/desktop/apply-effects-and-animation-presets/list-of-effects/generate-effects.html), [Keying effects](https://helpx.adobe.com/after-effects/desktop/animate-in-after-effects/work-with-keying-effects/keying-effects.html) and [Channel effects](https://helpx.adobe.com/after-effects/desktop/apply-effects-and-animation-presets/list-of-effects/channel-effects.html).

## Transform checks

- The [py-aep stream flag reference](https://forticheprod.github.io/py-aep/file_format/) describes the per-effect switch and separated dimension bits. In the Yuta fixture, 51 of 917 effects have a disabled group switch. Import preserves those entries with rendering turned off.
- In the existing Yuta fixture, 13 transforms contain independent X and Y keys and a combined fallback. The importer reads the dimension switch. For an older file without a flag record it checks the fallback at its keys before choosing the split clocks. Combined spatial paths keep their original tangents. Scale uses signed per-axis velocities in the original fractional units. The split-clock test compares each channel and the reversed editable curve at 241 times per transform. This checks timing against the stored tracks. It still needs a rendered After Effects reference to prove the final composite.
- XML rectangles, round rectangles and circles with omitted sizes start with 100-unit half-extents before the layer transform. The local reference definitions supply the defaults. The 124-layer project contains 61 such rectangles. Import a fresh copy to see corrected bounds. Existing saved layer transforms are left alone.

## Text position and spacing

On a fresh AEP import, supported point text is laid out from the first line's baseline. Paragraph text uses the saved box width, origin and first-line offset. Tracking converts from thousandths of the font size to pixels. Leading uses either the saved distance or the paragraph multiplier. The font reference survives saving even if the system substitutes the font. An imported animation's speed pivot follows the layer in-point after stretch. Native and previously centered layers retain their layout.

The standalone reader check used 35 first documents from the local AEP fixtures. In `text_ink.aep`, compare `Hello_36`, `Hello_36_center` and `Hello_36_right` at position (200, 300). Check 3.6 px tracking, 43.2 and 50 px baseline spacing, then the 220 px box in PROBE_MAIN. This covers the first paragraph style. Vertical text, overset text, font substitution and line-break parity need separate inspection.

### Mixed character styles

On fresh AEP imports the first source document can carry runs with independent font names, size, fill enablement and color, and stroke width and paint. The importer converts UTF-16 ranges into Text Studio character IDs. Inserting letters before a styled word keeps its overrides attached. Unsupported or inconsistent run lengths leave the base style intact. Fonts still need to be installed to match. Paragraph-specific spacing, changing Source Text documents over time and expression-driven style changes remain separate.

The standalone Swift reader was checked against 43 documents in [py-aep](https://github.com/forticheprod/py-aep/tree/main/samples/models/text) text_ranges, text_writes, text_writes2 and text_writes3. An independent byte-pattern scan matched all 54 additional character ranges across 29 mixed documents for position, font, size and enabled RGBA fill. This checks decoded data. It does not establish raster or stroke parity.

## Frame comparison

Run `python scripts/compare_exports.py source.mov app.mov --report comparison.json` for matching SDR renders. Use a fresh output path. Provide straight-alpha content, matching color settings, the same display orientation and raster, and identical start times. For lossy proxies, state the chosen tolerance in code levels with `--tolerance N`. For lossless reference frames keep the default zero.

The check reads every video frame with FFmpeg, checks presentation timestamps within 1 ms and compares the 8-bit result over both white and black, including opacity. The report records every frame's time, maximum error, mean maximum-channel error and count of out-of-tolerance pixels. It also gives the coordinates of the largest difference. It cannot establish higher-bit-depth parity, infer an unknown color space, compare audio, or validate that controls behave alike. Use the same export setup across a reference pair and inspect the marked frames before declaring a renderer verified.

## Shape groups and source clocks

A fresh AEP import builds an editable path for each supported item in Contents. Group transforms remain local. Paint operators below a path are scoped to their group, including disabled paint. A 46 × 46 ellipse in the Yuta project has an offset of (−269, −18) and a 3 px stroke with its fill disabled. Using one centered shape for the layer loses all three details. The fixture suite also checks multiple paths, invisible groups, nested nonuniform scaling and rotation, and animated dimensions. See [Adobe’s guide to shape groups and drawing order](https://helpx.adobe.com/after-effects/using/overview-shape-layers-paths-vector.html).

Primary fill and stroke are supported. Imported polygons and stars retain separate radius and roundness channels. The first [Lottie-based comparison](https://github.com/airbnb/lottie-android/blob/master/lottie/src/main/java/com/airbnb/lottie/animation/content/PolystarContent.java) showed errors up to 6.67 px with fixed handle scales. The point-dependent handle and skew-axis order follow [py-aep’s geometry reference](https://github.com/forticheprod/py-aep/blob/main/src/py_aep/resolvers/shape_bounds.py). Compare unpainted bounds to [the recorded AE measurements](https://github.com/forticheprod/py-aep/blob/main/samples/models/layer/shape_source_rect_probe.json). The 5.5-sided polygon uses a chord approximation for the new point. Its unstroked bounds differ by under 0.01 px in this sample. Other fractional counts need more comparisons. The geometry checks cover distances and tangent direction on 26 source objects and 1,001 fractional star counts. They do not establish rendered pixel equivalence. Multiple paints, gradients, operators that change topology, animated custom outlines, skew conventions and compositing overlapping members at group opacity still need rendered comparison or implementation.

Rational layer stretch determines the composition clock for trim, transforms, masks, effects and time-remap keys. Time-remap values themselves remain in source seconds. Reversal swaps incoming and outgoing handles after timing conversion. The [binary format notes](https://forticheprod.github.io/py-aep/file_format/) and [Adobe time remapping guide](https://helpx.adobe.com/after-effects/desktop/animate-in-after-effects/time-stretching-and-time-remapping/time-stretching-time-remapping.html) explain the distinction. The local clock check examined 945 layer records including 181 non-default stretches and five negative stretches. This checks numerical timing only. Compare the first visible frame, a hold, a reversed segment and the last visible frame with a matching source export before claiming parity.

### Incoming and outgoing holds

The [Adobe interpolation guide](https://helpx.adobe.com/after-effects/desktop/animate-in-after-effects/animation-keyframes/keyframe-interpolation.html) describes steps between keys. In the [measured HOLD stream](https://github.com/forticheprod/py-aep/blob/main/samples/models/property/value_at_time/keyframe_HOLD_value_at_time.json), the middle key has both hold flags and its neighbors are linear. Frame 0 keeps the first key, frames 1–95 take the middle value and frame 96 returns to full opacity. Apply the incoming edge only after the preceding key, and give the outgoing hold precedence where both would cover the same interval. The test fixture aeTiming24.json contains 1,200 reference frames across five projects. These checks measure position and opacity, separate from the final render.

### AEP scene lights

[Light Type](https://github.com/forticheprod/py-aep/tree/main/samples/models/layer) provides a binary project and matching property dump. Its spot omits default controls, with white color, 90° angle and 100% shadow darkness in the dump. Read authored intensity, color, cone, feather, radius and fade tracks. A missing or off falloff mode ignores the stored radius. The material flags control light reception and shadow casting.

[Adobe's light settings](https://helpx.adobe.com/after-effects/desktop/work-with-layers/camera-layer/cameras-lights-points-interest.html) define a constant inner radius and a separate fade distance. In Lighting Studio choose Limited Radius, then Smooth for a full core and a linear fade, or Inverse ² for a full core with an inverse-square tail. Linear preserves the original AWI radius. Those curves run on the Metal layer pass. SceneKit models and 3D text use its attenuation controls as an approximation, with a finite inverse tail. Spot and parallel lights can follow an animated point of interest. Placement exposes its XYZ tracks and angular offsets. Animated switches, environment lights and exact shadow diffusion remain open. The custom color and reach tests use constructed property streams. This is not a paired source render comparison.

### AEP local orientation

The import reads the separate otst stream for 3D layers, lights and cameras. Big-endian otda samples provide angles and the tdbs list supplies source times. Orientation and axis rotation stay independently editable through the 3D inspector and graph lanes. Composition uses the local-axis order documented by the [py-aep transform resolver](https://github.com/forticheprod/py-aep/blob/main/src/py_aep/resolvers/transform.py). Native projects and older saves without an orientation stream keep the previous matrix order.

The camera_rigs fixture checks the 5°, 15°, 0° camera. Additional checks exercise two sets of noncommuting rotations, save/reload, malformed sample counts, and a 350° to 10° crossing. Coordinated multi-axis keys use a spherical shortest arc with the source easing. Independent key edits and intentional extra turns use their component curves. Expressions on Orientation and rendered comparisons to AE remain open.

### AEP controller depth

For imported 3D parent chains, evaluate the nulls in local space, including their Z anchor, depth scale and rotation. Keep a frame-only matrix so nested tilts and non-uniform scale can affect artwork. Camera and light mounts follow the same chain with normalized direction axes. A two-node light also needs the same anchor conversion as a camera target. Check a two-null chain with a tilted root, camera, spotlight and artwork. Inspect save data for transient state and check cycles. Temporal echo baking and matching full AE shots remain separate checks.

### Default lens reference

Use 50 mm on a 36 mm gate for square-pixel AE compositions without an explicit lens. Compare three points on the tilted plane in camera_rigs.aep with the [AE source-point probe](https://github.com/forticheprod/py-aep/blob/main/samples/models/layer/camera_rigs_probe.json) under no_camera / conv / t0. The independent projection calculation differed by less than 0.00003 pixels. The simulator test accepts 0.001 pixels. This only verifies default-camera projection. Source-point measurements are independent of the active camera, so an animated camera still needs rendered frames. Non-square pixel aspect ratios need separate coverage.

## Path, matte and optics checks

AEP path timing and coordinates were inspected against the [py-aep property samples](https://github.com/forticheprod/py-aep/tree/main/samples/models/property). The two animated paths in property_path_orientation_ease.aep each pair two snapshots with two 64-byte time records. Preserve the original [vertex order](https://helpx.adobe.com/after-effects/using/animating-shape-paths-masks.html) and relative tangents. The sample uses 49,152 ticks for two seconds. The shape and text fixture stores signed layer pixels for text and vectors while a solid uses fractional bounds. Changing vertex counts, auto-roto tangents, changing closure and expressions on a path still need coverage.

Real XML groups in am_effects.xml use four mask rows and one exclude row. These keep or cut coverage from the accumulated layers in the current scene, separate from the Exclusion color blend. The same stack operation handles AE stencil and silhouette alpha or luma modes. Change it under Blending & Opacity → Mask Layers Below. Verify mixed stack and track mattes separately.

- PEDG and BCC3Directional Blur controls come from the project descriptors and per-instance tracks. All 61 and 52 occurrences respectively count as **approximations**. Older unavailable slots stay bypassed. Reimport for decoded controls. PEDG2 is a different ID.
- [BCC Directional Blur](https://cdn.borisfx.com/borisfx/Documentation/BCCOFX/BCC%20Directional%20Blur.pdf) has a horizontal zero angle. AE Directional Blur uses a vertical zero. Source keys above the displayed 100 slider range occur in the project, including a 211 to 0 transition. Verify distance and spread from reference frames. Displacement, advanced channel modes and pixel chooser are unrendered.
- For Deep Glow the current implementation thresholds luminance before tint and exposure, accumulates at multiple scales, and restores original opacity independently. Color-space handling, falloff and opacity require reference renders. Advanced mask inputs, aberration, dither and plug-in quality modes are retained only. No third-party binary is executed.

## Text selector boundaries

[Adobe’s range selector](https://helpx.adobe.com/after-effects/desktop/animating-text/text-animation/animating-text.html) can store either an absolute index or a percentage. Read the active [property names](https://ae-scripting.docsforadobe.dev/matchnames/layer/textlayer/) together. A 2–4 index range still selects those units when the title grows. The imported square selector’s Smoothness controls how quickly a partially selected letter switches on. Compare fractional boundaries against a source render before claiming exact coverage.

## Follow a source path

Use the [auto-orient project and measured points](https://github.com/forticheprod/py-aep/blob/main/samples/models/layer/auto_orient_probe.json). The layer flag at ldta byte 38 bit zero requests path orientation. For a 2D layer this turns the X axis along the path. For an AE 3D layer the local Z axis follows the XYZ tangent before authored rotations. Check the top left corner of the 100 px plate at 0, 0.25, 0.5, 1 and 1.5 seconds. The independent straight-line calculation differs from those ten observations by under 0.005 px per axis. The simulator test uses reconstructed keys and 0.01 px tolerance. The camera-facing switch is a separate mode.

### Face Camera

Keep the 3D artwork facing flag separate from path orientation and camera points of interest. Re-evaluate the camera position, including its parent mount, before posing the artwork. When a camera is itself attached to a facing layer the unrotated mount determines the eye for that evaluation. Preserve layer rotations on top. Near vertical, retain azimuth until the direction actually reaches the pole.

The [AE coordinate log](https://github.com/forticheprod/py-aep/blob/main/samples/models/layer/auto_orient_probe.json) supplies two points for the default-camera test. For an independent moving camera test the forward axis is checked against the current lens, including after a reverse seek. The two ORIENT_CAM points match when aiming at its two-node camera and measuring with the default projection. That verifies the facing basis. An export through the active lens still requires an independent render comparison. Per-character camera facing is separate and remains open.

### Imported blur and camera motion

- [S_BlurMoCurves](https://borisfx.com/documentation/sapphire/ae/blurmocurves/) has 26 instances in the fixture. All use the same four X values (200, −50, 10, 0) and reflected X and Y. Sample the keyed inverse transform across the shutter at the original comp rate. Transform and Blur follows the authored pose. Blur Only cancels the current transform. Static transforms need one sample. Up to 48 samples follow eased, rotating and reversing motion. This local approximation keeps mask, crop, subpixel, opacity mode and plug-in resolution settings as source data only.
- [BCC Fast Lens Blur](https://borisfx.com/documentation/continuum/bcc-fast-lens-blur/) has 29 layer instances. The 28 animated iris tracks use 0 → 40 → 0. The other entry uses the descriptor’s default 15. Match numeric suffixes even when longer than four digits. The local lens approximates radius and highlight response. Mocha, depth-map variation and advanced finishing controls still need reference work.
- [Alight Motion camera objects](https://support.alightmotion.com/hc/en-us/articles/10536993608977-Camera-Objects-Guide) measure the view angle across the longer side. Twelve camera samples match their source distance within 0.001 px. Zoom keys remain editable. At playback, reconstruct the endpoint angles, evaluate the segment in degrees and project with the resulting focal distance. The new convention applies only to newly imported XML lenses. Existing native and saved cameras retain their prior interpolation. Zero-only Z channels in animated XYZ tuples stay planar.


### Source finishing and animated gradients

A fresh import now routes 48 more instances from the 140-composition project. The original IDs and control indices stay editable after saving. The rendering is approximate. Reopen the original AEP to exercise these bindings. In particular, dense masks, Mocha tracking, alternate inputs, border expansion and third-party compositing rules can differ.

- [Shadow](https://borisfx.com/documentation/sapphire/ae/dropshadow/) separates the source and cast opacities, with independent blur and two signed shifts. [Vignette](https://borisfx.com/documentation/sapphire/ae/vignette/) supports animated radius and relative axes, rotated contour, soft edge, interior or border blur, tint, multiply and add.
- [Invert](https://borisfx.com/documentation/sapphire/ae/invert/) separates luminance, chroma, tint endpoints and channel switches. [Edge detection](https://borisfx.com/documentation/sapphire/ae/edgedetect/) uses a smoothed Scharr derivative in the selected color space.
- [Unmult](https://help.maxon.net/uni/en-us/Content/html/unmult.html) removes black or white backing with tolerance. [Gradient Ramp](https://help.maxon.net/uni/en-us/Content/html/gradient-ramp.html) keeps points off the canvas, with a separate alpha for each stop. Only the normal composite is available.
- Check the source inspector against AEPImportTests.testImportedOpticsKeepSourceControlsAndRealOverRangeKeys. Test a white plate, black plate, alpha ramp, off-center vignette and isolated edge with testSourceFinishingRespectsOpacityCenterAndMode. These checks do not compare against exports from the commercial plug-ins.

### AE depth runs and Cycore controls

AE projects separate consecutive 3D layers at flat artwork and adjustments. A processed 3D precomp with a mask, matte or effect also separates runs. Cameras, lights, audio and nulls do not. The compositor keeps sorting and shadow reception inside each run, including linked 3D cards. Native and XML projects retain their Z ordering. This controls stacking. Intersecting triangles, per-pixel clipping and full collapsed transforms need additional work. See [Adobe’s description of 3D bins](https://helpx.adobe.com/after-effects/desktop/work-with-3d-composition/work-with-3d-animation-settings/3d-animation-settings.html).

Two CC Toner instances and one CC Jaws instance bring the sample to 850 routed slots. The stored 0.97 blend becomes 97%. Completion starts at 39% on the 19-key split wipe. The source controls and four tooth profiles follow the [Cycore FX HD manual](https://workbench.tv/content/tutorials/2017-08-04_PixelSortingAndMore/assets/CycoreFXManual.pdf). The curve interpretation, sampling and luminance are approximations.

### Returning motion between identical values

A scalar can leave zero and return to zero with nonzero velocity. Preserve the AE handle offsets in property units when the endpoint difference vanishes. For example, the real Rotate Y track at ticks 28672 to 45568 on a 30720 Hz clock has outgoing speed 3.8802660754 and influence 41/62. Its outgoing control height is 1.41129° and the incoming one is zero. The peak at Bézier parameter 1/3 is 0.62724°. Save, reopen and reverse the segment without losing this movement. A replacement endpoint, a custom curve, a hold or a changed vertical ease takes precedence.

### CC Sphere

The sphere in `effects.aep` has a 200 px radius, centered offset and −85° light direction. Its stored parameter table defines all six rotation orders and the Full, Outside and Inside menu. AWI samples the front and back of the source texture with a wrapped seam, retains transparency and lights them separately. The outer face composites over the inner face in Full mode. External reflection maps, transparency falloff and internal shadow controls remain stored only. Projection and shading are approximations pending a reference render. See the [Cycore manual, pages 45–46](https://cycorefx.com/downloads/cfx_hd_std/CycoreFX%201.7%20Manual.pdf#page=45).
