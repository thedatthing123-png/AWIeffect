import CoreText
import UIKit
import XCTest
@testable import AWIeffect

final class TextPremadeTests: XCTestCase {
    private let source = TextPresetPreviewSource(layer: nil)
    private let media: (String) -> URL = { URL(fileURLWithPath: $0) }

    func testCatalogCountsKindsAndSettings() throws {
        let flat = TextPremadeMotion.flat
        let sculpted = TextPremadeMotion.dimensional
        let looks = TextPremadeLooks.all
        XCTAssertGreaterThanOrEqual(flat.count, 100)
        XCTAssertGreaterThanOrEqual(sculpted.count, 30)
        XCTAssertGreaterThanOrEqual(looks.count, 100)
        XCTAssertTrue(flat.allSatisfy { $0.material == nil && !$0.category.hasPrefix("3D") })
        XCTAssertTrue(sculpted.allSatisfy { $0.material != nil && $0.category.hasPrefix("3D") })
        XCTAssertEqual(Set((flat + sculpted).map(\.id)).count, flat.count + sculpted.count)
        XCTAssertEqual(Set(looks.map(\.id)).count, looks.count)
        for look in looks {
            XCTAssertFalse(look.effects.isEmpty, look.name)
            XCTAssertTrue(TextPresetLibrary.lookCategories.contains(look.category), look.name)
            for (id, settings) in look.effects {
                let definition = try XCTUnwrap(EffectRegistry.definition(id), look.name)
                let available = Set(definition.params.map(\.id))
                for key in settings.keys { XCTAssertTrue(available.contains(key), "\(look.name) · \(id) · \(key)") }
            }
        }
    }

    func testFontCutsAndLayerEffectsApplyRetimeAndRemoveAsOneGroup() throws {
        let preset = try XCTUnwrap(TextPresetLibrary.animation("premade.font-crash"))
        let project = Project.new(name: "Text", width: 480, height: 270, fps: 30, duration: 7, background: .black)
        var layer = project.makeLayer(name: "Heading", content: .text, size: Vec2(1,1))
        var text = TextData(string: "Night Signal", fontName: "Helvetica-Bold", fontSize: 57)
        text.migrateToCharIDs()
        text.charStyles = [try XCTUnwrap(text.resolvedCharIDs.first): TextCharStyle(fontName: "CourierNewPS-BoldMT")]
        layer.text = text
        layer.effects = [EffectRegistry.glow.makeInstance()]
        let authored = layer.effects[0]
        XCTAssertTrue(TextPresetLibrary.applyPreset(preset, to: &layer, start: 1, duration: 2))
        XCTAssertEqual(layer.effects.first, authored)
        XCTAssertEqual(layer.effects.last?.typeID, "awi.lineHold")
        let current = try XCTUnwrap(layer.text)
        XCTAssertEqual(current.animatedFont(at: 0.8), text.fontName)
        XCTAssertEqual(current.animatedFont(at: 1.35), "Menlo-Bold")
        XCTAssertEqual(current.animatedFont(at: 3.1), text.fontName)
        let glyphs = TextEngine.shared.layout(current, time: 1.35).glyphs
        XCTAssertEqual(glyphs.first.map { CTFontCopyPostScriptName($0.font) as String }, "CourierNewPS-BoldMT")
        XCTAssertTrue(glyphs.dropFirst().contains { (CTFontCopyPostScriptName($0.font) as String) == "Menlo-Bold" })
        let decoded = try JSONDecoder().decode(Layer.self, from: JSONEncoder().encode(layer))
        XCTAssertEqual(decoded.text?.fontCues, layer.text?.fontCues)
        var retime = AnimationTraversal(operation: .shift(2))
        layer.traverseAnimations(&retime)
        XCTAssertEqual(layer.text?.animatedFont(at: 3.35), "Menlo-Bold")
        XCTAssertEqual(layer.effects.last?.params["mix"]?.keyframeTimes.first, 3)
        TextPresetLibrary.applyPreset(preset, to: &layer, start: 0.2, duration: 0.6)
        let second = try XCTUnwrap(TextPresetLibrary.latestGroup(for: preset.id, in: layer))
        XCTAssertEqual(second, preset.id + "#2")
        TextPresetLibrary.removePresetGroup(second, from: &layer)
        XCTAssertTrue(TextPresetLibrary.hasGroup(preset.id, in: layer))
        TextPresetLibrary.removePresetGroup(preset.id, from: &layer)
        XCTAssertEqual(layer.text, text)
        XCTAssertEqual(layer.effects, [authored])
    }

    func testStackedDimensionalPremadesRestoreTheManualMaterialAfterRemoval() throws {
        let a = try XCTUnwrap(TextPresetLibrary.animation("premade.foundry-reveal"))
        let b = try XCTUnwrap(TextPresetLibrary.animation("premade.ceramic-fold"))
        let project = Project.new(name: "Material", width: 480, height: 270, fps: 30, duration: 3, background: .black)
        var layer = project.makeLayer(name: "Title", content: .text, size: Vec2(1, 1))
        layer.text = TextData(string: "Logo")
        var manual = Text3DOptions(material: .plastic)
        manual.extrusion = TPB.kf([(0, 25.0), (1, 33)])
        layer.text?.text3D = manual
        TextPresetLibrary.applyPreset(a, to: &layer, start: 0)
        TextPresetLibrary.applyPreset(b, to: &layer, start: 1)
        XCTAssertEqual(layer.text?.text3D, b.material)
        XCTAssertEqual(layer.text?.text3DGroup, b.id)
        TextPresetLibrary.removePresetGroup(a.id, from: &layer)
        XCTAssertEqual(layer.text?.text3D, b.material)
        var retime = AnimationTraversal(operation: .shift(2))
        layer.traverseAnimations(&retime)
        TextPresetLibrary.removePresetGroup(b.id, from: &layer)
        XCTAssertEqual(layer.text?.text3D?.front, manual.front)
        XCTAssertEqual(layer.text?.text3D?.extrusion.keyframeTimes, [2, 3])
        XCTAssertNil(layer.text?.text3DGroup)
        XCTAssertNil(layer.text?.text3DPremadeBackups)
    }

    @MainActor func testEveryNewLookRendersAndMotionFamiliesChange() throws {
        let renderer = try XCTUnwrap(Renderer.shared)
        let output = try reviewFolder()
        var sample = source
        sample.string = "NIGHT SIGNAL"
        var signatures = Set<Data>()
        for look in TextPremadeLooks.all {
            try autoreleasepool {
                let project = TextPresetBrowserPreviews.project(for: .look(look), source: sample)
                let pixels = try snapshot(renderer, project, at: 0.75)
                XCTAssertTrue(signatures.insert(Data(pixels)).inserted, look.name)
                let litPixels = stride(from: 0, to: pixels.count, by: 4).filter { offset in
                    max(pixels[offset], pixels[offset+1], pixels[offset+2]) > 12
                }
                XCTAssertGreaterThan(litPixels.count, 70, look.name)
                try writeFrame(renderer, project, 0.75, directory: output.appendingPathComponent("looks"), name: look.id)
            }
        }
        for preset in TextPremadeMotion.flat + TextPremadeMotion.dimensional {
            try autoreleasepool {
                let project = TextPresetBrowserPreviews.project(for: .animation(preset), source: sample)
                let first = try snapshot(renderer, project, at: 0.27)
                let second = try snapshot(renderer, project, at: 0.63)
                let third = try snapshot(renderer, project, at: 1.03)
                XCTAssertTrue(first != second || second != third, preset.name)
                let directory = output.appendingPathComponent(preset.material == nil ? "flat" : "3d")
                for (index, time) in [0.34, 0.65, 0.91].enumerated() {
                    try writeFrame(renderer, project, time, directory: directory, name: "\(preset.id)-\(index)")
                }
            }
        }
    }

    @MainActor func testExportAFontCutAFlashTitleAndA3DTitle() async throws {
        let ids = ["premade.font-crash", "premade.panel-punch", "premade.foundry-reveal"]
        let words = ["NIGHT SIGNAL", "BREAK THROUGH", "THE FOUNDRY"]
        let output = try reviewFolder()
        var project = Project.new(name:"Premade Motion Review", width:384, height:216, fps:30, duration:4.5,
                                  background:RGBA(0.064,0.077,0.10))
        for index in ids.indices {
            let inPoint = Double(index) * 1.5
            var layer = project.makeLayer(name:words[index], content:.text, size:Vec2(1,1))
            layer.inPoint = inPoint
            layer.outPoint = inPoint + 1.5
            layer.text = TextData(string:words[index],fontName:"AvenirNext-Heavy",fontSize:43)
            let preset = try XCTUnwrap(TextPresetLibrary.animation(ids[index]))
            XCTAssertTrue(TextPresetLibrary.applyPreset(preset, to:&layer, start:inPoint, duration:1.22))
            project.layers.append(layer)
        }
        let video = try await Exporter().export(project:project, settings:ExportSettings(format:.mp4), mediaURL:media) { _ in }
        defer { try? FileManager.default.removeItem(at:video) }
        let data = try Data(contentsOf:video)
        XCTAssertGreaterThan(data.count, 9000)
        try data.write(to:output.appendingPathComponent("text-premades.mp4"), options:.atomic)
    }

    private func snapshot(_ renderer: Renderer, _ project: Project, at time: Double) throws -> [UInt8] {
        try XCTUnwrap(renderer.renderPixels(project:project, time:time, renderScale:0.625, mediaURL:media)).rgba
    }

    private func writeFrame(_ renderer: Renderer, _ project: Project, _ time: Double, directory: URL, name: String) throws {
        try FileManager.default.createDirectory(at:directory, withIntermediateDirectories:true)
        let frame = try XCTUnwrap(renderer.renderImage(project:project, time:time, maxDimension:200, mediaURL:media))
        try XCTUnwrap(frame.pngData()).write(to:directory.appendingPathComponent(name + ".png"))
    }

    private func reviewFolder() throws -> URL {
        let folder = URL(fileURLWithPath:"/tmp/awi-authoring/text-premades", isDirectory:true)
        try FileManager.default.createDirectory(at:folder, withIntermediateDirectories:true)
        return folder
    }
}
