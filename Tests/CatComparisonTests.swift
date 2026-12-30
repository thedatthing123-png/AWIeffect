import UIKit
import XCTest
@testable import AWIeffect

/// Offline, reproducible edit comparisons. No provider calls and no grading by
/// proxy. Read the contact sheets blind, then open the answer key in metrics.json.
/// Each pair changes one editing decision. Both sides are saved and reopened.
final class CatComparisonTests: XCTestCase {
    private let destination = URL(fileURLWithPath: "/tmp/awi-authoring/cat-comparison", isDirectory: true)
    private let navy = RGBA(hex: 0x141525)
    private let ink = RGBA(hex: 0x241A31)
    private let paper = RGBA(hex: 0xFFF1CF)
    private let red = RGBA(hex: 0xF54C49)
    private let orange = RGBA(hex: 0xFF883F)
    private let gold = RGBA(hex: 0xFFC04B)
    private let mint = RGBA(hex: 0x88F0BA)
    private let blue = RGBA(hex: 0x5B60DD)
    private let lilac = RGBA(hex: 0xB3ADFF)
    private let clear = RGBA(0,0,0,0)
    private let heavy = "AvenirNext-Heavy"
    private let book = "Georgia-Italic"

    private struct Brief {
        let family: String
        let request: String
        let revision: String
        let samples: [Double]
        init(_ family: String, _ request: String, _ revision: String, _ samples: [Double] = [0.12,0.5,0.92]) {
            self.family = family
            self.request = request
            self.revision = revision
            self.samples = samples
        }
    }

    private var briefs: [Brief] {
        [
            Brief("Still design","Keep the print completely still.","Remove the automatic push on the sun."),
            Brief("Still design","Open up the masthead. Keep the same painting.","Give the title a clear band of sky above the ridge."),
            Brief("Product interaction","Make the thumb land on the selected day.","Derive the plate and selection marker from the same keyed positions."),
            Brief("Product interaction","The scrubber should lead the orange trace.","Use the current playhead for the trace endpoint."),
            Brief("Typography","Fit AFTERGLOW into the existing sign without clipping.","Reflow the expanded word into the original type area."),
            Brief("Typography","Hand the word over on the beat without an empty frame.","Overlap the outgoing and incoming editorial text cascades."),
            Brief("Drawn art","Keep the ear tips sharp and the cheeks round.","Replace the faceted outline with local cubic tangents."),
            Brief("Drawn art","Plant the character on the floor.","Move the contact shadow to the footprint and taper it."),
            Brief("Cutout and redraw","Move both eyes together. Leave the bridge intact.","Use disjoint source contours instead of a bounding box."),
            Brief("Cutout and redraw","Turn the eye ink into a clean floating cel.","Unmatte white paper in the partition before transfer."),
            Brief("Character performance","Blink once without collapsing the face.","Animate paired lids at fixed widths and hold the face."),
            Brief("Character performance","Keep the waving pennant pinned to the pole.","Offset the rotation pivot to the pole joint."),
            Brief("MMV and AMV","Leave the gaze clean during the rush.","Pass the speed lines behind the lead silhouette."),
            Brief("MMV and AMV","Let the contact flash clear in two frames.","Release the exposure plate before the recovery pose.",[0.44,0.5,0.59]),
            Brief("Camera and geometry","Circle the subject while keeping its center framed.","Orbit about the 3D subject instead of rotating in place."),
            Brief("Camera and geometry","Let the near post overtake the distant one.","Stage the two marks at separate depths before the truck."),
            Brief("Lighting and color","Cast a moving shadow into the shaft.","Use the moving slat as an alpha blocker in the beam."),
            Brief("Lighting and color","Cool the scenery but keep the warm face.","Limit the tint to the scenery instead of the full shot."),
            Brief("Custom effects","Keep the white keyline readable inside the glow.","Lower the emission exposure and tighten its radius."),
            Brief("Custom effects","Make the paper bend between two jitter poses.","Interpolate the seeded mesh inside a single pose interval.",[0.06,0.23,0.43]),
            Brief("Audio and captions","Land the scale peak on the recorded transient.","Move the hit to the closest measured audio attack.",[0.39,0.5,0.62]),
            Brief("Audio and captions","Keep the supplied line clear of the eyes.","Reapply the editable caption track below the gaze."),
            Brief("Interchange and delivery","Preserve the imported shape animation after reopening.","Keep the imported XML track instead of freezing the first size."),
            Brief("Interchange and delivery","Deliver a reusable title with no black plate.","Remove the opaque project backing and inspect the exported alpha.")
        ]
    }

    private struct Canvas {
        var p: Project
        init(_ background: RGBA, _ name: String = "Practice plate") {
            p = Project.new(name: name,width: 256,height: 144,fps: 30,duration: 1.5,background: background)
        }

        mutating func shape(_ name: String, _ x: Double, _ y: Double, _ w: Double, _ h: Double,
                            _ color: RGBA, _ kind: ShapeKind = .rectangle, _ radius: Double = 0,
                            _ edit: (inout Layer) -> Void = { _ in }) {
            var l = p.makeLayer(name: name,content: .shape(kind),size: Vec2(w,h))
            l.fill = Animated(color)
            l.transform.position = Animated(Vec2(x,y))
            l.cornerRadius = Animated(radius)
            edit(&l)
            p.layers.insert(l,at: 0)
        }

        mutating func path(_ name: String, _ points: [Vec2], _ color: RGBA, _ edit: (inout Layer) -> Void = { _ in }) {
            let vertices = points.map { PathVertex(point: $0 - Vec2(128,72)) }
            shape(name,128,72,256,144,color,.path) { l in
                l.path = Animated(BezierPath(vertices: vertices))
                edit(&l)
            }
        }

        mutating func text(_ copy: String, _ x: Double, _ y: Double, _ size: Double,
                           _ color: RGBA, _ font: String = "Helvetica-Bold", _ edit: (inout Layer) -> Void = { _ in }) {
            var l = p.makeLayer(name: copy,content: .text,size: Vec2(1,1))
            l.transform.position = Animated(Vec2(x,y))
            l.text = TextData(string: copy,fontName: font,fontSize: size)
            l.text?.fill = Animated(color)
            edit(&l)
            p.layers.insert(l,at: 0)
        }

        mutating func card(_ project: Project, _ edit: (inout Layer) -> Void = { _ in }) {
            p.precomps.append(project)
            var l = p.makeLayer(name: project.name,content: .precomp(id: project.id),size: Vec2(256,144))
            edit(&l)
            p.layers.insert(l,at: 0)
        }
    }

    private func track<T: Interpolatable>(_ keys: [(Double,T)]) -> Animated<T> {
        var a = Animated(keys[0].1)
        a.keyframes = keys.map { Keyframe(time: $0.0,value: $0.1) }
        return a
    }

    private func skyline(_ q: inout Canvas, drift: Bool = false) {
        q.shape("Sun",190,60,74,74,gold,.ellipse) { layer in
            if drift { layer.transform.position = track([(0,Vec2(182,58)),(1,Vec2(209,58))]) }
        }
        q.path("Vermilion ridge",[Vec2(0,83),Vec2(52,51),Vec2(110,94),Vec2(147,76),
                                 Vec2(204,87),Vec2(256,65),Vec2(256,144),Vec2(0,144)],red)
        q.path("Valley",[Vec2(0,74),Vec2(58,105),Vec2(95,97),Vec2(126,112),Vec2(197,91),
                         Vec2(240,82),Vec2(256,84),Vec2(256,144),Vec2(0,144)],ink)
        q.path("River bend",[Vec2(185,98),Vec2(134,115),Vec2(158,119),Vec2(121,144),
                             Vec2(65,144),Vec2(138,120),Vec2(116,116)],paper)
        for i in 0..<4 {
            q.shape("Cloud",172+Double(i)*12,48+Double(i)*6,64-Double(i)*7,1.6,paper)
        }
    }

    private func eyes(_ q: inout Canvas, monochrome: Bool = false, blink: Bool = false) {
        for x in [105.0,151.0] {
            q.shape("Eye",x,70,29,32,monochrome ? ink : gold,.ellipse) { l in
                if blink { l.transform.scale = track([(0.34,Vec2(100,100)),(0.48,Vec2(100,7)),(0.54,Vec2(100,7)),(0.66,Vec2(100,100))]) }
            }
            q.shape("Pupil",x+2,70,11,27,monochrome ? paper : ink,.ellipse) { l in
                if blink { l.transform.scale = track([(0.34,Vec2(100,100)),(0.48,Vec2(100,5)),(0.54,Vec2(100,5)),(0.66,Vec2(100,100))]) }
            }
            q.shape("Catchlight",x+5,63,5,5,.white,.ellipse) { l in
                if blink { l.transform.opacity = track([(0.36,100),(0.45,0),(0.59,0),(0.65,100)]) }
            }
        }
    }

    private func cat(_ q: inout Canvas, smooth: Bool = true, blink: Bool = false, eyeLayer: Bool = true) {
        let points = [Vec2(65,78),Vec2(68,16),Vec2(106,39),Vec2(150,39),Vec2(188,16),
                      Vec2(191,78),Vec2(177,107),Vec2(128,118),Vec2(79,107)]
        q.path("Silhouette",points,ink) { layer in
            guard smooth, var v = layer.path?.staticValue.vertices else { return }
            v[0].outTangent = Vec2(0,-15)
            v[1].inTangent = Vec2(-2,16)
            v[2].outTangent = Vec2(13,-4)
            v[3].inTangent = Vec2(-13,-4)
            v[4].outTangent = Vec2(2,16)
            v[5].inTangent = Vec2(0,-15)
            v[5].outTangent = Vec2(0,15)
            v[6].inTangent = Vec2(9,-6)
            v[6].outTangent = Vec2(-13,9)
            v[7].inTangent = Vec2(22,0)
            v[7].outTangent = Vec2(-22,0)
            v[8].inTangent = Vec2(13,9)
            v[8].outTangent = Vec2(-9,-6)
            v[0].inTangent = Vec2(0,15)
            layer.path = Animated(BezierPath(vertices: v))
        }
        for side in [-1.0,1.0] {
            func point(_ x: Double,_ y: Double) -> Vec2 { Vec2(128+side*x,y) }
            q.path("Inner ear",[point(54,28),point(34,42),point(53,48)],red)
            for k in 0...2 {
                q.shape("Whisker",128+64*side,82+Double(k)*7,42,1.6,paper) { l in
                    l.transform.rotation = Animated(side*Double(k-1)*11)
                }
            }
        }
        if eyeLayer { eyes(&q,blink: blink) }
        q.path("Nose",[Vec2(122,89),Vec2(134,89),Vec2(128,95)],red)
    }

    private func layout(_ id: Int, _ revision: Bool) -> Project {
        var q = Canvas(navy)
        switch id {
        case 0,1:
            q = Canvas(orange)
            skyline(&q,drift: id == 0 && !revision)
            q.text("SERRA",74,id == 1 && !revision ? 63 : 31,34,ink,heavy)
            q.text("THE LONG WALK",58,130,9,paper)
            q.text("07",234,124,15,gold,book)
        case 2:
            q.text("Late train",91,32,29,paper,book)
            q.shape("Week",128,84,216,46,RGBA(hex: 0x303148),.rectangle,23)
            let positions = [(0.1,Vec2(56,84)),(0.50,Vec2(128,84)),(0.90,Vec2(200,84))]
            q.shape("Plate",56,84,66,38,blue,.rectangle,19) { l in
                l.transform.position = revision ? track(positions) : track([(0.1,Vec2(56,84)),(0.90,Vec2(142,84))])
            }
            for (n,day) in ["THU","FRI","SAT"].enumerated() {
                q.text(day,56+Double(n)*72,84,13,.white)
            }
            q.shape("Selected index",56,116,5,5,mint,.ellipse) { l in
                l.transform.position = track(positions.map { ($0.0,$0.1+Vec2(0,32)) })
            }
        case 3:
            q.text("FIELD NOTES",73,24,15,paper,heavy)
            q.text("Side A",211,24,13,lilac,book)
            for i in 0..<42 {
                let h = 8+34*abs(sin(Double(i)*0.38)*cos(Double(i)*1.21))
                q.shape("Envelope",25+Double(i)*5,65,2.2,h,lilac,.rectangle,1.1)
            }
            q.shape("Duration",128,108,208,4,RGBA(hex: 0x4F4C60),.rectangle,2)
            let end = revision ? 220.0 : 140.0
            q.shape("Played",24,108,1,4,orange) { l in
                l.size = track([(0,Vec2(8,4)),(1,Vec2(end-24,4))])
                l.transform.position = track([(0,Vec2(28,108)),(1,Vec2(24+(end-24)*0.5,108))])
            }
            q.shape("Thumb",32,108,11,11,paper,.ellipse) { l in
                l.transform.position = track([(0,Vec2(32,108)),(1,Vec2(220,108))])
            }
        case 4:
            q = Canvas(paper)
            q.shape("Broadside",128,71,226,65,ink)
            q.text("FIELD  /  04",49,20,10,ink)
            q.text("AFTERGLOW",128,70,revision ? 33 : 54,paper,heavy)
            q.text("A radio journal",87,121,17,red,book)
            q.shape("Seal",225,122,17,17,red,.ellipse)
        default:
            q = Canvas(blue)
            q.text("NO.",31,23,11,paper)
            q.text("12",225,23,16,mint,book)
            q.text("BEFORE",128,68,43,paper,heavy) { l in
                l.transform.opacity = track([(0.29,100),(0.46,0)])
                l.transform.position = track([(0.27,Vec2(128,68)),(0.46,Vec2(128,42))])
            }
            q.text("DAWN",128,73,50,mint,heavy) { l in
                l.text?.animators = [TextCascade.editorial(start: revision ? 0.31 : 0.56,limit: 1,fontSize: 50,count: 4)]
            }
            q.shape("Rule",128,116,214,1.5,paper)
        }
        return q.p
    }

    private func illustration(_ id: Int, _ revision: Bool) -> Project {
        var q = Canvas(blue)
        switch id {
        case 6:
            cat(&q,smooth: revision)
            q.text("05",23,124,13,paper,book)
        case 7:
            q.shape("Table",128,129,256,30,lilac)
            q.shape("Contact",128,revision ? 117 : 131,revision ? 94 : 140,revision ? 10 : 18,RGBA(hex: 0x45459B),.ellipse)
            cat(&q)
        case 10:
            var portrait = Canvas(clear,"Eye rig")
            cat(&portrait,blink: revision)
            q.card(portrait.p) { l in
                if !revision {
                    l.transform.scale = track([(0.34,Vec2(100,100)),(0.48,Vec2(100,9)),(0.54,Vec2(100,9)),(0.66,Vec2(100,100))])
                }
            }
        case 11:
            q = Canvas(paper)
            q.shape("Sun",175,64,97,97,gold,.ellipse)
            q.shape("Foot",89,126,60,4,ink)
            q.shape("Mast",89,77,4,100,ink)
            q.shape("Pin",89,36,12,12,ink,.ellipse)
            q.path("Signal",[Vec2(89,36),Vec2(183,45),Vec2(152,54),Vec2(164,70),Vec2(89,62)],red) { l in
                if revision {
                    l.transform.anchor = Animated(Vec2(-39,-36))
                    l.transform.position = Animated(Vec2(89,36))
                }
                l.transform.rotation = track([(0,-24.0),(0.5,31.0),(1,-12.0)])
            }
            q.shape("Rivet",89,36,6,6,paper,.ellipse)
        case 12:
            q = Canvas(red)
            func rush(_ dest: inout Canvas) {
                for k in 0..<13 {
                    let x = Double(k % 3)*65+53, y = 11.0+Double(k)*10
                    dest.shape("Stroke",x,y,Double(80+k*6),k % 4 == 0 ? 4 : 1.7,paper) { l in
                        l.transform.rotation = Animated(-12)
                        l.transform.position = track([(0,Vec2(x+68,y-14)),(1,Vec2(x-60,y+13))])
                    }
                }
            }
            if revision { rush(&q) }
            cat(&q)
            if !revision { rush(&q) }
        default:
            q = Canvas(orange)
            cat(&q)
            q.text("!",215,43,52,paper,heavy)
            q.shape("Impact",128,72,256,144,paper) { l in
                l.transform.opacity = track([(0.46,0),(0.5,100),(revision ? 0.565 : 0.91,0)])
            }
        }
        return q.p
    }

    private func image(_ rgba: [UInt8], premultiplied: Bool = false) throws -> UIImage {
        let data = try XCTUnwrap(CGDataProvider(data: Data(rgba) as CFData))
        let alpha: CGImageAlphaInfo = premultiplied ? .premultipliedLast : .last
        let bitmap = try XCTUnwrap(CGImage(width: 256,height: 144,bitsPerComponent: 8,bitsPerPixel: 32,
            bytesPerRow: 256*4,space: CGColorSpaceCreateDeviceRGB(),bitmapInfo: CGBitmapInfo(rawValue: alpha.rawValue),
            provider: data,decode: nil,shouldInterpolate: true,intent: .defaultIntent))
        return UIImage(cgImage: bitmap)
    }

    /// Work on actual rasterized eyes. The alpha transfer and ownership map
    /// come from the same partition implementation used by Art Studio.
    private func partition(_ id: Int, _ revision: Bool, _ r: Renderer, _ temp: URL) throws -> Project {
        var inkStudy = Canvas(id == 9 ? .white : paper)
        if id == 8 { inkStudy.shape("Bridge print",128,70,8,35,red,.rectangle,4) }
        eyes(&inkStudy,monochrome: id == 9)
        let raw = try XCTUnwrap(r.renderPixels(project: inkStudy.p,time: 0,mediaURL: { temp.appendingPathComponent($0) })).rgba
        func box(_ a: Double, _ b: Double) -> [[Double]] { [[a,50],[b,50],[b,90],[a,90]] }
        var region = ArtPartition.Region(name: "Eyes",points: box(86,170))
        if id == 8 && revision {
            region = ArtPartition.Region(name: "Eyes",points: box(86,122),rings: [box(134,170)])
        }
        if id == 9 && revision { region.inkOnWhite = true }
        let split = try ArtPartition(width: 256,height: 144,rgba: raw,regions: [region])
        let eye = split.pixels(1,from: raw)
        XCTAssertGreaterThan(split.counts[1],100)
        var q = Canvas(id == 9 ? gold : blue)
        if id == 9 {
            q.shape("Ink bed",128,70,212,80,orange,.rectangle,40)
            q.text("ON PAPER",128,127,12,ink,heavy)
        } else {
            q.shape("Proof stock",128,70,146,78,paper,.rectangle,39)
            q.shape("Protected mark",128,70,8,35,red,.rectangle,4)
        }
        let file = "eyes-\(id)-\(revision).png"
        let png = try XCTUnwrap(image(eye,premultiplied: true).pngData())
        try png.write(to: temp.appendingPathComponent(file))
        var l = q.p.makeLayer(name: "Paired eyes",content: .image(fileName: file,pixelWidth: 256,pixelHeight: 144),size: Vec2(256,144))
        l.transform.position = track([(0,Vec2(128,72)),(0.5,Vec2(128,58)),(1,Vec2(128,72))])
        q.p.layers.insert(l,at: 0)
        return q.p
    }

    @MainActor private func space(_ id: Int, _ revision: Bool, _ temp: URL) throws -> Project {
        var q = Canvas(navy)
        var cam = q.p.makeLayer(name: "Tripod",content: .camera,size: Vec2(1,1))
        cam.camera = CameraOptions(zoom: Animated(290))
        cam.transform.positionZ = Animated(-290)
        if id == 14 {
            q.shape("Focus",128,72,68,68,red,.ellipse) { $0.is3D = true }
            let target = try XCTUnwrap(q.p.layers.first?.id)
            q.text("O",128,72,48,paper,heavy) { $0.is3D = true }
            for x in [42.0,214.0] {
                q.shape("Foreground",x,72,8,110,lilac) { l in
                    l.is3D = true
                    l.transform.positionZ = Animated(-38)
                }
            }
            q.p.layers.insert(cam,at: 0)
            if revision {
                let store = ProjectStore(root: temp.appendingPathComponent("scene"))
                let state = EditorState(project: q.p,store: store)
                XCTAssertTrue(state.keySceneOrbit(around: target,degrees: 21,duration: 1))
                return state.project
            }
            q.p.layers[0].transform.rotationY = track([(0,0.0),(1,21.0)])
        } else {
            // Compensate lens scale and registration at t=0 so the parallax
            // measurement isolates the relative move, not a size jump.
            for sign in [1.0,-1.0] {
                let z = revision ? sign*104 : 0
                let magnification = (290+z)/290
                let x = 128 - sign*22*magnification
                q.shape("Post",x,72,14*magnification,100*magnification,sign > 0 ? lilac : gold) { l in
                    l.is3D = true
                    l.transform.positionZ = Animated(z)
                }
            }
            cam.transform.position = track([(0,Vec2(128,72)),(1,Vec2(208,72))])
            q.p.layers.insert(cam,at: 0)
            q.shape("Registration",80,72,156,1,paper)
            q.text("04 / LENS",215,127,10,paper)
        }
        return q.p
    }

    @MainActor private func effectStudy(_ id: Int, _ revision: Bool) throws -> Project {
        // Exercise the same native, non-destructive audition path as the editor.
        func trial(_ p: Project, _ layerID: UUID, _ type: String, _ params: [String:Any], guide: UUID? = nil) throws -> Project {
            var add: [String:Any] = ["type":type,"params":params]
            if let guide { add["guide"] = guide.uuidString }
            let args: [String:Any] = ["layer":layerID.uuidString,"add":[add]]
            return try AssistantEditor.audition(p,args)
        }
        var q = Canvas(navy)
        switch id {
        case 16:
            q.shape("Air",128,72,256,144,navy)
            let source = try XCTUnwrap(q.p.layers.first?.id)
            q.shape("Blind",128,44,18,12,.white) { l in
                l.isVisible = false
                l.transform.position = track([(0,Vec2(106,44)),(1,Vec2(150,44))])
            }
            let blocker = try XCTUnwrap(q.p.layers.first?.id)
            q.shape("Aperture",128,10,14,4,gold,.rectangle,2)
            let params: [String:Any] = ["source":[0.5,0.055],"spread":37.0,"length":250.0,
                    "color":"#F6AB6A","occlusion":revision ? 1.0 : 0.0,"intensity":1.6]
            return try trial(q.p,source,"awi10.volumetricBeam",params,guide: blocker)
        case 17:
            var hills = Canvas(clear,"Dusk")
            hills.shape("Sky",128,72,256,144,orange)
            skyline(&hills)
            q.card(hills.p)
            let ground = try XCTUnwrap(q.p.layers.first?.id)
            var portrait = Canvas(clear,"Portrait")
            cat(&portrait)
            q.card(portrait.p) { l in
                l.transform.scale = Animated(Vec2(83,83))
                l.transform.position = Animated(Vec2(114,76))
            }
            var target = ground
            if !revision {
                let adjustment = q.p.makeLayer(name: "Full-frame look",content: .adjustment,size: Vec2(256,144))
                target = adjustment.id
                q.p.layers.insert(adjustment,at: 0)
            }
            return try trial(q.p,target,"ae.tint",["black":"#151333","white":"#B1DFFF","amount":100.0])
        case 18:
            q.text("EXIT",128,70,58,mint,heavy)
            let sign = try XCTUnwrap(q.p.layers.first?.id)
            q.shape("Keyline",128,100,133,1.6,paper)
            let params: [String:Any] = ["radius":revision ? 24.0 : 90.0,"exposure":revision ? -0.9 : 5.0,
                                        "threshold":16.0,"tint":"#47FFC2"]
            return try trial(q.p,sign,"awi.deepGlow",params)
        default:
            var print = Canvas(clear,"Fold")
            for i in 0..<9 {
                print.shape("Line",128,25+Double(i)*12,184,3,i == 4 ? gold : lilac)
            }
            print.text("WAVE",128,74,48,paper,heavy)
            q.card(print.p)
            let sheet = try XCTUnwrap(q.p.layers.first?.id)
            return try trial(q.p,sheet,"awi14.meshJitter",["rate":2.0,"amount":42.0,"seed":12.0,"timing":revision ? 1 : 2])
        }
    }

    private func soundAndDelivery(_ id: Int, _ revision: Bool, attack: Double) throws -> Project {
        var q = Canvas(navy)
        switch id {
        case 20:
            let hit = revision ? attack : attack + 0.12
            q.shape("Reference pulse",128,72,82,82,blue,.ellipse)
            q.shape("Hit",128,72,35,35,gold,.ellipse) { l in
                l.transform.scale = track([(hit-0.08,Vec2(100,100)),(hit,Vec2(230,230)),(hit+0.11,Vec2(100,100))])
            }
            q.shape("Time",128,127,200,2,lilac)
            q.shape("Onset",28+200*attack,127,3,15,gold)
            q.shape("Playhead",28,127,8,8,paper,.ellipse) { l in
                l.transform.position = track([(0,Vec2(28,127)),(1,Vec2(228,127))])
            }
        case 21:
            q = Canvas(blue)
            cat(&q)
            var t = CaptionTrack()
            t.styleID = CaptionStyle.bold.rawValue
            t.positionY = 0.49
            t.align("Did you see that?",over: 0...1.1)
            q.p.applyCaptions(t)
            if revision {
                var placed = try XCTUnwrap(q.p.captionTracks?.first)
                placed.positionY = 0.90
                q.p.applyCaptions(placed)
            }
            XCTAssertEqual(q.p.captionTracks?.count,1)
            XCTAssertEqual(q.p.captionTracks?.first?.lines.first?.text,"Did you see that?")
        case 22:
            let xml = """
            <scene width="256" height="144" fps="30" totalTime="1500">
                <shape id="1" label="Signal" s=".roundrect" startTime="0" endTime="1500">
                  <property name="size"><kf t="0" v="23,19"/><kf t="1" v="102,19"/></property>
                  <property name="cornerRadius" value="12"/>
                </shape>
            </scene>
            """
            let imported = try AMImporter.load(data: Data(xml.utf8),fallbackName: "Signal").project
            var bar = try XCTUnwrap(imported.layers.first)
            XCTAssertTrue(bar.size.isAnimated)
            bar.fill = Animated(mint)
            bar.transform.position = Animated(Vec2(128,76))
            if !revision { bar.size = Animated(bar.size.value(at: 0)) }
            q.p.layers = [bar]
            q.text("SIGNAL",128,36,13,paper,heavy)
            q.text("AM   /   AWI",128,117,10,lilac)
        default:
            q = Canvas(revision ? clear : .black)
            q.text("indigo",128,70,53,blue,book)
            q.shape("Dot",203,78,9,9,red,.ellipse)
        }
        return q.p
    }

    /// A train of short calibration transients. No external audio or speech
    /// recognition, no network downloads, and no lyrics inferred from a beat.
    private func measuredAttack() throws -> Double {
        let rate = 22050.0
        var samples = [Float](repeating: 0,count: Int(rate*8))
        for beat in 1..<16 {
            let base = Int(Double(beat)*rate/2)
            for i in 0..<900 {
                let time = Double(i)/rate
                samples[base+i] = Float(sin(time*2*Double.pi*100)*exp(-Double(i)/180))
            }
        }
        let measured = BeatDetector.analyze(samples: samples,sampleRate: rate,bpm: 120)
        let hit = try XCTUnwrap(measured.times.first { abs($0 - floor($0) - 0.5) < 0.07 })
        return hit - floor(hit)
    }

    @MainActor private func make(_ id: Int, _ revision: Bool, _ r: Renderer, _ temp: URL, _ attack: Double) throws -> Project {
        switch id {
        case 0...5: return layout(id,revision)
        case 8,9: return try partition(id,revision,r,temp)
        case 6,7,10...13: return illustration(id,revision)
        case 14,15: return try space(id,revision,temp)
        case 16...19: return try effectStudy(id,revision)
        default: return try soundAndDelivery(id,revision,attack: attack)
        }
    }


    /// Raw rendered evidence only. Counts and distances are not art grades.
    private struct Probe {
        let name: String
        let value: Double
        init(_ name: String, _ value: Double) { self.name = name; self.value = value }
    }

    private func probe(_ id: Int, _ sample: Int, _ rgba: [UInt8]) -> Probe {
        typealias Match = (Int,Int,Int) -> Bool
        let dark: Match = { $0 < 75 && $1 < 75 && $2 < 100 }
        let light: Match = { $0 > 207 && $1 > 208 && $2 > 174 }
        let hot: Match = { $0 > 192 && $1 < 129 && $2 < 127 }
        let amber: Match = { $0 > 192 && $1 > 144 && $2 < 133 }
        func count(_ x: Range<Int>, _ y: Range<Int>, _ matches: Match) -> Double {
            var total = 0
            for j in y {
                for i in x {
                    let k = (j*256+i)*4
                    if matches(Int(rgba[k]),Int(rgba[k+1]),Int(rgba[k+2])) { total += 1 }
                }
            }
            return Double(total)
        }
        func center(_ x: Range<Int>, _ y: Range<Int>, _ matches: Match) -> Double {
            var total = 0.0, mass = 0.0
            for i in x {
                let n = count(i..<(i+1),y,matches)
                mass += n
                total += n*Double(i)
            }
            return mass == 0 ? -1 : total/mass
        }
        func averageGreen(_ x: Range<Int>, _ y: Range<Int>) -> Double {
            var sum = 0
            for j in y {
                for i in x { sum += Int(rgba[(j*256+i)*4+1]) }
            }
            return Double(sum)/Double(x.count*y.count)
        }
        switch id {
        case 0: return Probe("sun center x",center(138..<254,12..<73,amber))
        case 1: return Probe("title ink in sky",count(8..<143,8..<49,dark))
        case 2:
            let x = [56,128,200][sample]
            let plate: Match = { $0 < 149 && $1 < 151 && $2 > 163 }
            return Probe("thumb distance to active day in pixels",abs(center(20..<236,64..<104,plate)-Double(x)))
        case 3:
            let knob = center(20..<239,103..<113,light)
            let played: Match = { $0 > 205 && $1 < 183 && $2 < 110 }
            let end = (20..<239).last { count($0..<($0+1),105..<111,played) > 0 } ?? -1
            return Probe("thumb center minus played end in pixels",knob-Double(end))
        case 4:
            let border = count(15..<25,40..<103,light) + count(231..<241,40..<103,light)
            return Probe("letter ink inside sign margins",border)
        case 5: return Probe("visible title pixels during handoff",count(34..<223,37..<111,{ $0 > 109 && $1 > 166 && $2 > 122 }))
        case 6: return Probe("lower cheek ink",count(54..<202,93..<120,dark))
        case 7: return Probe("dark contact below chin",count(89..<167,118..<122,{ $0 < 120 && $1 < 120 && $2 < 185 }))
        case 8: return Probe("displaced red bridge ink",count(122..<134,32..<51,hot))
        case 9: return Probe("white matte pixels on cel",count(86..<170,30..<92,light))
        case 10: return Probe("head ink outside the eye band",count(60..<196,14..<49,dark)+count(60..<196,92..<120,dark))
        case 11: return Probe("fabric near fixed rivet",count(83..<99,32..<45,hot))
        case 12: return Probe("white strokes over eyes",count(81..<175,53..<82,light))
        case 13: return Probe("flash coverage",count(0..<256,0..<144,light))
        case 14: return Probe("red area in center",count(96..<160,40..<104,hot))
        case 15:
            let near = center(0..<256,36..<109,amber)
            let far = center(0..<256,36..<109,{ $0 > 116 && $1 > 108 && $2 > 222 })
            return Probe("near minus far center x in pixels",near-far)
        case 16: return Probe("beam center mean green",averageGreen(118..<138,80..<108))
        case 17: return Probe("warm eye pixels",count(81..<150,53..<85,amber))
        case 18: return Probe("keyline minus neighboring halo green",averageGreen(68..<188,99..<101)-averageGreen(68..<188,103..<105))
        case 19: return Probe("paper pixels across center row",count(10..<246,70..<74,light))
        case 20: return Probe("hit disk area",count(66..<190,18..<120,amber))
        case 21: return Probe("caption ink in lower third",count(18..<238,114..<144,light))
        case 22: return Probe("mint signal area",count(0..<256,50..<103,{ $0 < 191 && $1 > 182 && $2 > 110 }))
        default:
            var n = 0
            for i in stride(from: 3,to: rgba.count,by: 4) where rgba[i] == 0 { n += 1 }
            return Probe("fully transparent pixels",Double(n))
        }
    }

    private func delta(_ a: [UInt8], _ b: [UInt8]) -> Int {
        var changed = 0
        for k in stride(from: 0,to: a.count,by: 4) {
            for j in k..<(k+4) where abs(Int(a[j])-Int(b[j])) > 6 {
                changed += 1
                break
            }
        }
        return changed
    }

    private struct Row {
        let title: String
        let times: [Double]
        let pictures: [UIImage]
        let checkerboard: Bool
    }

    @MainActor private func sheet(_ rows: [Row], _ page: Int) throws {
        let fmt = UIGraphicsImageRendererFormat()
        fmt.scale = 1
        fmt.opaque = true
        let size = CGSize(width: 1608,height: CGFloat(rows.count*199+42))
        let composite = UIGraphicsImageRenderer(size: size,format: fmt).image { _ in
            func label(_ s: String, _ x: CGFloat, _ y: CGFloat, _ color: UIColor, _ points: CGFloat) {
                let font = UIFont.systemFont(ofSize: points,weight: .semibold)
                (s as NSString).draw(at: CGPoint(x: x,y: y),withAttributes: [.font: font,.foregroundColor: color])
            }
            UIColor(red: 0.055,green: 0.065,blue: 0.1,alpha: 1).setFill()
            UIRectFill(CGRect(origin: .zero,size: size))
            let teal = UIColor(red: 0.55,green: 0.96,blue: 0.83,alpha: 1)
            label("AWI    /    EDIT STUDY    \(page)     •     Compare the same moments from left to right on each side",14,10,teal,16)
            for (i,row) in rows.enumerated() {
                let y = CGFloat(42+199*i)
                label(row.title,14,y,.white,17)
                for (j,image) in row.pictures.enumerated() {
                    let x = CGFloat((j < 3 ? 14 : 816) + (j%3)*261)
                    let position = String(format: "%.3f s",row.times[j%3])
                    label((j < 3 ? "A    " : "B    ")+position,x,y+22,teal,13)
                    let rect = CGRect(x: x,y: y+40,width: 256,height: 144)
                    if row.checkerboard {
                        for v in 0..<9 {
                            for u in 0..<16 {
                                UIColor(white: (v+u)%2 == 0 ? 0.8 : 0.95,alpha: 1).setFill()
                                UIRectFill(CGRect(x: x+CGFloat(u*16),y: rect.minY+CGFloat(v*16),width: 16,height: 16))
                            }
                        }
                    }
                    image.draw(in: rect)
                }
            }
        }
        let bytes = try XCTUnwrap(composite.pngData())
        try bytes.write(to: destination.appendingPathComponent("sheet-\(page).png"),options: .atomic)
    }

    @MainActor private func render(_ id: Int, _ revised: Bool, _ renderer: Renderer, _ temporary: URL,
                                   _ attack: Double, _ times: [Double]) throws -> [[UInt8]] {
        let original = try make(id,revised,renderer,temporary,attack)
        let data = try JSONEncoder().encode(original)
        let copy = try JSONDecoder().decode(Project.self,from: data)
        XCTAssertEqual(copy.layers.map(\.id),original.layers.map(\.id))
        return try times.map { time in
            let frame = try XCTUnwrap(renderer.renderPixels(project: copy,time: time,preserveAlpha: true,
                mediaURL: { temporary.appendingPathComponent($0) }),"Pair \(id+1), revision \(revised) at \(time)")
            guard frame.width == 256, frame.height == 144, frame.rgba.count == 256*144*4 else {
                throw NSError(domain: "AWI.Comparison.CanvasSize",code: id+1)
            }
            return frame.rgba
        }
    }

    @MainActor func testPairedVisualExercises() throws {
        guard let renderer = Renderer.shared else { throw XCTSkip("SKIP-GPU") }
        let fm = FileManager.default
        let temp = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString,isDirectory: true)
        try fm.createDirectory(at: temp,withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: temp) }
        try fm.createDirectory(at: destination,withIntermediateDirectories: true)
        let tasks = briefs
        XCTAssertEqual(tasks.count,24)
        let groups = Dictionary(grouping: tasks,by: \.family)
        XCTAssertEqual(groups.count,12)
        XCTAssertTrue(groups.values.allSatisfy { $0.count == 2 })
        let attack = try measuredAttack()
        var rows = [Row]()
        var records = [[String:Any]]()
        var indistinguishable = [Int]()
        var durations = [Double]()
        for (id,brief) in tasks.enumerated() {
            try autoreleasepool {
                let started = ProcessInfo.processInfo.systemUptime
                let times = id == 20 ? [attack-0.11,attack,attack+0.12] : brief.samples
                let first = try render(id,false,renderer,temp,attack,times)
                let second = try render(id,true,renderer,temp,attack,times)
                let elapsed = ProcessInfo.processInfo.systemUptime-started
                durations.append(elapsed)
                let changed = times.indices.map { delta(first[$0],second[$0]) }
                if !changed.contains(where: { $0 > 0 }) { indistinguishable.append(id+1) }
                let swap = [0,3,4,6,9,10,14,15,17,19,21,22].contains(id)
                let a = swap ? second : first
                let b = swap ? first : second
                let aProbe = times.indices.map { probe(id,$0,a[$0]) }
                let bProbe = times.indices.map { probe(id,$0,b[$0]) }
                let title = String(format: "%02d",id+1)+"     "+brief.family+"     /     "+brief.request
                let photos = try (a+b).map { try image($0) }
                rows.append(Row(title: title,times: times,pictures: photos,checkerboard: id == 23))
                let record: [String:Any] = [
                    "id":id+1,"sheet":id/4+1,"row":id%4+1,"family":brief.family,"request":brief.request,
                    "revisedSide":swap ? "A" : "B","changedDecision":brief.revision,
                    "sampleSeconds":times,"renderAndReopenSeconds":elapsed,"changedPixelsAB":changed,
                    "motionPixelsA":[delta(a[0],a[1]),delta(a[1],a[2])],
                    "motionPixelsB":[delta(b[0],b[1]),delta(b[1],b[2])],
                    "measure":aProbe[0].name,"valuesA":aProbe.map(\.value),"valuesB":bProbe.map(\.value),
                    "review":"pending"
                ]
                records.append(record)
                if id == 0 {
                    XCTAssertGreaterThan(delta(first[0],first[2]),0)
                    XCTAssertEqual(delta(second[0],second[2]),0,"Still print must stay still.")
                }
                if id == 23 {
                    XCTAssertEqual(first[0][3],255)
                    XCTAssertEqual(second[0][3],0)
                    XCTAssertTrue(stride(from: 3,to: second[0].count,by: 4).contains { second[0][$0] > 224 },
                                  "Transparent delivery lost its title.")
                }
            }
            if rows.count == 4 {
                try sheet(rows,id/4+1)
                rows.removeAll()
            }
        }
        durations.sort()
        let median = (durations[11]+durations[12])*0.5
        let summary: [String:Any] = [
            "kind":"Programmed native edit comparisons. No model calls or automatic judgments of artistic quality.",
            "providerCalls":0,"externalAssetBytes":0,"pairsRendered":records.count,
            "families":groups.count,"pendingVisualReview":records.count,
            "measuredCueSeconds":attack,"medianRenderAndReopenSeconds":median,
            "changeDefinition":"Pixel differs by more than six 8-bit levels in any RGBA channel.",
            "noVisibleDifference":indistinguishable,"pairs":records
        ]
        let json = try JSONSerialization.data(withJSONObject: summary,options: [.prettyPrinted,.sortedKeys])
        try json.write(to: destination.appendingPathComponent("metrics.json"),options: .atomic)
        print("Cat comparisons rendered \(records.count) pairs. No visible difference for \(indistinguishable). Review sheets before reading metrics.json.")
    }
}
