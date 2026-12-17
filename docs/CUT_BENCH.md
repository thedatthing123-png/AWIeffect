# Cut Bench

Overlap the two shots and put a Cut Bench transition on the upper shot. Keyframe **Progress** from 0 to 100 across the overlap. **Exit** starts with the original picture and ends fully clear. **Enter** reverses that movement. The lower layer supplies the incoming picture through normal alpha compositing. Place an effect on a precomp to move a group of layers as one shot.

All five effects evaluate the progress track at the current frame. Easing applies before direction reversal. There is no history buffer or random seed. Use linear progress for accurate placement of Line Time and Peak Time. With custom easing, these values mark positions on the eased curve. An adjustment layer processes the composite beneath it, so keep a background outside that adjustment if it must remain visible.

## Five cuts

| Effect | Starting point | What to look for |
| --- | --- | --- |
| **Texture Dissolve** (`awi.textureDissolve`) | Try 18 frames, Detail Scale 7 px, Separation +1.8. | Flat fields give way first while hair, type and high-frequency texture remain. Negative Separation reverses that order. Zero produces a regular opacity fade. |
| **Palette Relay** (`awi.paletteRelay`) | Set First Hue to the color you want to release. Try 0° for red, 120° for green or 240° for blue. | A hue and its complement leave at opposite ends of the cut. Neutral Timing places desaturated areas separately. At zero Stagger all colors fade together. |
| **Nodal Pan** (`awi.nodalPan`) | Try 10 frames with a 79° lens and a 9% shutter. Set both Shutter and Sensor Readout to zero to check the projection. | The virtual camera pans about its optical center. Framing changes faster at the edges. Positive horizontal camera motion sends the outgoing picture left. The incoming layer stays fixed unless animated separately. |
| **Raster Collapse** (`awi.rasterCollapse`) | Try 16 frames. Set Line Time to 62.5% for the narrowest line at frame 10, then move the Anchor. | The image contracts along one axis and then the other. Beam Width determines the narrow dimension. The line contains filtered source colors. Phosphor Gain brightens existing signal and keeps black dark. |
| **Print Flash** (`awi.printFlash`) | Try 12 frames with Peak Time at 33.3%, then match Diffusion to the size of the highlights. | Bright source regions drive a tinted exposure pulse that spreads into neighboring detail. The alpha fades on a separate curve. No pixels are painted beyond the existing matte. |

## Design and limits

- Texture Dissolve uses an alpha-normalized low pass and residual contrast to weight two timing curves. The scale separation is informed by [Burt and Adelson's multiresolution blending work](https://persci.mit.edu/pub_abstracts/spline83_abs.html). It uses a single scale and retains the original pixel colors. Fine noise can register as detail.
- Palette Relay measures angular proximity in an opponent-color plane, drawing on [chroma key angle controls](https://docs.blender.org/manual/en/latest/compositing/types/keying/chroma_key.html). A smooth chroma threshold suppresses unstable hue near gray. The timing curves have bounded slopes at both endpoints.
- Nodal Pan uses the rotation-only camera mapping described in [Szeliski, Computer Vision, section on pure camera rotation](https://people.ciirc.cvut.cz/~hlavac/teaching/F7DIAOP-DoktorskyFBMI/2020-09SzeliskiBookCompVisionDraft.pdf#page=528). Its field of view spans the layer projected onto the chosen axis. It integrates up to 17 shutter poses of the same source frame and applies a bounded prefilter. No depth or additional source times are read. Very long exposures can soften or repeat fine detail.
- Raster Collapse borrows the appearance of [lost vertical deflection in a CRT](https://www.repairfaq.org/samnew/tvfaq/tvsinghli.htm). It reduces only the contracting dimensions in half-size steps and blends neighboring levels. A one-render-pixel minimum protects the line. The electronic timing and brightness are stylized.
- Print Flash draws on the editing role of [dip-to-white and additive dissolves](https://helpx.adobe.com/premiere/desktop/add-video-effects/effects-and-transitions-library/list-of-video-dissolve-transitions.html). The exposure control scales the pulse in the effect's working RGB values. It is an artistic response without calibrated film sensitometry.

## Verification

The browser preview pairs the local image with a tighter, cool-toned version of the same asset. Its 0–100 sweep affects only the outgoing shot. Run `AWIeffectTests/CutBenchTests` on a Metal-capable Apple target for numerical pixel checks, empty and partial mattes, offset anchors, both directions, easing, timeline reopening and reverse seeks. Review the five sweeps on real moving footage before making a delivery-quality claim.
