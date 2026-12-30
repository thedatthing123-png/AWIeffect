# Studio decisions for an editable AWIeffect shot

## Taking over a human edit and recovering a failed batch

Keep the user's contract in one sentence. “Separate the coat, keep the face together” makes the face a protected region. “What would you do?” calls for discussion. “Finish it” permits making the requested shot. Respect a lock, a timing choice, an approved drawing and an explicit stop. Leave credentials and account settings alone.

Read `timeline` after switching projects, opening a group or returning from a precomp. Keep layer UUIDs in this composition distinct from effect instances, drawing parts and attachment indices. `read_layer` accepts `{"layer":"<UUID>","field":"effects.0.params"}`. Read `fields` for patchable roots. Page large arrays with `offset` and `limit`, following `nextOffset`. A partial page cannot replace an array. For one atomic correction use `patch_layers` with `{"patches":[{"layer":"<UUID>","set":{"isVisible":true}}]}` only after checking the actual schema. Opacity lives under `transform`, so prefer `edit_layer` with `{"id":"<UUID>","set":{"opacity":82}}` for that case.

Use `edit_batch` for ordered work. Each step has `id`, `tool` and `args`. A committed Build step called `base` supplies `"$base.layers.word"` as the whole value of a later layer argument. On a failed step the completed prefix may already be on the timeline. Reread those IDs and resume at the missing result. After a timeout check for the new plate, pins or keys before creating them again. Opening projects, entering or leaving precomps, playback, physics bake, undo and export run separately. For an accidental deletion of a required layer, `editor_action` with `action:"recover_deleted_layer"` and `args:{layer}` works only if that deletion is the latest undo entry. Never undo a later hand edit to recover an earlier mistake.

## Build scene layers with registered media and persistent expression links

Use `build_scene` for construction in one active composition. List layers bottom to top with unique letter, digit or underscore aliases. Use increasing absolute composition seconds for keys. Static `z` and `corner` become `positionZ` and `cornerRadius` under `keys` or `drive`. `ease` means outgoing x,y then incoming x,y. A parent or effect guide comes earlier or uses an existing layer UUID. A forward expression link uses `@{alias}`. A `media` source is an existing visual media layer UUID. It reuses content, source start and speed. Recheck masks, remap and placement separately.

For a caption band that follows a replacement word at unrotated unit scale, these are complete validation arguments.

```json
{"previewOnly":true,"layers":[
 {"id":"band","kind":"rectangle","color":"#212521","corner":5,
  "drive":{"size":"var b=@{word}.sourceRectAtTime(time,false); [b.width+40,b.height+16]",
           "position":"var t=@{word}; var b=t.sourceRectAtTime(); [t.position[0]+b.left+b.width/2,t.position[1]+b.top+b.height/2]"}},
 {"id":"word","kind":"text","text":"Intermission","fontSize":60,"color":"#F5F0E4",
  "keys":{"tracking":[[0,5],[0.45,0]]},"ease":[0.2,0.7,0.2,1]}
]}
```

`previewOnly` checks a draft and drivers at zero. It returns temporary IDs without rendering. Commit once by omitting that flag and use the returned `layers` map. Check the shortest and longest copy. For rotated or scaled type, keep the pair in one space and transform the container. A local box alone cannot give a parented world position. A keyed property plus `drive` can use `value` to preserve the keyed base.

## Expression drivers and graph handles for repeatable motion

Ask `read_layer` for `expressionProperties`. On an existing position track, `expression` takes `{"layer":"<UUID>","property":"position","expression":"[value[0],value[1]+4*Math.sin(2*Math.PI*time)]"}`. This adds a four-pixel vertical oscillation to the keyed value. Preserve any existing driver intentionally. `clear:true` removes the expression. Use `thisComp.layerById('<UUID>')` outside Build. Referenced properties are sampled before expression evaluation. Drive siblings from one keyed control directly to avoid a chain of stale readings.

Return a scalar for rotation, opacity or depth, a pair for position, and the native color shape for fill. `effect_expression` uses a different address, e.g. `{"layer":"<UUID>","effect":"<instance UUID>","param":"exposure","expression":"value+0.15*Math.sin(time*2)"}` on an installed glow with that numeric parameter. Use `find_effects` for the registered type and control IDs and read `effects` for the instance UUID. A toggle or choice needs a native setting. Scene creation, drawing strokes and fetching assets belong to tools outside frame evaluation.

For a slow arrival, try `graph_handles` with `{"layer":"<UUID>","property":"position","segment":0,"out":[0.22,0.62],"in":[0.36,1]}`. Check the next segment's incoming speed. A spatial kink needs path tangents. A pause at a join needs timing or aligned velocities. Check sub-beat reversals and a backward scrub. Stop when the original keyed intent survives and the loop joins without a jump.

## Still design, poster hierarchy, graphic layout and vector identity

Find the first read at phone size. Cover the ornament and name what remains. If the subject disappears, move the crop or change the value behind its contour. If two lines fight, change measure, leading or weight before hue. A quiet poster with one strong silhouette, one unusual alignment and deliberate space may be complete as a still. Preserve the author's irregular contour instead of rounding every corner.

For a source mark, measure outside bounds, counters, optical center, stroke endings and asymmetry from an image crop. Build a `path` with local vertices `[x,y,inX,inY,outX,outY]`, tangents relative to that vertex. Put points at curvature changes. For an open detail supply `closed:false` and `stroke` in pixels. For cut-through counters inspect editable `shapeContents` and available shape operations. Never fake a hole with a background-colored patch that will show when the mark moves. For a gradient use `shape_gradient` with the component UUID when the layer contains several paths, then judge the angle against the light in the source.

Compare the same crop at intended display scale and close up. If a symbol looks heavy, check inside gaps before reducing the entire stroke. Test once over a different background. A finished poster has no accidental tangencies, fake texture over type or gratuitous motion. Preserve the vector paths and live words for revision.

## Product interaction, app UI, real assets and transitions

Decide what someone actually does, what changes and what stays put. For a queue opening from a player, carry the same cover and title into the compact header. Keep stable navigation pinned. Reveal queued rows behind a moving aperture, transfer attention to the selected row, then let its artwork become the next player. One action has one cause. A spin is appropriate only when the control or source justifies rotation.

Match the supplied app version. `research_web` finds leads, `read_web_page` reads text and `inspect_web_media` checks a direct public image or video. A failed dynamic page or text snippet proves no layout. Prefer the user's screenshot for spacing and state. Preserve real album covers and names. Use `import_attachment` with a one-based `attachmentIndex`, then verify the resulting timeline ID. Use the user's supplied or connected audio. In Add, Pinterest browsing, account interaction, choosing a pin and sharing an offered file are human steps. Cat can place a directly accessible public visual file on request via `editor_action` with `action:"import_web_media"` and `args:{url,title}`.

Check the touch state, halfway geometry and final reading frame. If the row seems to teleport, compare the same icon center and size on either side. Retain one moving instance or match both transforms at a covered seam. Group related editable pieces for a shared move. Precompose when a crop, matte, distortion or time change needs one rendered unit. Stop once the intended action reads without a cursor explanation.

## Typography, Cascade II, letter baseline and kinetic text

Lay out the longest line at rest. Set the break by meaning, fit the actual typeface, then choose the moving unit. If the eye must read a phrase at once, move words or lines. For a struck consonant or logo use individual characters. Start the next phrase from a shared stem, edge or direction before the last phrase loses its anchor. Check the widest glyph, punctuation, descenders and exit.

In Text Studio, Cascade II uses a progress clock. Spacing controls the sweep of departures. Travel controls the response. Pin end keeps the landing beat when Start or Spacing changes. Keep travel long enough for the last character to arrive. If the tail snaps on longer copy, shorten spacing or start earlier. Try Glide with zero rebound first. Raise damping if a deliberate rebound rings too long. Shorten the opacity span so letters read before the turn settles. Use visual order for shaped runs when reading order differs. Legacy Cascade retains its own timing until upgraded.

`text_animators` with `operation:"list"` reveals real IDs. Adding an animator creates an empty one. To edit existing timing inspect `text.animators` and retain the complete array in `patch_layers`. An existing `cascade.timing` uses `pinEnd`, `distribution` such as `Even`, `response` such as `Glide`, `frequency`, `damping`, `visualOrder` and `opacitySpan`, `scaleSpan`, `rotationSpan` in fractions. Preserve selector IDs. The ribbon below Raise lets the user draw a baseline across two or more selected letters in one gesture. Cat can edit the equivalent `text.charStyles` by stable character IDs after reading the native data. Preserve fill, scale and stroke overrides. Verify the lettering after a copy change. For reusable movement use `editor_action` with `{"action":"text_template","args":{"operation":"list"}}` then `apply` with destination `layer`, template `id` and `fit:true` to adapt duration.

## Batch editing, letter repeat and revision of an existing title

For a word that audibly trails off, extend just its last vowel. Here one `edit_batch` builds a live title on a dark 1080 square canvas, repeats only the O and inspects its landing. It commits immediately. Use when this is the requested edit and the composition covers at least a second.

```json
{"steps":[
 {"id":"base","tool":"build_scene","args":{"layers":[
  {"id":"word","kind":"text","text":"ECHO","fontSize":110,"color":"#F7F2E8",
   "keys":{"position":[[0,342,540],[0.55,432,540]]},"ease":[0.18,0.66,0.3,1]}]}},
 {"id":"echo","tool":"editor_action","args":{"action":"letter_repeat","args":{
   "layer":"$base.layers.word","start":3,"count":1,"copies":3,"spacing":82,"sharedTurn":true}}},
 {"id":"proof","tool":"preview_motion","args":{"times":[0,0.2,0.55,0.8]}}
]}
```

`start` is a zero-based character index here. Count zero with start zero follows the whole string. For an existing title omit the build and use its actual UUID. Omit `start` to preserve the existing range. `lagMs` offsets the source glyph pose. Give it a changing character pose to sample. A whole-layer slide alone carries every copy together. Set `sharedTurn` to false for accumulating angles. If the first copy collides with the original, check the measured width at the worst frame and change spacing. Keep a deliberate overlap when it reads as one shape. Reapply only the repeat step and preview, never the whole build. In batch arguments, escape a literal leading dollar with `$$`.

## Drawn art, drawing line weight, shading and frame animation in Art Studio

Plan at final size. Reduce the drawing to a silhouette with clear overlaps. Set a light direction and a connected shadow shape before texture. A cast shadow follows its receiving plane. A contact shadow tightens where two surfaces meet. On a face, preserve negative shapes around the nose and eyes. Avoid uniform black outlines around lit and unlit edges unless that is the source style.

Use `art_studio` with `{"operation":"discover"}` for installed tools and `{"operation":"inspect"}` before touching an open draft. Coordinates start at the drawing's top left in pixels. Create a separate ink or shadow part with `{"operation":"layers","layerOperation":"add","name":"Jaw shadow"}`. For controlled outlines use `path` with anchors such as `{"point":[160,340],"handle":[16,-4]}` and `action:"draft"` for editable mirrored handles, or `stroke` or `fill` for marks. Batch freehand `draw` strokes with `points:[[x,y,pressure],…]`. Smudge follows the form locally. Keep the sharpest edge at the focal point.

For drawn motion, use `animation` with `enabled`, `fps` and `onionSkin`. Block the biggest pose change, check the contact and only then add a passing drawing with `addFrame` and optional `copyCurrent`. A held reaction can beat another in-between. Inspect the live draft with `preview`, save the editable document with `save`, and use `send` with `output:"frames"` for a sequence. A saved drawing alone proves nothing about timeline placement. Verify the first changed frame there.

## Source cutout, separate parts, hidden redraw and joint registration

Choose the deliverable before separating. One subject against transparency needs one matte. A blink needs a clean lid behind the moving line. A sleeve needs only enough hidden upper arm to cover the requested bend. Keep eyes, markings and hair together if they move as one. Preserve tiny white highlights and holes between dark strands.

After the matte, call `art_studio` with `{"operation":"open","layer":"<media UUID>","sourceOnly":true}`. This creates an independent source draft including saved cutout, before placement and grade. Inspect its dimensions. Above 12 MP or 8192 pixels per side a composition fallback is possible. Enlarging a small draft cannot recover texture. On a normal visible layer clear selection and run `partition` with `regions:[{name,points,rings}]` front to back. The first outline wins. Rings cut holes or keep loose islands by parity. Reserve `inkOnWhite:true` for interior marks on opaque white. Using it on gray tone removes shading.

Use `art_studio` with `{"operation":"preview","part":"<part ID>","testOffset":[8,-3],"background":"both","region":[0.25,0.2,0.5,0.5]}`. The offset is temporary in integer source pixels. Change it to the actual travel and crop to the touching seam. For a small exposed gap, select it and use `repair` with `mode:"ink"`, `edge`, `smooth` or `texture`. For a missing contour draw the continuation on a separate backing part. Inspect rest and displacement again. Save, then `send` with `output:"parts"` for a placed precomp on native source drafts. Clear any diagnostic solos and compare the assembly to the original without a duplicate underneath hiding holes.

## Moving subject, video cutout, brush rescue and tracking through occlusion

Start with `cutout_studio` and `{"operation":"automatic","layer":"<UUID>","mode":"drawn"}` for ink, `object` for products or `realistic` for people. Check output against both a bright and a dark plate. If an entire ear is gone, restore its coverage before softening the boundary. If only the edge crawls, compare adjacent frames before changing stability, choke or feather.

Inspect `source_frame` at the source frame index. With Object or Drawn, test `guided` on an unoccluded pose. The box and every mark are normalized to source dimensions. Put a keep mark inside the subject and exclusions on confusing neighbors inside that same box. An isolated moving detail may use these example arguments after replacing the coordinates and ID.

`{"operation":"guided","layer":"<UUID>","frame":42,"part":true,"box":[0.2,0.1,0.5,0.7],"marks":[{"point":[0.44,0.4]},{"point":[0.62,0.65],"exclude":true}]}`

If correct, repeat with `apply:true`. Use `track_part` from that saved frame with `direction:"forward"` or `"backward"` and `seconds` from 0.1 to 2. Stop before a cut or occlusion. Check `trackedFrames` and `reviewFrames` plus immediate neighbors. Reseed after reappearance. Correct a specific source frame with `brush`, `brush:"keep"` or `"cut"`, normalized `points` and `radius` relative to the long side. In `art_studio` use `operation:"aiBrush"` with drawing pixels, `snap:"edges"` and `mode:"preview"` before keep or erase. Verify a playback-speed pass before promising stability. A short tracked span proves only that span.

## Character performance, puppet pins, rig bones, IK and secondary hair motion

Pick the pose that tells the story before adding sway. Plant the supporting foot, move the weight through the hips, let the chest lead the turn and delay only loose shapes. For a nod, place the hinge near the skull base and check the chin against the collar. A single moving lock can use a pinned root, soft middle and trailing tip. Bend or wave suits a broad repeating sweep. Use a joint chain for a deliberate silhouette change, a new drawing for a newly visible face.

Read `rig_edit` with `{"command":"inspect"}`. Add a segment with `{"command":"add_bone","artwork":"<layer UUID>","start":[260,320],"end":[300,420]}` in canvas pixels. Use its returned ID as `parent` on the next bone. `move_rest_joint` changes setup. For performance use `pose_bone` with `bone` and `point` at the intended playhead, then inspect the actual keys. `rig_ik` expects `upper` and `lower` bone IDs and an optional distinct `controller`. For mesh work `puppet_pin` takes a layer UUID, `operation:"add"` or `"starch"` and canvas `point`. `move` targets a zero-based pin `index`. Verify pin order after removal.

If a shoulder collapses, inspect rest placement and influence before adding more keys. Weight painting itself is hands-on. Read native `boneMesh` or `artworkRig` before a supported patch. Test rest, extension and reversal. Stop once the joint holds, the contact stays fixed and the gesture reads. Run `physics_bake` separately and check the resulting keys before relying on it.

## MMV, AMV, manga panels, speed ramps and Motion Path Studio

Choose a story beat first. Let a gaze point into the next panel, an outgoing dark mass become the incoming occlusion, or a bright opening land on a cut. A still panel can hold while sound advances. On a layered panel put the slowest plane farthest away. Reveal only as much new background as is painted. On footage measure motion direction, source cadence and contact before remapping.

Use `time_remap` with `{"layer":"<video UUID>","points":[{"time":2,"source":5},{"time":2.5,"source":5.25},{"time":2.75,"source":5.25},{"time":3,"source":6}]}` only if the layer covers those composition seconds and the file contains those source seconds. This replaces the track with linear segments at half speed, a hold and triple speed. Negative slopes reverse. Preserve existing curved keys if editing one beat. In the manual remap graph adjust In, Linked or Out speeds around a join without smoothing across a deliberate freeze. Check at source cadence for repeated cels and doubled faces. Prefer a held drawing to a warped eye.

For a requested motion path use `motion_path` with `layer`, `samples:[[seconds,x,y],…]`, `smoothing` from 0 to 1 and `ease`. Use `open_motion_path` to show an existing path. Preserve the contact point if smoothing rounds off the turn. Review `review_cut` at the exact hit, then check the wider pickup and release. If the accents compete, remove one kick. When a single direction already connects the two shots, leave the seam clean.

## Camera and geometry, 3D scene staging, orbit and focus

First identify the object that must stay framed. In `editor_action` use `{"action":"viewport","args":{"mode":"3d"}}` for Orbit inspection. Return to `mode:"camera"` to judge the scene. Neither view edits geometry. A text layer with `is3D:true` is a card. For actual extruded letters start with `text_3d` and `text`. `editor_action` with `action:"import_model"` needs a model `file` already available in this project. Verify the resulting layer and bounds after loading.

In a fresh 1080 square composition lasting at least one second, this `build_scene` example starts head-on and arcs about thirty degrees. The two drivers share the same clamped angle in radians. The placard stays at the target. It needs a second plane or visible perspective cue for depth to read.

```json
{"previewOnly":true,"layers":[
 {"id":"placard","kind":"rectangle","size":[540,280],"is3D":true,"color":"#C7C2AD"},
 {"id":"lens","kind":"camera","position":[540,540],"z":-1080,"zoom":1080,
  "target":[540,540],"targetZ":0,
  "drive":{"position":"var a=0.523599*Math.min(time,1); [540+1080*Math.sin(a),540]",
           "positionZ":"-1080*Math.cos(0.523599*Math.min(time,1))"}}
]}
```

Validate, then commit once without `previewOnly`. Inspect the beginning, middle and end through the active camera. For a smooth stop ease the angle identically in both drivers. For a truck hold camera direction and shift target with the body. For a focus rack enable `dof` and animate `focusDistance` with enough `aperture` for separation. Check type at the actual focal frame. Resolve an existing camera's active span before adding another.

## Lighting and color, Relight depth cleanup, smooth normals and CC

Match a believable key direction from the source shadows. Place the broad key before a rim, then look at the contact between cutout and environment. Keep shadow density consistent on both sides of a cut. Lift a dark face locally before lifting an entire black costume. If isolated colors fight, compare value and saturation at the focal point before reaching for a LUT.

Call `editor_action` with `{"action":"relight","args":{"layer":"<UUID>","operation":"inspect"}}` on an image, video, group or precomp. Preserve authored maps. Use `generate` only for a needed surface. The first `addLight` on an uninitialized local set disables scene lights. Check `sceneLights` before judging exposure. `operation:"preview"` selects a diagnostic pass on the phone and returns state. Ask for that view only if a decision depends on pixels unavailable from a composition render. Restore `pass:"composite"` after diagnosis.

Compare `rawDepth` with `depth` for speckle, `normals` for stepped shading and `matte` for silhouette bleed. For granular depth, try `operation:"tune"` with a small increase in `depthCleanup`. For a faceted cheek try `formSmoothing`. Recheck the hairline before changing `edgeRefinement`. Those three and `reliefSoftness` use 0–1. `depthRange` uses 0.1–2. If specular alone makes a clean gradient harsh, reduce the highlight response on the inspected material. Verify at full size with a moving light. For grading, `list_luts` identifies available looks. The phone's CC scopes and bypass comparison need visual inspection. Never report scope readings from a thumbnail.

## Custom effects, Deep Glow, emissive detail, volumetric beam and smoke

Choose what emits light, what blocks it and whether the air should be visible. `find_effects` with `{"id":"awi.deepGlow"}` gives actual settings. To isolate a title use `audition_stack` at the smallest reading frame. This example adds a trial only. Include an existing glow instance in `bypass` when comparing a replacement.

`{"layer":"<UUID>","time":0.8,"add":[{"type":"awi.deepGlow","params":{"optics":1,"emitter":2,"radius":32,"exposure":-0.25,"shoulder":55}}]}`

The left image is current and the right is the trial. Alpha emission works on a clean isolated silhouette. For footage choose luminance 0 or brightest channel 1 and lift the threshold until dark areas stop emitting. Check `glowOnly` for leaks, then return to the composite. If counters close, cut energy or radius before raising resolution. For a keeper use `add_effect` once or `set_effect` with the installed instance UUID. An audition leaves the stack untouched.

For `awi10.volumetricBeam` start with `integrator:1` and `occlusion:0` to judge direction and spread. Match `source` to the fixture. Increase density just enough to read the shaft. In an audition or Build use `guide` for a real blocker. `blocker` values 0, 1, 2 and 3 mean alpha, dark areas, light areas and the artwork's own alpha. A full opaque plate can block everything. Inspect moving gaps, foreground edges and the darkest frame before trying Fine 2. Keep smoke behind the silhouette where motivated. Recheck skin and text without the pass. If it adds haze without depth, leave it out.

## Shake, recoil, Flow Twitch, flash and glitch timing

Distinguish a single collision from a nervous camera. For a collision inspect the incoming velocity and aim the first push accordingly. In `awi.recoilRig`, `hit` is peak time, `attack` and `release` are seconds, `amount` is pixels and `direction` and `rotation` are degrees. Set the direction and travel with roll and lens kick at zero. Then judge whether the action calls for rebound. Use `frequency` and `damping` to land before the next read. If the frame jumps before contact, examine the attack against the preceding pose and the time origin in the current composition.

For `awi18.shakePro` choose `mode:7` for Shoulder Drift, 0 for smooth motion, 6 for Flow Twitch and 1 for deliberately stepped jumps. For a fluid pass keep `hold:0`, choose a stable `seed` and keep `continuousSpeed:true` when keying rate. A quiet camera can need only a few pixels at 1080. For a distressed signal interrupt one region or channel on a motivated beat and restore the clean plate. A held smear, an exposure accent or a brief registration error often gives a stronger single hit than stacking all three.

Check before, peak, rebound and first clean read in `preview_motion`. Inspect the outer corners for revealed transparency. If a fast tremor is actually a dropped preview, inspect `playback_report` and rendered neighbors before changing animation. If the camera and the subject both kick, bypass one at a time. Stop when the force has a direction, the eye knows where to land and the next shot starts clean.

## Audio and captions, lyric timing, sound library and quiet speech

For an attached take, `audio_cues` with `{"source":"attachment","attachmentIndex":2,"start":1,"end":6}` returns acoustic attacks and mono sample peak. `waveform` shows energy. `beats` places musical pulse markers. A loud transient alone cannot identify speech or measure integrated loudness. `listen_audio` covers up to 45 seconds. ChatGPT receives band levels and peaks, NVIDIA receives audio. Describe only what arrived.

Use `transcribe_audio` with `source:"attachment"`, the index and `wordTimes:true` or `source:"project"` on the actual mix. Follow continuation times. Retry a muddy passage once on a cleaner supplied take or with the correct locale. If sung words are uncertain, keep verified fragments, mark the gap and ask for the missing wording when necessary. Never reconstruct lyrics from a title. For timing against supplied text, compare the onsets and line endings with the take. Account for trim, speed, placement and remap when converting source seconds to composition seconds.

For requested captions use `add_timed_captions` with `{"words":[{"text":"Right","start":1.2,"end":1.47},{"text":"here","start":1.5,"end":1.9}],"highlight":"fill"}`. Check the reading line over the busiest background and the last consonant at the cut. For a reusable sound use `library_import` with `{"source":"layer","layer":"<UUID>","destination":"sound","start":2,"end":3.5,"title":"Hinge close"}` in source seconds. `insert_library` through `editor_action` places the stored item at the playhead. Verify it once in the mix.

## Interchange and delivery, XML, AEP, project recovery and export

Use `import_awi` with `attachmentIndex` for an attached AWI package. This opens a separate project. Record the prior project and reread `timeline`. For AEP, AEPX and XML, use the file picker in Projects. Ask for that step when needed. Preserve import warnings and inspect missing footage, replacements, fonts, parent transforms, masks, blend and matte order. Compare one quiet frame and one moving boundary with a provided reference. Matching names do not guarantee identical effects. Substitute only the failing part.

An export uses the root project, even during a precomp edit. Confirm the requested range and root appearance. Dispatch `editor_action` separately with `{"action":"export","args":{"format":"MP4","codec":"H.264","start":0,"end":2,"scale":0.5,"bitrateMbps":12}}` for a requested two-second proof where the project covers that range. Use full scale and the project frame rate for a normal final unless delivery calls for something else. For transparency choose `MOV (alpha)`, `ProRes 4444` or `PNG Sequence` and inspect against a contrasting background. Protect storage by testing a short representative interval before a heavy master.

Use `{"action":"export_status","args":{"job":"<job UUID>"}}` until the status is completed with a file, failed or expired. `cancel_export` needs the same job ID. If an export stalls, inspect status before starting a duplicate. A completed job confirms file creation. A decoded output check for duration, audio, alpha and first and last frames requires access to the result. State which checks actually ran.

## Reference analysis, matched frames, playback performance and retry decisions

For an attached clip use `inspect_reference` with one-based `attachmentIndex`. `start` and `end` use source seconds. Choose `samples` from 1 to 100 per sheet or `step` for regular intervals. Cover a longer request in adjacent ranges and revisit sudden changes more densely. Check the returned times. A repeated frame may reflect a hold or duplicate extraction. Inspect one timestamp and a normalized top-left `region:[x,y,width,height]` before calling it either. Never claim unsampled motion. Use `compare_reference` with `{"attachmentIndex":1,"pairs":[{"referenceTime":0.78,"projectTime":1.1},{"referenceTime":1.02,"projectTime":1.46}]}` for equivalent events. Choose up to four pairs. For stills omit `referenceTime`.

For an app preview that stutters, `playback_report` may describe an earlier session. Look for measured frame gaps and cache use on the actual passage. Inspect `preview_quality` before changing a temporary preview setting and restore it afterward. Rendered samples at exact times distinguish a pose discontinuity from slow playback. A smooth strip alone cannot establish device performance.

When a visible defect justifies a correction, include `reviewBefore` such as `"matte fringe"` or `"typography spacing"` in `edit_batch`. Change one cause and compare the same interval. Keep a correction only if it preserves the rest. After visually reviewing your own render, follow the in-app review protocol, e.g. `[[take typography spacing keep]]` for verified spacing. Use uncertain if the comparison is inconclusive. Omit review metadata for unobserved work. An executed command, a visually checked outcome and user approval are distinct. Report the unresolved part if a source, diagnostic or permission is missing. For a clean first pass, stop.
