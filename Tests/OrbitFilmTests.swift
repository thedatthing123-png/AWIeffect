import XCTest
import UIKit
@testable import AWIeffect

final class OrbitFilmTests: XCTestCase {
    @MainActor func testOrbitFilm() async throws {
        let paper = RGBA(hex: 0xF4F0E4), ink = RGBA(hex: 0x171815), red = RGBA(hex: 0xF44624)
        var p = Project.new(name: "Orbit", width: 900, height: 1120, fps: 60, duration: 6.4, background: paper)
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
        sweep(0,0.73,Vec2(720,1190),Vec2(440,620),Vec2(46,880),Vec2(127,560))
        sweep(0.87,1.39,Vec2(127,560),Vec2(108,780),Vec2(483,798),Vec2(532,766))
        sweep(1.72,2.35,Vec2(532,766),Vec2(745,674),Vec2(848,725),Vec2(774,610))
        pointer.transform.scale = xy([(0.70,100,100),(0.78,78,78),(0.87,100,100),(2.34,100,100),(2.42,78,78),(2.53,100,100)])
        pointer.outPoint = 3.58
        var caret = shape("Insertion",127,560,4,162,red)
        caret.inPoint = 0.8
        caret.outPoint = 1.85
        caret.transform.opacity.keyframes = [(0.16,100.0),(0.41,0.0),(0.63,100.0)].map { Keyframe(time:$0.0,value:$0.1,interpolation:.hold) }
        var word = p.makeLayer(name: "Orbit",content:.text,size:Vec2(890,330))
        word.transform.position = Animated(Vec2(432,560))
        var text = TextData(string:"ORBIT",fontName:"HelveticaNeue-Bold",fontSize:207)
        text.tracking = Animated(-9)
        text.fill = Animated(ink)
        var type = TextAnimator(name:"Strike")
        type.properties.opacity = Animated(0)
        type.selector.start.keyframes = [Keyframe(time:0,value:0,interpolation:.hold)]
        caret.transform.position.keyframes = [Keyframe(time:0,value:Vec2(127,560),interpolation:.hold)]
        let stops = [291.0,431,569,612,749]
        for (i,t) in [1.0,68.0/60,81.0/60,86.0/60,98.0/60].enumerated() {
            type.selector.start.keyframes.append(Keyframe(time:t,value:Double(i+1)*20,interpolation:.hold))
            caret.transform.position.keyframes.append(Keyframe(time:t,value:Vec2(stops[i],560),interpolation:.hold))
        }
        text.animators = [type]
        word.text = text
        var dot = shape("Period",774,610,53,53,red)
        dot.content = .shape(.ellipse)
        dot.motionBlur = true
        dot.inPoint = 1.85
        var orbit: [(Double,Double,Double)] = [(1.85,774,610),(2.49,774,610)]
        var sizes: [(Double,Double,Double)] = [(1.85,5,5),(1.94,118,118),(2.02,100,100),(2.35,100,100),(2.43,74,74),(2.49,100,100)]
        func scalar(_ keys: [(Double,Double)]) -> Animated<Double> {
            var a = Animated(keys[0].1)
            a.keyframes = keys.map { Keyframe(time:$0.0,value:$0.1,interpolation:.linear) }
            return a
        }
        func copy(_ source: Layer, _ name: String) -> Layer {
            var l = source
            l.id = UUID()
            l.name = name
            return l
        }
        var target = shape("Click target",127,560,24,24,red)
        target.content = .shape(.ellipse)
        target.transform.scale = xy([(0,100,100),(0.48,100,100),(0.71,130,130),(0.8,16,660)])
        target.outPoint = 0.8
        var hit = shape("Click ripple",127,560,104,104,RGBA(0,0,0,0))
        hit.content = .shape(.ellipse)
        hit.stroke.enabled = true
        hit.stroke.width = Animated(3)
        hit.stroke.color = Animated(red)
        hit.transform.scale = xy([(0,46,46),(0.55,68,68),(0.78,25,25),(0.91,130,130),(1.05,159,159)])
        hit.transform.opacity = scalar([(0,52),(0.78,100),(1.04,0)])
        hit.outPoint = 1.05
        var ring = copy(hit,"Orbital plane")
        ring.stroke.color = Animated(ink)
        ring.stroke.width = Animated(2.5)
        ring.inPoint = 2.49
        ring.outPoint = 4.93
        ring.transform.opacity = scalar([(2.49,0),(2.78,80),(4.58,80),(4.93,0)])
        var radii: [(Double,Double,Double)] = []
        var angles: [(Double,Double)] = []
        var visibility = [Keyframe(time:0.0,value:100.0,interpolation:.hold)]
        var inFront = true
        for i in 0...150 {
            let t = 2.49+Double(i)/60
            let u = Double(i)/150
            let theta = 0.62 - 4.58*Double.pi*(0.32*u + 0.68*ease(u))
            let join = ease(u/0.15)
            let finish = ease((u-0.84)/0.16)
            let angle = -0.44 + 0.83*ease((u-0.18)/0.57)
            let rx = 390.0*(1-finish)
            let ry = (199.0-150.0*sin(u*Double.pi))*(1-finish)
            let dx = rx*cos(theta), dy = ry*sin(theta)
            let x = 774+(450+dx*cos(angle)-dy*sin(angle)-774)*join
            let y = 610+(560+dx*sin(angle)+dy*cos(angle)-610)*join
            let factor = (0.05+0.95*join)*100/52
            radii.append((t,max(1,rx*factor),max(1,ry*factor)))
            angles.append((t,angle*180/Double.pi))
            if i == 0 { continue }
            orbit.append((t,x,y))
            if i <= 22 { cursorKeys.append((t,x+34,y+49)) }
            let scale = 100+join*(44+88*sin(theta))*(1-finish)
            sizes.append((t,scale,scale))
            let front = sin(theta) >= 0 || u > 0.82
            if front != inFront {
                visibility.append(Keyframe(time:t,value:front ? 100:0,interpolation:.hold))
                inFront = front
            }
        }
        ring.transform.position = Animated(Vec2(450,560))
        ring.transform.rotation = scalar(angles)
        ring.transform.scale = xy(radii)
        let tip = cursorKeys.last!
        sweep(2.86,3.57,Vec2(tip.1-34,tip.2-49),Vec2(600,140),Vec2(235,235),Vec2(150,-145))
        pointer.transform.position = xy(cursorKeys)
        sizes += [(5.06,77,77),(5.12,144,144),(5.2,710,710),(5.30,2110,2110),(5.39,2910,2910)]
        dot.transform.position = xy(orbit)
        dot.transform.scale = xy(sizes)
        dot.transform.opacity.keyframes = visibility
        var behind = copy(dot,"Far pass")
        behind.transform.opacity.keyframes = visibility.map { Keyframe(time:$0.time,value:100-$0.value,interpolation:.hold) }
        behind.outPoint = 4.6
        var ending = copy(word,"Reverse ink")
        ending.inPoint = 5.28
        ending.text?.fill = Animated(paper)
        ending.text?.animators = []
        ending.transform.position = Animated(Vec2(450,560))
        ending.transform.scale = xy([(5.28,69,69),(5.36,94,94),(5.46,102,102),(5.6,100,100)])
        ending.motionBlur = true
        var wipe = shape("Return to paper",127,560,240,240,paper)
        wipe.content = .shape(.ellipse)
        wipe.inPoint = 5.95
        wipe.transform.scale = xy([(5.95,1,1),(6.03,13.5,13.5),(6.10,80,80),(6.21,470,470),(6.32,840,840)])
        var reset = copy(target,"Reset")
        reset.inPoint = 6.06
        reset.outPoint = 6.4
        reset.transform.scale = xy([(6.06,1,1),(6.21,124,124),(6.34,100,100)])
        var resetRing = copy(hit,"Reset ring")
        resetRing.inPoint = 6.21
        resetRing.outPoint = 6.4
        resetRing.transform.opacity = Animated(52)
        resetRing.transform.scale = xy([(6.21,18,18),(6.4,46,46)])
        p.layers = [reset,resetRing,wipe,pointer,ending,dot,caret,word,behind,ring,target,hit]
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
