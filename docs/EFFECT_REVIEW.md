# AWIeffect visual checks

## Effects review for every new or revised renderer

The owner prioritizes clean motion and control over catalog size. Keep the larger expansion open until individual effects pass an editing and rendering review. Recoloring the same geometry, changing constants or shipping a composition as a new renderer does not count as another effect.

1. Start with a shot and the editor's intended operation. Record a specific reference, the behavior to match, what remains adjustable, and why the existing tools do not already cover it.
2. Design the result on actual content. Test opaque footage, a transparent cutout with fine hair, letters with tight counters, a group or precomp, and an adjustment when supported. A neutral setting must leave the source unchanged. At the end of a reveal the lower layer must be completely visible.
3. Default a centered effect to the center of the unpadded artwork, including after the renderer adds a margin. Test corners, a custom pivot, an off-center layer and a different aspect ratio. Preserve saved pivot and progress keys. Show settings only where they affect the current mode.
4. Inspect frame sequences for jagged edges, bright spikes outside the matte, stepped shadows, unintended blocks, flicker, clipped highlights and visible sampling patterns. Keep anti-aliased coverage separate from glow. Inspect the original render at delivery size as well as the browser tile. Deliberate pixel sorting or a user-selected pixel look is different from sampling damage.
5. Check stationary and moving versions. Check speed zero, negative speed where offered, scrubbing backward, looping, held frames, undo/redo, save/reopen, and changing source content. Compare actual preview and exported frames at matching times.
6. Measure on the phone with a cold cache and after looping. In Settings open Projects and enable Measure playback. Record composition rate, display rate, long frame gaps, cache hits, effect settings, frame dimensions, device and thermal conditions. Compare before/after with identical content. Capture peak memory and CPU/GPU time separately in Instruments. Do not claim a phone performance result from the simulator.

### Current review fixtures

- **Edge Current** sends the hot light through covered pixels. Light Spill controls halo strength. Glow Radius controls the extent. Try a full revolution over EDGE with spill set to zero. The alpha of every frame should match the original, including the gap between D and G. Compare spill on and off, change Edge Width and move Pivot.
- **Volumetric Backlight** reconstructs optical density before shading. The narrow-stroke test compares the visible haze to the analytical integral from four light positions. Check above and below LIGHT while the source crosses the text.
- **Ignition** offers Preserve Highlights in Highlights mode. Check the hair and face against the source. In Edge mode use a dark, isolated title and move the wind across it.
- **Impact Glass** uses centered, individual shards on new instances. A saved radial wipe keeps its settings until Individual Shards is selected. Crack Only holds the plate together. Check cut edges on diagonals and ensure holes reveal real content. The Eclipse package contains two editable compositions, a keyed break and a second title that can be replaced.
- **Preview on Layer** starts from a long press in the effect browser. Try the loop, compare Before, Split and After, pause, return to the playhead and apply. Applying should add one undoable effect with exactly the reviewed settings. Preview playback must not insert example keys, change the timeline playhead, or run off the end of a trimmed layer.

The effect-polish workflow runs focused tests including export. Download the visual-review-scope artifact. Review the 25 PNGs per effect under awi-authoring/motion-review, full-size samples under awi-authoring/light-detail and the editable project under awi-authoring/eclipse. Compare the same source and playhead across revisions using scripts/review_light_frames.py with the two motion-review directories. Numerical comparisons are signals for inspection. A uniformly dim image can have low banding and still be a bad result.

### Reference material

- [Real-time glow](https://developer.nvidia.com/gpugems/gpugems/part-iv-image-processing/chapter-21-real-time-glow) for separating emission, filtering and composition.
- [Apple multisample antialiasing](https://developer.apple.com/documentation/metal/improving-edge-rendering-quality-with-multisample-antialiasing-msaa) for resolving coverage in tile memory.
- [Metal presentation timestamps](https://developer.apple.com/documentation/metal/mtldrawable/presentedtime) for measuring when a drawable reached the display.
