# Video Enhance review

## Comparing a detail

Choose a frame, then choose **Preview zoom**. At 2× or 4× the two position sliders move the inspection area across the displayed picture, including portrait or mirrored footage. Choose **Preview → Compare frame** for a movable divider or **Compare 2 seconds** for a silent moving wipe. Both use the same area and magnification. The moving preview uses a fixed center divider and shifts the interval earlier if necessary to stay within the picture.

The pipeline restores the whole frame first. [Nearest-neighbor sampling](https://developer.apple.com/documentation/coreimage/ciimage/samplingnearest()) magnifies the chosen area for inspection. The saved movie always uses the full frame. Still comparisons fit within 2048 pixels per side per image. On large output sizes, inspect a smaller region to check fine lettering or linework.

**Upscale 2×** controls the delivered dimensions separately. On compatible devices, choose Apple Super Resolution or Lanczos. If hardware processing fails, choose Lanczos and repeat the comparison. **Keep Resolution** has a separate reconstruction switch. **Reset filters** keeps these output and scaling choices. Current delivery is SDR H.264.

## Timing and encoding

A cut at tick 3002 of a 90 kHz track falls at 0.03335556 seconds. Rounding it to 0.03335 seconds on a fixed 60 kHz grid can show the preceding frame. The preview and video writer now use an integer multiple of the [source track time scale](https://developer.apple.com/documentation/avfoundation/avpartialasyncproperty/naturaltimescale). The writer sets both [movie](https://developer.apple.com/documentation/avfoundation/avassetwriter/movietimescale) and [video track](https://developer.apple.com/documentation/avfoundation/avassetwriterinput/mediatimescale) time scales before starting.

The source sample timestamps drive delivery. The [expected frame rate](https://developer.apple.com/documentation/avfoundation/avvideoexpectedsourceframeratekey) helps configure the H.264 encoder. The bitrate target grows above 30 fps up to 80 Mb/s. A 1080p60 target is about 49.8 Mb/s, roughly twice the 1080p30 target. Actual file sizes vary.

## Verification

Run VideoEnhanceRetimingTests and the Video Enhance cases in ExportTests on an iOS simulator. The generated fixtures cover a 90 kHz cut, uneven frame holds, portrait and mirrored crop geometry, both sides of the moving wipe, full-frame delivery, audio tails and cancellation. The 90 kHz test checks every delivered sample timestamp on a silent movie. The audio test separately checks picture offset and audio duration after muxing.

On a supported phone, compare Lanczos and hardware scaling using the same area and source time. Check a fast-moving title, a hard cut, fine linework and skin texture. Check the complete delivery against the source for frame count and sync at both ends. Hardware throughput, thermal behavior and perceptual quality need device measurements.
