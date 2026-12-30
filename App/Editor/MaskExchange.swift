import Foundation
import CoreGraphics
import simd

/// Geometry handoff uses the same placement and content operators as the
/// canvas. A copied shape becomes a playhead snapshot on the destination.
/// In the reverse direction the mask's own path animation can be preserved.
enum MaskExchange {
    static func project(_ path: BezierPath, using matrix: simd_double3x3) -> BezierPath? {
        guard path.vertices.count >= 2, matrix.determinant.isFinite, abs(matrix.determinant) > 1e-14 else { return nil }
        var result = path
        var side: Bool?
        func map(_ point: Vec2) -> Vec2? {
            let q = matrix * SIMD3(point.x,point.y,1)
            guard q.z.isFinite, abs(q.z) > 1e-10 else { return nil }
            let positive = q.z > 0
            if let side, side != positive { return nil }
            side = positive
            let v = Vec2(q.x/q.z,q.y/q.z)
            guard abs(v.x) < 1e7, abs(v.y) < 1e7 else { return nil }
            return v
        }
        for i in path.vertices.indices {
            let v = path.vertices[i]
            guard let p = map(v.point), let a = map(v.point + v.inTangent),
                  let b = map(v.point + v.outTangent) else { return nil }
            result.vertices[i] = PathVertex(point: p, inTangent: a - p, outTangent: b - p)
        }
        return result
    }

    static func accepts(_ layer: Layer) -> Bool {
        !layer.isLocked && !layer.isAudioOnly && layer.content != .camera && layer.content != .light
    }

    static func snapshot(_ layer: Layer, content id: UUID, time: Double, matrix: simd_double3x3) -> [LayerMask]? {
        let contents = layer.editableShapeContents
        guard let index = contents.firstIndex(where: { $0.id == id }), contents[index].visible else { return nil }
        let item = contents[index]
        let inputs = item.merge != nil ? Array(contents[...index]) : [item]
        let drawings = ShapeContentsRenderer.evaluate(inputs, time: time)
        let copies = layer.shapeOps?.repeater.map { ShapeOpsMath.copies($0, time: time) } ?? [(matrix_identity_double3x3, 1.0)]
        var groups = [[BezierPath]]()
        for (copy, opacity) in copies where opacity > 0 {
            for draw in drawings where draw.opacity > 0 {
                var paths = [BezierPath]()
                for path in draw.paths {
                    guard let placed = project(path, using: draw.matrix), placed.closed else { return nil }
                    let base = layer.shapeOps.map { ShapeOpsMath.apply($0, to: placed, time: time) } ?? placed
                    guard let projected = project(base, using: matrix * copy) else { return nil }
                    paths.append(projected)
                }
                if !paths.isEmpty { groups.append(paths) }
            }
        }
        guard let first = groups.first, let firstPath = first.first else { return nil }
        if groups.count == 1 && first.count == 1 {
            return [LayerMask(name: item.name, path: Animated(firstPath))]
        }
        // Normalize intersecting repeaters and retain holes in compound
        // contours. An outer ring must be applied before its inner rings.
        let union = ShapeBoolean.combine(groups, mode: .add)
        guard !union.isEmpty else { return nil }
        let paths = union.map { ShapeBoolean.cgPath([$0]) }
        var ranked: [(depth: Int, index: Int)] = []
        for i in union.indices {
            guard let point = union[i].vertices.first?.point else { return nil }
            let test = CGPoint(x: point.x, y: point.y)
            let depth = paths.indices.filter { $0 != i && paths[$0].contains(test) }.count
            ranked.append((depth,i))
        }
        ranked.sort { $0.depth == $1.depth ? $0.index < $1.index : $0.depth < $1.depth }
        return ranked.enumerated().map { number, contour in
            LayerMask(name: "\(item.name) \(number+1)", path: Animated(union[contour.index]),
                      mode: contour.depth.isMultiple(of: 2) ? .add : .subtract)
        }
    }
}

extension EditorState {
    func copyShapeAsMask(_ content: UUID, to destination: UUID) {
        guard let sourceID = selectedLayerID, let source = displayProject.layers.first(where: { $0.id == sourceID }),
              let index = project.layers.firstIndex(where: { $0.id == destination }),
              MaskExchange.accepts(project.layers[index]) else { return }
        guard let from = displayPlacement(of: sourceID), let to = displayPlacement(of: destination),
              let masks = MaskExchange.snapshot(source, content: content, time: currentTime, matrix: to.inverse * from)
        else {
            recoveryNotice = "Use a visible, closed contour and a layer facing the camera."
            return
        }
        mutate("Copy Shape to Mask") { project in
            project.layers[index].masks.append(contentsOf: masks)
        }
        selectedLayerID = destination
        maskSelection = nil
        panel = .masks
    }

    func promoteMask(_ id: UUID) {
        guard let i = selectedIndex else { return }
        let source = project.layers[i]
        guard let mask = source.masks.first(where: { $0.id == id }), !source.isLocked,
              mask.path.value(at: currentTime).vertices.count >= 2 else { return }
        var draft = project
        var shape = draft.makeLayer(name: mask.name, content: .shape(.path), size: source.size.value(at: currentTime))
        shape.transform = source.transform
        shape.is3D = source.is3D
        shape.parentID = source.parentID
        shape.groupID = source.groupID
        shape.inPoint = source.inPoint
        shape.outPoint = source.outPoint
        shape.motionBlur = source.motionBlur
        shape.path = mask.path
        let closed = mask.path.value(at: currentTime).closed
        shape.stroke.enabled = !closed
        if !closed { shape.fill = Animated(RGBA(0,0,0,0)) }
        mutate("Copy Mask as Shape") { $0.layers.insert(shape, at: i) }
        selectedLayerID = shape.id
        panel = .shape
    }

    func duplicateMask(_ id: UUID) {
        guard let i = selectedIndex, !project.layers[i].isLocked,
              let j = project.layers[i].masks.firstIndex(where: { $0.id == id }) else { return }
        var copy = project.layers[i].masks[j]
        copy.id = UUID()
        copy.name += " copy"
        mutate("Duplicate Mask") { $0.layers[i].masks.insert(copy, at: j+1) }
    }

    func shiftMask(_ id: UUID, by delta: Int) {
        guard let i = selectedIndex, !project.layers[i].isLocked, delta == -1 || delta == 1,
              let j = project.layers[i].masks.firstIndex(where: { $0.id == id }),
              project.layers[i].masks.indices.contains(j+delta) else { return }
        let guide = project.layers[i].textGuideMask?.id
        mutate("Reorder Masks") { project in
            // Legacy text used the first mask implicitly. Reordering the
            // coverage stack must not make letters jump to a different path.
            if let guide {
                if project.layers[i].text?.onPath == true { project.layers[i].text?.pathMaskID = guide }
                if project.layers[i].outlineText?.onPath == true { project.layers[i].outlineText?.pathMaskID = guide }
            }
            project.layers[i].masks.swapAt(j,j+delta)
        }
    }

    func removeMaskSafely(_ id: UUID) {
        guard let i = selectedIndex, !project.layers[i].isLocked,
              let j = project.layers[i].masks.firstIndex(where: { $0.id == id }) else { return }
        let guide = project.layers[i].textGuideMask?.id
        mutate("Delete Mask") { project in
            if guide == id {
                if project.layers[i].text?.onPath == true {
                    project.layers[i].text?.onPath = false
                    project.layers[i].text?.pathMaskID = nil
                }
                if project.layers[i].outlineText?.onPath == true {
                    project.layers[i].outlineText?.onPath = false
                    project.layers[i].outlineText?.pathMaskID = nil
                }
            }
            project.layers[i].masks.remove(at: j)
        }
        if maskSelection?.maskID == id { maskSelection = nil }
    }
}
