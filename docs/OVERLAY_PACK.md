# Molob overlay pack

Open **My Library → Overlays** at the top level. Install downloads the 2.43 GB archive and organizes 181 files into the existing four categories. A fresh install needs about 5.4 GB free, including extraction and a 64 MiB allowance for filesystem and index writes. The installer checks space again before unpacking.

## Interrupting an installation

* **Pause** closes the active transfer and keeps resumable bytes. Reopen My Library and choose **Resume Molob Overlay Pack**. A completed ZIP can resume offline. Pausing during extraction clears the staging directory and starts extraction from the beginning on the next attempt.
* **Cancel and Discard** asks for confirmation and removes the temporary download. The trash button beside a paused download does the same. Neither action removes an installed pack, project media or library imports.
* A network interruption keeps the partial file when the response supplied a validator. On a storage error, free space and resume. If Google Drive changes the representation and returns a complete replacement, the download starts over. A rejected range or Drive error page leaves the old checkpoint alone.
* Downloads use a foreground session. iOS can suspend the app in the background or reclaim files in Caches under pressure. An evicted checkpoint requires a new download. This feature does not guarantee uninterrupted background transfer.

## Data path

The archive uses a versioned filename in the app's Caches directory. An [Apple URLSession data delegate](https://developer.apple.com/documentation/foundation/fetching-website-data-into-memory) writes each arriving chunk to that file on its serial queue. The file length gives the resume offset. The sidecar holds a strong ETag when available or the server's Last-Modified date. The transfer asks for identity encoding, sends [Range and If-Range](https://www.rfc-editor.org/rfc/rfc9110.html#section-13.1.5) and checks the status, offsets, version and byte count before appending.

The installer rejects a duplicate before unpacking. It validates the category counts, file types, total declared size and emitted bytes. [ZIPFoundation's streaming extraction API](https://github.com/weichsel/ZIPFoundation/blob/0.9.21/Sources/ZIPFoundation/Archive%2BReading.swift) lets the installer check cancellation during a large entry. Files retain the library's generated IDs and original display names. Staged files are promoted under the existing index lock. Errors or cancellation before index publication roll back this attempt's promotions. The next attempt clears abandoned staging before its storage check.

## Verification

Run OverlayPackTests and OverlayLibraryTests on the simulator. The tests use an eight-byte local URL protocol fixture, tiny generated ZIP entries and temporary library folders. They cover a paused network request, conditional resume after reopening, a complete offline retry, rejected and replacement responses, low storage, staging cleanup, extraction cancellation, duplicate preflight and preservation of user imports.

Two range probes against the configured Drive URL returned 206 with the expected total of 2,434,113,483 bytes and the same Last-Modified date. The second used If-Range. Only the first eight body bytes were read. No archive was downloaded to disk.

On a phone, verify a complete install, app suspension and termination during transfer and extraction, cancellation near publication, cleanup under real storage pressure, and legacy AVI/WMV playback. A hard kill during the short interval between individual media moves and the index write can still leave unindexed files. The installer deliberately leaves existing library files intact.
