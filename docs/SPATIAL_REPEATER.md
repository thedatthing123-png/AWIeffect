# Spatial Repeater

## Create a linked array

Select a flat shape, solid, image, video, text layer or precomposition. Open the layer's 3D controls or select it under Layers in 3D Scene. Tap **Add Spatial Repeater**. This enables 3D and fits a 3 by 3 grid around the layer anchor. The grid takes the place of the original draw. The timeline still contains one source. Edit its text, footage, masks or local effects once to update every card.

Use **Repeat Layer** to bypass the array without losing settings. **Remove Repeater** leaves the source's 3D switch on. Undo the original add to restore its previous switch. Canvas selection, handles, audio and animation remain attached to the source. Individual cards have no separate selection or media records.

## Place the cards

- **Grid** uses signed local pixel steps. Step Z advances with each column and each row. A positive value pushes successive cards away from the default camera.
- **Path** distributes the copies along a quadratic guide. The two ends lie at opposite X and Z offsets from the anchor, with Path Bend setting their Y displacement from the center. Follow Tangent points the card's local X axis along the curve. Spacing uses a 32-segment approximation of arc length.
- **Card Size** scales each card independently of spacing. The normal layer transform moves, scales and rotates the whole arrangement. Size Jitter uses the Seed and each card's index, so it stays stable when scrubbing or playing backwards.

For a folding wave, set Pivot X to 100% on a centered source and Y Tilt to 65 degrees. Leave Field Width at 45%. Use the diamonds to key Field Position from -50% to 150%. The wave starts and ends outside the cards. It travels diagonally across the grid or along the path. Depth Lift moves the affected cards along local Z. Pivot distances are percentages of the source's half-width and half-height measured from its anchor. Layout, counts, tangent alignment and seed are static. The numeric sliders are keyframeable.

## Scope and limits

Each composition can repeat its first four active eligible sources in timeline order. Further sources draw once. A grid is at most 5 by 5, and a path holds up to 25 cards. The renderer shares a processed source texture per array per frame, up to 2048 pixels on its longest side. When several arrays are active, they divide a target of 48 MiB for these shared RGBA16F textures. Lighting, blur, effect scratch textures, source media and the output frame require additional memory. The renderer skips fully offscreen cards and excludes cards behind the lens when choosing the shared resolution. The cards have separate camera projections, light responses and focus blur, capped at eight texture pixels of blur sigma. They use the scene's existing draw calls and anchor-depth sorting. There is no new hardware-instancing pipeline or per-pixel intersection test. Intersecting cards can swap order when their anchors cross.

The existing shadow pass stores up to five caster entries and uses up to four per receiver. Cards share the source ID and do not cast shadows onto one another. Repeated cards bypass transform shutter blur. Complex or very large artwork can look softer when zoomed in. For unsupported combinations, precompose the artwork and repeat the resulting flat layer. These include extruded geometry, 3D type, models, groups, rigged meshes, relighting, layer clipping or track mattes, backdrop and other-layer effects, automatic motion tiling, trails and echoes.

## Verify

Run SpatialRepeaterTests and SpatialProjectTests on an Apple test target with Metal. Inspect the wave from Orbit, add a light, place a contrasting 3D solid between near and far cards and compare a transparent PNG export with the same frame after reopening. The tests cover the shared plate allocation, offscreen skipping, parent and pivot geometry, bounded counts, arc spacing, time edits, deterministic seeking, lighting and export. Device frame times and particle or trail intersections still need visual qualification.

### Reproduce the title edit

The SpatialProjectTests fixture uses a 240 by 144 composition at 12 fps. A camera slides past a 5 by 3 grid of mint tiles lit by a parallel light. The tiles have rounded corners, Glow and Gaussian Blur. Their animated hinges move them in front of and behind the white TIDE title at Z = 0.

1. Prepare frames 2 through 7 in Render Preview. Compare the cached half-float image at frame 6 with a fresh render, then seek back to frame 2. The opening and closing images should differ.
2. While the preview plays, change Pivot X to -100%, Y Tilt to -68 degrees and Depth Lift to 40 px. Playback should stop. At frame 6 the fold should change, and Undo should restore the original frame.
3. Redo the fold, change the title to EBB, save and reopen the AWI package. Check that there are still four layers and that the tile source retains both effects. Compare a PNG at frame 6 with the inspector image from before packaging.
4. For scratch allocation checks, the tests hold focus and card resolution fixed while changing the grid from one to 25 cards. A second comparison inserts a fully transparent 3D title between cards. Both checks compare new texture-pool allocations in a single frame. They do not measure total device memory.
