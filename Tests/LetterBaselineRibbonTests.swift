import XCTest
@testable import AWIeffect

final class LetterBaselineRibbonTests: XCTestCase {
    func testFastReverseSweepAndPartialRedrawUseOnlySelectedLetterIDs() throws {
        var text = TextData(string: "XABC-DY")
        text.ensureCharIDs()
        let ids = text.resolvedCharIDs
        text.setCharStyle(2..<3) { $0.sizePercent = 120; $0.fill = .black }
        text.setCharStyle(4..<5) { $0.baselineShift = 19 }
        let slots = LetterBaselineSlot.selection(in: text, selected: [ids[5], ids[1], ids[3], ids[2], 999])
        XCTAssertEqual(String(slots.map(\.glyph)), "ABCD")
        var stroke = LetterBaselineStroke(slots)
        LetterBaselineSlot.apply(stroke.sample(x: 1, lift: -30), to: &text)
        LetterBaselineSlot.apply(stroke.sample(x: 0, lift: 30), to: &text)
        XCTAssertEqual(stroke.lifts, [30, 10, -10, -30])
        LetterBaselineSlot.apply(stroke.sample(x: 1.0 / 3.0, lift: 0), to: &text)
        XCTAssertEqual(stroke.lifts, [30, 0, -10, -30])
        XCTAssertNil(text.charStyle(at: 0))
        XCTAssertEqual(text.charStyle(at: 2)?.fill, .black)
        XCTAssertEqual(text.charStyle(at: 2)?.sizePercent, 120)
        XCTAssertNil(text.charStyle(at: 2)?.baselineShift)
        XCTAssertEqual(text.charStyle(at: 4)?.baselineShift, 19)
        XCTAssertNil(text.charStyle(at: 6))
        XCTAssertEqual(text.charIDs, ids)
        XCTAssertTrue(text.animators.isEmpty)
    }

    func testComposedGlyphsAndStylesFollowTypingAndDoNotResurrectDeletedCharacters() throws {
        var text = TextData(string: "A👩🏽‍🎨\nZ")
        text.ensureCharIDs()
        let ids = text.resolvedCharIDs
        let slots = LetterBaselineSlot.selection(in: text, selected: Set(ids))
        XCTAssertEqual(slots.map(\.id), [ids[0], ids[1], ids[3]])
        var stroke = LetterBaselineStroke(slots)
        LetterBaselineSlot.apply(stroke.sample(x: 0.52, lift: 8), to: &text)
        LetterBaselineSlot.apply(stroke.sample(x: 0.51, lift: 12), to: &text)
        text.edit(replacing: 0..<0, with: "Start ")
        XCTAssertEqual(text.charStyle(at: 7)?.baselineShift, 12)
        let copy = try JSONDecoder().decode(TextData.self, from: JSONEncoder().encode(text))
        XCTAssertEqual(copy.charStyles, text.charStyles)
        text.edit(replacing: 7..<8, with: "")
        LetterBaselineSlot.apply([ids[1]: 44, ids[0]: .nan], to: &text)
        XCTAssertNil(text.charStyles)
    }

    func testWaveInterpolatesSkippedCentersAndRejectsNonfiniteSamples() {
        let text = TextData(string: "123456789")
        var stroke = LetterBaselineStroke(LetterBaselineSlot.selection(in: text, selected: Set(text.resolvedCharIDs)))
        for (i, h) in [0.0, 40, 0, -40, 0].enumerated() {
            _ = stroke.sample(x: Double(i) / 4, lift: h)
        }
        XCTAssertEqual(stroke.lifts, [0, 20, 40, 20, 0, -20, -40, -20, 0])
        XCTAssertTrue(stroke.sample(x: .nan, lift: 1).isEmpty)
        XCTAssertTrue(stroke.sample(x: 0, lift: .infinity).isEmpty)
        XCTAssertEqual(stroke.sample(x: 2, lift: 5).count, 1)
        XCTAssertEqual(stroke.lifts.last, 5)
    }

    @MainActor func testLongBaselineStrokeIsOneUndoAndPersistsThroughRedo() throws {
        var project = Project.new(name: "Typeface", width: 1080, height: 1080, fps: 60)
        var layer = project.makeLayer(name: "Title", content: .text, size: Vec2(200, 100))
        let text = TextData(string: "TYPE")
        layer.text = text
        project.layers = [layer]
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let editor = EditorState(project: project, store: ProjectStore(root: root))
        editor.selectedLayerID = layer.id
        var stroke = LetterBaselineStroke(LetterBaselineSlot.selection(in: text, selected: Set(text.resolvedCharIDs)))
        let original = editor.project
        editor.beginPanelGesture("Draw Letter Baseline")
        for i in 0...480 {
            let changes = stroke.sample(x: Double(i) / 480, lift: Double(i) / 12 - 20)
            if !changes.isEmpty { editor.editTextContinuous { LetterBaselineSlot.apply(changes, to: &$0) } }
        }
        XCTAssertEqual(editor.project, original)
        editor.endPanelGesture()
        let edited = try XCTUnwrap(editor.selectedLayer?.text)
        XCTAssertEqual(edited.charStyle(at: 0)?.baselineShift, -20)
        XCTAssertEqual(edited.charStyle(at: 3)?.baselineShift, 20)
        XCTAssertEqual(editor.undoStack.count, 1)
        editor.undo()
        XCTAssertEqual(editor.project, original)
        editor.redo()
        XCTAssertEqual(editor.selectedLayer?.text, edited)
    }
}
