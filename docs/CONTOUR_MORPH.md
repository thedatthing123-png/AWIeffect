# Matching Bézier paths by distance

Use **Morph** on a keyed path in Shape Contents or on a keyed mask. This is an explicit edit. Opening or playing an older project keeps its original interpolation, including the halfway switch between keys with unequal point counts.

## Choosing a match

- **Match all path keys** uses the existing compact match. It brings every key up to the largest input point count, then aligns neighboring keys. Try it first when keeping the fewest possible control points matters.
- **Match by distance → Align start and direction** shares the positions of all authored corners across the keys. Use it when a short edge bulges during a morph, a curve has extra knots, or a path runs backwards. The first key retains its original direction and first point.
- **Match by distance → Keep chosen starts and directions** honors each key’s point order. Use this when automatic alignment moves the wrong feature or the start of a trimmed stroke. Move to a key, use Previous start point or Next start point on a closed outline, and use Reverse direction if needed. Repeat for the other keys, then choose this option.

For example, split the short edge of a wide rectangle at the second key. The compact match may place the corresponding point on a long edge of the first rectangle. The distance match adds the point at the same fraction of the perimeter, keeping the sides straight throughout.

The resulting points and handles are ordinary editable path data. Scrub the span and undo the match if a different starting point works better. Start and direction affect trim, taper and text on a path. For a symbol with a hole, match the outer and inner paths separately. Existing Merge Paths operations remain in place.

## Geometry and limits

Automatic alignment compares 24 evenly spaced perimeter samples, including one extra endpoint for open paths. It centers each sample set and divides by the contour length, then tries both directions and every authored closed start against the sparsest key. After inserting points, it restores the first key’s seam and direction across the whole track. A rotated or symmetric shape can have several plausible alignments. The manual option avoids guessing in that case.

The matcher integrates cubic speed with five-point Gaussian quadrature in 16 intervals per segment. It collects the normalized distances of the original vertices from every key. Matches within one ten-millionth of the perimeter are treated as one cut. For each missing cut, bisection locates the cubic parameter and de Casteljau subdivision preserves the curve. The original endpoints stay fixed. Handles adjacent to cuts shorten to represent the original curve on each smaller span.

A match may add more points than the most detailed source. The operation rejects mixed closure, collapsed or nearly coincident segments, nonfinite path lengths and work exceeding the following bounds. Rejection leaves all keys intact.

| Limit | Maximum |
| --- | ---: |
| Keys | 256 |
| Input points across the track | 8,192 |
| Points per input or output contour | 512 |
| Output points across the track | 16,384 |

Matching runs once when requested. It changes key values and retains key IDs, times, holds and easing. It does not infer semantic landmarks, connect unrelated subpaths, or create and remove holes over time. Use separate path components and staged masks for changes in topology.

## Checks

Run `AWIeffectTests/ContourMorphTests` and `AWIeffectTests/RenewCanvasTests/testContourMatchKeepsCubicAndRestoresDirection`. The new tests include a three-key union on a closing cubic, a 1/120-second eased span, hold timing, project-value round trips, manual order, translation and scale, rejection without mutation and undo with an independent hole and subtract operation.

An isolated Swift run exercised the actual path math on 1,344 equivalent pairs. The fixtures use a 200 × 40 rectangle, a 170 × 110 ellipse and an open two-segment cubic. Each segment was split at eight parameters from 0.001 through 0.999. The comparison covers each closed start, both directions and both key orders. The maximum Euclidean discrepancy between paired vertex positions or relative handles was 1.91 × 10⁻⁹ px after matching by distance. The compact match reached 142.42 px on this particular sweep.

For the rectangle with a split at parameter 0.27 on the short edge, 101 samples per segment at the midpoint showed a maximum distance from the intended boundary of 2.45137 px with the compact match and less than 10⁻¹² px with the distance match. These are geometric measurements before rasterization. They do not predict how artists will want different silhouettes to correspond.
