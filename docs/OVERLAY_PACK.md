# Molob overlay pack

Open **My Library → Overlays** at the top level. Install downloads the 2.43 GB archive and organizes 181 files into the existing four categories. A fresh install needs about 5.4 GB free, including extraction and a 64 MiB allowance for filesystem and index writes. The installer checks space again before unpacking.

## Interrupting an installation

* **Pause** closes the active transfer and keeps resumable bytes. Reopen My Library and choose **Resume Molob Overlay Pack**. A completed ZIP can resume offline. Pausing during extraction clears the staging directory and starts extraction from the beginning on the next attempt.
* **Cancel and Discard** asks for confirmation and removes the temporary download. The trash button beside a paused download does the same. Neither action removes an installed pack, project media or library imports.
* A network interruption keeps the partial file when the response supplied a validator. On a storage error, free space and resume. If Google Drive offers a full replacement, the installer keeps the previous checkpoint until the first nonempty, size-checked chunk arrives. A rejected range, an error page or a connection lost after the headers leaves the old checkpoint alone.
* Before checking free space, the installer clears abandoned extraction files and incomplete downloads that cannot resume, including a partial ZIP whose validator was evicted. It keeps a valid partial download and a complete ZIP even if the complete ZIP has no sidecar. A filesystem read failure stops the retry so the installer can preserve the checkpoint.
* Downloads use a foreground session. iOS can suspend the app in the background or reclaim files in Caches under pressure. An evicted checkpoint requires a new download. This feature does not guarantee uninterrupted background transfer.

## Data path

The archive uses a versioned filename in the app's Caches directory. An [Apple URLSession data delegate](https://developer.apple.com/documentation/foundation/fetching-website-data-into-memory) writes each arriving chunk to that file on its serial queue. The file length gives the resume offset. The sidecar holds a strong ETag when available or the server's Last-Modified date. The transfer asks for identity encoding, sends [Range and If-Range](https://www.rfc-editor.org/rfc/rfc9110.html#section-13.1.5) and checks the status, offsets, version and byte count before appending.

The installer rejects a duplicate before unpacking. It validates the category counts, file types, total declared size and emitted bytes. [ZIPFoundation's streaming extraction API](https://github.com/weichsel/ZIPFoundation/blob/0.9.21/Sources/ZIPFoundation/Archive%2BReading.swift) lets the installer check cancellation during a large entry. Files retain the library's generated IDs and original display names.

The installer stages all 181 files alongside a manifest describing only this pack. One atomic directory rename publishes the collection. An interruption before publication leaves the existing library unchanged. An interruption after publication leaves the pack and its manifest together for recovery. The installer does not replace the user's other library folders or imports. If cancellation races a successful publication, the library shows the installed collection.

## Verification

Run OverlayPackTests and OverlayLibraryTests on the simulator. The offline tests use an eight-byte local URL protocol fixture, tiny generated ZIP entries and temporary library folders. They cover pause and conditional resume, a complete offline retry, rejected ranges, a full response with no body, replacement bytes, unusable and unreadable checkpoints, low storage, staging cleanup, extraction cancellation, interrupted publication, duplicate preflight and preservation of user imports.

Two range probes against the configured Drive URL returned 206 with the expected total of 2,434,113,483 bytes and the same Last-Modified date. The second used If-Range. Only the first eight body bytes were read. No archive was downloaded to disk.

On a phone, verify a complete install, app suspension and termination during transfer and extraction, cancellation near publication, cleanup under real storage pressure, and legacy AVI/WMV playback. After terminating at publication, reopen the library and check that either the previous library or the complete collection appears, with existing user media intact.

## Hosted simulator delivery check

Choose the editor scope and enable `live_overlay` to include the real archive in OverlayLibraryTests. This is off by default. It interrupts after 4 MiB, opens a fresh session, verifies every ZIP entry during extraction and reopens all four folders. Look for `OVERLAY_REVIEW` in the core test log. The format breakdown reports track and image discovery. Discovery alone cannot guarantee playback of every codec. Only the temporary simulator holds the ZIP and media, which the test removes before returning.


## Legacy pack originals

The [first live delivery check](https://github.com/thedatthing123-png/AWIeffect/actions/runs/50008770776/job/154162286962) resumed from 4,276,215 bytes. It recovered all 181 originals in four folders (2,833,277,560 bytes). AVFoundation and ImageIO identified 177. Two raw AVI files and two VC-1 WMV files had no native video track.

The reader opens only the matching silent clips in the installed collection. Selecting one creates a project-local H.264 copy. Closing the panel or choosing Cancel stops conversion. The original remains in the library. The AVI clips contain 19 frames at 30 fps and 32 at 24000/1001 fps. The WMVs carry 150 pictures at 30 fps and 1,551 at 25 fps, despite headers suggesting twice that rate. The live check decodes the MP4s, verifies every timestamp, compares asymmetric bright areas for orientation, and checks the originals still account for the complete pack. No media enters the repository.

For a local Apple build, run `python3 scripts/prepare_overlay_codec.py iphonesimulator` or `python3 scripts/prepare_overlay_codec.py iphoneos` before XcodeGen. Use the host architecture for simulator builds. Delete the SDK's build/overlay-codec subfolder before rebuilding the decoder after source changes. CI caches by source, architecture, SDK and Xcode version. The script builds the [unmodified FFmpeg 9.1 source](https://ffmpeg.org/releases/ffmpeg-9.1.tar.xz) with only local custom I/O, two demuxers and two video decoders. The bridge and build flags are in scripts/overlay_codec and scripts/prepare_overlay_codec.py. The original LGPL text ships as a resource. The project can be rebuilt against a modified library using the same interface.
