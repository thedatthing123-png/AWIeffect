import XCTest
@testable import AWIeffect

final class SceneRecipeTests: XCTestCase {
    @MainActor func testEditableBuildPreviewUndoReopen() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let p = Project.new(name: "Trial",width: 640,height: 360,fps: 30)
        let editor = EditorState(project:p,store:ProjectStore(root: root))
        let base = editor.project
        let input = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(SceneRecipe.example.utf8)) as? [String:Any])
        let draft = try SceneRecipe.prepare(input, in:base)
        XCTAssertEqual(editor.project,base)
        XCTAssertEqual(draft.ids.count,2)
        XCTAssertEqual(draft.project.layers.last?.transform.scale.keyframes.count,3)
        XCTAssertEqual(draft.project.layers.first?.path?.staticValue.vertices.count,2)
        XCTAssertNotNil(draft.project.layers.first?.transform.rotation.expression)
        try SceneRecipe.commit(draft,original:base,editor:editor)
        XCTAssertEqual(editor.project.layers.count,2)
        XCTAssertThrowsError(try SceneRecipe.commit(draft,original:base,editor:editor))
        let data = try JSONEncoder().encode(editor.project)
        let loaded = try JSONDecoder().decode(Project.self,from:data)
        XCTAssertEqual(loaded.layers.map(\.id),draft.project.layers.map(\.id))
        XCTAssertEqual(loaded.layers.first?.path,draft.project.layers.first?.path)
        editor.undo()
        XCTAssertEqual(editor.project.layers,base.layers)
    }
    @MainActor func testInvalidFinalStepCannotLeakPartialLayers() throws {
        let p = Project.new(name:"Reject",width:640,height:360,fps:30)
        for bad in [["kind":"solid","id":"a"],["kind":"camera","parent":"missing"],["kind":"path"],["kind":"text"],["kind":"unknown"]] {
            let input: [String:Any] = ["layers":[["kind":"solid","id":"a"],bad]]
            XCTAssertThrowsError(try SceneRecipe.prepare(input,in:p))
        }
        XCTAssertTrue(p.layers.isEmpty)
    }
    @MainActor func testCameraParentAndLayerReference() throws {
        var p = Project.new(name:"Rig",width:640,height:360,fps:30)
        let original = p.makeLayer(name:"Image",content:.image(fileName:"art.png",pixelWidth:200,pixelHeight:100),size:Vec2(200,100))
        p.layers = [original]
        let rows: [[String:Any]] = [
            ["kind":"text","text":"Type","id":"title","z":50.0],
            ["kind":"media","source":original.id.uuidString,"parent":"title","id":"plate"],
            ["kind":"camera","id":"cam","keys":["positionZ":[[0.0,-640.0],[1.0,-500.0]]]],
            ["kind":"light","id":"light"]]
        let result = try SceneRecipe.prepare(["layers":rows],in:p)
        XCTAssertTrue(result.project.layers[3].is3D)
        XCTAssertEqual(result.project.layers[2].parentID,result.ids["title"])
        XCTAssertEqual(result.project.layers[2].content,original.content)
        XCTAssertEqual(result.project.layers[1].transform.positionZ.keyframes.count,2)
        XCTAssertNotNil(result.project.layers.first?.light)
    }
    func testKeyAndScreenPlacementKeepDifferentBlendModes() throws {
        var p = Project.new(name:"Ink",width:640,height:360,fps:30)
        let item = StagedOverlay(url:URL(fileURLWithPath:"/tmp/art.png"),name:"Art",content:.image(fileName:"art.png",pixelWidth:200,pixelHeight:100),size:Vec2(200,100),duration:nil)
        let keyed = item.layer(in:&p,at:1,screen:false,green:true,sequence:true)
        XCTAssertEqual(keyed.blendMode,.normal)
        XCTAssertEqual(keyed.effects.first?.typeID,"awi11.advancedChromaKey")
        XCTAssertEqual(keyed.outPoint,3)
        let spark = item.layer(in:&p,at:3,screen:true,green:false,sequence:true)
        XCTAssertEqual(spark.blendMode,.screen)
        XCTAssertTrue(spark.effects.isEmpty)
    }
}
