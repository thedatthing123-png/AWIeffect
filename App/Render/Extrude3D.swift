import Foundation
import UIKit
import simd
import SceneKit

/// Turns 2D layers into real extruded 3D geometry (Alight Motion "3D element" style).
enum Extrude3D {
    /// Keep malformed imports out of SceneKit's tessellator. Validate the
    /// flattened area as well as control points (a diagonal can have large bounds).
    static func canExtrude(_ paths: [BezierPath]) -> Bool {
        guard !paths.isEmpty, paths.count <= 1024 else { return false }
        var remaining = 32768
        for path in paths {
            guard path.closed, path.vertices.count >= 2, path.vertices.count <= remaining else { return false }
            remaining -= path.vertices.count
            for v in path.vertices {
                for q in [v.point, v.point + v.inTangent, v.point + v.outTangent] {
                    guard q.x.isFinite, q.y.isFinite, abs(q.x) <= 1_000_000, abs(q.y) <= 1_000_000 else { return false }
                }
            }
            let area = path.segments(stepsPerCurve: 8).reduce(0.0) { sum, s in
                sum + Double(s.x) * Double(s.w) - Double(s.y) * Double(s.z)
            }
            guard area.isFinite, abs(area) > 0.0001 else { return false }
        }
        return true
    }

    /// Groups and precomps render their own live children. Reject recursive or
    /// missing links before enabling 3D, including cycles in imported projects.
    static func validContainer(_ root: Layer, in project: Project) -> Bool {
        let library = Dictionary(project.precomps.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var comps: Set<UUID> = [project.id]
        var groups = Set<UUID>()
        var completed = Set<UUID>()
        func visit(_ layer: Layer, _ scope: Project, _ depth: Int) -> Bool {
            guard depth <= 12 else { return false }
            if layer.isGroup {
                guard groups.insert(layer.id).inserted else { return false }
                defer { groups.remove(layer.id) }
                for child in scope.layers where child.groupID == layer.id {
                    guard visit(child, scope, depth + 1) else { return false }
                }
            }
            if case .precomp(let id) = layer.content {
                if completed.contains(id) { return true }
                guard comps.insert(id).inserted, let child = library[id],
                      child.width > 0, child.height > 0 else { return false }
                defer { comps.remove(id) }
                for part in child.layers where part.groupID == nil {
                    guard visit(part, child, depth + 1) else { return false }
                }
                completed.insert(id)
            }
            return true
        }
        return visit(root, project, 0)
    }

    static func wallSliceCount(span: Double) -> Int {
        guard span.isFinite else { return 3 }
        return Int(min(700, max(3, (span / 0.6).rounded(.up))))
    }

    /// Outline of any shape layer as a bezier in layer-local px (y down), including polygons and stars.
    static func outline(_ layer: Layer, time: Double) -> BezierPath? {
        guard case .shape(let k) = layer.content else { return nil }
        let s = layer.size.value(at: time)
        switch k {
        case .path: return layer.path?.value(at: time)
        case .ellipse: return .ellipse(size: s)
        case .rectangle: return .rectangle(size: s)
        case .polygon, .star:
            let sides = layer.sides.value(at: time)
            guard sides.isFinite, sides <= 4096 else { return nil }
            let n = Int(max(3, sides.rounded()))
            let star = k == .star
            let count = star ? n * 2 : n
            let inner = layer.innerRatio.value(at: time)
            let pts = (0..<count).map { i -> Vec2 in
                let a = -Double.pi / 2 + Double(i) * 2 * .pi / Double(count)
                let r = star && i % 2 == 1 ? inner : 1
                return Vec2(cos(a) * s.x / 2 * r, sin(a) * s.y / 2 * r)
            }
            return BezierPath(vertices: pts.map { PathVertex(point: $0) })
        }
    }

    /// UIKit path (y up, as SceneKit expects) from a layer-local bezier.
    static func uiPath(_ p: BezierPath) -> UIBezierPath {
        let u = UIBezierPath()
        guard let first = p.vertices.first else { return u }
        func f(_ v: Vec2) -> CGPoint { CGPoint(x: v.x, y: -v.y) }
        u.move(to: f(first.point))
        let n = p.vertices.count
        for i in 0..<(p.closed ? n : n - 1) {
            let a = p.vertices[i], b = p.vertices[(i + 1) % n]
            if a.outTangent == .zero && b.inTangent == .zero { u.addLine(to: f(b.point)) }
            else { u.addCurve(to: f(b.point), controlPoint1: f(a.point + a.outTangent), controlPoint2: f(b.point + b.inTangent)) }
        }
        u.close()
        return u
    }

    /// Silhouette of an image's alpha as closed polygons (y up, centered on the opaque bounds), plus the crop
    /// rectangle (pixels) those bounds cover so the front texture lines up.
    static func alphaOutline(_ image: CGImage, maxSide: Int = 220, threshold: UInt8 = 110) -> (path: UIBezierPath, crop: CGRect)? {
        guard (2...1024).contains(maxSide), image.width > 0, image.height > 0 else { return nil }
        let sc = min(1, Double(maxSide) / Double(max(image.width, image.height)))
        let w = max(2, Int(Double(image.width) * sc)), h = max(2, Int(Double(image.height) * sc))
        var px = [UInt8](repeating: 0, count: w * h * 4)
        let drawn = px.withUnsafeMutableBytes { buffer -> Bool in
            guard let ctx = CGContext(data: buffer.baseAddress, width: w, height: h, bitsPerComponent: 8,
                                      bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard drawn else { return nil }
        // Read actual alpha, not luminance: a black opaque silhouette is still solid geometry.
        func inside(_ x: Int, _ y: Int) -> Bool {
            x >= 0 && y >= 0 && x < w && y < h && px[((h - 1 - y) * w + x) * 4 + 3] >= threshold
        }
        var minX = w, minY = h, maxX = -1, maxY = -1
        for y in 0..<h { for x in 0..<w where inside(x, y) { minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y) } }
        guard maxX >= minX else { return nil }

        // Directed pixel-boundary edges (inside on the right going clockwise in y-down space), then chain them.
        var next: [Int: [Int]] = [:]
        func key(_ x: Int, _ y: Int) -> Int { y * (w + 1) + x }
        for y in minY...maxY { for x in minX...maxX where inside(x, y) {
            if !inside(x, y - 1) { next[key(x, y), default: []].append(key(x + 1, y)) }
            if !inside(x + 1, y) { next[key(x + 1, y), default: []].append(key(x + 1, y + 1)) }
            if !inside(x, y + 1) { next[key(x + 1, y + 1), default: []].append(key(x, y + 1)) }
            if !inside(x - 1, y) { next[key(x, y + 1), default: []].append(key(x, y)) }
        } }
        // A noisy matte can generate hundreds of thousands of triangles.
        guard next.count <= 16384 else { return nil }
        let cx = Double(minX + maxX + 1) / 2, cy = Double(minY + maxY + 1) / 2
        let path = UIBezierPath()
        path.usesEvenOddFillRule = true
        var contours = 0
        while let start = next.keys.first {
            contours += 1
            guard contours <= 1024 else { return nil }
            var loop: [Vec2] = []
            var cur = start
            while var outs = next[cur], !outs.isEmpty {
                let to = outs.removeLast()
                next[cur] = outs.isEmpty ? nil : outs
                loop.append(Vec2(Double(cur % (w + 1)), Double(cur / (w + 1))))
                cur = to
                if cur == start { break }
            }
            next[start] = next[start]?.isEmpty == true ? nil : next[start]
            guard cur == start, loop.count >= 4 else { return nil }
            // Chaikin smoothing knocks the pixel stairs off.
            var pts = loop
            for _ in 0..<2 {
                var o: [Vec2] = []
                for i in pts.indices { let a = pts[i], b = pts[(i + 1) % pts.count]; o.append(a * 0.75 + b * 0.25); o.append(a * 0.25 + b * 0.75) }
                pts = o
            }
            path.move(to: CGPoint(x: pts[0].x - cx, y: -(pts[0].y - cy)))
            for p in pts.dropFirst() { path.addLine(to: CGPoint(x: p.x - cx, y: -(p.y - cy))) }
            path.close()
        }
        guard !path.isEmpty else { return nil }
        let dx = Double(image.width) / Double(w), dy = Double(image.height) / Double(h)
        let crop = CGRect(x: Double(minX) * dx, y: Double(minY) * dy,
                          width: Double(maxX - minX + 1) * dx, height: Double(maxY - minY + 1) * dy)
        return (path, crop)
    }

    /// Extruded SceneKit geometry for an options set (shape outline or image silhouette), or nil for text/models.
    static func geometry(_ o: Model3DOptions, mediaURL: (String) -> URL) -> (geometry: SCNGeometry, front: SCNMaterial?)? {
        guard o.extrusion.isFinite, (0...100000).contains(o.extrusion),
              o.chamfer.isFinite, o.chamfer >= 0 else { return nil }
        if let contours = o.shapeContours {
            guard canExtrude(contours) else { return nil }
            let u = UIBezierPath()
            for p in contours { u.append(uiPath(p)) }
            let s = SCNShape(path: u, extrusionDepth: CGFloat(o.extrusion))
            s.chamferRadius = CGFloat(min(o.chamfer, o.extrusion / 2))
            return (s, nil)
        }
        if let p = o.shapePath {
            guard canExtrude([p]) else { return nil }
            let s = SCNShape(path: uiPath(p), extrusionDepth: CGFloat(o.extrusion))
            s.chamferRadius = CGFloat(min(o.chamfer, o.extrusion / 2))
            return (s, nil)
        }
        if let f = o.imageFile, let img = UIImage(contentsOfFile: mediaURL(f).path)?.cgImage,
           let out = alphaOutline(img) {
            // Scale the silhouette back to source pixels so depth/bevel keep their meaning.
            let k = out.crop.width / max(out.path.bounds.width, 1)
            out.path.apply(CGAffineTransform(scaleX: k, y: k))
            out.path.flatness = 0.6
            let s = SCNShape(path: out.path, extrusionDepth: CGFloat(o.extrusion))
            s.chamferRadius = CGFloat(min(o.chamfer, o.extrusion / 2))
            var front: SCNMaterial?
            if let cropped = img.cropping(to: out.crop) {
                let m = SCNMaterial()
                m.diffuse.contents = UIImage(cgImage: cropped)
                m.lightingModel = .physicallyBased
                m.roughness.contents = o.roughness
                m.metalness.contents = 0.0
                front = m
            }
            return (s, front)
        }
        return nil
    }
}

extension EditorState {
    /// Converts the selected shape / text / image / drawing into a real extruded 3D object; video becomes a thick 3D card.
    func makeSelected3DObject() {
        guard let l = selectedLayer, !l.isLocked, !l.isNull, !l.isAudioOnly else { return }
        let t = currentTime
        let scale = l.transform.scale.value(at: t)
        let size = Renderer.layerHalfSize(l, time: t)
        guard scale.x.isFinite, scale.y.isFinite, abs(scale.x) > 1e-6, abs(scale.y) > 1e-6,
              size.x.isFinite, size.y.isFinite, min(size.x, size.y) > 0, max(size.x, size.y) <= 1_000_000 else {
            recoveryNotice = "Give this layer a visible size and a nonzero scale before converting it."
            return
        }
        if let parent = l.parentID {
            guard let frame = Renderer.parentAffine(parent, in: project, time: t),
                  frame.m.determinant.isFinite, abs(frame.m.determinant) > 1e-9 else {
                recoveryNotice = "Check the parent transform before converting this layer."
                return
            }
        }
        var o = Model3DOptions()
        o.yaw = Animated(-28); o.pitch = Animated(14)
        o.metalness = 0.15; o.roughness = 0.45
        switch l.content {
        case .shape:
            let paths: [BezierPath]
            if let items = l.shapeContents {
                paths = ShapeContentsRenderer.evaluate(items, time: t).flatMap { draw in
                    draw.paths.map { path in
                        let p = path.mapped(draw.matrix)
                        return l.shapeOps.map { ShapeOpsMath.apply($0, to: p, time: t) } ?? p
                    }
                }
            } else {
                guard let p = Extrude3D.outline(l, time: t) else { recoveryNotice = "Choose a closed shape to extrude."; return }
                paths = [l.shapeOps.map { ShapeOpsMath.apply($0, to: p, time: t) } ?? p]
            }
            if l.shapeContents != nil || l.shapeOps?.repeater != nil {
                let copies = l.shapeOps?.repeater.map { ShapeOpsMath.copies($0, time: t) } ?? [(matrix_identity_double3x3, 1.0)]
                guard copies.count <= 1024, paths.count <= 1024 / max(1, copies.count),
                      paths.reduce(0, { $0 + $1.vertices.count }) <= 32768 / max(1, copies.count) else {
                    recoveryNotice = "This outline has too many repeated vertices. Simplify the artwork or use the live 3D layer switch."
                    return
                }
                o.shapeContours = copies.flatMap { m, opacity in opacity > 0 ? paths.map { $0.mapped(m) } : [] }
            } else {
                o.shapePath = paths.first
            }
            let contours = o.shapeContours ?? o.shapePath.map { [$0] } ?? []
            guard Extrude3D.canExtrude(contours) else {
                recoveryNotice = "The outline is empty, open, too complex or has no area. Repair it or use the live 3D layer switch."
                return
            }
            o.color = Animated(l.fill.value(at: t))
            o.extrusion = max(10, min(l.size.value(at: t).x, l.size.value(at: t).y) * 0.25)
            o.chamfer = o.extrusion * 0.12
        case .text:
            guard let d = l.text?.resolved(at: t), !d.string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                recoveryNotice = "Enter some text before making a 3D object."
                return
            }
            o.text = d.string; o.fontName = d.fontName
            o.color = Animated(d.fill.value(at: t))
        case .image(let file, _, _):
            guard let image = UIImage(contentsOfFile: mediaURL(file).path)?.cgImage, Extrude3D.alphaOutline(image) != nil else {
                recoveryNotice = "This image is missing, transparent or too detailed to extrude. A live 3D layer preserves the original alpha."
                return
            }
            o.imageFile = file
            o.color = Animated(RGBA(0.85, 0.85, 0.9))
            o.extrusion = 40; o.chamfer = 3
        case .video, .precomp, .solid:
            guard Extrude3D.validContainer(l, in: project) else {
                recoveryNotice = "A nested group or composition is missing, recursive or too deep. Repair the link before converting it."
                return
            }
            mutate("Make 3D") { p in
                guard let i = p.layers.firstIndex(where: { $0.id == l.id }) else { return }
                p.layers[i].is3D = true
                // Containers stay live and initially flat. A 40 px wall used to
                // invoke dozens of full-frame passes for a transparent scene.
                if l.isGroup { return }
                if case .precomp = l.content { return }
                if !l.extrude.isAnimated { p.layers[i].extrude = Animated(40) }
                if !p.layers[i].transform.rotationY.isAnimated { p.layers[i].transform.rotationY = Animated(-25) }
                if !p.layers[i].transform.rotationX.isAnimated { p.layers[i].transform.rotationX = Animated(12) }
            }
            panel = .threeD
            return
        default: return
        }
        o.source2D = l.content
        o.sourceSize = l.size
        mutate("Make 3D Object") { p in
            guard let i = p.layers.firstIndex(where: { $0.id == l.id }) else { return }
            p.layers[i].content = .model
            p.layers[i].model3D = o
            // Enough room for the object as it turns.
            let side = max(size.x, size.y) * 2.6
            p.layers[i].size = Animated(Vec2(side, side))
        }
        panel = .model
    }

    func restoreExtrudedSource() {
        guard let layer = selectedLayer, !layer.isLocked, layer.content == .model,
              let options = layer.model3D, var source = options.source2D, let size = options.sourceSize else { return }
        // Clipboard transfers may have given the referenced file a new name.
        if case .image(_, let w, let h) = source, let file = options.imageFile {
            source = .image(fileName: file, pixelWidth: w, pixelHeight: h)
        }
        mutate("Restore 2D Source") { p in
            guard let i = p.layers.firstIndex(where: { $0.id == layer.id }) else { return }
            p.layers[i].content = source
            p.layers[i].size = size
            p.layers[i].model3D = nil
        }
        panel = .layerHome
    }
}
