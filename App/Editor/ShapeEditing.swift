import Foundation
import simd

extension EditorState {
    func coalescedShapeContent(_ id: UUID, _ label: String, _ change: (inout ShapeComponent) -> Void) {
        coalescedEdit(label) { l in
            var items = l.editableShapeContents
            guard let i = items.firstIndex(where: { $0.id == id }), var c = items[i].component else { return }
            change(&c); items[i].component = c; l.shapeContents = items
        }
    }
    var selectedShapeContent: ShapeContent? {
        let items = selectedLayer?.editableShapeContents ?? []
        return items.first { $0.id == selectedShapeContentID } ?? items.first { $0.component != nil }
    }

    func editShapeContent(_ id: UUID, _ label: String, continuous: Bool = false, _ change: (inout ShapeContent) -> Void) {
        beginEdit(label)
        mutateLayer { l in
            guard case .shape = l.content, !l.isLocked else { return }
            var items = l.editableShapeContents
            guard let i = items.firstIndex(where: { $0.id == id }) else { return }
            change(&items[i]); l.shapeContents = items
        }
        if !continuous { endEdit() }
    }

    func addShapeContent(_ kind: ShapeKind) {
        guard let l = selectedLayer, !l.isLocked, case .shape = l.content else { return }
        var c = ShapeComponent(); c.kind = kind
        c.size = Animated(Vec2(180, 180))
        if kind == .path { c.path = Animated(BezierPath(vertices: [], closed: false)) }

        let item = ShapeContent(name: "Path \(l.editableShapeContents.filter { $0.component != nil }.count + 1)", component: c)
        beginEdit("Add Path")
        mutateLayer { $0.shapeContents = $0.editableShapeContents + [item] }
        endEdit(); selectedShapeContentID = item.id
    }

    func duplicateShapeContent(_ id: UUID) {
        guard let layer = selectedLayer, !layer.isLocked,
              let i = layer.editableShapeContents.firstIndex(where: { $0.id == id }) else { return }
        var items = layer.editableShapeContents
        var copy = items[i]
        copy.id = UUID()
        copy.name += " copy"
        // Splitting the contours of a text glyph breaks its holes.
        if let group = copy.outlineGroup {
            let members = items.indices.filter { items[$0].outlineGroup == group }
            guard let last = members.last else { return }
            let newGroup = UUID()
            let copies = members.map { index -> ShapeContent in
                var value = items[index]
                value.id = index == i ? copy.id : UUID()
                value.name += " copy"
                value.outlineGroup = newGroup
                return value
            }
            items.insert(contentsOf: copies, at: last+1)
        } else {
            items.insert(copy, at: i+1)
        }
        beginEdit("Duplicate Shape Content")
        mutateLayer { $0.shapeContents = items }
        endEdit()
        selectedShapeContentID = copy.id
    }

    func addMergePaths(_ mode: MergePathsMode) {
        guard let layer = selectedLayer, case .shape = layer.content, !layer.isLocked else { return }
        let item = ShapeContent(name: "Merge Paths", merge: mode)
        beginEdit("Add Merge Paths")
        mutateLayer { $0.shapeContents = $0.editableShapeContents + [item] }
        endEdit(); selectedShapeContentID = item.id
    }

    func moveShapeContent(_ id: UUID, before target: UUID) {
        guard id != target, let layer = selectedLayer, !layer.isLocked else { return }
        var items = layer.editableShapeContents
        guard let i = items.firstIndex(where: { $0.id == id }), let j = items.firstIndex(where: { $0.id == target }) else { return }
        let item = items.remove(at: i)
        items.insert(item, at: i < j ? j - 1 : j)
        guard items != layer.editableShapeContents else { return }
        beginEdit("Reorder Shape Contents")
        mutateLayer { $0.shapeContents = items }
        endEdit()
    }

    func dropShapeContent(_ id: UUID, onto target: UUID) -> Bool {
        guard id != target, let layer = selectedLayer, !layer.isLocked else { return false }
        var items = layer.editableShapeContents
        guard let i = items.firstIndex(where: { $0.id == id }),
              let j = items.firstIndex(where: { $0.id == target }) else { return false }
        let item = items.remove(at: i)
        // Landing on a row means its final index, including the last row.
        // Inserting before the target made a one-row downward move a no-op.
        items.insert(item, at: j)
        beginEdit("Reorder Shape Contents")
        mutateLayer { $0.shapeContents = items }
        endEdit()
        selectedShapeContentID = id
        return true
    }

    func removeShapeContent(_ id: UUID) {
        guard let layer = selectedLayer, !layer.isLocked, layer.editableShapeContents.contains(where: { $0.id == id }) else { return }
        beginEdit("Remove Shape Content")
        mutateLayer { l in l.shapeContents = l.editableShapeContents.filter { $0.id != id } }
        endEdit(); selectedShapeContentID = nil
    }

    /// Existing stroke controls use Layer key paths; route them to the selected path without duplicating the UI.
    func editShapeStyle(_ id: UUID?, _ change: (inout Layer) -> Void) {
        mutateLayer { l in
            guard let id else { change(&l); return }
            var items = l.editableShapeContents
            guard let i = items.firstIndex(where: { $0.id == id }), var c = items[i].component else { return }
            var proxy = l; proxy.stroke = c.stroke; proxy.fill = c.fill
            change(&proxy); c.stroke = proxy.stroke; c.fill = proxy.fill
            items[i].component = c; l.shapeContents = items
        }
    }

    func shapePenPath(layer id: UUID, content cid: UUID) -> BezierPath? {
        guard let l = displayProject.layers.first(where: { $0.id == id }),
              let c = l.editableShapeContents.first(where: { $0.id == cid })?.component,
              let m = displayPlacement(of: id) else { return nil }
        return c.base(at: currentTime).mapped(m * c.matrix(at: currentTime))
    }

    func commitShapePen(_ path: BezierPath, layer id: UUID, content cid: UUID) {
        guard selectedLayerID == id, let l = selectedLayer,
              let c = l.editableShapeContents.first(where: { $0.id == cid })?.component,
              let m = displayPlacement(of: id) else { return }
        let placement = m * c.matrix(at: currentTime)
        guard abs(placement.determinant) > 1e-10 else { return }
        let local = Self.maskLocal(path, placement: placement), t = currentTime
        editShapeContent(cid, "Edit Path") { item in
            guard var c = item.component else { return }
            if c.kind == .path && c.path.staticValue.vertices.isEmpty {
                c.fillOn = local.closed; c.stroke.enabled = !local.closed
            }
            c.kind = .path
            c.path.set(local, at: t)
            item.component = c
        }
    }
}
