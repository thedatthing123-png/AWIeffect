# Source effect coverage

Reimport the original file to exercise new renderer bindings. An existing project with a saved unavailable slot retains its old behavior. Duplicate any edited project before comparing a fresh import. The project file supplies controls and timing. A match name alone cannot provide a missing plug-in.

Run `python scripts/audit_source_routes.py` at the repository root. Add `--json` to see per-file counts, unavailable IDs and XML parameter names with no mapped control. The scanner counts stored instances in every composition once, including hidden entries. It reads AEP effect parades independently of the app parser and compares identifiers with the Swift registries. A matching route can still have unsupported property values, timing or pixels.

## Snapshot at 49bd24a

| Files | Route | Instances |
| --- | --- | ---: |
| 24 AEP | Dedicated AE implementation | 312 |
| | No implementation for an ADBE ID | 159 |
| | Other unresolved IDs | 374 |
| 3 XML | Bundled fragment | 346 |
| | Host or layer control path | 204 |
| | Custom Black Bars | 2 |

One project accounts for 826 of the 845 AE entries. The sample cannot predict general compatibility. There are 16 registered AE match names and 15 appear in these files. Some unresolved ADBE entries are audio effects and controller properties. Treat these separately from image effects. Third-party entries include Twitch, BCC, Keylight and Deep Glow. Preserve the source data when a renderer is missing.

## Comparisons

1. In an AEP, scrub Motion Tile before and after a displacement. Check the tile center in layer coordinates, width and height in percent, alternating mirror phase and transparent padding. Recheck after copying to a differently sized layer.
2. Use a white plate with four animated points. Check the color near each point, drag a point outside the frame, then overlap two stops. Popup value 5 is Multiply. It includes a separator before Add. The gradient weighting and dither need reference frames. Compare None with Normal on semitransparent artwork.
3. Stack two Linear Color Keys. Key Colors removes a range and Keep Colors restores detail from the input to that consecutive group of keys. An intervening warp starts a new group. Test RGB, hue wrapping at red, chroma and matte view with a soft edge.
4. Try Minimax with one channel followed by horizontal alpha erosion. Check the other channels, direction, boundary setting and the order of opening and closing. Compare against both straight and premultiplied input.
5. In XML, animate a Copy Background layer over artwork with empty margins. The underlying image should stay in place as the mask moves. Change the fill and add Soft Glow with Outer Glow enabled. Check a frame with zero alpha. Compare a nested composition and a fresh paste.
6. Scrub Blink forward and backward around its half cycle. Move a fade to another clip length and compare the last frame. Verify that a disabled drawing trim leaves the enabled trim intact. Change the hue, saturation or bias of an animated tint independently.
7. Compare original and rendered frames with the same footage and fonts. Check disabled steps, preserved settings, relinking, reverse scrubs, preview and export. Log each visual difference independently of the dispatch counts.

For the intended controls see Adobe's [Generate effects](https://helpx.adobe.com/after-effects/desktop/apply-effects-and-animation-presets/list-of-effects/generate-effects.html), [Keying effects](https://helpx.adobe.com/after-effects/desktop/animate-in-after-effects/work-with-keying-effects/keying-effects.html) and [Channel effects](https://helpx.adobe.com/after-effects/desktop/apply-effects-and-animation-presets/list-of-effects/channel-effects.html).
