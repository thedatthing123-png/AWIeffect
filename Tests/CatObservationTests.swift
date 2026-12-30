import XCTest
@testable import AWIeffect

final class CatObservationTests: XCTestCase {
    func testOldPracticeAndPrivateInputs() throws {
        let request = UUID()
        var ledger = CatPractice()
        ledger.record(request,"repair","failed")
        ledger.record(request,"private_file_name","returned")
        ledger.record(request,"art_studio","returned")
        let old = try JSONEncoder().encode(ledger)
        let previous = try JSONDecoder().decode(CatPractice.self, from: old)
        XCTAssertNil(previous.recent.first?.observation)
        let p = Project.new(name: "Private title",width: 1080,height: 1920,fps: 30)
        let proof = CatObservation(project:p,media:[.image],times:[0.25,0.4,.nan,-1,0.25],attempts:ledger.recent)
        XCTAssertEqual(proof.format,.portrait)
        XCTAssertEqual(proof.actions,["art_studio"])
        XCTAssertEqual(proof.failed,["repair"])
        XCTAssertEqual(proof.frames,[0.25,0.4])
        let data = try JSONEncoder().encode(proof)
        let text = String(decoding:data,as:UTF8.self)
        XCTAssertFalse(text.contains("Private"))
        XCTAssertFalse(text.contains("private_file_name"))
        ledger.record(request,"visual_review","matte/fringe/revise/single",observation:proof)
        ledger.record(request,"visual_review","matte/clear/keep/rechecked",observation:proof)
        let encoded = try JSONEncoder().encode(ledger)
        var saved = try JSONDecoder().decode(CatPractice.self,from:encoded)
        let art = saved.advice(for:"matte", project:p,media:[.image])
        XCTAssertTrue(art.contains("rechecked"))
        XCTAssertFalse(art.contains("fringe"))
        XCTAssertFalse(art.contains("Tools used"))
        XCTAssertTrue(saved.advice(for:"matte",project:p,media:[.video]).isEmpty)
        saved.ratings[request] = true
        let rated = saved.advice(for:"matte",project:p,media:[.image])
        XCTAssertTrue(rated.contains("Tools used: art_studio"))
        XCTAssertFalse(rated.contains("Tools used: repair"))
        saved.ratings[request] = false
        XCTAssertTrue(saved.advice(for:"matte",project:p,media:[.image]).isEmpty)
        for i in 0...170 { saved.record(UUID(),"preview","\(i)") }
        XCTAssertEqual(saved.recent.count,160)
        XCTAssertNil(saved.ratings[request])
    }

    func testSingleOrUnrelatedFrameCannotClearAMovingChange() {
        for fps in [23.976,24,25,29.97,30,50,59.94,60,120] {
            var r = CatReview()
            r.change(0.8...1.7)
            r.requireMotion()
            XCTAssertFalse(r.covers([1],fps:fps))
            XCTAssertFalse(r.covers([1,1+0.001],fps:fps))
            XCTAssertFalse(r.covers([0.1,0.25,0.42],fps:fps))
            XCTAssertTrue(r.covers([0.7,0.9,1.2,2.0],fps:fps))
            r.inspect(times:[0.9,1.2])
            XCTAssertEqual(r.proofTimes,[0.9,1.2])
            r.change(2...3)
            XCTAssertFalse(r.observed)
            XCTAssertTrue(r.covers([2.5],fps:fps))
        }
    }

    func testRequestedTimesAndContactSheetShareOneClock() {
        var p = Project.new(name:"Clock",width:640,height:360,fps:30)
        p.duration = 4
        func samples(_ args: [String:Any]) -> [Double] {
            CatPreview.times("preview_motion",args,project:p,playhead:0.1)
        }
        XCTAssertEqual(samples(["times":[4.0,4.0,3.999]]),[4.0-1.0/30.0])
        XCTAssertEqual(samples(["times":[0.1,0.0,0.1]]),[0,0.1])
        XCTAssertTrue(samples(["times":[Double.nan]]).isEmpty)
        XCTAssertTrue(samples(["times":[0.0,4.01]]).isEmpty)
        XCTAssertTrue(samples(["times":Array(repeating:1.0,count:9)]).isEmpty)
        XCTAssertEqual(samples(["start":1.0,"end":1.0]),[1])
        XCTAssertEqual(samples(["start":1.0,"end":3.0,"samples":3]),[1,2,3])
        XCTAssertEqual(samples([:]).first,0)
        XCTAssertEqual(CatPreview.times("preview",["time":2.0],project:p,playhead:0),[2])
        XCTAssertEqual(CatPreview.times("review_cut",["time":1.0],project:p,playhead:0),
                       AssistantCutReview.times(at:1,duration:4,fps:30))
        XCTAssertTrue(CatPreview.times("inspect_reference",[:],project:p,playhead:0).isEmpty)
    }

    func testAllBundledHeadingsResolveAndLongNotesHaveAContinuation() {
        let titles = AssistantEditingKnowledge.titles
        XCTAssertGreaterThan(titles.count,190)
        XCTAssertEqual(titles.count,Set(titles.map { $0.lowercased() }).count)
        var long = 0
        for name in titles {
            let full = AssistantEditingKnowledge.chapter(name,offset:0,pageSize:1_000_000)
            XCTAssertTrue(full.hasPrefix(name + "\n"),name)
            let body = String(full.dropFirst(name.count + 1))
            XCTAssertFalse(body.isEmpty,name)
            if body.count > 250 {
                long += 1
                let page = AssistantEditingKnowledge.chapter(name,offset:250,pageSize:1_000_000)
                XCTAssertEqual(page,name + "\n" + body.dropFirst(250),name)
            }
        }
        XCTAssertGreaterThan(long,50)
        let snippet = AssistantEditingKnowledge.lookup("Redraw hidden artwork ink and smudge repair",maxCharacters:325)
        XCTAssertLessThanOrEqual(snippet.count,325)
        XCTAssertTrue(snippet.contains("offset"))
        let p = Project.new(name:"Private project",width:640,height:360,fps:30)
        let advice = AssistantEditingKnowledge.forShot("remove the background",project:p,media:[.video])
        XCTAssertTrue(advice.contains("640×360"))
        XCTAssertFalse(advice.contains(p.name))
        XCTAssertTrue(advice.lowercased().contains("rotoscope"))
        XCTAssertLessThanOrEqual(advice.count,4200)
        let color = AssistantEditingKnowledge.forShot("skin turns green halfway through, leave the wall as it was",project:p,media:[.video])
        XCTAssertTrue(color.lowercased().contains("color correction"))
        let rig = AssistantEditingKnowledge.forShot("lock both heels during the torso twist",project:p,media:[.illustration])
        XCTAssertTrue(rig.lowercased().contains("puppet"))
        let delivery = AssistantEditingKnowledge.forShot("save with alpha, how big is this render",project:p,media:[])
        XCTAssertTrue(delivery.lowercased().contains("export"))
    }
}
