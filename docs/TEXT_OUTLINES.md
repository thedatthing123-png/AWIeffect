# Editable letter outlines

In Text Studio → Layout, move to the desired frame and choose **Create Letter Outlines**. Open Shape → Contents to edit a path, key its points, move a counter, or add stroke trim. Duplicate the layer before restoring if both versions should remain. **Restore Editable Text** returns the original wording, fonts, styles and animators, discards the path edits after confirmation and is undoable.

The layer's ID, order, transformations, parenting and effect stack stay in place. Each Core Text contour is editable. A closed curve retains the final incoming tangent on its first vertex. Adjacent contours of a glyph share the first visible contour's paint and a winding fill, so the counters of two neighboring letters remain independent. Separating that group in the contents list breaks the shared fill. Path guides stay reserved as text guides.

A snapshot captures the current glyph placement, path following, scramble, repeats and solid tint. A gradient starts from its first stop. Pixel styling, texture, moving glyph effects and extrusion are not baked into paths. A perspective-turned glyph approximates the projected curve by transforming the controls. Flat glyphs retain exact cubic controls. The operation refuses color glyphs, extruded titles, empty frames and oversized outlines before changing the project.

References include [Adobe's shape and text workflow](https://helpx.adobe.com/after-effects/using/creating-shapes-masks.html) and [Core Text glyph paths](https://developer.apple.com/documentation/coretext/ctfontcreatepathforglyph(_:_:_:)). Run TextOutlineTests for closed tangent, hollow counter, persistence and undo coverage.
