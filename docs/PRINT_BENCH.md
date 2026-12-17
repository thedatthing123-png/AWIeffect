# Print Bench

These seven effects work on images, type and precompositions. For a print with several colors, group the artwork first so a single effect can see the seams. For the white backing, keep the background outside the group. Mix at zero bypasses every pass. Ordinary proof modes keep the original alpha. Plate modes can remove coverage.

## Separations and stock

**Process Proof** (`awi.processProof`) models four process inks. Black Generation moves a fraction of the common dark component into K. Total Ink Limit reserves K and scales the three remaining inks proportionally when necessary. A 200% limit permits two full ink layers in total. Midtone Dot Gain increases apparent coverage most strongly at a half tint. Inspect each separation as dark ink on white paper. Ink Load shows the limited total divided by four. Over Limit marks where the original separation exceeded the budget. The controls follow [Adobe's print separation guidance](https://helpx.adobe.com/content/dam/help/en/indesign/pdf/CS6_PrintGuide.pdf#page=64).

**Color Trap** (`awi.colorTrap`) reduces visible gaps between adjacent inks by spreading missing colorants from the lighter region under the darker one. Use Inspect Trap Plate to see the affected pixels. Start at one or two source pixels, then adjust Minimum Color Step to exclude texture. The shader checks eight directions and four distances. Thin, irregular seams can require a narrower trap. See [Adobe's explanation of color traps](https://helpx.adobe.com/photoshop/desktop/print/create-a-color-trap-for-commercial-printing.html).

**White Underbase** (`awi.whiteUnderbase`) previews transparent artwork printed over a white backing on colored stock. Match Stock to the intended background. Raise Choke until the backing sits just inside the silhouette. Protect Dark Ink reduces backing where all three RGB channels are low. Choose White Plate for a separately compositable backing on transparency. At zero White Ink, Stock Proof shows the print directly on the substrate. See [ScreenPrinting.com's underbase guide](https://help.screenprinting.com/en-US/how-do-you-make-an-underbase-in-illustrator-16484).

**Overprint Palette** (`awi.spotPalette`) takes three chosen inks and generates eight candidate colors including the bare paper. At zero Color Softness, each pixel selects the nearest combination using RGB and luminance error. Softness blends neighboring choices, and each isolated plate carries their weighted ink membership in its alpha. The discrete overprint states draw on the [Neugebauer model for binary color printing](https://itn-web.it.liu.se/~sasgo26/Dig_Halftoning/Literature/ColorPrinting.pdf#page=5).

These are editable RGB simulations. Process plates and overprints use simplified channel arithmetic. They do not measure spectral reflectance, apply a printer ICC profile, write CMYK files or replace a press proof.

## Line and motion tools

**Ink Centerline** (`awi.inkCenterline`) locates paired paper boundaries on four axes and redraws the midpoint of the narrowest pair. Choose a Search Radius just beyond the half width of a typical stroke. Set Ink Below so pencil lines qualify while the background stays clean. Ink Only gives a transparent line layer. The design uses the opposing-boundary idea from [Stroke Width Transform](https://www.microsoft.com/en-us/research/wp-content/uploads/2016/02/201020CVPR20TextDetection.pdf#page=3). The bounded local search can omit wide fills or simplify intersections. It produces pixels, without creating vector paths.

**Relief Plot** (`awi.reliefPlot`) samples the picture along parallel rows and raises each trace according to brightness. Peak Height is measured in row spacings. Set it to one to move white up by one row. Animate Phase through 360° for a single-row scan. Hide Back Lines lets nearer profiles cover those behind them. The overlapping curves use the visual convention of [ridgeline plots](https://plotly.com/blog/ridgeline-plot-guide/). The shader resolves a pixel-wide stroke segment and keeps spacing at least two render pixels.

**Flow Brush** (`awi.flowBrush`) samples the original picture along both directions of a streamline, using an RGB structure tensor to identify contours. Increase Edge Following to preserve coherent edges, rotate Base Angle for flat regions and animate Brush Bias to pull color toward one end. The method draws on [line integral convolution](https://graphics.stanford.edu/papers/flowvis2/). It uses one full-size temporary field and eight integration steps on each side. Short strokes work best on fine or tightly curved detail.

## Verification

Run `AWIeffectTests/PrintBenchTests` on a Metal-capable Apple target. The tests check K reservation and dot gain, trap direction, fractional backing alpha, odd and even stroke centers, profile placement, flow direction, all eight overprint combinations, zero Mix and reverse seeks after serialization. Browser studies provide editable artwork for the seam, backing and centerline examples. Review thin lines at full delivery resolution as well as at preview scale.
