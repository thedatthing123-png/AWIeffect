# Audio inside eased precompositions

Preview, render preview and export use `AudioPreview.buildComposition`. A parent time remap used to omit audio on every Bézier interval. Supported moving sections now follow the same `Animated<Double>.value(at:)` time curve as the picture. Constant speeds and linear remaps retain the existing path. Holds, frozen parents and out-of-source time remain silent.

For example, a two-second parent with Quad In from source 0 to 2 seconds reaches source 0.5 at project 1 and source 1.125 at project 1.5. A child cue trimmed between those source positions plays for exactly half a second. Its fades and volume keys follow the child clock.

## Repeat, Back & Forth and Bounce

Repeat with three cycles plays the child three times. A cue trimmed to the middle half of the source plays three short times with gaps between them. Its gain automation restarts each time. Back & Forth with the same count plays five passes, alternating forward and reverse and finishing forward.

Bounce Out advances to the second key, then retraces a shorter part of the source on each rebound. Bounce In mirrors the motion. The audio clock uses the picture's geometric durations and splits at each impact and rebound midpoint. A cue plays only on passes that reach it. Trimmed curve windows and reversed segments follow the picture, including the linear fallback between equal window values.

Clipping uses the two sides of a Repeat reset independently. At the exact instant of a reversed reset, the picture can still point to the preceding pass. The sampler follows the authored curve there and includes the following sample when choosing how much audio to decode. This avoids misreading a full loop as an empty source window. There is no automatic crossfade across a deliberate jump.

## Timing and limits

- Each clock stores only the traversed two-key segments and adjacent linear transforms. For cubic handles, roots of the value derivative divide a segment into at most three monotonic intervals, including overshoots and keyed return trips. Nested reverse and forward clocks compose in order.
- Inverse clipping uses at most 48 bisections per curve. Each output sample evaluates the composed clock at its own project time. The existing Bézier evaluator's numerical tolerance still applies. Shared boundaries round to the same 48 kHz sample index.
- Each audible interval gets one disk-backed PCM render. With no source processing, the sampler combines parent and leaf timing in one pass. Where needed, leaf processing runs in its original clock before parent resampling. Variable speed changes pitch. Constant-speed Keep Pitch behavior outside curved parents is unchanged.
- The picture's count limits allow up to 1,000 Repeat passes, 1,999 Back & Forth passes or 12 rebounds per segment. Runs count toward the traversal budget. Intervals that round to zero samples are discarded before entering a child. Each audible interval still costs a track and scratch audio, so high repeat counts can be expensive.
- Existing limits remain 4,096 audible placements, 8,192 nested scopes and 250,000 traversal visits. The retime cache retains up to four entries with a 256 MiB cost limit. Live timelines retain their own scratch files until playback or export finishes. The cache key includes the curved path and rounded window, so changing only the handles still invalidates audio. Cancellation checks cover traversal, decoding, each 4,096-frame output block and gain sampling.
- Supported math presets include the monotonic sine, polynomial, exponential, circular and smooth curves, Snap and monotonic Swing. Step intervals are silent. Parent Back, Elastic, Spring, Overshoot, nonmonotonic Swing, expressions and transient scene smoothing remain unsupported and skip their intervals. A cubic overshoot authored with handles is supported. Manually keyed loops and reversals work as separate legs.

## Verification

Run `AWIeffectTests/NestedAudioTests` with an iOS simulator. The eased tests check an actual trimmed 440 Hz stereo WAV, source sample phase, gain, cancellation, reverse nesting, equal-duration cache invalidation and a cubic return that turns between samples.

The loop tests cover a trimmed cue with volume keys, WAV phase across a reversed reset, fractional-sample cuts, trimmed windows, extreme counts and cancellation. A standalone Windows Swift replay combined the scalar picture evaluator, placement traversal and sample clock with minimal project and layer records. Across 182 runs, 2,633,535 interior sample times matched the scalar picture curve exactly. Separate reset checks covered reversed keys and a reversed outer composition. A 12-sample timeline with a requested trillion cycles used just 12 single-sample placements after clamping. These calculations did not use AVFoundation.

A standalone Swift calculation using the production clock and sample-index code checked 34,648 positions for Quad In followed by reversed smoothstep. Maximum disagreement with the analytic source time was 4.45 × 10⁻¹⁶ seconds. It also verified two return legs and three overshoot legs. This calculation covers timing only. AVFoundation playback, exported sound, device latency and long-session resource usage need Apple-platform checks.
