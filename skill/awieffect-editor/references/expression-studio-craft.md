# Expression Studio and procedural craft

## AWIeffect expression target and type
Expression Studio evaluates one property per frame. The last JavaScript statement is the value. Put artwork on editable layers first. Build a stable controller or measurement, then reuse it across several properties with purpose. The direct expression tool handles position, scale, rotation, opacity, anchor, size, fill, cornerRadius, positionZ, rotationX and rotationY. The effect_expression tool handles a number, point or color parameter from an installed effect. Get the layer UUID and effect instance UUID from the timeline or mutation result, and the parameter ID from find_effects. Apply or clear expressions independently of keyframes. The keyed value remains the underlying input.

Match output to target. Angles are degrees on native rotation tracks, timeline time is seconds, opacity is typically 0–100, layer positions are comp pixels before parenting and color is an RGB or RGBA array in the renderer's numeric convention. Inspect the layer to see its scale units before assuming 1 or 100. Use add/sub/mul/div for vector arithmetic. Verify ranges and units for every effect parameter. For example, a normalized effect point can use very different units from a layer position. Return finite numbers. Use Math.max for safe denominators, clamp for bounded gains, and sensible fallbacks for an absent controller.

## Linking graphic layout and composition controls
Read another layer's original keyed property at the current time with thisComp.layer("Control").transform.position, or thisComp.layerById("UUID").transform.position to survive renaming and layer reordering. A reference is sampled before expression results and before parent or camera projection. Derive the related values from the same keyed controller instead of chaining computed properties. Use separate controllers per design system, preserve readable layer names, and tie numbers to comp dimensions instead of magic screen coordinates.

For an adaptive card, center a rectangle at [thisComp.width/2, thisComp.height/2], derive proportional width from thisComp.width with a minimum safe margin, and drive related accents from the same controller. Measure the text in the actual studio or render if dynamic text bounds are needed. In AWIeffect do the text contents and styles through native Text Studio. Adobe's sourceText styles, sourceRectAtTime, per-character expression selectors, arbitrary coordinate conversion and sampleImage are distinct APIs. Verify support before porting a snippet. Use a parent, native shape paths, typed fields or an editable calculated layout when that is the better implementation.

## Procedural color, masking and relight
Use numeric, point and color expressions to build consistent visual relationships. For a soft moving light, share a keyed controller with the source glow, animate only the necessary gain, and constrain the glow to chosen bright edges. If an adjustment must stop at the subject, use a native matte or clip-to-below and keep the relight effect after the edge cleanup. Link a swatch or scalar by reading a native effect's keyed control through nativeEffect("instance UUID")("paramID"). You can read it from another layer with thisComp.layerById("layer UUID").nativeEffect("instance UUID")("paramID"). Use a stable instance UUID when effects are repeated. Values are the original keyed inputs, so designing with shared controls stays deterministic. Native choices are zero-based. Imported Adobe controls keep their source semantics and use effect(). Use round-tripping between effect_expression and find_effects to confirm it went to the intended instance.

For a procedural tint mix use linear(u, 0, 1, [r0,g0,b0,a0], [r1,g1,b1,a1]) on a color field. Choose an authored starting palette under the source lighting, only then add the control. For a progress panel, use one keyed control to coordinate fill extent, label reveal and shadow strength. If the progress is supposed to repeat, make sure its phase resets at an intentional boundary. Keep a legible stable reference frame and preview the effect at extreme values.

## Accents from markers and words
thisComp.marker.numKeys is the number of native timeline markers, thisComp.marker.key(i) returns {index,time} for one-based i, and thisComp.marker.nearestKey(time) gives the nearest marker. Use verified beat markers as an editorial input. Measure dialogue and irregular acoustic events separately. Guard for zero markers. For an attack after the most recent beat, read the nearest marker and move back one index if it is later than the current time. Use a small exponential decay over a finite window for a controlled visual accent. Use a native keyframe cue when only a few accents matter. A marker is a timestamp. It does not provide continuous audio amplitude, the words of a song or a transcription.

Example on a numeric glow parameter, after checking that the registered range supports this amplitude:

```javascript
var m = thisComp.marker;
var gain = 0;
if (m.numKeys > 0) {
    var n = m.nearestKey(time).index;
    if (m.key(n).time > time) n--;
    if (n > 0) {
        var dt = time - m.key(n).time;
        gain = 0.2 * ease(dt, 0, 0.24, 1, 0);
    }
}
value + gain;
```

## Timing, secondary motion and determinism
Use time/inPoint/outPoint, framesToTime, timeToFrames, valueAtTime, velocityAtTime, key, nearestKey and numKeys. The host valueAtTime samples the current property's underlying keys. Cross-layer references are snapshots at the current frame. For repeated art use a controlled cycle with loopOut or check the first and last phase by hand. For a deterministic palette or hold variation, seedRandom(seed, true) then random. Use an analytic decaying sine only when the brief needs overshoot. Test at multiple frame rates and at the onset, peak and settle. Avoid an ever-growing scan from frame zero and per-frame random jitter unless requested. For source stretches, reversals, freezes and speed ramps use native time remap and verify source seconds at the cut. For spatial arcs and velocity use Motion Path Studio or native keyframes as specified.

Use Math, arithmetic and a few controls for procedural craft. Expressions are scoped to values. Structural edits, media downloads, arbitrary file or app actions and modifying the canvas belong to native editing tools. Where a neat procedural idea requires an unsupported Adobe API, use the closest native workflow made of editable pieces and preview the outcome.

Research
[Adobe expression reference](https://helpx.adobe.com/after-effects/desktop/work-with-expressions/expression-language-reference/expression-language-reference.html), [Adobe expression controls](https://helpx.adobe.com/after-effects/desktop/work-with-expressions/expression-controls/expression-controls.html), [Adobe text styles](https://helpx.adobe.com/after-effects/desktop/work-with-expressions/expressions-to-edit-and-access-text-properties/expressions-text-properties.html), [MotionScript trails](https://motionscript.com/mastering-expressions/follow-the-leader.html), [MotionScript bounce and overshoot](https://motionscript.com/articles/bounce-and-overshoot.html), [MotionScript beat counter](https://motionscript.com/design-guide/audio-count.html), [Adobe speed graph](https://helpx.adobe.com/after-effects/desktop/animate-in-after-effects/speed-between-keyframes/speed.html) and [Adobe time remap](https://helpx.adobe.com/after-effects/desktop/animate-in-after-effects/time-stretching-and-time-remapping/time-stretching-time-remapping.html) describe approaches to translate into the installed AWIeffect controls.

## Build a controllable design system with expressions
Choose the inputs the user can understand later: spacing, duration, palette weight, relative depth, focus, or light intensity. Use keyframes for the main poses and expressions for dependent values. For example, build a manually adjustable safe width and padding for a title and pill; drive fill, border and text contrast from one bounded control; or bind multiple lights to one switch with separate per-light strengths. Pick stable layer names and inspect the exact supported AWIeffect property paths, units and value types before adding expressions. Test the smallest and largest values and the neutral state with actual renders. Use native art tools for pixels and native layer/group operations for changes to document structure. After Effects' expression API is a reference for ideas; check AWIeffect's installed function list before using an Adobe-specific method.
[Adobe expression language](https://helpx.adobe.com/after-effects/desktop/work-with-expressions/expression-language-reference/expression-language-reference.html).
