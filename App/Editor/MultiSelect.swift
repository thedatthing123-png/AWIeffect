import Foundation
import SwiftUI

/// Multi-layer selection (hold a layer in the timeline, then drag up/down) and the actions that work on many layers.
extension EditorState {
    var isMultiSelecting: Bool { multiSelection != nil }

    /// Selected layers in stacking order (top first).
    var multiLayers: [Layer] {
        guard let ids = multiSelection else { return [] }
        return project.layers.filter { ids.contains($0.id) }
    }

    func beginMultiSelect(_ id: UUID) {
        pause()
        multiSelection = [id]
        multiAnchor = id
        selectedLayerID = id
        panel = .multi
        UIImpactFeedbackGenerator(style: .heavy).impactOccurred()
    }

    /// Selects the contiguous range from the anchor to the row under the finger.
    func extendMultiSelect(toRow row: Int) {
        guard let anchor = multiAnchor, let a = project.timelineLayers.firstIndex(where: { $0.id == anchor }), !project.timelineLayers.isEmpty else { return }
        let b = max(0, min(project.timelineLayers.count - 1, row))
        let ids = Set(project.timelineLayers[min(a, b)...max(a, b)].map(\.id))
        if ids != multiSelection { multiSelection = ids; UISelectionFeedbackGenerator().selectionChanged() }
    }

    func toggleInMulti(_ id: UUID) {
        guard var s = multiSelection else { return }
        if s.contains(id) { s.remove(id) } else { s.insert(id) }
        multiSelection = s
        if s.isEmpty { endMultiSelect() }
    }

    func selectAllLayers() { if multiSelection == nil { panel = .multi }; multiSelection = Set(project.timelineLayers.map(\.id)) }

    func endMultiSelect() {
        multiSelection = nil
        multiAnchor = nil
        panel = selectedLayerID == nil ? .none : .transform
    }

    func deleteMulti() {
        guard let selected = multiSelection, !selected.isEmpty else { return }
        let ids = expandedLayerIDs(selected)
        mutate("Delete \(ids.count) Layers") { p in
            Self.unparentKeepingWorld(&p) { l in l.parentID.map { ids.contains($0) } ?? false }
            p.layers.removeAll { ids.contains($0.id) }
        }
        selectedLayerID = nil
        endMultiSelect()
    }

    func duplicateMulti() {
        guard let selected = multiSelection, !selected.isEmpty else { return }
        let ids = rigTransferIDs(selected)
        var newIDs = Set<UUID>()
        mutate("Duplicate \(ids.count) Layers") { p in
            var out: [Layer] = []
            var remap: [UUID: UUID] = [:]
            for l in p.layers where ids.contains(l.id) { remap[l.id] = UUID() }
            for l in p.layers {
                if ids.contains(l.id) {
                    var c = l; c.id = remap[l.id]!; c.name += " copy"
                    // Copies of a parent+child pair stay linked to each other, not to the originals.
                    if let pid = c.parentID, let np = remap[pid] { c.parentID = np }
                    if let gid = c.groupID, let ng = remap[gid] { c.groupID = ng }
                    c.remapRigReferences(remap)
                    if c.isContainer {
                        var colorProject = p; colorProject.layers += out
                        c.tag = colorProject.nextContainerTag()
                    }
                    out.append(c); if selected.contains(l.id) { newIDs.insert(c.id) }
                }
                out.append(l)
            }
            p.layers = out
        }
        multiSelection = newIDs
    }

    /// Groups the selection into one pre-comp, keeping order and timing.
    func precomposeMulti(name: String? = nil, cropBounds: CGRect? = nil) {
        guard let selected = multiSelection, !selected.isEmpty else { return }
        precomposeLayers(selected, name: name, cropBounds: cropBounds)
    }

    /// Both entry points move the full subtree. Internal parenting survives.
    /// Detaching links that cross the boundary is part of the same undo step.
    func precomposeLayers(_ selected: Set<UUID>, name: String?, cropBounds: CGRect?) {
        let ids = rigTransferIDs(selected)
        var clean = project
        Self.unparentKeepingWorld(&clean) { l in
            guard let pid = l.parentID else { return false }
            return ids.contains(l.id) != ids.contains(pid)
        }
        let picked = clean.layers.filter { ids.contains($0.id) }
        guard let firstIndex = project.layers.firstIndex(where: { ids.contains($0.id) }) else { return }
        var comp = Project.new(name: name ?? "Precomp \(project.precomps.count + 1)", width: project.width, height: project.height,
                               fps: project.fps, duration: project.duration, background: RGBA(0, 0, 0, 0))
        comp.layers = picked
        if let cropBounds {
            comp.width = max(1, Int(ceil(cropBounds.width))); comp.height = max(1, Int(ceil(cropBounds.height)))
            var offset = comp.makeLayer(name: "Mask origin", content: .solid, size: Vec2(1, 1))
            offset.isNull = true
            offset.transform.position = Animated(Vec2(-cropBounds.minX, -cropBounds.minY))
            for i in comp.layers.indices where comp.layers[i].parentID == nil { comp.layers[i].parentID = offset.id }
            comp.layers.append(offset)
        }
        var newID = UUID()
        mutate("Pre-compose \(picked.count) Layers") { p in
            p = clean
            var all = p.precomps; all.append(comp); p.precomps = all
            var pl = p.makeLayer(name: comp.name, content: .precomp(id: comp.id), size: Vec2(Double(comp.width), Double(comp.height)))
            if let cropBounds { pl.transform.position = Animated(Vec2(cropBounds.minX + Double(comp.width) / 2, cropBounds.minY + Double(comp.height) / 2)) }
            pl.inPoint = picked.map(\.inPoint).min() ?? 0
            pl.outPoint = picked.map(\.outPoint).max() ?? p.duration
            pl.sourceStart = pl.inPoint
            pl.tag = p.nextContainerTag()
            newID = pl.id
            p.layers.removeAll { ids.contains($0.id) }
            p.layers.insert(pl, at: min(firstIndex, p.layers.count))
        }
        selectedLayerID = newID
        multiSelection = nil; multiAnchor = nil
        panel = .layerHome
    }

    /// Mask with the top layer (AE track matte, set up in one tap): the top selected layer becomes the matte and only
    /// what's inside it (or, inverted, outside it) of the other selected layers shows. Several layers under it are
    /// pre-composed first so the matte cuts them as one.
    func maskWithTop(inverted: Bool) {
        guard let ids = multiSelection, ids.count >= 2,
              let matteIndex = project.layers.firstIndex(where: { ids.contains($0.id) }) else { return }
        beginEdit(inverted ? "Mask with Top (Inverted)" : "Mask with Top")
        defer { endEdit() }
        let matteID = project.layers[matteIndex].id
        let rest = Set(ids.subtracting([matteID]))
        var targetID: UUID
        if rest.count == 1, let only = rest.first {
            targetID = only
        } else {
            multiSelection = rest
            precomposeMulti(name: "Masked Group")
            guard let g = selectedLayerID else { return }
            targetID = g
        }
        mutate(inverted ? "Mask with Top (Inverted)" : "Mask with Top") { p in
            guard let mi = p.layers.firstIndex(where: { $0.id == matteID }) else { return }
            let matte = p.layers.remove(at: mi)
            guard let ti = p.layers.firstIndex(where: { $0.id == targetID }) else { p.layers.insert(matte, at: mi); return }
            p.layers.insert(matte, at: ti)          // directly above the target: the layer a track matte uses
            p.layers[ti + 1].trackMatte = inverted ? .alphaInverted : .alpha
            p.layers[ti + 1].matteSourceID = nil
            p.layers[ti + 1].clipToBelow = false
        }
        // Keep the matte and its artwork editable together. Their container uses their
        // content bounds, rather than turning a small masked piece into a full-canvas object.
        let members = project.layers.filter { $0.id == matteID || $0.id == targetID }
        var crop: CGRect?
        if !project.layers.contains(where: { $0.content == .camera || $0.is3D }) {
            let times = Set([currentTime] + members.flatMap { $0.transform.position.keyframeTimes + $0.transform.rotation.keyframeTimes + $0.transform.scale.keyframeTimes })
            for time in times {
                guard let matte = members.first(where: { $0.id == matteID }), let target = members.first(where: { $0.id == targetID }),
                      let mb = LayerPlacement.bounds(matte, project: project, time: time),
                      let tb = LayerPlacement.bounds(target, project: project, time: time) else { continue }
                let visible = inverted ? tb : mb.intersection(tb)
                if !visible.isNull && !visible.isEmpty { crop = crop.map { $0.union(visible) } ?? visible }
            }
        }
        multiSelection = Set([matteID, targetID])
        precomposeMulti(name: inverted ? "Inverted Mask" : "Mask", cropBounds: crop?.integral)
        multiAnchor = nil
        panel = .transform
    }

    func setVisibilityMulti(_ visible: Bool) {
        guard let ids = multiSelection else { return }
        mutate(visible ? "Show Layers" : "Hide Layers") { p in for i in p.layers.indices where ids.contains(p.layers[i].id) { p.layers[i].isVisible = visible } }
    }

    func make3DMulti(_ on: Bool) {
        guard let ids = multiSelection else { return }
        mutate(on ? "Make 3D" : "Make 2D") { p in
            for i in p.layers.indices where ids.contains(p.layers[i].id) && p.layers[i].content != .camera && p.layers[i].content != .adjustment {
                p.layers[i].is3D = on
            }
        }
    }

    /// Offsets each selected layer's timing so they start one after another (cascade / stagger).
    func staggerMulti(step: Double) {
        guard let ids = multiSelection else { return }
        mutate("Stagger Layers") { p in
            let start = p.layers.filter { ids.contains($0.id) }.map(\.inPoint).min() ?? 0
            var k = 0.0
            for i in p.layers.indices where ids.contains(p.layers[i].id) {
                let shift = p.snapToFrame(start + k * step) - p.layers[i].inPoint
                p.layers[i].shiftTiming(by: shift, duration: p.duration)
                k += 1
            }
        }
    }

    /// Aligns the selection in the comp: 0 left, 1 center, 2 right (x) / 3 top, 4 middle, 5 bottom (y).
    func alignMulti(_ mode: Int) { alignSelected(mode) }

    func trimMultiToPlayhead(keepAfter: Bool) {
        guard let ids = multiSelection else { return }
        let t = currentTime
        mutate(keepAfter ? "Trim Start" : "Trim End") { p in
            for i in p.layers.indices where ids.contains(p.layers[i].id) {
                if keepAfter, t > p.layers[i].inPoint, t < p.layers[i].outPoint {
                    p.layers[i].sourceStart += (t - p.layers[i].inPoint) * p.layers[i].speed
                    p.layers[i].inPoint = t
                }
                if !keepAfter, t > p.layers[i].inPoint, t < p.layers[i].outPoint { p.layers[i].outPoint = t }
            }
        }
    }
}

extension Layer {
    /// Moves the layer and all its keyframes in time.
    mutating func shiftTiming(by dt: Double, duration: Double) {
        guard dt.isFinite, dt != 0 else { return }
        let length = outPoint - inPoint, oldStart = inPoint
        inPoint = max(0, inPoint + dt)
        outPoint = inPoint + length
        var visit = AnimationTraversal(operation: .shift(inPoint - oldStart))
        traverseAnimations(&visit)
    }
}

extension Animated {
    mutating func shift(by dt: Double) {
        keyframes = keyframes.map { var k = $0; k.time += dt; return k }
    }
}

/// Bottom panel while several layers are selected.
struct MultiSelectPanel: View {
    @ObservedObject var state: EditorState
    @State private var tab = 0

    var body: some View {
        VStack(spacing: 8) {
            HStack {
                Text("\(state.multiSelection?.count ?? 0) selected").font(.system(size: 15, weight: .bold)).foregroundStyle(Theme.text)
                Spacer()
                Button("All") { state.selectAllLayers() }.font(.system(size: 13, weight: .semibold))
                Button("Done") { state.endMultiSelect() }.font(.system(size: 13, weight: .bold)).foregroundStyle(Theme.accentGlow)
                    .padding(.leading, 10)
            }
            .padding(.horizontal, 14).padding(.top, 10)
            Text("Hold the left side of a layer and drag up/down to select a range · tap layers to add / remove")
                .font(.caption2).foregroundStyle(Theme.textDim).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 14)
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    section("Layers") {
                        ToolTile(icon: "folder.badge.plus", title: "Group") { state.groupSelected() }
                        ToolTile(icon: "square.stack.3d.up", title: "Pre-compose") { state.precomposeMulti() }
                        ToolTile(icon: "circle.square", title: "Mask with Top") { state.maskWithTop(inverted: false) }
                        ToolTile(icon: "circle.square.fill", title: "Mask Inverted") { state.maskWithTop(inverted: true) }
                        ToolTile(icon: "plus.square.on.square", title: "Duplicate") { state.duplicateMulti() }
                        ToolTile(icon: "trash", title: "Delete") { state.deleteMulti() }
                    }
                    section("Timing") {
                        ToolTile(icon: "arrow.right.to.line", title: "Trim Start") { state.trimMultiToPlayhead(keepAfter: true) }
                        ToolTile(icon: "arrow.left.to.line", title: "Trim End") { state.trimMultiToPlayhead(keepAfter: false) }
                        ToolTile(icon: "stairs", title: "Stagger") { state.staggerMulti(step: 0.1) }
                    }
                    section("View") {
                        ToolTile(icon: "eye", title: "Show") { state.setVisibilityMulti(true) }
                        ToolTile(icon: "eye.slash", title: "Hide") { state.setVisibilityMulti(false) }
                        ToolTile(icon: "cube", title: "Make 3D") { state.make3DMulti(true) }
                        ToolTile(icon: "square", title: "Make 2D") { state.make3DMulti(false) }
                    }
                    Text("ALIGN").font(.system(size: 11, weight: .bold)).foregroundStyle(Theme.textDim)
                    HStack(spacing: 8) {
                        ForEach(Array(["align.horizontal.left", "align.horizontal.center", "align.horizontal.right",
                                       "align.vertical.top", "align.vertical.center", "align.vertical.bottom"].enumerated()), id: \.offset) { i, icon in
                            Button { state.alignMulti(i) } label: {
                                Image(systemName: icon).font(.system(size: 15, weight: .semibold)).frame(maxWidth: .infinity, minHeight: 36)
                                    .background(RoundedRectangle(cornerRadius: 9).fill(Theme.surface)).foregroundStyle(Theme.text)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .padding(.horizontal, 12).padding(.bottom, 12)
            }
            Spacer(minLength: 0)
        }
    }

    private func section<C: View>(_ title: String, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title.uppercased()).font(.system(size: 11, weight: .bold)).foregroundStyle(Theme.textDim)
            HStack(spacing: 8) { content() }
        }
    }
}
