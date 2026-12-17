# Map Bench

These four native effects work with a second layer. Open the effect card and select its named guide. Position that layer in the composition to register the plates. It can be hidden, and its own precomposition can contain editable ramps, masks, type or animation. An adjustment layer can process the visible composite through the same guide. Removing the link, deleting the guide or setting Amount to zero leaves the incoming picture unchanged.

## Coordinate Map

Apply Coordinate Map to the picture being warped. Link a coordinate plate whose red channel gives the horizontal source position and whose green channel gives the vertical position. Each output pixel looks up one absolute location. A constant field pulls the same point into every covered pixel. This is useful for reusing a tracked surface replacement or applying a custom warp across several shots.

- Bottom Left makes green increase upward. Top Left makes green increase downward.
- With Image Edges, pixel centers for a top-left identity map are `((x + 0.5) / width, (y + 0.5) / height)`. With Pixel Centers, use `(x / (width - 1), y / (height - 1))` on dimensions larger than one. Endpoints refer to the original layer rectangle inside effect padding.
- Animate Warp to travel between locations. Animate Amount to dissolve the two images. The guide’s coverage scales the dissolve.
- Linear uses one bilinear sample. Adaptive and Fine estimate the local footprint from adjacent coordinates and integrate up to four or sixteen samples respectively. At a sharp UV cut the shorter one-sided estimate limits streaking. Strong minification can still alias.
- Use a precise map in the editor’s working RGB values. A lossy, color-corrected or low-bit-depth plate can shift the result. This tool does not add a raw EXR loader or undo an upstream color transform.

The mapping follows the absolute UV workflow in [Foundry’s STMap guide](https://learn.foundry.com/nuke/15.1v4/content/reference_guide/transform_nodes/stmap.html). The sampling design draws on [MIT’s treatment of backward mapping and resampling](https://people.csail.mit.edu/fredo/comp-photo-book/03-basic-image-processing-and-isp-08-resampling.html).

## Channel Splice

Use Channel Donor to repair one damaged color channel from a registered second take or to assemble working masks into RGB. Each output channel can use a source or donor component, luma, alpha, black or white. The original source coverage remains intact.

For a matte packed into blue, set Blue Output to Donor Alpha and Donor Coverage to Raw Channels. This stores a half-covered edge as 0.5. Fade by Alpha would blend that value with the original blue, useful when patching color through the donor’s cutout. In Raw Channels, a transparent donor supplies zero RGB and zero alpha, so its transparent portions can deliberately write zero. This is RGB routing within the editor’s existing image format. It adds no auxiliary file channels.

The two-input routing model is informed by [Foundry’s ShuffleCopy reference](https://learn.foundry.com/nuke/17.0v2/content/reference_guide/channel_nodes/shufflecopy.html).

## Frequency Graft

Link a Detail Plate that contains the surface texture to transfer. Start with Luma and a small Separation Radius. Raise the radius to include broader features. Use RGB for color detail, or Chroma to isolate the residual after removing luma. A negative Donor Detail reverses the sign of the transferred detail.

The shader subtracts the Gaussian low pass from straight color on each plate. The low pass divides blurred premultiplied RGB by blurred alpha, keeping a flat cutout from developing a dark rim. Replace Detail subtracts the source band before the donor band is added. At 100% replacement and 100% donor gain, identical aligned plates reproduce the original. A zero replacement skips the source blur. Maximum Change limits the largest channel excursion and scales the others proportionally. The donor’s coverage gates the operation. Pre-align moving shots to prevent texture sliding.

The two-band workflow builds on [Adobe’s frequency separation overview](https://www.adobe.com/products/photoshop/frequency-separation).

## Blend Ranges

Place type or graphics above a textured shot. Link the shot as Underlying Plate. With the defaults, its dark features show through the artwork. Move Underlying Fade Out and Underlying White inward to reveal the brightest features too. Inspect Matte shows the range overlap within the artwork. Hold Out reverses which tones survive.

Each plate has its own luma or RGB component selector. Black to Fade In raises coverage and Fade Out to White lowers it. Each handle pair is sorted independently. Coincident handles produce a hard cutoff that includes the endpoint. The two plates’ weights multiply. Guide opacity blends the processed result back toward the source. Use a fully covered guide for a strict matte. This selection uses an explicit linked layer, so a group of several backing plates should first be precomposed.

This workflow draws on [Adobe’s split Blend If ranges](https://helpx.adobe.com/photoshop/desktop/create-manage-layers/apply-layer-effects/use-advanced-blending-options.html).

## Verification

Run `AWIeffectTests/MapBenchTests` on a Metal-capable simulator or device. The tests exercise half-float textures, opaque and fractional coverage, seam filtering, band and channel isolation, hard and soft thresholds, keyframes, hidden guides on footage and adjustments, linked precompositions at thumbnail size, still PNG encoding in memory, save and reopen, reverse scrubbing and guide deletion. They do not validate third-party file interchange, external plug-in equivalence or a full movie encode.
