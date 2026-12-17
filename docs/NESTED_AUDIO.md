# Audio inside eased precompositions

Preview, render preview and export use `AudioPreview.buildComposition`. A parent time remap used to omit audio on every Bézier interval. Supported moving sections now follow the same `Animated<Double>.value(at:)` time curve as the picture. Constant speeds and linear remaps retain the existing path. Holds, frozen parents and out-of-source time remain silent.

For example, a two-second parent with Quad In from source 0 to 2 seconds reaches source 0.5 at project 1 and source 1.125 at project 1.5. A child cue trimmed between those source positions plays for exactly half a second. Its fades and volume keys follow the child clock.

## Timing and limits

- Each clock stores only the traversed two-key segments and adjacent linear transforms. For cubic handles, roots of the value derivative divide a segment into at most three monotonic intervals, including overshoots and keyed return trips. Nested reverse and forward clocks compose in order.
- Inverse clipping uses at most 48 bisections per curve. Each output sample evaluates the composed clock at its own project time. The existing Bézier evaluator's numerical tolerance still applies. Shared boundaries round to the same 48 kHz sample index.
- Each audible interval gets one disk-backed PCM render. With no source processing, the sampler combines parent and leaf timing in one pass. Where needed, leaf processing runs in its original clock before parent resampling. Variable speed changes pitch. Constant-speed Keep Pitch behavior outside curved parents is unchanged.
- Existing limits remain 4,096 audible placements, 8,192 nested scopes and 250,000 traversal visits. The retime cache retains up to four entries with a 256 MiB cost limit. Live timelines retain their own scratch files until playback or export finishes. The cache key includes the curved path and rounded window, so changing only the handles still invalidates audio. Cancellation checks cover traversal, decoding, each 4,096-frame output block and gain sampling.
- Supported math presets include the monotonic sine, polynomial, exponential, circular and smooth curves, Snap and monotonic Swing. Step intervals are silent. Parent bounce, back, elastic, spring, overshoot presets, nonmonotonic Swing, repeat and ping-pong presets, expressions and transient scene smoothing remain unsupported and skip their intervals. A cubic overshoot authored with handles is supported. Manually keyed loops and reversals work as separate legs.

## Verification

Run `AWIeffectTests/NestedAudioTests` with an iOS simulator. The eased tests check an actual trimmed 440 Hz stereo WAV, source sample phase, gain, cancellation, reverse nesting, equal-duration cache invalidation and a cubic return that turns between samples.

A standalone Swift calculation using the production clock and sample-index code checked 34,648 positions for Quad In followed by reversed smoothstep. Maximum disagreement with the analytic source time was 4.45 × 10⁻¹⁶ seconds. It also verified two return legs and three overshoot legs. This calculation covers timing only. AVFoundation playback, exported sound, device latency and long-session resource usage need Apple-platform checks.
