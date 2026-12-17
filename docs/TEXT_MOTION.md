# Reuse a title move

## Make a clean slide

1. Select a fresh text layer. Clear any individual letter picks to target the whole title. Put the playhead where the entrance should begin.
2. Open **Text Studio → Animate → Add Animator → Cascade**.
3. In **Properties**, set Position to **0, 80** to start below the resting position. Set Scale to **100, 100** and Rotation to **0°**. If the stack already contains Rotation X or Y, set those to zero too.
4. In **Timing**, choose **Enter** and **Words**, set Spread to **0%** and Rebound to **0%**. The entire line slides in together. To delay the starts, raise Spread. Choose **Characters Excl. Spaces** for individual letters.
5. The two **Progress** keys control the entire entrance. Move them closer for a quicker landing, or use the graph beside Progress to change the pacing. Play through the last letter before trimming the clip.

Use ordinary layer Transform when the entire title should rotate around one shared pivot. Matching the start time of individual letters still lets each rotate about its own pivot.

## Save once and reuse across projects

Open **Animate → Add Animator → My Motion**, name the motion and tap **Save**. On another title, open the same shelf and tap the saved motion.

- **Fit Layer** scales the timing to the destination clip. **Keep Timing** preserves seconds relative to the start. Short clips can trim the end of an animation.
- **Expand letter picks to full text** clears explicit letter restrictions on application. Leave it off to keep targeting the corresponding character positions. Positions beyond the new text have no target.
- The shelf saves a single layer’s text animators and their letter effects. The new layer keeps its wording and base style. Ordinary layer effects, layer transforms, backgrounds and other layers stay outside the template.

## Rebuild the Afterimage entrance

The [test composition](../Tests/TextStudioEngineTests.swift) uses two animated title layers and two separate credits. These are the entrance settings for the 1080 × 1352 study. They illustrate opposite directions and different landing weights.

| Layer | Start → end | Offset | Rotation | Rotation Y | Order | Spread | Rebound |
| --- | --- | --- | --- | --- | --- | --- | --- |
| AFTER | 0.10 → 1.30 s | 272, 305 | 108° | 56° | Forward | 56% | 18% |
| IMAGE | 0.45 → 1.65 s | −272, −305 | −108° | −56° | Reverse | 56% | 28% |

The demo leaves the Cascade starting scale at zero. For its exit, each layer uses a second Cascade in Exit mode, center out, with zero rebound. Save each row separately if you want to retain the opposite directions. Saving just the entrance before adding the exit gives you an entrance-only template.

## Save a complete title template

Open **Text Studio → Presets → Templates** or **Animate → Add Animator → My Templates**. The built-in premades and the animator-only My Motion shelf stay separate.

1. Choose **+** to save the current text layer and name it. Static looks work too.
2. On another text layer, tap the saved name. Check your own lettering in the isolated preview. Drag the playback slider to pause and inspect a frame. Use **…** to rename or delete the template.
3. **Adapt to new duration** is the only timing option. When checked, a 1.5 s effect key from a 3 s clip lands 2.5 s into a 5 s clip. The same key lands 4 s into an 8 s clip. When unchecked, the key stays 1.5 s from the new start. The end of a shorter clip can cut off later keys.
4. Tap **Apply Template**. Use Undo to reverse the entire application, or edit the transferred controls normally.

The destination keeps its words, base and per-letter fonts, layout, path, spacing and layer transforms. The template replaces paint, character color and stroke overrides, 3D material, repeats, text animators, temporary font cues, letter effects and ordinary layer effects. Letter assignments follow character positions, including emoji clusters. Missing positions are skipped. Keep required fonts installed. Puppet and CC Studio stay with the destination. Linked layers must be reselected. A saved effect can carry a file referenced by its file field. A template cannot supply a renderer for an unsupported effect.

The preview isolates the title on a neutral canvas. It targets 24 samples per second through eight seconds, then spreads 192 samples over longer titles. It ignores the original camera, other layers and scene lighting. Check the result in context on the editor timeline.
