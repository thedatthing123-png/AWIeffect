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

extension SceneRecipeTests {
    @MainActor func testDrivenLightLensAndTypeAreEditableAndReproducible() throws {
        let input = #"""
        {"layers":[
          {"kind":"text","text":"Ink","drive":{"tracking":"8*time"},"blend":"screen"},
          {"kind":"light","lightType":"point","shadows":true,"drive":{"intensity":"120 - 10*time"}},
          {"kind":"camera","dof":true,"drive":{"focusDistance":"800+time*50","target":"[time*40,120]"},"ease":[0.14,0.42,0.36,1],"keys":{"zoom":[[0,800],[2,900]]}}
        ]}
        """#
        let p = Project.new(name:"Trial",width:640,height:360,fps:30)
        let data = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(input.utf8)) as? SceneRecipe.Fields)
        let trial = try SceneRecipe.prepare(data, in:p).project
        let saved = try JSONDecoder().decode(Project.self, from:JSONEncoder().encode(trial))
        let frame = ExpressionResolver.resolve(saved,time:1)
        XCTAssertEqual(frame.layers[0].camera?.pointOfInterest?.staticValue, Vec2(40,120))
        XCTAssertEqual(frame.layers[0].camera?.focusDistance.staticValue,850)
        XCTAssertEqual(frame.layers[0].camera?.zoom.keyframes.first?.easeOut.x,0.14)
        XCTAssertEqual(frame.layers[1].light?.intensity.staticValue,110)
        XCTAssertEqual(frame.layers[1].light?.castsShadows,true)
        XCTAssertEqual(frame.layers[2].text?.tracking.staticValue,8)
        XCTAssertEqual(frame.layers[2].blendMode,.screen)
        XCTAssertEqual(saved.layers[2].text?.tracking.expression,"8*time")
        XCTAssertThrowsError(try SceneRecipe.prepare(["layers":[["kind":"ellipse","drive":["zoom":"time"]]]],in:p))
    }
}

extension SceneRecipeTests {
    @MainActor func testBindingsSurviveLayerReorderAndRejectInvalidExpressions() throws {
        let p = Project.new(name:"Links",width:640,height:360,fps:30)
        func scene(_ code: String) -> SceneRecipe.Fields {
            let layers: [SceneRecipe.Fields] = [
                ["id":"main","kind":"solid","position":[18.0,50.0]],
                ["id":"chip","kind":"ellipse","drive":["position":code]]
            ]
            return ["layers":layers]
        }
        var copy = try SceneRecipe.prepare(scene("@{main}.position"),in:p).project
        copy.layers.reverse()
        copy.layers[0].name = "New Name"
        copy.layers[0].transform.position = Animated(Vec2(46,92))
        XCTAssertEqual(ExpressionResolver.resolve(copy,time:1).layers[1].transform.position.staticValue,Vec2(46,92))
        XCTAssertThrowsError(try SceneRecipe.prepare(scene("@{missing}.position"),in:p))
        XCTAssertThrowsError(try SceneRecipe.prepare(scene("badName +"),in:p))
        XCTAssertThrowsError(try SceneRecipe.prepare(scene("[NaN,Infinity]"),in:p))
        XCTAssertTrue(p.layers.isEmpty)
    }
}

extension SceneRecipeTests {
    @MainActor func testTitleBackingFollowsShapedTypeAfterReplacement() throws {
        let p = Project.new(name:"Title",width:1280,height:720,fps:30)
        let data = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(SceneRecipe.fitTitle.utf8)) as? SceneRecipe.Fields)
        var draft = try SceneRecipe.prepare(data,in:p).project
        let original = ExpressionResolver.resolve(draft,time:1).layers[1].size.staticValue
        draft.layers[0].text?.string = "after hours on the train"
        let result = ExpressionResolver.resolve(draft,time:1)
        let r = try XCTUnwrap(Renderer.textBounds(draft.layers[0],time:1))
        let newSize = result.layers[1].size.staticValue
        XCTAssertGreaterThan(newSize.x,original.x)
        XCTAssertEqual(newSize.x, Double(r.width)+68,accuracy:0.001)
        XCTAssertEqual(newSize.y, Double(r.height)+28,accuracy:0.001)
        XCTAssertEqual(result.layers[1].transform.position.staticValue.x,p.center.x+Double(r.midX),accuracy:0.001)
    }
}
