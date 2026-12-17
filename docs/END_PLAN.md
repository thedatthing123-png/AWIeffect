# AWIeffect end plan

Saved November 25, 2026. Use this roadmap to recover the agreed direction when returning to the project. Read the working rules and relevant handoff before implementation. This plan describes intended work. A later explicit owner decision takes precedence.

## Product direction

One phone editor for compositing and timing, 2D and 2.5D character animation, spatial scene editing, illustration, and text motion. Use After Effects and Alight Motion as workflow references for editing, Blender for spatial controls, Spine for character rigging, and ibisPaint for drawing. Build AWI's own interface and add or replace engine components where needed. Preserve projects, one-tap controls, and established editing workflows. Put controls where the user edits the object and keep frequently used actions visible. Judge features by finished shots, phone responsiveness, and how much control they give the editor.

## Interface standard

Every workspace must feel finished on a phone. Keep the canvas visible, give the selected object the controls that affect it, and reuse the existing timeline and graph tools. Keep frequent actions one tap away, with rare actions in menus. Avoid repetitive confirmation taps, oversized setup forms, duplicated panels, and placeholder UI. Give key controls readable labels, consistent numeric editing, and comfortable tap targets. Verify placement, precision, and discoverability in real editing sessions and inspect phone screenshots at narrow widths.

## First priority: one Rig Studio

Replace the fragmented authoring workflow with one studio containing Setup and Animate. The main composition sees one character or rig layer. The studio exposes the internal bone hierarchy, geometry, bindings, constraints, and keys without creating a timeline layer for every joint or controller.

- Offer precision placement with the same interaction as vector points. Zoom into the artwork, position a crosshair with the X/Y pad or enter coordinates, and tap **Add Bone** to pin the start. Position the endpoint and confirm. Direct canvas drawing remains available for quick placement. Either endpoint can be selected and nudged afterward. Use a high-contrast overlay and a magnified placement view so the artwork remains visible beneath the finger. The pad and canvas drag should agree in direction at any zoom.
- Separate placement from hierarchy. Select any bone and choose **Make Root** or **Set Parent**, then pick a valid parent on the canvas or in the tree. Allow multiple roots, branching chains, and reparenting while preserving the current pose. Keep rest-pose edits in Setup. Store bones and controllers inside the artwork's rig, with bone tracks visible inside the studio.
- Support one intact image and separate artwork pieces in the same rig. For an intact image, generate a surface mesh from its alpha silhouette or an editable outline. Bind the selected bones and compute initial weights using the mesh topology. Moving the wrist should carry the forearm and bend the elbow. Auto binding should serve as the starting point, with influence overlays, paint, smooth, lock, and local rebind when needed.
- Allow rigid attachments and weighted attachments on the same hierarchy. Hidden pixels may require a separate piece or a redraw when exposed by a pose. Artist-guided cutout remains optional.
- Rotate joints directly in FK. Add IK explicitly to a chosen root-to-tip chain and expose its target, bend direction, stretch limits, and blend only when selected. Support branching and chains beyond a fixed upper/lower limb form.
- Keep Puppet Pin available as a quick local tool. Rig Studio covers full character authoring. Later use shared controls for facial poses, such as one Mouth Open value driving lip shapes, jaw movement, and the mask for teeth and tongue.
- Keep meshes and bind weights cached. Evaluate poses and constraints without rebuilding the mesh or entire timeline each frame. Profile drag, playback, and export on a phone. Preserve existing saved rigs and their rendering until a migration is tested.

First acceptance shot: take an uncut manga arm, bend it with shoulder/elbow/wrist joints, add a rigid accessory, pose with and without IK, then place the character in a layered background with a camera move. Test dragging, scrubbing, undo, save/reopen, and export before expanding the toolset.

Spine references: [Meshes](https://eu.esotericsoftware.com/spine-meshes) and [Weights](https://en.esotericsoftware.com/spine-weights). Spine computes initial weights when a mesh is bound and allows manual correction. AWI's automatic mesh generation is a planned addition to that workflow.

## Manga scenes, 3D Scene, and Lighting Studio

Use Bri's 2.5D manga animation as a visual target once the exact handle or clip is confirmed. The search found edits crediting @bri but did not verify how those backgrounds were made. Analyze camera motion, Z separation, foreground occlusion, lighting, and which elements appear to be image planes or geometry from confirmed clips. The supplied elevator-hand and mouth-rig videos are already useful tests for relighting and expression controls.

- Refresh the 3D Scene and Lighting Studio interfaces as dedicated workspaces. Prioritize the live canvas, a compact scene hierarchy, direct position/aim handles, and controls relevant to the selected object, light, or camera. Confirm the design on phone captures. Fix slider direction, range, and precision against canvas behavior.
- Keep flat 2D artwork compatible with lighting and let editors use Z for 2.5D layers. Build toward shared lights for artwork and imported models, controllable falloff and shadows, and better contact and distance-dependent softness.
- Add optional normal and depth maps to image/video materials. Normals let inked surfaces respond to light across the artwork. Depth can add limited relief and parallax. Use the elevator hand as a test: a blue light sweeps over fingers while linework survives and the hand sits convincingly in the room.
- Current checkpoint: Lighting Studio passed full CI and screenshot review at b1ee559. It supports point/spot/sun/ambient lights, per-layer reception, keyframeable color and placement, and shadow-edge blur for depth layers. Imported meshes still use their existing lighting. The standalone TV prototype was set aside by the owner.

## Text Studio, Art Studio, and cutout

Improve Text Studio's existing controls with the depth of a good motion graphics plug-in and direct access to the features editors actually use. Make new premades fully editable, with deliberate typography, timing, and motion. Judge them on different words and lengths and by quality in motion. Add variety across text, 3D text, and effects as warranted by distinct uses. Avoid quotas and duplicate variants.

Improve Art Studio's access to drawing, selection, and refinement with ibisPaint as a workflow reference. Keep the current working auto-cutout available. Resume training and evaluation of the archived brush-guided cutout model after the rig and studio foundations are stable. Prior reference requirements include previewing the selection before applying it, retaining linework, and keeping corrections local. Keep the model files and training data for that phase.

## Alight Motion XML and After Effects AEP compatibility

Preserve an imported project's source identity and the original effect IDs, parameters, animation, and effect order. Keep imported effect implementations separate from AWI effects even when their display names match. Copying an imported effect into a regular AWI project should carry its versioned implementation reference and settings, plus supported resources and dependency bindings. Use explicit IDs/namespaces and cached render pipelines so the same effect has the same meaning in either project. Import source graphs into a validated supported representation.

An AEP can reference effect code installed separately on the desktop and depend on AE host features. Render supported effects using compatible implementations. Preserve unsupported settings and report what is unresolved. Allow baked media from the source app for exact looks that depend on unavailable plug-ins, while keeping supported layers editable. Apply the same capability checks to XML effects with unavailable native stages or resources. Test import, copy/paste, save/reopen, and visual parity using actual projects.

Use freely released or open-source AEP and Alight Motion XML projects, including downloadable examples linked from YouTube, as test fixtures. Prefer an explicit free download from the creator or source repo. Record the source URL, expected look, bundled media, and known effect dependencies. Use a disposable project or stripped-down test copy, remove fixture artwork and layers when testing is done, and keep third-party project assets out of builds. Keep small synthetic fixtures for repeatable regression checks alongside real-project testing. This is a later workstream, separate from Rig Studio.

Reference: [After Effects SDK guide](https://ae-plugins.docsforadobe.dev/intro/what-can-i-do/).

## Delivery order

1. Design and build one Rig Studio, then validate the manga shot on a phone.
2. Modernize the 3D Scene and Lighting Studio workspaces and renderer. Validate the layered shot and relighting.
3. Improve Text Studio, its curated premades, and Art Studio workflows.
4. Resume the trained cutout model after those foundations are stable.
5. Stage XML/AEP compatibility as its own workstream. Prove a supported effect can be copied between projects before widening coverage.

Treat performance as part of each phase. Use stills and moving renders, inspect phone UI captures, preserve saved projects, and only send builds after the agreed validation passes.

## Part 2 — Effects, scene motion, timeline precision, and UI

Saved November 26, 2026. Use this section for the latest priorities and delivery order. Part 1 remains the reference for the broader Rig, Lighting, 3D, Text, Art, and import requirements.

### Reference edits and native effect quality

Use all four supplied edits as moving references. The Black Flash ranking shows readable poses between impact flashes. The Yuta edit times lyric reveals, panel motion, and transitions independently. The blue Gojo pullback uses light, smoke, and particles to create depth around the character. The phone-screen edit carries the framing through a screen into the next shot, then uses small movements and lighting to keep the composition alive. Around 10.7–11.1 seconds it also gives a close reference for coordinated position, roll, and scale. Judge the whole sequence, including image animation, depth, text, transitions, and timing.

- Keep the native effects that have useful, distinct behavior. Improve how Shake and other animated effects evaluate curves and motion over time. Check continuity during playback, scrubbing, and export, especially at high speed and when effects are stacked. Fix unintentional stepping, jitter, and timing differences.
- Preserve the editor's chosen direction, speed, intensity, and timing. Sustained shakes, abrupt stops, stepped glitches, and other deliberate jumps must remain available. Retain compatible saved behavior and controls. Judge changes using moving renders at both gentle and extreme settings.
- Keep AWI branding only on **AWI CC** inside CC Studio. Review AWI-branded catalog entries such as AWI Glitch and AWI Looks beside their closest equivalents. Retire duplicates from the public browser while preserving their legacy IDs for saved projects. Give any replacement genuinely distinct behavior and a plain name that describes it. Review output in motion before adding it to the catalog.
- The native AWI remake pass covers all nine retired AWI-branded entries. Edge Current replaces Saber, Sync Roll replaces VHS, Line Hold replaces Glitch, Ink Overprint replaces Manga, Sort Bands replaces Pixel Sort, and Panel Flash replaces Impact Frame. AWI CC, God Rays, and Particle System cover Looks, Shine, and Particles. Keep legacy effect IDs loadable and keep the native Deep Glow name and implementation. Dedicated AEP and XML source effect rendering remains part of the import workstream.
- Keep **Ghost** independently keyframeable as a scaled negative overlay of the current frame. Validate it on individual artwork and on an adjustment layer. The effect and motion blur remain independently controllable.
- Judge native animation with motion blur disabled in preview and export. Preserve the editor's choice of soft, heavy, sustained, abrupt, or intentionally stepped motion. Use explicit primary categories for Effects, with secondary search tags and new families where they help discovery. Place 3D Shape under 3D.

### Boris FX lighting references and animatable distortion

- Keep AWI's existing **Light Sweep** as the quick shine control. Evaluate a separate advanced sweep inspired by **BCC Light Sweep**. Compare beam position, angle, width, intensity, color, falloff, and mask behavior on text, transparent artwork, and a shot. Review other Continuum lighting effects against AWI's catalog and add an effect only when it gives the editor a distinct result or useful control. Use native implementations for new AWI effects. For imported BCC instances, preserve the source match ID and settings and verify render parity before marking an implementation compatible. [Boris FX Light Sweep](https://borisfx.com/documentation/continuum/bcc-light-sweep/) · [BCC effects list](https://borisfx.com/documentation/continuum/bcc-effects-list/)
- Audit animated controls on Turbulent Displace, Wave Warp, Fractal Warp, and the other distortion families. Verify in the renderer and in the effect panel that Evolution, Phase, Offset, and Parallax actually animate where applicable. Put the control that drives motion near the main strength control, with a visible keyframe affordance. Use After Effects and Alight Motion behavior as references. [After Effects distortion controls](https://helpx.adobe.com/ph_fil/after-effects/desktop/apply-effects-and-animation-presets/list-of-effects/distort-effects.html) · [Alight Motion Turbulent Displace](https://guide.alightmotion.com/effects/turbulent-displace)
- Separate automatic travel from deform strength. A speed of zero should hold the pattern still while the editor keys strength to fade the warp in or out. For Wave Warp, test zero Wave Speed with a Wave Height ramp and with manually keyed Phase. For Turbulent Displace, test fixed Evolution with keyed Amount, then key Evolution to animate the pattern. Add optional automatic motion where useful and keep legacy defaults when reopening saved projects. Test forward, reverse, zero speed, intentional holds, and preview/export parity with motion blur disabled.

### Smooth Scene

Add an opt-in **Smooth Scene** control for the existing adjustment layer and camera. It should improve how motion is evaluated or paced while producing a single image at the output frame. Shutter accumulation, trails, and pixel-motion blur remain separate controls.

- **Adjustment layer:** apply smoothing to eligible content beneath that layer during its active span and within its composition, following the existing adjustment scope. An adjustment layer spanning the timeline can cover that full span. Layers above it and motion outside its span remain unaffected.
- **Camera:** expose the control on the camera itself. Scope it to the active shot and to the scene motion that camera governs. Respect camera cuts and the camera's existing 2D influence.
- Start by verifying fractional-time evaluation of transforms, camera motion, and compatible animated effects. Give the editor control over the strength if the feature changes motion pacing. Preserve deliberate holds, hard cuts, and stepped effects. Keep beat timing, key positions, and authored endpoints intact. Treat smoothing internal footage motion as a separate capability that needs its own validation.
- Decide how overlapping camera and adjustment scopes resolve before implementation, so motion is evaluated consistently when both are enabled. Measure on-device responsiveness and compare preview and export. Use a test scene with moving artwork above and below the adjustment, two camera shots, and a fast effect crossing an intentional cut.

The current implementation interpolates the existing linear transform and selected effect segments in place. Strength softens changes in velocity and reduces fine noise in continuous Shake. Authored Bezier curves, holds, and spatial paths evaluate as saved. Scope transitions fade over two frames inside the clip or shot. The higher strength wins when scopes overlap on an eligible layer. The renderer keeps source media time and motion blur independent. [Adobe speed graph](https://helpx.adobe.com/after-effects/desktop/animate-in-after-effects/speed-between-keyframes/speed.html) · [Blender curve smoothing](https://docs.blender.org/manual/en/5.3/editors/graph_editor/fcurves/properties.html)

### Timeline precision

Make clip moves, trim handles, and split workflows align to exact project frames. Use frame positions as the common reference so an edge at 2.00 seconds can be matched exactly by another edge. Snap to eligible clip starts and ends, the playhead, and applicable markers. Show the active snap guide during the gesture and commit the same frame the guide showed on release. Keep free placement available when snapping is off.

Verify the 2-second example at multiple timeline zoom levels and project frame rates. Test both edges, drag and trim direction, split at an aligned playhead, undo, and save/reopen. Preserve source offsets, speed remapping, and layer duration according to the editing operation.

### Effects, CC Studio, Puppet, and layout

- CC grades and LUTs belong in **CC Studio**, and pins belong in **Puppet**. Remove duplicate studio entries from the Effects browser and visible effect stack. Check search, favorites, and recents as well. Preserve rendering, order, parameters, keyframes, and access to older projects' controls.
- Replace CC Studio's text LUT list with a **three-column picture grid** for built-in and imported LUTs. Use the scene at the current playhead as the common preview, before the selected grade's LUT stage. Include a **None** tile for comparison. A tile selects the LUT directly. Keep strength and import close to the grid. Reuse one captured frame, load visible thumbnails as needed, and refresh when the playhead settles so browsing and scrubbing remain responsive.
- Tighten oversized rows, fills, and padding across the editor for the iPhone 16 Pro Max. Give the space back to the canvas and timeline. Keep one-tap actions on the objects and bars they control, with comfortable hit areas even when the visible controls get smaller. Review the layout in normal editing sessions and on narrower phones.
- Continue the Art Studio workflow and layout pass with direct access to drawing, selection, and refinement. Schedule cutout model work separately after the editing systems are stable.

### Import parity and reusable source effects

Carry forward the AEP/XML plan in Part 1. Extend, add, or replace renderer and animation-engine components where source fidelity requires it. Import the composition as editable layers where supported, including transforms, motion paths, opacity, blending, masks, cameras, nested compositions, and text animation. Match source timing and rendering in motion. Optimize for the phone while preserving the visible result.

Resolve effects by source format and original effect ID, with a versioned implementation reference. Instances from different projects share that implementation and keep their own settings, keyframes, curves, and stack order. A script or plugin can create standard keys, layers, text animators, or effects in the project. Import everything it saved in a supported form. For example, if a plugin applies Deep Glow and saves a Deep Glow effect instance, import that instance with its original ID and settings and render it when a compatible Deep Glow implementation is available. Copy/paste into an AWI project must retain the source behavior and resources it depends on. If an effect still needs an unavailable runtime, preserve its original slot and source data and report the dependency.

Keep imported AE text editable where the project exposes the underlying text and the animation can be evaluated. Preserve a supported plugin-authored animation as an editable text template with its original choreography. Expose the wording, playback speed, overall color, per-word and per-letter colors, and the normal ability to stack additional effects. Preserve the source animation's order, easing, and relationships when those controls change. The plugin's internal animation controls can stay encapsulated. Standard text keyframes and animators remain editable when supported. If a live plugin stage is unresolved, retain the authored text and animation data and identify which part needs the runtime.

For a transform-based shake, compare the imported position, rotation, scale, easing, and shutter against a source render. For a plugin-based shake, verify matching output with a compatible implementation before calling it equivalent. Keep AWI's native effects useful independently of import coverage. Use publicly released fixtures, including [HOUDINI](https://github.com/ShubhamAdelkar/free-adobe-presets/blob/main/HOUDINI.aep) for real transform data and the existing effect fixtures for automated checks. Test a whole imported shot and a single copied effect through save, reopen, and export.

The first source-import build pins source IDs and raw properties independently of the selected renderer, retains unresolved plug-in slots, and keeps the effect clipboard across projects. The existing AEP fixtures include the Yuta edit and the existing Alight Motion fixtures include a real shake edit. Oscillate 3 uses its documented cyclic frequency and clip-local clock. Reviewed Alight Motion renderers are selected by the exact source ID where available. Compare against actual source exports before marking rendering parity. Desktop plug-ins that lack a compatible renderer and unsupported text plug-in internals remain saved as unresolved. [Alight Motion Oscillate](https://guide.alightmotion.com/effects/oscillate)

### Relight Studio for footage and artwork

Use the supplied Beeble-to-Blender elevator clip as the reference. The creator isolates the moving hand with alpha, generates aligned normal, depth, and base-color passes, then uses depth to displace the surface in Blender and lights it inside the elevator scene.

Build a layer-level workspace that prepares an image, drawing, or clip for relighting and sends the resulting surface into the existing 3D Scene and Lighting Studio. It should support importing matching passes and, once quality is verified, generating them in AWI. Start with alpha, normals, depth, and base color. Keep the source timing, trim, and transparency aligned with the passes. Provide a live preview and direct controls for depth amount and normal strength. Add roughness and specular controls where reflective footage benefits from them.

Relight Studio opens on an image or video layer. Import still maps or synchronized video passes. The scene lights shade the imported normals and depth, including optional relief shadows within the cutout. Camera projection still uses the layer plane. Depth changes lighting and relief shadows while preserving the imported silhouette. Generating passes and moving the camera around reconstructed geometry are separate work.

Prove the renderer with supplied passes before committing to automatic generation. Use the elevator hand as the acceptance shot. Animate a blue light over the moving fingers, preserve the linework and clean edges, and check depth, occlusion, and frame-to-frame stability in a moving export. Treat depth as relief from the visible view. A wide camera orbit needs additional geometry or views.

Build Relight after the editing-readiness pass and before the AEP/XML import overhaul. [Beeble's relighting workflow](https://beeble.space/features/3d-relight)

### Home screen and Video Enhance

Redesign the AWIeffect home screen with a persistent bottom bar. Put Projects on the left, a prominent center + for Create Project, and Video Enhance on the right. Keep AEP/XML import visible at the top of Projects, next to the project list it adds to. Keep the rest of that screen focused on browsing and opening projects.

Finish the edit, then open Video Enhance and choose an AWIeffect export or a video from Photos or Files. Work on the rendered video in a standalone preview and save a new video.

- **Keep Resolution** is a full restoration mode. Improve visible compression damage, noise, ringing, aliasing, and fine detail at the exact input dimensions. **Upscale** uses the same restoration workflow with an explicit output resolution. Preserve aspect ratio, FPS, timing, and audio sync in both modes.
- Offer Auto as a starting point and expose manual restoration controls directly, including detail recovery, compression cleanup, denoise, sharpening, halo removal, and original texture. Let the editor adjust each independently. Compare the same moving range before and after at the same zoom. [Topaz Video Enhancement controls](https://docs.topazlabs.com/topaz-video/filters/enhancement)
- Judge restoration at the original dimensions against the source and a simple sharpen baseline. Check anime linework, manga screentones, small titles, and live-action texture for meaningful improvement and frame-to-frame stability. For upscale, also compare against a conventional resize at the same output dimensions.
- Run enhancement as a standalone render with progress and cancellation. Start with a short preview range and measure sustained memory, heat, and processing time on the iPhone 16 Pro Max before selecting the model and execution path.

### Text Studio overhaul

Owner update November 27, 2026. Start this pass after AEP/XML import is validated. Use the same Text Studio for native, After Effects, and Alight Motion text. Follow it with the remaining studio work and build new premades after the authoring tools settle.

Give the studio a compact, persistent tab bar using AWI colors and typography. Keep the live canvas and playhead visible. Pin the current selection and its common actions within reach, and show detailed controls in the tab that owns them. Verify the layout with the keyboard open and on narrower phones.

- **Style** owns wording, fonts, colors, stroke and appearance. Use a clear Layer, Word, Letter, or Selection scope. Apply a font to the whole layer or mix families and weights within a line. Show mixed values when styles differ. Let editors clear an override and restore the layer style. Reuse the existing per-character font data and stable character IDs. Preserve unaffected styles through typing, undo, save, and copy/paste.
- **Layout** owns alignment, wrapping, kerning, tracking, leading, baseline, and text on a path. Preview path direction, alignment, and travel on the canvas, with a keyframeable path offset. Evaluate paragraph boxes and fitting controls for multi-line titles and captions. [Motion text layout controls](https://support.apple.com/guide/motion/text-layout-controls-motn159c2279/mac)
- **Animate** owns the animator stack, target selectors, timing and keyframes. Make character, word, line, and custom-range targets easy to see and adjust. Add or improve selector stacking, stagger, order, seeded variation, and easing wherever the current engine falls short. Expose the selected animator's tracks near the playhead. Evaluate variable-font axes on fonts that expose them, with independent keys for the supported axes. [After Effects text animators and selectors](https://helpx.adobe.com/after-effects/desktop/animating-text/text-animation/animating-text.html) · [After Effects variable font axes](https://helpx.adobe.com/after-effects/using/working-with-variable-font-axes.html)
- **3D** owns extrusion, bevel, front and side materials, depth, and orientation. Keep object pose and per-character motion accessible, including editable X/Y rotation, Z offsets, and grouped pivots where supported. Test mixed-font 3D titles with the scene camera, lighting, and effects.
- Reuse the same scoped typography controls for imported editable text. Preserve source font names and formatting where the importer can read them, and make unavailable fonts easy to replace. Editing wording, scoped fonts, colors, or playback speed must preserve imported animation timing and effect identity. Use the regular Effects stack for source effects so copying preserves their renderer and settings. Keep a distinct indication for imported animation that needs an unavailable renderer.

Acceptance shot. Style a single letter and a whole word with different fonts inside an imported animated title. Retype adjacent text, edit the animation speed, paste the title and a source effect into another project, and verify the selected formatting and motion in preview and export after reopening. Repeat with native text, multiline text, and a script that uses complex shaping.

### Puppet overhaul

Rework Puppet after the Text Studio overhaul. Keep the dedicated Puppet workspace for quick local deformation. Study After Effects' Position, Starch, Bend, Advanced, and Overlap pins in actual shots before choosing the mesh and constraints. [Adobe Puppet tools](https://helpx.adobe.com/after-effects/desktop/animate-in-after-effects/animate-with-puppet-tools/animating-puppet-tools.html)

- Use smaller visible pins and a precision placement cursor. Move it with the Rig Studio-style XY pad or type coordinates, then tap Add Pin. Keep direct placement on the artwork and make nearby pins independently selectable. Show scale and rotation handles only while editing a selected pin that supports them.
- Separate rest placement from posing. Use stationary Position pins to hold points in place and Starch pins to stiffen a region. Provide dedicated Bend and Advanced controls for targeted rotation and scale. Build deformation from the layer silhouette or mask and test overlap handling where limbs cross.
- Verify a wrist or hair tip can move while the shoulder, torso, and nearby hair roots stay fixed. Check closely spaced pins, transformed layers, zoom and pan, fast motion, undo, save and reopen, and preview versus export. Preserve how earlier Puppet projects render.

### Updated delivery order

1. Organize Effects, CC Studio, LUTs, and Puppet. Apply the compact layout standard and fix timeline alignment during the editor UI overhaul.
2. Polish the motion of existing effects, validate Smooth Scene on both scopes, and review full edits in motion. Continue the remaining studio work, including Art Studio, with the same UI and performance standards.
3. Finish the full Effects category audit and verify an end-to-end edit with timeline snapping, scoped motion, effect stacking, and export. Work on Art Studio friction that interrupts that workflow.
4. Build Relight Studio around imported, aligned passes and verify the moving reference shot in Lighting Studio.
5. Build AEP and XML import fidelity and cross-project source effect reuse as a dedicated workstream. Extend the animation and render engines where source behavior requires it.
6. Overhaul Text Studio for both native and imported text, including easy access to mixed fonts and deeper animation controls.
7. Overhaul Puppet placement and localized deformation.
8. Redesign the home screen and build the standalone Video Enhance studio together.
9. Finish the curated premades. Judge them by what they let editors make and review them in motion.
10. Finish the trained cutout model. Keep the current auto-cutout available and retain the model and training data during development.

## Production implementation checkpoint

These changes are in source. Device quality, simulator results and release packaging are separate checks.

| Workflow | Changes to exercise | Verification still needed |
| --- | --- | --- |
| Open and play | Home metadata loading, staged editor startup, frame and matte cache limits, audio-only preview identity | Measure tap to first frame, memory after repeated opens and frame pacing on iPhone |
| Type and paths | Loop a title around a guide, key its distance, animate available font axes, change solid letters to flat two-sided planes and back | Reopen with the same font installed, rotate through 180 degrees, check character selection and compare exported glyphs |
| Artwork | Map mismatched contours, repair small gaps on a new layer and compare optional Illustration Edges | Test masks, hands and overlapping hair on original images and real moving shots. See [model evidence](ILLUSTRATION_EDGES.md) |
| Effects | Composite Crosstalk, Lenticular Print, Split Diopter, Impact Glass, Ink Pull and Fog Bank | Check static, moving, transparent and nested inputs. Use a hidden depth layer in Fog Bank and reverse its near/far control |
| Sound and timing | Crossfade overlapping clips in Clip, retain volume keys and short fades, compare guarded slow motion across hard cuts | Listen at the edit and check exported duration, drift and frame order |
| Import | XML group storage, nested markers, animated media gain and text shadows | Compare against source renders. Unresolved desktop plug-ins and unsupported source controls remain open |
| Video Enhance | Compare a frame or two seconds, choose original resolution or 2x, check optional temporal denoise, halo protection and compatible hardware scaling | Verify on phone with grain, cuts, thin type, facial detail and audio. Current delivery is SDR |

### Later effects expansion

- [x] **Hand Drawn Effect** (awi.contourRedraw). In 3986359139085888161.mp4 the preset is applied around 5.5 s. At 10.97 s two Turbulent Displace passes are visible. Broad contour motion uses amount 8, size 50, complexity 2. Fine edge chatter uses amount 30, size 5, complexity 5. Both show Pin All and matching evolution. The four master controls read Overall Displacement 8, Rough Edges 30, Effect Speed 8 and Wiggle Amount 1500. Treat these as reference readings. The clip does not expose the expressions or units for the last two.
  - Compare against the existing Line Boil renderer before deciding whether this warrants a separate effect. Give artists independent coarse motion and fine roughness, optional stepped redraw, a stable seed, animated evolution, edge pinning and a static speed-zero state. Keep the subject registered while small contours redraw. Do not add a duplicate catalog entry for a preset.
  - Verify on thin transparent lettering, a cutout holding a small prop, opaque footage and a nested comp. Check facial details, temporal holds, silhouette alpha, resolution scaling, reverse scrubbing, 60 fps playback cost and export parity.

### Effect quality and phone verification

Use the [effect review checklist](EFFECT_REVIEW.md) on every revised and new effect, including the later expansion. Check placement on the actual layer, sharp silhouettes with adjustable spill, smooth lighting, fully editable controls, source detail, and motion through a complete cycle. Check the 1080p samples and actual exports, then measure on the phone. A green simulator job alone cannot establish 60 fps or visual quality.

- Implemented for review in this pass: Hand Drawn (awi.contourRedraw), Projected Light, Ignition, centered Impact Glass with editable shards, Edge Current coverage, and Volumetric Backlight reconstruction. Hand Drawn still needs the full comparison against the reference clip. The larger 100-500 effect expansion is still open.
- Keep the Eclipse two-composition study separate from the seven release projects. A successfully reopened short study verifies a specific transition and title workflow.

### Workflow follow-up after the editor repairs

- [ ] In the regular studio review, check what opening **Physics** from a layer, Rig Studio and Puppet actually edits. If the standalone controls still use the older workflow, bring them up to date. Show the affected layer, pin or bone, its driver and which tracks playback and Bake will change. Keep local edits distinct from parent follow-through. Verify reopening, reverse scrubs and undo on a linked precomp. Preserve saved rigs and one-tap access.
- [ ] Keep the sideways bottom tool strip primary. The searchable grid is an optional shortcut. Exercise tool changes with partial labels at both ends of the strip, a small inspector and no panel expansion. Verify groups still open at the original tap point through reflow, dragging past Hold Original scrolls, and export previews survive a cancelled retry.

### Additions for the next typography and transition work

These are planned features. Finish the export repair first. Keep animation editable and use the existing sideways tool strip and scrollable inspector.

- [ ] **Text Studio > Animate > Letter Repeat.** Select the final E of FREE and drag one Spread control to stretch the held sound into a line of E copies. Zero returns the untouched word. Keep the original spelling, grapheme clusters, range selectors and each glyph's font, fill, outline and animator stack. Support words, lines and selections. Reuse glyph rasters and keep the repeats inside the text layer. Use a count with a soft last copy, direction, signed spacing, travel, stagger, falloff, pivot, per-step scale and rotation, plus an optional override for an individual copy. Let the editor key the spread or slide a fixed train independently. Provide an on-canvas direction handle and isolate a copy without adding timeline layers.
- [ ] **Ordinary 3D layers.** Give the repeats a signed local Z step and X/Y tilt. Flat text must follow the layer and scene camera without extrusion. Carry the same layout into modeled text where enabled. Extend animated bounds, hit testing, clipping at the near plane, motion samples and exports. Compare front, orbit, angled and reverse-camera moves. Check the same letters in a masked precomp, with letter effects, RTL text, combining marks, undo, save, reopen and a retimed paste. See [Adobe text selectors and per-character 3D](https://helpx.adobe.com/after-effects/desktop/animating-text/text-animation/animating-text.html) and [repeater transforms](https://helpx.adobe.com/after-effects/desktop/drawing-painting-and-paths/shapes-and-shape-attributes/shape-attributes-paint-operations-path.html).
- [ ] **Morph between layers.** Offer a source and destination picker for characters, backgrounds, masks, shapes, titles, moving footage and precomps. Scrub with both originals visible as guides. Pair landmarks or short feature lines, pin the background, lock the silhouette and correct occlusions with holdout masks. Give progress, curvature, blending, falloff, edge extension and timing independent controls. Keep existing path correspondence for compatible vectors. For pictures, warp both sources into intermediate coordinates before blending. Require exact source and destination endpoints and a clean midpoint without doubled outlines. Handle source crops, alpha, different aspect ratios, out-of-range frames and deleted targets without a flash or a dependency loop.
- [ ] **Morph verification.** Compare a face-to-face move with eye and jaw pins, a full-frame background change and a shape-to-title cut with holes. Check high-contrast hair, thin lines, transparent edges and wildly crossing or coincident pins at 1080p and 4K, including reverse scrubs. Use filtered subpixel sampling, premultiplied color, bounded working textures and motion-aware resampling. Compare preview with exported frames and profile the phone. See [feature-based video morphing](https://www.cs.cornell.edu/zeno/projects/vmorph/mm97/VMorph-MM97.html) and [MIT warping and resampling](https://people.csail.mit.edu/fredo/comp-photo-book/06-warping-and-morphing-01-warping-and-resampling.html).

### Import and repair review for 49bd24a

- [x] Inspect AEP effect fields on actual project files, including stored units, sparse popup menus, stack order and missing effects. Keep imported controls in separate source namespaces across copy, paste and reopen. See [source route checks](SOURCE_ROUTES.md) for the exact coverage and the remaining gaps.
- [x] Connect Copy Background and Soft Glow to the composite beneath XML layers. Include the source color components, drawing trims, Blink, Fade, Chroma Key and Replace Color on fresh imports. Check the moved backdrop, stacked keys, gradient points, alpha and timing in the import suite.
- [ ] Match source renders through complete shots at the same resolution, color settings and times. Check transformed artwork, camera and null parenting, off-frame gradients, color changes, nested compositions, footage relinking and edits after paste. Keep unimplemented effects recoverable, including the custom XML bars. Audit all built-in IDs, including geometry, turbulence, mesh deformation, audio, text and expression controls. Only mark a match verified when reference frames and editable controls agree.
- [x] Cross-check Swift edge inference with 72 moving-object samples and 32 size and boundary probes. Check directional ink repair on isolated and paired strokes. See [mask evidence](ILLUSTRATION_EDGES.md).
- [ ] Verify actual device segmentation, partial selection, subtractive strokes, video tracking, occlusion recovery and editable redraw on unseen artwork and footage. The edge check starts from a mask. It cannot test object selection. Small round gaps over nearby ink lines still need work.
- [ ] Run the seven release projects and measure frame pacing, memory, thermal response and export on the target phone. Treat the editable studies as targeted checks.

### Source, cutout and typography checks for 1e46d1b

- [x] Inventory the full effect parade including subfolders, preserve custom titles and read keyframed source controls by name and index. Add Transform, Wiggle Position, Turbulent Displace, Bevel Alpha, Color Balance (HLS), the packed Hue/Saturation format and five expression controls. See [the route inventory](SOURCE_ROUTES.md) for exact sample coverage. Treat every built-in effect and every XML ID as in scope. A flame is one regression case.
- [x] Run signed channel values through the AEP reader, check red at the 360-degree seam and test color math against an independent HLS conversion. Run scripts/check_source_hue.py and scripts/check_source_field.py. The probes test the kernel mathematics on the CPU.
- [ ] Compare source software exports for entire shots with the same media, fonts, color pipeline, rate, camera, nulls, keyframe handles and timeline. Measure how much the result changes on a second paste and after reopening. Keep the unsupported IDs explicit. Add animated channel-range records, Warp, Lumetri, Curves and the remaining audio, geometry and controller paths against measured examples.
- [x] Limit new assisted brush strokes locally and replay manual and assisted edits chronologically. Test small Keep/Remove taps with independent footage and thin moving mattes. Check the [illustration and brush benchmarks](ILLUSTRATION_EDGES.md) for coverage and limitations.
- [x] Implement editable Letter Repeat in Animate, including selected graphemes, delayed spread, spacing, slide, direction, depth, per-step turn, scale, fade, per-copy overrides, retiming and a timeline lane. The render budget is 48 copies and 1,024 additional glyph draws, with whole selections only.
- [ ] Check the editable Break Free study on the phone. Select the last E, change Motion and Copy, reverse scrub and export. Confirm glyph masks, line breaks, imported text, variable fonts and the limits on long selections. Test 3D mesh placement separately from projection on a flat text layer. Add on-canvas direction and pivot handles, isolated copies and camera-aware per-copy Z on ordinary 3D layers.

### Auto Box, imported Curves and comparison checks for e2289fe

- [x] Read and retain the five sampled Curves channels, draw individual edits, restore a channel and resolve the 3D Point expression vector. Check the import inventory and [comparison instructions](SOURCE_ROUTES.md).
- [x] Rank the detected instances over the drawn box. Keep disconnected soft features on the same instance and use this for Auto Box on stills and video. The trial on labeled masks selected 428 of 429 targets. See [cutout test conditions](ILLUSTRATION_EDGES.md).
- [x] Evaluate EfficientSAM-Ti separately on a Windows CPU. A loose box beat a single tap on average, and corrections occasionally lost the whole subject. Keep the production path on Vision while testing alternative models.
- [x] Compare video frames for both study previews before and after audio muxing. All 108 frames matched. Reuse the displayed Art Studio filter result when committing an unchanged preview.
- [ ] Verify unfamiliar Curves records and animated controller depth in an actual AE render. Verify one-frame subject loss, Smart brush correction, parented text and tracking recovery in a real phone export. Continue the remaining release checks above.

### Cascade text animator and playback qualification

Reference clip ending in 8959962163643155717.mp4, 39 seconds. In the opening, letters roll up from the lower right. At 10–23 s the author sets position to 500,500, scale to zero and rotation to 180 degrees. Three expression selectors share a 0–100 Progress slider. The reveal at 36–39 s has a growing, turning leading edge, a small overshoot and a settled line behind it. The recording shows only the first few lines of the expressions.

- Build this as a native editable animator in Text Studio. Make the entry vector, scale, spin, spacing of starts, rebound and order independent. A single Progress track must scrub and reverse deterministically, including on selected glyphs, words and lines. Use the same pose for ordinary type, text effects and 3D type. Preserve entered text, fonts and the other animators.
- Test a continuous graph at 60 samples per second and a Steps graph with held poses. Only the selected animator should hold. Keep the preview, transport, timeline and unrelated motion running at their normal rate. Check export, retype, paste, undo and reopen separately. Compare device frame pacing with the playback meter.
- Keep the compact inspector below the canvas. The main control and graph must be easy to reach with the other motion controls available inline. See [Adobe’s text animation examples](https://helpx.adobe.com/after-effects/desktop/animating-text/text-animation-examples/examples-resources-text-animation.html).

### Manual landmark morph and drawing follow-up

- [x] Implement Landmark Morph in Transitions. Choose a hidden destination that overlaps the playhead. Use a full-frame adjustment for a whole scene or apply to a layer to keep its local bounds. Match up to eight numbered source and destination points, leave a pair stationary to anchor detail, and key Progress. Reach, Hold Edges, Follow Turn & Scale, Arc, Blend Center and Blend Span are independent. Missing, expired and cyclic references leave the source intact.
- [x] Check the inverse coordinate math with `python scripts/check_landmarks.py`. The 12,688 probes cover portrait and landscape resolutions through 4K, endpoint correspondence, curved travel, rotation, scale, crossing and coincident pairs. The worst control point error was below 0.001 px in Clang. This check excludes Metal sampling and texture placement. See [moving least squares deformation](https://people.engr.tamu.edu/schaefer/research/mls.pdf) and [warping and resampling](https://people.csail.mit.edu/fredo/comp-photo-book/06-warping-and-morphing-01-warping-and-resampling.html).
- [ ] Verify placement and hand corrections on the target phone, including reflected parents, offscreen crops, rapid scrubbing and moving footage. Add independent occlusion handling, feature lines and silhouette holds. Check edge sampling on high-contrast line art and 4K material.
- [x] Reduce diagonal bridges at tapered brush edges. Train and compare mask candidates outside the app. See [selection and ink results](ILLUSTRATION_EDGES.md) for held-out scores and regressions.
- [ ] The local correction experiment still needs better recovery from a bad first selection. Require independent edit and video tests before replacing Vision or shipping the experimental ranking weights.

### Text, compositing and cutout verification

- [x] Text Studio → Animate → Add Animator → Cascade. Key Progress once for travel, rotation and size. Adjust pose independently. Timing includes Rebound, Settle time, Spread, order and unit. Each response is computed from the sampled time, so reverse scrubs do not depend on playback history. The tutorial did not show its complete expressions.
- [x] Letter Repeat → Motion controls per-copy X and Y tilt around a local pivot. In Copy, offset an individual repeat. The same glyph states feed 2D and modeled text. For scene-camera projection without thickness use 3D → Flat letters. Do not assume a normal 2D text layer has a separate world matrix per copy.
- [x] SceneKit uses the far clear value for its active depth mode. Preserve portrait and landscape projection when the longer dimension exceeds 2048. Accumulate shutter samples at the actual scene target size. Apply masks and screen-space Landmark Morph to both projected model and modeled text layers. Match the hidden target and restore the source if deleted.
- [x] [Full simulator run](https://github.com/thedatthing123-png/AWIeffect/actions/runs/49700368003) at 1954433 recorded 973 passes, 2 failures, 1 skip. All 52 UI checks passed. The cutout test skipped. Afterimage round-tripped as four text layers. The 216 decoded frames in the 540 × 676, 60 fps preview matched the earlier Apple silicon run exactly. The [follow-up run](https://github.com/thedatthing123-png/AWIeffect/actions/runs/49704594245) passed 95 checks including the new 3D morph endpoint test. Inspect the seven turn frames under the visual review artifact.
- [x] [XML rerun](https://github.com/thedatthing123-png/AWIeffect/actions/runs/49705744345) at b254554 passed 94 checks. Zero-strength Gaussian Blur now preserves single-pixel detail and idle ripples skip their pass. The unchanged heavy XML benchmark measured 854.2 ms/frame after 1066.0 on an earlier runner. Run-to-run variance prevents attributing the full difference to these changes. The 90-frame allocation test now matches MetalPreview output size and playback settings and requires every command buffer to succeed. Peak spare pool memory was 47.4 MB, excluding in-use textures and driver allocations.
- [ ] Reproduce Intel-only empty 3D silhouettes and UI timing failures. The same checks passed on Apple silicon before and after the depth change. Record first-frame latency, memory and playback timing on a physical phone with real media and camera changes. Do not infer 60 fps playback from encoded frame timestamps.
- [ ] Validate cutout on device. The [additional mask training](ILLUSTRATION_EDGES.md) remains experimental. Keep the shipping selection engine until a stable improvement holds across strokes, clips and artwork. The other release projects, missing source renderers and expansion work remain open.

### Simulator qualification and remaining work

The owner accepts simulator qualification for this pass. This supersedes the earlier requirement to use their physical phone. Record simulator model, OS, scene and render path. Actual iPhone GPU timing, thermal limits, and memory pressure remain unknown. Run validation with packaging disabled until all production work and acceptance checks are complete.

- [x] Physics Lab now filters invalid targets and bakes parent motion before child motion. Text Repeat has canvas direction control. Text Frame follows the layout or animated glyph bounds. Add offers composition start and current time. Shapes has its own focused palette.
- [x] Restore the original silhouette when a subtract brush touches a small detail. Verify the [paper matte fallback and the two repair modes](ILLUSTRATION_EDGES.md) with their focused checks. Keep texture copying and ink bridging as separate, undoable operations. The offline correction selector is a research artifact.
- [x] Add source-specific AEP Warp, Upscale, sound controls and Layer Control links plus the custom XML Black Bars path. Read [source route coverage and limits](SOURCE_ROUTES.md) before assessing fidelity.
- [x] [Core simulator run](https://github.com/thedatthing123-png/AWIeffect/actions/runs/49723727995) at 13be4ec passed all 715 core tests. The 124-layer XML benchmark measured 443.5 ms per scaled offline frame, compared with 902.6 on a different host at 0be77a4. These results cannot isolate code changes. Peak spare textures were 24 MB, which excludes live resources.
- [ ] Qualify deferred shader compilation, live source-rate mattes, PNG sequences and independent cover exports. Confirm the earlier tour failures are resolved. [Metal pipeline compilation guidance](https://developer.apple.com/documentation/metal/using-the-metal-4-compilation-api) informed the cache design. The app continues to use its existing Metal API.
- [ ] Compare paired blur taps to direct passes on the simulator. Check preview median, 95th percentile, per-frame allocations, playback continuity, and 3D camera stress under the same workload. No guarantee of 60 fps from encoded timestamps.
- [ ] Complete the seven editable project exercises, source-render comparisons, remaining effect expansion and workflow reviews. Validate video and part cutout with independent prompts and footage. Restore occluded details without changing identity or inventing linework. Keep the model selector out of production until it improves the actual editor workflow.

### Text motion reuse, AEP fidelity and edge cleanup

- [x] Save editable text animators in My Motion. Check Fit Layer, Keep Timing, independent curves and updated wording. The [full validation at c00ad12](https://github.com/thedatthing123-png/AWIeffect/actions/runs/49744770204) passed 1,027 tests without packaging. The large XML preview measured 83.7 ms median and 173.4 ms p95 per frame. Playback performance remains open.
- [x] Train and compare the [adaptive alpha response and windowed repair](ILLUSTRATION_EDGES.md). Keep correction strokes authoritative. Assess selection, tracking and reconstruction independently.
- [ ] Check [AEP Contents, layer stretch, reversal and source-time remapping](SOURCE_ROUTES.md) against rendered originals, including nested transforms, masks, text, paint order and relinked footage. Prioritize AEP before additional XML coverage. Preserve unresolved source identifiers and parameters.
- [ ] Keep packaging off until the open production and validation work is complete.

### Title templates and verification notes

- [x] Keep the existing premades. In [My Templates](TEXT_MOTION.md), save and rename editable styles, 3D looks, animators, temporary font cues and effects. Use the destination text, font, paragraph layout and layer placement. The [focused simulator run](https://github.com/thedatthing123-png/AWIeffect/actions/runs/49944791578) passed 122 tests including the save, rename, preview and apply sequence.
- [x] Adapt from the original layer start to the new layer start. A key 1.5 seconds into a 3-second title lands 2.5 seconds into a 5-second title or 4 seconds into an 8-second title. With adaptation off it stays 1.5 seconds from the new start. The selected preview has its own memory budget.
- [x] Compare [1,200 measured AE timing samples](SOURCE_ROUTES.md) for position, opacity and both edges of a hold. This is a timing check. Pixel comparisons still require a matching render and all source assets.
- [ ] Verify the expanded title render comparisons, source clock on letter effects, AEP lighting, light target overrides, split distortion pipelines and backward video tracking in the full simulator run. Check shot changes and occlusion on video separately from frame scheduling.
- [ ] Preserve the current correction policy. The [207-image comparison](ILLUSTRATION_EDGES.md) found that the experimental ranker lost accuracy on the first corrective tap. Require improvement on real strokes, isolated parts and moving footage before enabling it.
- [ ] Keep the release checks above open until the remaining authored projects, effect reviews, independent cutout and redraw comparisons, performance and source fidelity are demonstrated. Do not create an interim IPA.

### Heavy projects and layer navigation · December 16

- [x] Added **Render Preview** below Full / 1⁄2 / 1⁄4 / 1⁄8 in Preview Quality. Default off. Use the same playback path for AWI, AEP and XML. This is a disposable preview of the composition. Keep all layers editable, never create a precomp, flatten a source effect, alter project timing or use preview frames for export.
- [x] With the switch on, Play prepares the work area (otherwise the whole edit) in frame order at the chosen preview resolution and composition frame rate. Show progress, support stop, scrub, resume and clear. Start synchronized playback from the range start once ready. Repeat without recomputing effects. Keep ordinary adaptive playback available immediately when switched off.
- [x] Extend the ruler and PreviewCacheMonitor. Gray means no frame, blue means in progress or a lower-quality frame, green means a complete frame at the requested quality available for playback. A submitted command buffer alone cannot turn green. Update spans on completion, failure and eviction. Provide an accessible status and ready frame count.
- [ ] Use a bounded RAM window plus a disk-backed frame cache with read-ahead, cancellation, low-space checks and automatic cleanup. At capacity offer a shorter work area or lower resolution. Invalidate on source, nested comp, timing, camera, lighting, effect, quality and viewport changes. Reuse only provably unaffected frames. Test edits during preparation and memory pressure. Compare first pass, warm playback, seek accuracy, audio sync and full-quality exports on dense projects from each format.
- [x] Route ordinary canvas and timeline layer taps to a compact, scrollable layer overview including camera and light tools. Keep direct tool gestures, link picking, multi-selection and double-tap into containers. Make Replace Media available on individual AWI and imported footage layers with undo. Keep batch relink independent.

### Layer navigation and source geometry verification

- [x] Check media and camera overview layouts on the simulator. Media opens Replace Media, Move & Transform and Effects. Cameras open Camera, Lens & 3D and Motion Path. Group and precomp shortcuts are distinct from the top menu. Preserve source timing and edits through replacement and undo. A replacement fills the original frame and may stretch. Detach old source cutouts, drawings and relight maps. Keep batch relink separate.
- [x] Scope the existing RAM preview ruler to its editor and active project. Ignore late updates from a replaced preview. [Render Preview](RENDER_PREVIEW.md) is implemented. Stress and source comparisons remain open. Use [Adobe’s Cache Before Playback](https://helpx.adobe.com/after-effects/desktop/view-and-preview/preview-video-and-audio/previewing.html) as a workflow reference and keep AWI’s requested gray, blue and green meanings.
- [x] Check mixed AEP text styles, editable 3D orientation, shortest-arc turns, nested nulls, light targets and three square-pixel projection points. See [source verification](SOURCE_ROUTES.md) for limits. Whole-shot comparisons, effect parity and heavy-project playback remain open.
- [x] The [full run](https://github.com/thedatthing123-png/AWIeffect/actions/runs/49964457652) passed 1,046 of 1,048 checks. The revised chooser and group names resolved both UI failures in the [focused rerun on f75d94e](https://github.com/thedatthing123-png/AWIeffect/actions/runs/49970947173). All 209 focused checks passed with zero skips, including the new projection and preview ownership checks. The three overview and media-choice screenshots were reviewed. No IPA was generated.


### December 16 · integration and release evidence

A checked implementation means its controls and rendering path exist. Treat pending comparisons separately. Do not package an interim IPA.

- [x] Connect the shared [Render Preview cache](RENDER_PREVIEW.md) to playback, work areas and the ruler. A repair writes to an independent slot before publishing. Recheck the first frame and timeline after a viewport change or low-space cancellation.
- [x] Extend [AEP and XML routes](SOURCE_ROUTES.md) through source cameras, independently keyed scale and depth, 3D spatial pacing, active-camera facing, nested audio, editable masks and source effect units. The real 140-composition project opens at the assembled root by default and the composition picker is still available. An unresolved plug-in remains an editable source record with rendering unavailable.
- [x] Add [distance-based correspondence](CONTOUR_MORPH.md) for compatible open and closed curves, including manual seam preservation. Test letter counters and acute corners separately from face-to-face image morphs.
- [x] Add [linked 3D cards](SPATIAL_REPEATER.md) with editable pitch, curve, rotation, timing and depth, a shared texture and bounded memory. Verify off-axis hinges, a foreground title, focus, and scene ordering on the Apple renderer.
- [x] Add [resumable overlay installation](OVERLAY_PACK.md), with source validation, storage checks, pause, discard and cancellation. The application does not bundle the archive. Verify a full foreground installation, forced termination and retry on adequate storage.
- [x] Compare held-out correction strokes, local illustrated-edge inference, box-guided part selection, temporal masks and small repairs. Keep the tested Smart brush as the default. The [correction notes](ILLUSTRATION_EDGES.md) distinguish experimental weights and shipping settings.
- [x] Author the [seven editable workflows](EDIT_SCENARIOS.md). Reopen the revised files and evaluate timing, silhouette, focus, lettering, alpha and audio in addition to test results.
- [ ] Finish integrated verification of the latest branches above, including rapid edits during cache preparation, a full-length media mix and a dense imported composition. Save device measurements separately from simulator pacing.
- [ ] Resolve or disclose remaining [source differences](SOURCE_ROUTES.md). Compare the same frames against external source renders with the same fonts and media. Source identifiers, registered routes and editable controls alone do not establish a match.
- [ ] Continue quality review and the effects expansion. Only count distinct, reviewed native tools. Exclude importer adapters, alternate default settings and fixture-only examples. Recheck centered lighting, thin edge coverage and transitions at multiple scales on stills and in motion.
- [ ] Complete broader cutout, video occlusion and redraw evaluation on independent portraits, illustration, props and moving scenes. Keep the final package disabled until validation and remaining creative requirements are complete.


### December 16 · core editor first

- Pause further AEP and XML development at `71d2b96`. Keep existing source projects, routes, raw properties, tests, comparison data and all earlier changes. Continue running regression checks as part of the integrated app. Resume new importer work only at the owner's request after the editor pass. Source parity is deferred and no longer blocks core editor work or the eventual core package.
- In the 24 AEP samples, 851 of 936 entries have a renderer or controller route. This includes approximations, audio and expression controls. The 3 XML examples reference 346 shader instances and 206 host operations. These are coverage counts, not a visual match percentage. See [source differences](SOURCE_ROUTES.md).
- Prioritize cutout and redraw on photos, artwork and moving footage. Review original effects in motion and exercise selection, navigation, mix, preview and export under load. Preserve old masks, original media, fonts and user-made templates. Do not package an interim IPA. Use simulator checks for release as requested and report any device-only limits separately.


### December 16 · editor before model training

1. Complete native workflow work first. Include [editable glyph outlines](TEXT_OUTLINES.md), saved title recovery, [eased nested audio](NESTED_AUDIO.md), seek priority, effect authoring, preview review and the continuous three-minute movie test. Validate the current editor with the editor scope. It cannot package an IPA.
2. Then evaluate part selection, background removal, video propagation and redraw together. Keep the [rejected edge correction](PART_EDGES.md) out of production. Retain clean masks and undo history. Stop or roll back any model change that degrades finished edges. Report actual held-out results.
3. Keep AEP and XML development parked at the existing checkpoint until separately requested. Their saved tests continue as regression checks. No percentage of completion is inferred from the number of routed effects or test cases.
4. Require an integrated final check before release. The editor and segmentation test inventories must partition the full suite exactly. Preserve the no-interim-IPA decision, simulator target and device measurement caveats.


### December 17 · native editor verification

- [x] Implement 100 separately editable native additions. Use **New 100** in the effects browser. Search by control or effect name, check the example on the selected layer and adjust the parameters. The last two families are [inverse warps](WARP_BENCH.md) and [print processes](PRINT_BENCH.md). Review of the complete 108-scene motion set, including eight earlier effects, remains separate from registration.
- [x] Verify the [continuous three-minute export](EDIT_SCENARIOS.md#continuous-export-check). All 18 tests in the render group passed, including the 5,400-frame sync check. Keep this result distinct from the performance of a dense full-resolution project.
- [x] Reconcile all 24 validation selections before and after reducing the full matrix from seven Mac jobs to five. At `0c3a787`, the 1,328 editor checks and 71 segmentation checks cover all 1,399 selectors with no overlap. These are inventory counts. A full release run now requires a pass for every assigned test.
- [ ] Recheck the fixes for trimmed audio, letter outline persistence and effect control artwork. Review the live overlay installation, UI, all motion examples and full editor test results. Keep the importer parked and the release package off until the rest of the editor and model work is verified.

### December 17 · integrated review

- [x] [Export and scene checks](https://github.com/thedatthing123-png/AWIeffect/actions/runs/50020759504) passed 50/50. Inspect the model's optional local key, lid registration and replaced screen. Confirm the same-name movie retry and the three-minute mix.
- [x] [Targeted editor tests](https://github.com/thedatthing123-png/AWIeffect/actions/runs/50026027702) passed 342/342. This overlaps the export group. Reviewed 2,700 frames across 108 native effect scenes. All moved. The ECHO browser tile lost the type for several frames despite passing the motion check.
- [x] [Live pack verification](https://github.com/thedatthing123-png/AWIeffect/actions/runs/50014997061) resumed at byte 4,204,424, installed 181 assets and decoded all four legacy clips. This result covers the library check within that run. Other groups had separate failures.
- [x] Compare [alternate part masks](PROMPT_BENCHMARK.md), check [cut continuity](PART_TRACKING.md) and measure [narrow redraw gaps](REDRAW_REVIEW.md). Reject the experimental automatic ranker. Keep the existing model order and let the editor compare tap-compatible alternatives.
- [ ] Recheck LUT loading, the Smooth Scene switch and Files presentation from [the integrated run](https://github.com/thedatthing123-png/AWIeffect/actions/runs/50030349605). The [focused run](https://github.com/thedatthing123-png/AWIeffect/actions/runs/50093552349) adds rendered ECHO coverage at 120 and 320 pixels. Verify all test groups including the new cutout handoff before packaging. AEP/XML work remains paused.

### December 17 · native editor follow-up

The owner has paused both AI and AEP/XML development. Keep prior results and fixtures. The [native review at 42d522e](https://github.com/thedatthing123-png/AWIeffect/actions/runs/50095927649) selects 320 distinct tests, including all 209 text and effects checks that could not get a hosted Mac in the integrated retry. It cannot produce an IPA.

The [integrated retry at 18321c0](https://github.com/thedatthing123-png/AWIeffect/actions/runs/50030349605) passed 1,000 core, 129 effects and 18 render checks. The camera sweep at 192 × 128 took 7.614 ms median and 9.810 ms p95 across 21 measured frames with 508,384 bytes peak new scratch allocation. Direct blur and copy took 1.732 ms median, paired 1.197 ms. Maximum channel difference was 0.001465. This small offscreen simulator sample excludes display presentation.

Open native review areas, grouped by editing workflow

1. Browser and touch. Verify the revised LUT previews, Smooth Scene switch, Files sheet and ECHO study, plus the complete text and effects group.
2. Transitions and audio. Check per-landmark Lead and Radius through moving footage, reverse seeks and export. Verify [repeat and bounce timing](NESTED_AUDIO.md) against generated WAVs. The standalone timing replay matched 2,633,535 interior samples. Dense repeats still require a track per audible pass.
3. Character and scene work. Compare live and baked puppet hair, arm, glove, eye and lid animation, reverse scrub and undo in CharacterPerformanceTests. Check Relight, camera and model scenes.
4. Retime and [Video Enhance](VIDEO_ENHANCE_REVIEW.md). Check irregular presentation times, rotated comparison crops, high-rate output, SDR detail and uncropped delivery. Apple hardware acceleration is outside simulator coverage.
5. Integrated stability. Reconcile the latest native changes with the remaining UI and export results. Review long playback, seeks, memory, project reopen and export retries together. Keep simulator timings separate from measured phone performance. Defer packaging until all release checks including postponed work are complete.
