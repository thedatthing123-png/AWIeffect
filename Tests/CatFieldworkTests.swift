import XCTest
import UIKit
@testable import AWIeffect

final class CatFieldworkTests: XCTestCase {
    func testChatAttachmentBatchesKeepEarlierIndicesAndRejectOverflow() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let manifest = dir.appendingPathComponent("chat.reference")
        let files = try (0..<50).map { i -> AssistantAttachment in
            let url = dir.appendingPathComponent("item-\(i)." + (i.isMultiple(of: 2) ? "jpg" : "wav"))
            try Data([UInt8(i)]).write(to: url)
            return try AssistantAttachment.read(url)
        }
        defer { files.forEach { $0.removeVideo() } }
        XCTAssertThrowsError(try AssistantAttachment.appendBatch(files + [files[0]], to: manifest))
        XCTAssertEqual(try AssistantAttachment.appendBatch(Array(files.prefix(4)), to: manifest).count, 4)
        XCTAssertEqual(try AssistantAttachment.appendBatch(Array(files[4..<8]), to: manifest).count, 8)
        XCTAssertEqual(try AssistantAttachment.appendBatch(files, to: manifest).count, 58)
        let restored = try AssistantAttachment.appendBatch([], to: manifest)
        XCTAssertEqual(restored.map(\.name), (Array(files.prefix(8)) + files).map(\.name))
        for (i, file) in restored.enumerated() {
            XCTAssertTrue(file.data.isEmpty)
            let local = try file.localFile()
            XCTAssertFalse(local.temporary)
            XCTAssertEqual(try Data(contentsOf: local.url), Data([UInt8(i < 8 ? i : i - 8)]))
        }
        XCTAssertTrue(try AssistantAttachment.appendBatch([], to: dir.appendingPathComponent("other")).isEmpty)
        try Data([0xff]).write(to: manifest)
        XCTAssertThrowsError(try AssistantAttachment.appendBatch(files, to: manifest))
        XCTAssertEqual(try Data(contentsOf: manifest), Data([0xff]))
    }

    func testPublicPageDiscoveryAndContinuation() throws {
        let base = try XCTUnwrap(URL(string: "https://example.org/help/start"))
        let html = """
        <head><meta content="https://cdn.example.org/cover.jpg" property="og:image"></head>
        <main><a href='../queue'>Queue</a><img src="/sample.png"><a href="http://localhost/secret">Bad</a>
        <a href="mailto:test@example.org">Skip</a><script>hidden()</script>\(String(repeating: "A", count: 12500))finish</main>
        """
        let result = try AssistantWebResearch.pageResult(html, url: base)
        for value in ["https://cdn.example.org/cover.jpg", "https://example.org/queue", "https://example.org/sample.png", "offset 12000"] {
            XCTAssertTrue(result.contains(value))
        }
        for value in ["localhost", "mailto:", "hidden()", "finish"] { XCTAssertFalse(result.contains(value)) }
        XCTAssertTrue(try AssistantWebResearch.pageResult(html, url: base, offset: 12000).contains("finish"))
        XCTAssertThrowsError(try AssistantWebResearch.pageResult("<title>Page not found - Example</title>" + html, url: base))
    }

    func testPublicArticleText() {
        let html = "<header>Menu</header><main class='content'><script>hidden()</script><h1>Play Queue</h1><p>Music &amp; podcasts</p><svg>icon</svg></main>"
        XCTAssertEqual(AssistantWebResearch.articleText(html), "Play Queue Music & podcasts")
    }

    private let folder = URL(fileURLWithPath:"/tmp/awi-authoring/cat-fieldwork", isDirectory:true)
    private func save(_ rows: [[String:Any]], _ file: String) throws {
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
        try JSONSerialization.data(withJSONObject:rows,options:[.sortedKeys]).write(to:folder.appendingPathComponent(file))
    }

    @MainActor func testFieldNotesAndControlNamesAreDiscoverable() throws {
        for title in ["Redraw hidden artwork ink and smudge repair", "Kinetic typography lyric 3D text and connected transitions",
                      "MMV hair bend wave puppet bone rig and animation meme", "Comparing a correction and preserving a successful first pass"] {
            let excerpt = AssistantEditingKnowledge.lookup(title, maxCharacters: 2200)
            XCTAssertTrue(excerpt.hasPrefix(title + "\n"), title)
            XCTAssertLessThanOrEqual(excerpt.count,2200)
        }
        let result = try AssistantEditor.findEffects(["query":"beam Air Density","limit":60])
        XCTAssertTrue(result.contains("awi10.volumetricBeam"))
    }

    func testFollowUpCarriesTechniqueWithoutReplayingBrief() {
        let prior = "Animate the camera orbit in 3D with layers.\nAttachments: secretposter.png"
        let next = AssistantEditingKnowledge.studyQuery("make it smoother", previous: prior)
        XCTAssertTrue(next.contains("camera"))
        XCTAssertFalse(next.contains("secretposter"))
        XCTAssertFalse(next.contains("layers"))
        XCTAssertEqual(AssistantEditingKnowledge.studyQuery("fix this poster", previous: prior),"fix this poster")
        XCTAssertEqual(AssistantEditingKnowledge.studyQuery("continue", previous:nil),"continue")
    }

    func testShortHandoffCoverageAndRecheck() {
        for fps in [23.976, 24.0, 25, 30, 50, 59.94, 60, 120] {
            for index in 1...120 {
                let range = 0.0...5.0
                let start = Double(index) / 30
                var check = CatReview()
                check.change(range)
                let baseline = check.times(in: range, fps: fps)
                check.mark([.nan, .infinity, start, start + 0.16])
                XCTAssertTrue(check.needsSequence)
                let actual = check.times(in: range, fps: fps)
                XCTAssertTrue(Set(baseline).isSubset(of: Set(actual)))
                XCTAssertLessThanOrEqual(actual.count, 8)
                XCTAssertTrue(actual.contains { $0 >= start && $0 <= start + 0.16 })
                check.sampled(range, times: actual)
                check.change(range)
                check.mark([1.33, 1.4])
                XCTAssertEqual(actual, check.times(in: range, fps: fps))
            }
        }
    }

    @MainActor func testBlankHandoffAndRepairedOverlap() throws {
        guard let renderer = Renderer.shared else { throw XCTSkip("SKIP-GPU") }
        var rows = [[String:Any]]()
        for fps in [24.0, 30, 60] {
            for t in [0.4, 1.2, 2.9, 3.95] {
                var project = Project.new(name:"Handoff", width:128, height:96, fps:fps, duration:5, background:.black)
                var outgoing = project.makeLayer(name:"Message", content:.text, size:Vec2(1,1))
                outgoing.text = TextData(string:"Hi",fontSize:32)
                outgoing.text?.fill = Animated(.white)
                outgoing.transform.position = Animated(Vec2(64,48))
                outgoing.transform.opacity.keyframes = [Keyframe(time:t-0.05,value:100),Keyframe(time:t,value:0)]
                var incoming = outgoing
                incoming.id = UUID()
                incoming.text = TextData(string:"OK",fontSize:32)
                incoming.text?.fill = Animated(.white)
                incoming.transform.opacity.keyframes = [Keyframe(time:t+0.16,value:0),Keyframe(time:t+0.21,value:100)]
                project.layers = [outgoing,incoming]
                var review = CatReview()
                review.change(0...5)
                review.mark(outgoing.keyframeTimes + incoming.keyframeTimes)
                for layer in project.layers {
                    review.markOpacity(layer.transform.opacity.keyframes.map { ($0.time, $0.value) })
                }
                let times = review.times(in:0...5,fps:fps)
                let at = try XCTUnwrap(times.first { $0 >= t && $0 <= t + 0.16 })
                func ink(_ p: Project) throws -> Int {
                    let pixels = try XCTUnwrap(renderer.renderPixels(project:p,time:at,mediaURL:{ URL(fileURLWithPath:$0) })).rgba
                    return stride(from:0,to:pixels.count,by:4).filter { pixels[$0] > 64 }.count
                }
                let before = try ink(project)
                XCTAssertEqual(before,0)
                project.layers[1].transform.opacity.keyframes = [Keyframe(time:t-0.05,value:0),Keyframe(time:t,value:100)]
                let after = try ink(project)
                XCTAssertGreaterThan(after,8)
                rows.append(["fps":fps,"sample":at,"before":before,"after":after])
            }
        }
        try save(rows,"handoffs.json")
    }

    func testReviewRequiresFreshPixelsAndRejectsInventedLabels() {
        var r = CatReview()
        let note = "Check the hair.\n[[take matte fringe revise]]"
        XCTAssertNil(r.finish(note).evidence)
        r.change(0.2...0.7)
        let first = r.times(in:0.2...0.7,fps:30)
        XCTAssertEqual(first.count,7)
        r.sampled(0.2...0.7)
        XCTAssertEqual(r.finish(note).text,"Check the hair.")
        XCTAssertEqual(r.finish(note).evidence,"matte/fringe/revise/single")
        r.change(0.3...0.6)
        XCTAssertNil(r.finish(note).evidence)
        r.change(0.2...0.7)
        XCTAssertEqual(r.pending,r.last)
        r.sampled(0.2...0.7)
        XCTAssertEqual(r.finish(note).evidence,"matte/fringe/revise/rechecked")
        XCTAssertEqual(r.finish("Done [[take matte clear keep]]").text,"Done")
        r.invalidate()
        XCTAssertNil(r.finish(note).evidence)
        r.inspect()
        XCTAssertNil(r.finish("Done\n[[take matte send_secrets keep]]").evidence)
        XCTAssertNil(r.finish("Done\n[[take matte clear approved]]").evidence)
        XCTAssertEqual(r.times(in:0...0,fps:60),[0])
        var p = CatPractice()
        let id = UUID()
        p.record(id,"visual_review","matte/fringe/revise/rechecked")
        XCTAssertTrue(p.advice(for:"cutout").contains("fringe"))
        XCTAssertTrue(p.advice(for:"camera").isEmpty)
        p.ratings[id] = false
        XCTAssertTrue(p.advice(for:"cutout").isEmpty)
    }

    @MainActor func testOrderAndCompositionChangesInvalidateReview() {
        var p = Project.new(name:"Cut",width:120,height:120,fps:24,duration:2,background:.black)
        p.layers = ["A","B"].map { p.makeLayer(name:$0,content:.solid,size:Vec2(80,80)) }
        var q = p
        q.layers.reverse()
        XCTAssertNotNil(AssistantEditor.changedVisualRange(before:p,after:q))
        q = p
        q.background = .white
        XCTAssertNotNil(AssistantEditor.changedVisualRange(before:p,after:q))
        q = p
        q.name = "Owner"
        XCTAssertNil(AssistantEditor.changedVisualRange(before:p,after:q))
    }

    @MainActor func testTrialCannotAffectAuthoredStack() throws {
        var p = Project.new(name:"Proof",width:120,height:120,fps:24,duration:2)
        var l = p.makeLayer(name:"Plate",content:.solid,size:Vec2(80,80))
        l.effects = [EffectRegistry.beam10.makeInstance()]
        p.layers = [l]
        let args: [String:Any] = ["layer":l.id.uuidString,"bypass":[l.effects[0].id.uuidString],
                                   "add":[["type":EffectRegistry.beam10.id,"params":["density":0.6]]]]
        let q = try AssistantEditor.audition(p,args)
        XCTAssertFalse(q.layers[0].effects[0].isEnabled)
        XCTAssertEqual(q.layers[0].effects[1].number("density",0),0.6)
        XCTAssertEqual(p.layers,[l])
        for key in ["wrong","density"] {
            XCTAssertThrowsError(try AssistantEditor.audition(p,["layer":l.id.uuidString,"add":[["type":EffectRegistry.beam10.id,"params":[key:Double.infinity]]]]))
        }
    }

    @MainActor func testTrialAcceptsAnOptionalBeamAndValidatesRequiredGuides() throws {
        var p = Project.new(name:"Beams",width:128,height:128,fps:30,duration:1)
        let base = p.makeLayer(name:"Back",content:.solid,size:Vec2(128,128))
        let ref = p.makeLayer(name:"Edge",content:.shape(.ellipse),size:Vec2(48,48))
        p.layers = [base,ref]
        func trial(_ type: String, _ guide: UUID?) throws -> EffectInstance {
            var args: [String:Any] = ["type":type]
            if let guide { args["guide"] = guide.uuidString }
            let result = try AssistantEditor.audition(p,["layer":base.id.uuidString,"add":[args]])
            return try XCTUnwrap(result.layers.first?.effects.first)
        }
        let beam = EffectRegistry.beam10.id
        XCTAssertTrue(EffectRegistry.layerRefIDs.contains(beam))
        XCTAssertFalse(EffectRegistry.requiredLayerRefIDs.contains(beam))
        XCTAssertNil(try trial(beam,nil).text?["layer"])
        XCTAssertEqual(try trial(beam,ref.id).text?["layer"],ref.id.uuidString)
        XCTAssertThrowsError(try trial(beam,base.id))
        XCTAssertThrowsError(try trial(beam,UUID()))
        let map = "awi18.displacementMap"
        XCTAssertThrowsError(try trial(map,nil))
        XCTAssertEqual(try trial(map,ref.id).text?["layer"],ref.id.uuidString)
        XCTAssertTrue(p.layers.allSatisfy { $0.effects.isEmpty })
    }

    @MainActor func testCatalogueAgainstEveryTrialAndRecordSetupRequirements() throws {
        var p = Project.new(name:"Lab",width:128,height:128,fps:30,duration:2)
        let l = p.makeLayer(name:"Ink",content:.shape(.ellipse),size:Vec2(80,80))
        p.layers = [l]
        var rows = [[String:Any]]()
        let catalog = try XCTUnwrap(AILink.catalog()["effects"] as? [[String:Any]])
        XCTAssertEqual(catalog.count,EffectRegistry.all.count)
        for (base, entry) in zip(EffectRegistry.all, catalog) {
            let d = try XCTUnwrap(EffectRegistry.definition(base.id))
            XCTAssertEqual(entry["id"] as? String, d.id)
            let fields = try XCTUnwrap(entry["params"] as? [[String:Any]])
            XCTAssertEqual(fields.compactMap { $0["id"] as? String }, d.params.map(\.id), d.id)
            let needsSetup = (EffectRegistry.layerRefIDs.contains(d.id) && d.id != "awi10.volumetricBeam") || d.id == "awi20.softBody" || !(d.isPixelEffect || d.isTransformEffect)
            let q = try? AssistantEditor.audition(p,["layer":l.id.uuidString,"add":[["type":d.id]]])
            XCTAssertEqual(q == nil,needsSetup,d.id)
            if let fx = q?.layers.first?.effects.first {
                XCTAssertEqual(fx.typeID,d.id)
                XCTAssertEqual(Set(fx.params.keys),Set(fields.compactMap { $0["id"] as? String }), d.id)
            }
            rows.append(["id":d.id,"category":d.category.rawValue,"parameters":d.params.count,"trial":q != nil])
        }
        XCTAssertTrue(p.layers[0].effects.isEmpty)
        try save(rows,"trial-catalog.json")
    }

    // Compare native renders of two layouts against the stated requirement of fully visible type.
    // A coverage check cannot decide if the lettering is beautiful.
    @MainActor func testTypeFramingAcrossFormatsAndAngles() throws {
        guard let r = Renderer.shared else { throw XCTSkip("SKIP-GPU: Metal unavailable") }
        var rows = [[String:Any]]()
        let words = ["OK","TIME","TURN","WAVE","OFFLINE","OUTSIDE","IN MOTION","FEELING","AFTER DARK","RELEASE"]
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
        for (w,h) in [(192,108),(144,144),(108,192)] {
            for angle in [0.0, 32.0, -50.0, 68.0] {
                for (ordinal,word) in words.enumerated() {
                    try autoreleasepool {
                        var p = Project.new(name:"Framing",width:w,height:h,fps:30,duration:2,background:.black)
                        var l = p.makeLayer(name:word,content:.text,size:Vec2(1,1))
                        l.is3D = angle != 0
                        l.transform.rotationY = Animated(angle)
                        l.text = TextData(string:word,fontSize:32)
                        l.text?.fill = Animated(.white)
                        l.transform.position = Animated(Vec2(Double(w)/2,Double(h)/2))
                        p.layers = [l]
                        func review(_ size: Double, _ label: String) throws -> [Int] {
                            p.layers[0].text?.fontSize = size
                            let data = try XCTUnwrap(r.renderPixels(project:p,time:0,mediaURL:{ URL(fileURLWithPath:$0) })).rgba
                            var n = 0, border = 0, left = w, right = 0
                            for k in 0..<(w*h) where data[4*k] > 64 {
                                let x = k%w, y = k/w
                                n += 1
                                if min(x,w-1-x,y,h-1-y) < 3 { border += 1 }
                                left = min(left,x)
                                right = max(right,x)
                            }
                            if ordinal == 8 || ordinal == 0 {
                                let image = try XCTUnwrap(r.renderImage(project:p,time:0,maxDimension:192,mediaURL:{URL(fileURLWithPath:$0)}))
                                try image.pngData()?.write(to:folder.appendingPathComponent("\(w)-\(Int(angle))-\(ordinal)-\(label).png"))
                            }
                            return [n,border,max(0,right-left+1)]
                        }
                        let a = try review(32,"before")
                        let size = min(32.0,Double(w)*0.81/(Double(word.count)*0.72))
                        let b = try review(size,"after")
                        let selected = a[1] > 0 && b[1] == 0 && b[0] > 8 ? "fit" : (a[1] == 0 && a[0] > 8 ? "keep" : "inspect")
                        rows.append(["w":w,"angle":angle,"text":word,"a":a,"b":b,"result":selected])
                    }
                }
            }
        }
        try save(rows,"framing.json")
        XCTAssertEqual(rows.count,120)
        XCTAssertTrue(rows.contains { $0["result"] as? String == "fit" })
        XCTAssertTrue(rows.contains { $0["result"] as? String == "keep" })
    }
}
