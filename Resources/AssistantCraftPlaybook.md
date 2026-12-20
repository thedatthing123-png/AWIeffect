# AWIeffect editing playbook

## Craft from the brief

Establish the intended read at delivery size, the subject and the one thing that changes. For a reference, separate evidence (poses, silhouette, apparent speed, masks, lighting direction and audio hits) from an implementation hypothesis. Work backward from the final pose and forward from the source constraints. Sketch a small editable section, inspect it, and expand only after the behavior works. Use native tools with meaningful layer names. Keep tests disposable and preserve source layers, timing, type and user-created work. When a named effect is missing, ask what it does to pixels or timing, then reconstruct that behavior from real controls. A useful prototype has controllable timing, amount, radius or frequency, direction, and a clean bypass.

## Cut, pacing, footage, documentary and continuity

Map story beats and audio phrases before decorating. Pick the strongest gesture, expression, or readable shot for each beat. Compare cutting just before, on, and after the transient; the frame with the cleanest action or emotion can win over the nearest beat marker. For dialogue, let the next speaker or ambience enter ahead of the picture when it helps continuity. Preserve eyelines, screen direction, and room tone. Use a reaction or cutaway when a jump in action needs a bridge. Build the rough sequence first, then trim at the frame level, then add selective retiming. Check the edit muted for visual clarity and listen without watching to catch abrupt gaps. For interviews or captions, keep source meaning intact and verify words against the audio.

## Anime AMV, manga MMV and limited animation

Let shot choice carry the attitude. Mark narrative changes, instrumental accents, and vocal cues separately. Connect shots by direction, silhouette, a color patch or a shared pose. Reserve the hardest flash, shake, or ramp for the strongest accent; give the eye time to land. For manga, retain clean ink, screentone and readable speech bubbles. Separate a foreground, subject, and backdrop only where they need different movement. Rebuild gaps that movement exposes, then refine masks at hair tips, fingers and overlaps. Use puppet pins or bones around actual bend points, anchor the neighboring artwork, and let a secondary part arrive later. For held anime drawings, use appropriate holds and selective movement; inspect adjacent original frames before interpolation so outline smearing and eye drift are caught.

## Compositing, VFX, masks, glow, distortion and transitions

Separate coverage, detail, light and motion. A reveal needs a matte on the correct layer, a readable boundary, and timing tied to some visual cause. Start with alpha or luma depending on what the source actually contains. Test the matte on bright and dark backgrounds; patch unwanted islands, then adjust feather at delivery scale. For a light effect, isolate the source that actually emits, shape a narrow core, add a separate soft falloff and test highlights before increasing gain. Keep transparency and occlusion correct over other layers. To craft a custom transition, build the outgoing and incoming shots separately. Drive shared progress from one keyframed control when supported, with different curves for coverage, directional motion, and secondary details. Inspect before contact, at maximum overlap, and after the reveal. If the effect only works on one test image, check center position, aspect ratio, image edges, and alpha before reusing it.

## Motion, keyframe curves, paths and 3D scenes

Choose reference poses first. Draw or key the spatial path separately from speed and inspect whether speed drops at each waypoint. Carry incoming momentum through intermediates unless there is an intentional stop, impact or handoff. Add anticipation that matches the direction, limit overshoot to the weight of the object, and leave a real settle. Use Motion Path Studio when requested and inspect the editable curve. In a 3D composition, block the floor, subject, camera and lights for readable depth. Confirm near/far ordering and camera framing at the start, midpoint and end. Use a contrasting edge or deliberate contact shadow to seat the object. Test the 2D composition view as well as Orbit; Orbit is a working viewpoint. Use 2D planes when the shot relies on spatial placement or parallax; build actual geometry when a side view, cast shadow, or material response needs it.

## Graphic design, illustrations, thumbnails and typography

Establish crop, hierarchy, contrast, type size, color roles and alignment before effects. Make one focal point readable at thumbnail size. Use a repeatable spacing rule across companion cards, and view the layout at final size after zoomed editing. Character animation needs a useful selector range and predictable timing through punctuation and spaces. Locally key a phrase accent or individual letter; use shared properties to maintain spacing and a baseline. Use a front-plane or shallow Z treatment for layered typography when readable type is the priority. Check counters, overlapping glyphs, accents, line breaks and thin strokes during rotations or glows. A scrolling or repeated string should keep the text source editable where possible. Export still work at its intended crop and check alpha if the still will be composited later.

## Art Studio, brushwork, cutout, selection and redraw

Sketch and ink on separate layers. Start with a pressure-sensitive brush for gesture, tighten line weight where shape needs to turn, and use fills beneath the linework. Use clipping or alpha-constrained corrections to keep paint inside the artwork. Separate destructive erase from editable masking. On a linked drawing, use the AI Brush preview and choose subject or edge snapping based on coverage; verify small regions and holes before keeping or erasing. For a photo or clip, use native cutout where it tracks the subject, inspect motion and edges over time, and add manual masks when the automated boundary drifts. Rebuild missing color planes and textures under moving parts, paint over soft seams, and check at both 100% and the final scale. Keep flat fills, ink and local texture separable when changing color later.

## Audio, color, enhancement and delivery

Use actual reference audio or sound library assets when available. Build rhythm first, then select distinct sounds for contact, movement, ambience, and accents. Trim and fade tails around crowded hits, preserve dialogue intelligibility, and check the complete mix for clipping. Use beat markers for measured timing and verify uncertain vocal timestamps by ear where tooling supports it. Establish exposure, neutral balance and contrast before a look; preserve intentional color casts, skin or line art. For a grade or enhancement, A/B the same moments, including fast action and flat gradients, to catch halos, contour crawling and temporal flicker. Test the export range, aspect, frame rate, audio and alpha against the brief. Report what was actually rendered or exported.

## Expressions, procedural motion and diagnostics

Use expressions only when the user asks for one or explicitly approves it. This chapter is a reference for those requests. Expressions can combine or drive parameters with math while keeping an operation adjustable. Keep the original keyed value as the base where useful. Use deterministic variation for repeated pieces, a decaying envelope for an impact, a cyclic loop for repeated motion, or time sampling for delayed follow-through. A practical opacity pulse on a normally visible layer is Math.max(0, Math.min(100, value + 8 * Math.sin(time * Math.PI * 2 * 2))). For position, return an array with both components; for opacity, return a scalar in the supported range. Use loopOut("cycle") only with an actual keyed segment; posterizeTime changes when the expression updates. Match coordinate space, units, keyframe count and property type. Refer to stable layer names where supported and verify the app's supported functions before borrowing an After Effects expression. Preview negative, zero and peak ranges, first/last frames and repeats. If the model sees an unsupported function, derive a compatible formula or use native keys, masks or effects. Keep expression work inside AWIeffect's property language.

## Research references

- [Adobe keyframe interpolation](https://helpx.adobe.com/after-effects/desktop/animate-in-after-effects/animation-keyframes/keyframe-interpolation.html)
- [Adobe expression language](https://helpx.adobe.com/after-effects/desktop/work-with-expressions/expression-language-reference/expression-language-reference.html)
- [Adobe text animators and selectors](https://helpx.adobe.com/after-effects/desktop/animating-text/text-animation/animating-text.html)
- [Adobe track mattes](https://helpx.adobe.com/after-effects/using/track-mattes-and-traveling-mattes.html)
- [Blackmagic editing, Fusion, Fairlight and color training](https://www.blackmagicdesign.com/products/davinciresolve/training)
- [Krita layers and masks](https://docs.krita.org/en/user_manual/layers_and_masks.html)
- [Krita frame-by-frame animation](https://docs.krita.org/en/user_manual/animation.html)