import XCTest
import UIKit
@testable import AWIeffect

final class CatWorkshopTests: XCTestCase {
    func testCompoundPartKeepsIslandsAndExcludesHoles() throws {
        let rgb = [UInt8](repeating: 255, count: 8*4*4)
        var part = ArtPartition.Region(name: "Arm", points: [[0,0],[4,0],[4,4],[0,4]],
            rings: [[[1,1],[3,1],[3,3],[1,3]], [[6,1],[8,1],[8,3],[6,3]]])
        let split = try ArtPartition(width: 8, height: 4, rgba: rgb, regions: [part])
        XCTAssertEqual(split.counts, [16,16])
        XCTAssertEqual(Array(split.owner[8..<16]), [1,0,0,1,0,0,1,1])
        part.rings = [[[1,1],[3,1]]]
        XCTAssertThrowsError(try ArtPartition(width: 8, height: 4, rgba: rgb, regions: [part]))
    }

    func testInkOnWhiteUnmatesWithoutChangingArtwork() throws {
        let rgba: [UInt8] = [255,255,255,255, 43,43,43,255, 125,125,125,255, 0,0,0,0]
        let outline = ArtPartition.Region(name: "Eyelid", points: [[0,0],[4,0],[4,1],[0,1]], inkOnWhite: true)
        let split = try ArtPartition(width: 4, height: 1, rgba: rgba, regions: [outline])
        let base = split.pixels(0, from: rgba), ink = split.pixels(1, from: rgba)
        XCTAssertEqual(split.counts, [3,2])
        XCTAssertEqual(ink, [0,0,0,0, 0,0,0,212, 0,0,0,130, 0,0,0,0])
        for i in rgba.indices {
            XCTAssertEqual(Int(ink[i]) + Int(base[i]) * (255 - Int(ink[i/4*4+3])) / 255, Int(rgba[i]))
        }
        XCTAssertThrowsError(try ArtPartition(width: 4, height: 1, rgba: rgba, regions: [outline,outline]))
    }

    @MainActor func testSourcePlacementAndBatchUndo() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ProjectStore(root: root)
        var project = Project.new(name: "Motion", width: 160, height: 96, fps: 30, duration: 3)
        guard let engine = DrawEngine(width: 240, height: 128) else { throw XCTSkip("SKIP-GPU: Metal drawing unavailable") }
        let image = try XCTUnwrap(engine.cgImage([UInt8](repeating: 255, count: 240*128*4)))
        let file = try store.importMedia(data: XCTUnwrap(UIImage(cgImage: image).pngData()), ext: "png", into: project.id)
        var source = project.makeLayer(name: "Art", content: .image(fileName: file, pixelWidth: 240, pixelHeight: 128), size: Vec2(240,128))
        source.is3D = true
        source.transform.positionZ = Animated(880)
        source.transform.scale = Animated(Vec2(20,20))
        source.transform.position = Animated(Vec2(44,33))
        project.layers = [source]
        let editor = EditorState(project: project, store: store)
        let draft = try XCTUnwrap(editor.makeDrawEngine(editing: source, independentSource: true))
        XCTAssertEqual(draft.width,240)
        XCTAssertEqual(draft.height,128)
        let report = try await draft.partitionActive([.init(name:"Front", points:[[0,0],[80,0],[80,128],[0,128]])], remainder:"Back")
        XCTAssertEqual(report.count,2)
        let front = try XCTUnwrap(draft.activeLayer)
        let before = draft.revision
        let displaced = try XCTUnwrap(draft.jointPreview(part: front.id, dx: -8, dy: 0, region: CGRect(x: 70,y: 32,width: 16,height: 2)))
        let gap = CutoutBake.pixels(of: displaced, width: 16, height: 2)
        XCTAssertEqual(gap[3],255)
        XCTAssertEqual(gap[4*5+3],0)
        XCTAssertEqual(gap[4*13+3],255)
        XCTAssertEqual(draft.revision,before)
        draft.undo()
        XCTAssertEqual(draft.layers.count,1)
        draft.redo()
        XCTAssertEqual(draft.layers.count,2)
        let id = UUID(), folder = store.mediaFolder(for: project.id)
        _ = try draft.save(doc:id, folder:folder)
        let restored = try XCTUnwrap(DrawEngine.load(doc:id,folder:folder))
        try editor.finishDrawing(restored,editing:nil,output:.parts)
        let placed = try XCTUnwrap(editor.selectedLayer)
        XCTAssertTrue(placed.is3D)
        XCTAssertEqual(placed.transform,source.transform)
        XCTAssertEqual(editor.project.precomps.last?.layers.count,2)
        XCTAssertEqual(editor.project.precomps.last?.width,240)
        XCTAssertEqual(editor.project.layers.last,source)
        editor.undo()
        XCTAssertEqual(editor.project.layers,[source])
    }

    func testLocalExperienceSeparatesExecutionFromApproval() throws {
        var history = CatPractice()
        let request = UUID()
        history.record(request, "partition", "returned")
        XCTAssertTrue(history.advice(for:"separate eyes").isEmpty)
        history.ratings[request] = false
        let copy = try JSONDecoder().decode(CatPractice.self, from: JSONEncoder().encode(history))
        XCTAssertTrue(copy.advice(for:"separate eyes").contains("rejected"))
        XCTAssertTrue(copy.advice(for:"3D camera").isEmpty)
        history.record(UUID(),"partition","failed")
        XCTAssertTrue(history.advice(for:"cutout").contains("failed"))
    }

    func testVocalRetryPreservesTimingAndSkipsSilence() throws {
        XCTAssertNil(AssistantResearch.speechBand([Float](repeating:0,count:16000)))
        var impulse = [Float](repeating:0,count:16000)
        impulse[8000] = 0.1
        let result = try XCTUnwrap(AssistantResearch.speechBand(impulse))
        XCTAssertEqual(result.count,impulse.count)
        XCTAssertTrue(result.prefix(8000).allSatisfy { $0 == 0 })
        XCTAssertGreaterThan(result[8000],0.1)
    }

    @MainActor func testBeamDensityAndOcclusionChangeOutput() throws {
        guard let r = Renderer.shared else { throw XCTSkip("SKIP-GPU: Renderer unavailable") }
        func energy(_ density: Double, _ occlusion: Double) throws -> Int {
            var p = Project.new(name:"Beam",width:96,height:96,fps:30,duration:1,background:.black)
            var plate = p.makeLayer(name:"Plate",content:.solid,size:Vec2(96,96))
            plate.fill = Animated(.black)
            var beam = EffectRegistry.beam10.makeInstance()
            beam.params["density"] = .number(Animated(density))
            beam.params["occlusion"] = .number(Animated(occlusion))
            beam.params["dust"] = .number(Animated(0))
            plate.effects = [beam]
            p.layers = [plate]
            let pixels = try XCTUnwrap(r.renderPixels(project:p,time:0,mediaURL:{URL(fileURLWithPath:$0)})).rgba
            return stride(from:0,to:pixels.count,by:4).reduce(0) { $0 + Int(pixels[$1]) }
        }
        let lit = try energy(0.6,0)
        XCTAssertGreaterThan(lit,try energy(0,0) + 100)
        XCTAssertGreaterThan(lit,try energy(0.6,1) + 100)
    }

    func testRetryLimits() throws {
        let url = try XCTUnwrap(URL(string:"https://example.org"))
        for (seconds, delay) in [("8",Double(8)),("500",nil)] {
            let http = try XCTUnwrap(HTTPURLResponse(url:url,statusCode:429,httpVersion:nil,headerFields:["Retry-After":seconds]))
            XCTAssertEqual(CatTemporaryFailure.delay(CatTemporaryFailure(http),attempt:0),delay)
        }
        XCTAssertNil(CatTemporaryFailure.delay(URLError(.timedOut),attempt:2))
        XCTAssertNil(CatTemporaryFailure.delay(URLError(.cancelled),attempt:0))
    }
}
