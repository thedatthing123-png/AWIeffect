import XCTest
import UIKit
@testable import AWIeffect

final class OrbitFilmTests: XCTestCase {
    @MainActor func testOrbitFilm() async throws {
        let paper = RGBA(hex: 0xF4F0E4), ink = RGBA(hex: 0x171815), red = RGBA(hex: 0xF44624)
        var p = Project.new(name: "Orbit", width: 900, height: 1120, fps: 60, duration: 5.4, background: paper)
        p.motionBlurEnabled = true
        p.shutterAngle = 210
        p.blurSamples = 10
        func xy(_ keys: [(Double,Double,Double)]) -> Animated<Vec2> {
            var a = Animated(Vec2(keys[0].1,keys[0].2))
            a.keyframes = keys.map { Keyframe(time: $0.0, value: Vec2($0.1,$0.2), interpolation: .linear) }
            return a
        }
        func shape(_ name: String,_ x: Double,_ y: Double,_ w: Double,_ h: Double,_ color: RGBA) -> Layer {
            var l = p.makeLayer(name: name, content: .shape(.rectangle), size: Vec2(w,h))
            l.transform.position = Animated(Vec2(x,y))
            l.fill = Animated(color)
            return l
        }
        func ease(_ t: Double) -> Double {
            let u = min(1,max(0,t))
            return u*u*(3-2*u)
        }
        var pointer = shape("Pointer",0,0,98,118,ink)
        pointer.content = .shape(.path)
        let pts = [Vec2(-34,-49),Vec2(39,3),Vec2(9,9),Vec2(28,45),Vec2(9,54),Vec2(-9,18),Vec2(-33,41)]
        pointer.path = Animated(BezierPath(vertices: pts.map { PathVertex(point: $0) }))
        pointer.stroke.enabled = true
        pointer.stroke.width = Animated(5)
        pointer.stroke.color = Animated(paper)
        pointer.motionBlur = true
        var cursorKeys: [(Double,Double,Double)] = []
        func sweep(_ start: Double,_ end: Double,_ a: Vec2,_ b: Vec2,_ c: Vec2,_ d: Vec2) {
            for i in 0...36 {
                let f = Double(i)/36
                let u = ease(f), v = 1-u
                let x = v*v*v*a.x + 3*v*v*u*b.x + 3*v*u*u*c.x + u*u*u*d.x
                let y = v*v*v*a.y + 3*v*v*u*b.y + 3*v*u*u*c.y + u*u*u*d.y
                cursorKeys.append((start+(end-start)*f,x+34,y+49))
            }
        }
        sweep(0,0.73,Vec2(720,1190),Vec2(440,620),Vec2(46,880),Vec2(113,560))
        sweep(0.87,1.39,Vec2(113,560),Vec2(108,780),Vec2(483,798),Vec2(532,766))
        sweep(1.72,2.35,Vec2(532,766),Vec2(745,674),Vec2(848,725),Vec2(789,612))
        pointer.transform.scale = xy([(0.70,100,100),(0.78,78,78),(0.87,100,100),(2.34,100,100),(2.42,78,78),(2.53,100,100)])
        pointer.outPoint = 3.43
        var caret = shape("Insertion",111,560,6,162,red)
        caret.inPoint = 0.16
        caret.outPoint = 2.04
        caret.transform.opacity.keyframes = [(0.16,100.0),(0.41,0.0),(0.63,100.0)].map { Keyframe(time:$0.0,value:$0.1,interpolation:.hold) }
        var word = p.makeLayer(name: "Orbit",content:.text,size:Vec2(890,330))
        word.transform.position = Animated(Vec2(432,560))
        var text = TextData(string:"ORBIT",fontName:"HelveticaNeue-Bold",fontSize:207)
        text.tracking = Animated(-9)
        text.fill = Animated(ink)
        var type = TextAnimator(name:"Strike")
        type.properties.opacity = Animated(0)
        type.selector.start.keyframes = [Keyframe(time:0,value:0,interpolation:.hold)]
        caret.transform.position.keyframes = [Keyframe(time:0,value:Vec2(111,560),interpolation:.hold)]
        let stops = [267.0,407,547,597,716]
        for (i,t) in [0.99,1.12,1.34,1.42,1.62].enumerated() {
            type.selector.start.keyframes.append(Keyframe(time:t,value:Double(i+1)*20,interpolation:.hold))
            caret.transform.position.keyframes.append(Keyframe(time:t,value:Vec2(stops[i],560),interpolation:.hold))
        }
        text.animators = [type]
        word.text = text
        var dot = shape("Period",789,612,53,53,red)
        dot.content = .shape(.ellipse)
        dot.motionBlur = true
        dot.inPoint = 1.84
        var orbit: [(Double,Double,Double)] = [(1.84,789,612),(2.49,789,612)]
        var sizes: [(Double,Double,Double)] = [(1.84,5,5),(1.94,118,118),(2.02,100,100),(2.35,100,100),(2.43,74,74),(2.49,100,100)]
        let angle = -0.46
        func loc(_ theta:Double) -> Vec2 {
            let x = 406*cos(theta), y = 188*sin(theta)
            return Vec2(450+x*cos(angle)-y*sin(angle),560+x*sin(angle)+y*cos(angle))
        }
        for i in 1...135 {
            let t = 2.49+Double(i)/60
            let u = Double(i)/135
            let theta = 0.95 - 4.7*Double.pi*ease(u)
            let at = loc(theta)
            let join = ease(u/0.19)
            let finish = ease((u-0.83)/0.17)
            let x = (789+(at.x-789)*join)*(1-finish)+450*finish
            let y = (612+(at.y-612)*join)*(1-finish)+560*finish
            orbit.append((t,x,y))
            if i <= 24 { cursorKeys.append((t,x+34,y+49)) }
            let s = 100+join*(40+74*sin(theta))
            sizes.append((t,s,s))
        }
        let tip = cursorKeys.last!
        sweep(2.90,3.42,Vec2(tip.1-34,tip.2-49),Vec2(670,210),Vec2(330,50),Vec2(218,-140))
        pointer.transform.position = xy(cursorKeys)
        sizes += [(4.81,250,250),(5.09,2900,2900),(5.4,2900,2900)]
        dot.transform.position = xy(orbit)
        dot.transform.scale = xy(sizes)
        var ring = shape("Trajectory",450,560,812,376,RGBA(0,0,0,0))
        ring.content = .shape(.ellipse)
        ring.stroke.enabled = true
        ring.stroke.width = Animated(3)
        ring.stroke.color = Animated(ink)
        ring.transform.rotation = Animated(angle*180/Double.pi)
        ring.transform.scale = xy([(2.51,5,5),(2.75,90,90),(2.88,103,103),(3.0,100,100),(4.31,100,100),(4.73,1,1)])
        ring.inPoint = 2.51
        ring.outPoint = 4.73
        var ending = word
        ending.id = UUID()
        ending.name = "Reverse ink"
        ending.inPoint = 5.02
        ending.text?.fill = Animated(paper)
        ending.transform.position = Animated(Vec2(450,560))
        ending.transform.scale = xy([(5.02,82,82),(5.16,104,104),(5.28,100,100)])
        p.layers = [pointer,ending,dot,caret,word,ring]
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        let store = ProjectStore(root: root)
        let review = URL(fileURLWithPath: "/tmp/awi-authoring/orbit")
        try fm.createDirectory(at:review,withIntermediateDirectories:true)
        let archive = try ProjectPackage.export(p,store:store)
        defer { try? fm.removeItem(at:archive) }
        let bytes = try Data(contentsOf:archive)
        let opened = try ProjectPackage.importPackage(bytes,store:store)
        try bytes.write(to:review.appendingPathComponent("Orbit.awi"))
        let settings = ExportSettings(scale:1,format:.mp4,bitrateMbps:16)
        let movie = try await Exporter().export(project:opened,settings:settings,mediaURL:{URL(fileURLWithPath:$0)}) { _ in }
        defer { try? fm.removeItem(at:movie) }
        try fm.copyItem(at:movie,to:review.appendingPathComponent("Orbit.mp4"))
    }
}
