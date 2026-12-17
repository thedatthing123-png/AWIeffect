# Render Preview

Turn on **Preview Quality → Render Preview**, choose the quality and set an optional work area. Play prepares frames in order and starts from the first included frame. The out marker includes its frame. Stop or scrub to interrupt preparation. Playing again reuses completed frames from the same rendition. Switching off returns to adaptive playback. Export always renders the editable project.

Gray indicates no prepared frame. Blue indicates a proxy or work in progress. Green requires completed GPU work, successful intermediate allocations and a fully written frame. The status counts disk-backed frames, so a memory warning can drop textures without turning a valid disk copy gray.

## Frame lifetime

The revision, clear counter, work area, viewport, pan, zoom, scale and rendered dimensions identify a rendition. A viewport change invalidates pending work immediately, even before the next drawable is available. Discard clears the ready set before notifying observers. The monitor accepts updates only from its attached preview. A late free-space probe cannot overwrite a newer estimate from the active writer.

The cache keeps a bounded window of up to 12 textures within a 64 MiB target and one unlinked, fixed-stride RGBA16Float file. Transfers use at most 1 MiB of whole rows at a time. A frame number maps to a physical slot only after all rows succeed. Interrupting a replacement leaves the original slot readable. A failed append truncates its temporary tail.

When Play resumes, the I/O queue compares completed slots with the main thread's published frame set. An abandoned write or a frame awaiting repair releases a slot for reuse. A seek to an unwritten frame reports a cache miss. Existing frames remain usable across pauses and low-space failures.

## Storage and verification

The file limit is 1 GiB, with 256 MiB of free space reserved. The estimate credits slots already allocated to this rendition. If another process consumes space mid-run, preparation stops, the status updates and completed frames stay available. Free space and press Play to continue, or shorten the range or reduce quality to prepare a smaller rendition.

Run **RenderPreviewTests** and **ResponsivePreviewTests** on an Apple simulator with Metal. Targeted checks cover cancelled replacement with different pixels, out-of-order access, stop between disk commit and UI publication, exact storage boundaries, low-space retry, stale callbacks and cache clearing. The existing dense AWI, AEP and XML checks compare cold and warm pixels and full-size exports. On a phone, measure sustained playback, longest seeks, thermal behavior and audio sync with real footage. A simulator pass alone does not establish those performance limits.
