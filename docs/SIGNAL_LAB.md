# Signal Lab

Five native Glitch effects operate on the current layer or an adjustment. Each uses one compute pass and one output texture. Mix at zero returns the incoming texture directly. None of the effects requires prior frames, randomized playback state or a source plugin.

## Editing notes

| Effect | Try this | Important behavior |
| --- | --- | --- |
| Predictor Drift | Set Packet Loss to zero and lower Max Change / Pixel across a hard cut. Raise loss for horizontal color errors. | Encoder and decoder normally agree. Losing a group of differences introduces a lasting offset until a reset or transparent gap. |
| Bayer Phase | Start with RGGB on small type. Animate Grid Phase X from 0 to 100 for one sampling cycle. | BGGR exchanges red and blue. GRBG and GBRG misread green sites. Chroma Recovery controls only color errors introduced by sampling. |
| Scan Interleaver | Duplicate a fully mixed pass on opaque footage and enable Inverse on the copy. Animate the second Mix to reveal the original. | Inversion needs matching time, seeds, line geometry and selection. Incomplete packets stay intact. A fixed matte can discard colors, so inverse recovery only applies to opaque areas. |
| Band Stop | Set Stripe Period to the distance between bright lines and point Filter Axis across them. Try Chroma on colored interference. | Gain at −100% suppresses the center frequency. Positive gain produces ringing. The finite filter has a softer response near long periods and diagonal detail. |
| Bitplane Slip | Start with bit 7 and two planes, then keyframe Displacement through zero. Try the red channel alone. | Plane selection proceeds down to bit 0. The donor replaces only the selected bits. Negative or over-range energy and fractional code values are retained. |

Predictor Drift and Scan Interleaver integrate the Patterns / s curve using the same time function as other rate-driven effects. The integer part rounded down selects a pattern. Zero speed freezes it. Seed changes the pattern independently. A hold key on Mix can cut between clean and broken frames.

## Implementation and references

* **Predictor Drift** uses a first-order [differential PCM predictor](https://www.mathworks.com/help/comm/ug/differential-pulse-code-modulation.html) per RGB component. A bounded quantizer limits slope. Each thread follows one horizontal interval of 4–128 render pixels, reconstructing both sides of a lossy link. Four groups per interval share packet decisions across the specified height. This is a spatial model of error propagation within a frame.
* **Bayer Phase** models the [color filter array described by Getreuer](https://www.ipol.im/pub/art/2011/g_mhcd/). Each site measures one incoming channel. Four taps reconstruct each plane using bilinear interpolation on its own lattice. Green uses diagonal axes. This effect deliberately exposes aliasing from an already rendered RGB image. It does not process camera raw data.
* **Scan Interleaver** applies a [bit-reversal permutation](https://www.mathworks.com/help/signal/ref/bitrevorder.html) to 4–64 line addresses after a seeded XOR. The inverse reverses those two operations. Both directions preserve each line's internal pixel order. A two-read gather avoids sorting buffers.
* **Band Stop** uses the [window method for FIR design](https://docs.scipy.org/doc/scipy/reference/generated/scipy.signal.firwin.html). A Blackman-windowed difference of sinc kernels isolates a band. Subtracting the residual DC component and normalizing at the target frequency preserves flat regions and gives a known gain at the center. Eleven symmetric pairs and the center sample require 23 reads. At reduced resolution the response fades between two and 1.5 render pixels per cycle. Check the final look at full resolution.
* **Bitplane Slip** uses [eight-bit plane slicing](https://www.cs.uoi.gr/~cnikou/Courses/Digital_Image_Processing/Chapter_03a_Intensity_Transformations_%28Point_Processing%29.pdf#page=33). A displaced sample supplies a contiguous field of RGB code bits. Adding only the difference in those fields avoids requantizing unaffected channels. Each pixel takes two reads.

The shaders unpremultiply valid samples and restore the destination pixel's original coverage. Uncovered donors fall back to the local color. Layer origins keep grids attached through padding. The line and reset effects round packet geometry to whole render pixels. Sensor pitch has a one-render-pixel minimum. Fine patterns can change with preview resolution.

## Verification

Run the SignalLabTests target selection on a Metal-capable simulator or device. Tests exercise the actual registered stages with half-float textures. They check predictor slope and resets, sensor interpolation, inverse addressing, stripe rejection, code masks, matte preservation, bypass, pattern holds and seeking. A keyed title inside a precomposition also exercises save and reopen, reverse scrubbing and full-scale PNG export. Check interactive frame time on a target phone with the intended project resolution and stack.
