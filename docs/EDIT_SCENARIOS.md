# Editable project checks

Run `AWIeffectTests/EditScenarioTests` on an iOS simulator with Metal. The full suite discovers all seven methods in the core shard. To inspect the selectors locally, use `python -B scripts/test_shards.py --scope all --shard core` and search for `EditScenarioTests`. Discovery and Swift parsing alone give no rendering results.

The suite writes editable AWI packages and selected PNG, JPG or MP4 exports to `/tmp/awi-authoring/edit-scenarios/`, under the existing simulator artifact path. Each case imports its package under a new project ID in a temporary library. Open the before and revised packages side by side. Review transitions one frame at a time, at quarter speed and at playback speed.

| Folder | Automated check | Review still needed |
| --- | --- | --- |
| montage | Crosswind is a 22-second vertical cut with two original drawn cels and separate moving lights. Swap artwork, move the two-frame accent to 19.5 s and check the hold. | Inspect linework, light separation, title fragments and the closing pose throughout the shot. |
| logo | Revise the inner contour in Orbit, delay and retype the suffix, undo, redo and export the counter transition and transparent hold. | Check the counter, taper and glint through the revised motion. |
| product | Fold 02 is a 14-second projected display with a modeled dial, staggered slats and a focus pull. Compare the hinge pivot with a flat reference, replace the screen, reverse the camera move and change the dial finish. | Compare shadows, reflections, focus and geometry with an independent reference render. |
| interface | Move the existing Night Rail tap and handoff by 0.4 s, resize the panel, change the destination and compare frames with and without button glow. | Check cursor registration, readability and edge clearance at phone size. |
| graphics | Retint and retype a wide Night Rail cover. Keep the square source independent, crop a vertical PNG, export a JPG and reuse the title in motion with transparent output. | Inspect small type, alpha fringes, cropping and baseline alignment. |
| music | Switchback uses generated 24 and 30 fps cel clips, a synthetic 48 kHz cue track and a held remap. Roll a cut and add a half-second intro. Decode both 60 fps windows and check that the three white frames start on the pulse within one frame. | Test real mixed-rate animation, licensed music, sustained sync and editorial pacing. |
| long-edit | Signal Archive spans 180 s with two imported compositions, a masked and rigged restored illustration, live type and a WAV tail. Relink nested media, undo, redo, reverse-seek marks, cancel a late export and verify the retry's audio onset. | Check a continuous multi-minute movie, real missing AE footage, moving cutouts, background/resume and memory pressure. |

**Sources and limits.** The logo, interface and graphics build on the repository's Orbit and Night Rail studies. The other fixtures use locally drawn artwork, generated tones and native layers. Signal Archive uses the existing `2_gaussian_animated.aep` and `am_shakes.xml` test inputs. The AE solid-only study receives a synthetic missing insert. The XML media placeholders are relinked to generated stills. The portrait uses a hand-authored vector matte and the existing restoration filter. Movie exports cover selected windows. These checks leave full-duration exports, source-application comparisons, human visual approval and physical-device performance open.


## Continuous export check

[LongMixTests in the December 17 render group](https://github.com/thedatthing123-png/AWIeffect/actions/runs/50008770776/job/154162287072) passed alongside 17 other render checks. A separate 180-second composition uses a moving title, twelve 15-second intervals of stereo audio and twelve single-frame white cues. At 320 × 180 and 30 fps the simulator encoded an MP4 in 42.3 seconds. The reader checked all 5,400 presentation timestamps within 2 ms and tested five picture samples per frame. It recovered 180 beats and all twelve flashes, each within one frame of its matching beat. The test deletes the source and movie when it returns.

This covers sustained timing and repeated audio boundaries. Signal Archive above is a different, denser project. Its selected windows, real device performance and full-resolution timing should be reported separately.
