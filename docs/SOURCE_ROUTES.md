# Source effect coverage

Reimport the original file to exercise new renderer bindings. An existing project with a saved unavailable slot retains its old behavior. Duplicate any edited project before comparing a fresh import. The project file supplies controls and timing. A match name alone cannot provide a missing plug-in.

Run `python scripts/audit_source_routes.py` at the repository root. Add `--json` to see per-file counts, unavailable IDs and XML parameter names with no mapped control. The scanner counts stored instances in every composition once, including hidden entries. It reads AEP effect parades independently of the app parser and compares identifiers with the Swift registries. A matching route can still have unsupported property values, timing or pixels.

## Snapshot including nested folders and drawn curves

| Files | Route | Instances |
| --- | --- | ---: |
| 24 AEP | AE effect or controller implementation | 507 |
| | No implementation for an ADBE ID | 1 |
| | Other unresolved IDs | 428 |
| 3 XML | Bundled fragment | 346 |
| | Host or layer control path | 204 |
| | Custom Black Bars, approximate | 2 |

One project accounts for 917 of the 936 AE entries. The sample cannot predict general compatibility. There are 36 registered AE match names and 35 appear in these files. Count audio and controllers separately from image effects. Third-party entries include Twitch, BCC, Keylight and Deep Glow. Preserve the source data when a renderer is missing.

## What the counts cover

The 507 include 33 controls and 32 audio effects. A control contributes its keyed value to another property and has no visible output of its own. AEP records describe an effect and its parameters. They do not normally contain a copy of its renderer. XML can address a shader in the bundled reference catalog or a host operation. Appearance still requires matching coordinates, timing, color and sampling.

- [Expression controls](https://helpx.adobe.com/after-effects/desktop/work-with-expressions/expression-controls/expression-controls.html) support Slider, Checkbox, Color, Point, 3D Point and Angle. Reference a control by its saved instance name, source ID or stack index. Read the value on this layer or a named controller layer at the current time. Duplicate names resolve to the first supported match. The snapshot precedes expression evaluation. 3D Point exposes the layer-relative point and a separate Z track scaled to the layer height. Verify nondefault depth against a reference export. Layer Control resolves a one-based source slot to a stable project identity and follows changes to layer order. None and deleted links return null. The real fixture contains an unassigned control. Verify populated binary references and chained expressions separately.
- [Transform and Turbulent Displace](https://helpx.adobe.com/after-effects/desktop/apply-effects-and-animation-presets/list-of-effects/distort-effects.html) use the source fields, including scale linking, anchor, skew axis, sampling, pinning and evolution. The built-in wiggle controller supplies frequency and pixel amplitude. This uses deterministic local noise. Noise, displacement fields, sampling, motion blur and trajectories still need visual comparisons.
- [Bevel Alpha](https://helpx.adobe.com/after-effects/using/perspective-effects.html) uses the alpha contour and a directional derivative. Check the cutouts in an O against the outside edges. [Color Balance (HLS)](https://helpx.adobe.com/after-effects/using/color-correction-effects.html) has separate Hue, Lightness and Saturation values. Check hue wrap, grays, alpha and the zero adjustment.
- Curves reads five 256-entry tables from the live 1644-byte v1 record. The factory table is different. Draw and restore channels separately. Compare the order of channel and composite operations, intermediate precision and alpha against exported frames. Unknown formats and multiple records stay unavailable.
- All 13 Lumetri Color instances in the sample use the source field suffixes. [Basic correction](https://helpx.adobe.com/premiere/desktop/correct-color/color-correction-fundamentals/basic-color-correction-options.html), Creative fade, sharpening, vibrance, both saturation controls and Vignette have an approximate SDR renderer. Active switches gate the three groups. LUTs, custom curves, wheels, split toning, HDR and secondary keys are retained without rendering. The ordering of the descriptor list differs from the saved field numbers.
- [Lens Flare](https://helpx.adobe.com/after-effects/desktop/apply-effects-and-animation-presets/list-of-effects/generate-effects.html) reads the layer-relative centre, brightness, three lens options and original mix. Its three optical profiles are local approximations. Compare highlight shape, reflections and color against source frames before treating an imported shot as matched.
- The one remaining unresolved ADBE instance in these samples is FreePin3. Other vendor IDs account for another 428 entries.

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

## Frame comparison

Run `python scripts/compare_exports.py source.mov app.mov --report comparison.json` for matching SDR renders. Use a fresh output path. Provide straight-alpha content, matching color settings, the same display orientation and raster, and identical start times. For lossy proxies, state the chosen tolerance in code levels with `--tolerance N`. For lossless reference frames keep the default zero.

The check reads every video frame with FFmpeg, checks presentation timestamps within 1 ms and compares the 8-bit result over both white and black, including opacity. The report records every frame's time, maximum error, mean maximum-channel error and count of out-of-tolerance pixels. It also gives the coordinates of the largest difference. It cannot establish higher-bit-depth parity, infer an unknown color space, compare audio, or validate that controls behave alike. Use the same export setup across a reference pair and inspect the marked frames before declaring a renderer verified.

## Shape groups and source clocks

A fresh AEP import builds an editable path for each supported item in Contents. Group transforms remain local. Paint operators below a path are scoped to their group, including disabled paint. A 46 × 46 ellipse in the Yuta project has an offset of (−269, −18) and a 3 px stroke with its fill disabled. Using one centered shape for the layer loses all three details. The fixture suite also checks multiple paths, invisible groups, nested nonuniform scaling and rotation, and animated dimensions. See [Adobe’s guide to shape groups and drawing order](https://helpx.adobe.com/after-effects/using/overview-shape-layers-paths-vector.html).

Primary fill and stroke are supported. Imported polygons and stars retain separate radius and roundness channels. Their cubic handles follow the empirical ratios in [Lottie’s polystar implementation](https://github.com/airbnb/lottie-android/blob/master/lottie/src/main/java/com/airbnb/lottie/animation/content/PolystarContent.java). The local geometry check covered 26 source objects and 1,001 fractional star counts. It checked distances and tangent direction, not rendered pixel equivalence. Multiple paints, gradients, operators that change topology, animated custom outlines, skew conventions and compositing overlapping members at group opacity still need rendered comparison or implementation.

Rational layer stretch determines the composition clock for trim, transforms, masks, effects and time-remap keys. Time-remap values themselves remain in source seconds. Reversal swaps incoming and outgoing handles after timing conversion. The [binary format notes](https://forticheprod.github.io/py-aep/file_format/) and [Adobe time remapping guide](https://helpx.adobe.com/after-effects/desktop/animate-in-after-effects/time-stretching-and-time-remapping/time-stretching-time-remapping.html) explain the distinction. The local clock check examined 945 layer records including 181 non-default stretches and five negative stretches. This checks numerical timing only. Compare the first visible frame, a hold, a reversed segment and the last visible frame with a matching source export before claiming parity.
