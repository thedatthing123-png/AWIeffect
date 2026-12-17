import XCTest
@testable import AWIeffect

final class ContainerInteractionTests: XCTestCase {
    @MainActor private func editor() -> EditorState {
        var p = Project.new(name: "containers", width: 128, height: 128, fps: 30, duration: 3)
        for name in ["A", "B", "C", "D"] {
            p.layers.append(p.makeLayer(name: name, content: .solid, size: Vec2(20, 20)))
        }
        return EditorState(project: p, store: ProjectStore(root: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)))
    }

    @MainActor func testDeepEditSurvivesBothClosesSaveUndoAndReopen() throws {
        let s = editor()
        defer { try? FileManager.default.removeItem(at: s.store.root) }
        s.select(s.project.layers[0].id)
        s.precomposeSelected()
        let outer = try XCTUnwrap(s.project.precomps.first).id
        s.openPrecomp()
        XCTAssertEqual(s.project.id, outer)
        s.select(s.project.layers[0].id)
        s.precomposeSelected()
        let inner = try XCTUnwrap(s.project.precomps.first).id
        s.closePrecomp()
        XCTAssertEqual(s.project.precomps.count, 2)
        s.select(s.project.layers[0].id)
        s.openPrecomp()
        s.select(s.project.layers[0].id)
        s.openPrecomp()
        XCTAssertEqual(s.project.id, inner)
        s.mutate("Revise nested plate") { $0.layers[0].name = "Keep this" }
        func title(_ project: Project) -> String? {
            project.precomps.first(where: { $0.id == inner })?.layers.first?.name
        }
        XCTAssertEqual(title(s.rootProject), "Keep this")
        s.closePrecomp()
        XCTAssertEqual(title(s.rootProject), "Keep this")
        XCTAssertFalse(s.project.precomps.contains { $0.id == outer })
        s.closePrecomp()
        XCTAssertEqual(title(s.project), "Keep this")
        XCTAssertEqual(Set(s.project.precomps.map(\.id)), [outer, inner])
        XCTAssertTrue(s.project.precomps.allSatisfy { $0.precomps.isEmpty })
        try s.store.save(s.project)
        let reopened = try s.store.load(s.project.id)
        XCTAssertEqual(title(reopened), "Keep this")
        s.undo()
        XCTAssertEqual(title(s.project), "A")
        s.redo()
        XCTAssertEqual(title(s.project), "Keep this")
    }

    @MainActor func testMissingFootageSkipsLocksStaleTargetsAndOtherDocuments() throws {
        var root = editor().project
        let missing = ImportedFootage(name: "shot.mov", sourceReference: "14")
        root.layers[0].importedFootage = missing
        root.layers[1].importedFootage = missing
        root.layers[1].isLocked = true
        root.layers[2].importedFootage = missing
        var comp = Project.new(name: "Child", width: 128, height: 128, fps: 30)
        comp.layers = [comp.makeLayer(name: "Child clip", content: .solid, size: Vec2(32,32))]
        comp.layers[0].importedFootage = missing
        root.precomps = [comp]
        root.identifyFootageSources()
        root.layers[3].importedFootage = ImportedFootage(name: "shot.mov", sourceReference: "14", sourceDocument: UUID())
        let batches = root.missingFootageBatches(includeLibrary: true)
        XCTAssertEqual(batches.count, 2)
        let batch = try XCTUnwrap(batches.first)
        XCTAssertEqual(batch.targets.count, 3)
        XCTAssertEqual(batch.locked, 1)
        root.layers[2].importedFootage?.sourceReference = "15"
        let replacement = LayerContent.image(fileName: "linked.png", pixelWidth: 64, pixelHeight: 64)
        XCTAssertEqual(root.relink(batch, with: replacement), 2)
        XCTAssertEqual(root.layers[0].content, replacement)
        XCTAssertEqual(root.precomps[0].layers[0].content, replacement)
        XCTAssertTrue(root.layers.dropFirst().allSatisfy { $0.importedFootage != nil })
        XCTAssertEqual(root.relink(batch, with: replacement), 0)
    }

    @MainActor func testGroupIsOneRowAndInsideEditsReturnToParent() throws {
        let s = editor(), original = s.project.layers
        s.multiSelection = Set(original.prefix(2).map(\.id)); s.groupSelected()
        let group = try XCTUnwrap(s.selectedLayer)
        XCTAssertEqual(s.project.timelineLayers.map(\.id), [group.id, original[2].id, original[3].id])
        s.openGroup()
        XCTAssertEqual(s.project.timelineLayers.map(\.id), Array(original.prefix(2)).map(\.id))
        XCTAssertEqual(s.project.background.a, 0)
        s.selectedLayerID = original[0].id
        s.mutate("Rename") { $0.layers[0].name = "edited" }
        s.closePrecomp()
        XCTAssertEqual(s.project.layers.first(where: { $0.id == original[0].id })?.name, "edited")
        XCTAssertEqual(s.project.timelineLayers.count, 3)
    }

    @MainActor func testUngroupDropsContainerTreatmentsKeepsChildEffectsAndUndo() throws {
        let s = editor(), first = s.project.layers[0].id
        let childEffect = EffectRegistry.deepGlow.makeInstance()
        s.project.layers[0].effects = [childEffect]
        s.multiSelection = Set(s.project.layers.prefix(2).map(\.id)); s.groupSelected()
        let index = try XCTUnwrap(s.selectedIndex), gid = s.project.layers[index].id
        s.project.layers[index].effects = [EffectRegistry.lightSweep10.makeInstance()]
        s.project.layers[index].blendMode = .screen
        let grouped = s.project
        s.ungroupSelected()
        XCTAssertNil(s.recoveryNotice)
        XCTAssertFalse(s.project.layers.contains(where: { $0.id == gid }))
        XCTAssertEqual(s.project.layers.first(where: { $0.id == first })?.effects, [childEffect])
        XCTAssertEqual(s.project.timelineLayers.count, 4)
        s.undo()
        XCTAssertEqual(s.project.layers, grouped.layers)
    }

    @MainActor func testRangeSelectionUsesVisibleRowsAndDeleteCarriesChildren() throws {
        let s = editor(), original = s.project.layers
        s.multiSelection = Set(original.prefix(2).map(\.id)); s.groupSelected()
        let group = try XCTUnwrap(s.selectedLayer)
        s.beginMultiSelect(group.id); s.extendMultiSelect(toRow: 1)
        XCTAssertEqual(s.multiSelection, Set([group.id, original[2].id]))
        s.deleteMulti()
        XCTAssertEqual(s.project.layers.map(\.id), [original[3].id])
        s.undo()
        XCTAssertEqual(s.project.layers.count, 5)
    }

    @MainActor func testReorderAndDuplicateCarryGroupSubtreeAndUseDifferentTag() throws {
        let s = editor(), original = s.project.layers
        s.multiSelection = Set(original.prefix(2).map(\.id)); s.groupSelected()
        let group = try XCTUnwrap(s.selectedLayer)
        s.reorderTimelineLayer(group.id, to: 2)
        XCTAssertEqual(s.project.timelineLayers.map(\.id), [original[2].id, original[3].id, group.id])
        s.multiSelection = [group.id]; s.duplicateMulti()
        let copyID = try XCTUnwrap(s.multiSelection?.first)
        let copy = try XCTUnwrap(s.project.layers.first(where: { $0.id == copyID }))
        XCTAssertNotEqual(copy.tag, group.tag)
        XCTAssertEqual(s.parts(of: copy).count, 2)
        XCTAssertEqual(s.project.timelineLayers.count, 4)
    }

    @MainActor func testSingleLayerMenuPrecomposeKeepsGroupSubtreeAndUndo() throws {
        let s = editor()
        defer { try? FileManager.default.removeItem(at: s.store.root) }
        s.multiSelection = Set(s.project.layers.prefix(2).map(\.id))
        s.groupSelected()
        let group = try XCTUnwrap(s.selectedLayer)
        let before = s.project
        let moved = before.layers.filter { $0.groupID == group.id || $0.id == group.id }
        s.openLayer(group.id)
        s.precomposeSelected()
        guard case .precomp(let id) = s.selectedLayer?.content else { return XCTFail("Expected precomp") }
        let comp = try XCTUnwrap(s.project.precomps.first { $0.id == id })
        XCTAssertEqual(comp.layers, moved)
        XCTAssertEqual(comp.timelineLayers.map(\.id), [group.id])
        XCTAssertFalse(s.project.layers.contains { $0.groupID == group.id })
        XCTAssertEqual(s.panel, .layerHome)
        s.undo()
        XCTAssertEqual(s.project.layers, before.layers)
        XCTAssertEqual(s.project.precomps, before.precomps)
    }

    @MainActor func testPrecomposingGroupIncludesItsHiddenChildren() throws {
        let s = editor(), original = s.project.layers
        s.multiSelection = Set(original.prefix(2).map(\.id)); s.groupSelected()
        let group = try XCTUnwrap(s.selectedLayer)
        s.multiSelection = [group.id]; s.precomposeMulti()
        guard case .precomp(let id) = s.selectedLayer?.content else { return XCTFail("Expected precomp") }
        let comp = try XCTUnwrap(s.project.precomps.first(where: { $0.id == id }))
        XCTAssertEqual(comp.layers.count, 3)
        XCTAssertEqual(comp.timelineLayers.count, 1)
        XCTAssertEqual(s.project.layers.count, 3)
    }

    func testOldContainerColorsAreDistinctStableAndSaved() throws {
        var p = Project.new(name: "old", width: 32, height: 32, fps: 30)
        for i in 0..<6 {
            var l = p.makeLayer(name: "Group \(i)", content: .solid, size: Vec2(32, 32))
            l.isGroup = true; l.tag = .teal; p.layers.append(l)
        }
        p.distinguishContainerTags()
        XCTAssertEqual(Set(p.layers.map(\.tag)).count, 6)
        let tags = p.layers.map(\.tag)
        p.distinguishContainerTags()
        XCTAssertEqual(p.layers.map(\.tag), tags)
        let decoded = try JSONDecoder().decode(Project.self, from: JSONEncoder().encode(p))
        XCTAssertEqual(decoded.layers.map(\.tag), tags)
    }
}
