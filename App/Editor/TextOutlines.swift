import CoreText
import CoreGraphics
import Foundation
import simd

/// A layout snapshot. Never flatten the font's quadratic and cubic handles
/// into a cloud of line points. The live title stays in the same layer.
enum TextOutlines {
    enum Failure: LocalizedError {
        case locked, empty, color, complex, solid
        var errorDescription: String? {
            switch self {
            case .locked: return "Select an unlocked text layer."
            case .empty: return "Move to a frame with visible letters."
            case .color: return "This title contains a bitmap or color glyph. Put that character on a separate layer first."
            case .complex: return "Split this title into shorter lines before outlining it."
            case .solid: return "Switch off extruded text to create flat letter outlines."
            }
        }
    }

    static func paths(_ cg: CGPath, centeredAt center: CGPoint, matrix: simd_double3x3) -> [BezierPath] {
        var paths = [BezierPath](), verts = [PathVertex]()
        func map(_ p: CGPoint) -> Vec2 {
            let q = matrix * SIMD3(Double(p.x - center.x), Double(center.y - p.y), 1)
            return Vec2(q.x / q.z, q.y / q.z)
        }
        func finish() {
            if verts.count > 1, verts.last!.point == verts[0].point {
                let last = verts.removeLast()
                verts[0].inTangent = last.inTangent
            }
            if verts.count > 1 { paths.append(BezierPath(vertices: verts)) }
            verts.removeAll(keepingCapacity: true)
        }
        cg.applyWithBlock { element in
            let p = element.pointee.points
            switch element.pointee.type {
            case .moveToPoint:
                finish()
                verts.append(PathVertex(point: map(p[0])))
            case .addLineToPoint:
                verts.append(PathVertex(point: map(p[0])))
            case .addQuadCurveToPoint:
                guard let start = verts.last?.point else { return }
                let control = map(p[0]), end = map(p[1])
                verts[verts.count - 1].outTangent = (control - start) * (2.0 / 3.0)
                verts.append(PathVertex(point: end, inTangent: (control - end) * (2.0 / 3.0)))
            case .addCurveToPoint:
                guard let start = verts.last?.point else { return }
                let end = map(p[2])
                verts[verts.count - 1].outTangent = map(p[0]) - start
                verts.append(PathVertex(point: end, inTangent: map(p[1]) - end))
            case .closeSubpath: finish()
            @unknown default: break
            }
        }
        finish()
        return paths
    }

    static func snapshot(_ layer: Layer, at time: Double, beats: [Double] = []) throws -> [ShapeContent] {
        guard !layer.isLocked, layer.content == .text, let title = Renderer.renderTextData(layer, time: time)
        else { throw Failure.locked }
        guard title.text3D == nil else { throw Failure.solid }
        guard title.string.utf16.count <= 2048 else { throw Failure.complex }
        let layout = TextEngine.shared.layout(title, time: time)
        let states = TextEngine.glyphStates(title, layout: layout, time: time, beats: beats)
        let copies = TextEngine.repeats(title, layout: layout, states: states, time: time)
        let track = PathTrack.forText(title, layer: layer, time: time)
        let chars = Array(title.string)
        let fill = title.style?.fills.last(where: { $0.isEnabled })
        var result = [ShapeContent]()
        var points = 0
        // The vector stack draws back to front. Keep overlapping pairs and repeats in that order.
        for index in (0..<(copies.count + layout.glyphs.count)).reversed() {
            let i = index < copies.count ? copies[index].source : index - copies.count
            let st = index < copies.count ? copies[index].state : states[i]
            let source = layout.glyphs[i]
            guard !source.isSpace, st.opacity > 0.001 else { continue }
            let glyph = Renderer.displayedGlyph(source, st, chars, Int(floor(time * 20)))
            guard let pose = TextEngine.placement(glyph, st, layout: layout, track: track) else { continue }
            guard !glyph.isColor, let cg = CTFontCreatePathForGlyph(glyph.font, glyph.glyph, nil) else {
                if glyph.halfSize.x == 0 && glyph.halfSize.y == 0 { continue }
                throw Failure.color
            }
            var id = glyph.glyph
            var box = CGRect.zero
            CTFontGetBoundingRectsForGlyphs(glyph.font, .horizontal, &id, &box, 1)
            let contours = paths(cg, centeredAt: CGPoint(x: box.midX, y: box.midY), matrix: pose)
            let group = UUID()
            let char = chars.indices.contains(glyph.charIndex) ? String(chars[glyph.charIndex]) : "Glyph"
            let color = st.color.hueShifted(st.hueShift)
            let ink = fill?.colors.first?.value(at: time).hueShifted(st.hueShift) ?? color
            for (n, path) in contours.enumerated() {
                points += path.vertices.count
                guard points <= 8192, result.count < 256,
                      path.vertices.allSatisfy({ v in
                          [v.point, v.inTangent, v.outTangent].allSatisfy { abs($0.x) < 1e6 && abs($0.y) < 1e6 }
                      }) else { throw Failure.complex }
                var c = ShapeComponent()
                c.path = Animated(path)
                c.fill = Animated(RGBA.lerp(ink, color, st.tintMix))
                c.opacity = Animated(st.opacity * st.fillOpacity * (fill?.opacity.value(at: time) ?? 100))
                let label = "\(char) · \(glyph.charIndex + 1)" + (contours.count > 1 ? " / \(n + 1)" : "")
                result.append(ShapeContent(name: label, component: c, outlineGroup: contours.count > 1 ? group : nil))
            }
        }
        if result.isEmpty { throw Failure.empty }
        return result
    }
}

extension EditorState {
    func createLetterOutlines() throws {
        guard let l = selectedLayer, !textTyping else { throw TextOutlines.Failure.locked }
        let items = try TextOutlines.snapshot(l, at: currentTime, beats: project.markers + (project.detectedBeatTimes ?? []))
        pause()
        mutate("Create Letter Outlines") { p in
            guard let index = p.layers.firstIndex(where: { $0.id == l.id }) else { return }
            // Give a fresh title the same stable letter identifiers it will
            // have after a save, including targets for color spans and styles.
            var source = l.text
            if source?.counter == nil { source?.migrateToCharIDs() }
            p.layers[index].outlineText = source
            p.layers[index].text = nil
            p.layers[index].content = .shape(.path)
            p.layers[index].shapeContents = items
        }
        selectedShapeContentID = items.first?.id
        panel = .shape
    }

    func restoreOutlineText() {
        guard let l = selectedLayer, let source = l.outlineText, !l.isLocked else { return }
        pause()
        mutate("Restore Editable Text") { p in
            guard let i = p.layers.firstIndex(where: { $0.id == l.id }) else { return }
            p.layers[i].text = source
            p.layers[i].outlineText = nil
            p.layers[i].content = .text
            p.layers[i].shapeContents = nil
            p.layers[i].shapeOps = nil
            p.layers[i].path = nil
        }
        selectedShapeContentID = nil
        panel = .text
    }
}
