import Foundation
@testable import AWIeffect

/// A live route-search title made from the same text, paths, transforms and
/// hold keys as the editor. All units are layer pixels and composition seconds.
enum NightRailStudy {
    static func make(action hit: Double = 1.18) -> Project {
        let ink = RGBA(hex: 0x102A2D), paper = RGBA(hex: 0xF8F1D9)
        let citrus = RGBA(hex: 0xFF6038), mint = RGBA(hex: 0xA1DDCE)
        var p = Project.new(name: "Night Rail", width: 1080, height: 1350, fps: 60,
                            duration: 2.5, background: ink)
        func plate(_ name: String, _ x: Double, _ y: Double, _ w: Double,
                   _ h: Double, _ color: RGBA, radius: Double = 0) -> Layer {
            var l = p.makeLayer(name: name, content: .shape(.rectangle), size: Vec2(w, h))
            l.transform.position = Animated(Vec2(x, y))
            l.fill = Animated(color)
            l.cornerRadius = Animated(radius)
            l.tag = .teal
            return l
        }
        func lettering(_ words: String, _ x: Double, _ y: Double, _ size: Double,
                       _ color: RGBA, face: String = "Menlo-Bold", tracking: Double = 0) -> Layer {
            var l = p.makeLayer(name: words, content: .text, size: Vec2(1060, size * 1.55))
            l.transform.position = Animated(Vec2(x, y))
            var t = TextData(string: words, fontSize: size)
            t.fill = Animated(color)
            t.fontName = face
            t.tracking = Animated(tracking)
            l.text = t
            l.tag = .blue
            return l
        }
        func path(_ name: String, _ x: Double, _ y: Double, _ size: Vec2,
                  _ points: [Vec2], _ color: RGBA) -> Layer {
            var l = p.makeLayer(name: name, content: .shape(.path), size: size)
            l.path = Animated(BezierPath(vertices: points.map { PathVertex(point: $0) }))
            l.transform.position = Animated(Vec2(x, y))
            l.fill = Animated(color)
            l.tag = .amber
            return l
        }
        // The ticket grows from one fixed seam. Position and size share an ease.
        func rise(_ a: Vec2, _ b: Vec2, _ start: Double, _ length: Double) -> Animated<Vec2> {
            var v = Animated(a)
            v.keyframes = [Keyframe(time: start, value: a, interpolation: .bezier,
                                    easeOut: EaseHandle(x: 0.22, y: 0.92)),
                           Keyframe(time: start + length, value: b)]
            return v
        }
        func reveal(_ layer: Layer, _ delay: Double) -> Layer {
            var l = layer
            let end = l.transform.position.staticValue
            l.inPoint = hit + delay
            l.transform.position = rise(Vec2(end.x, end.y + 48), end, l.inPoint, 0.38)
            l.transform.opacity.keyframes = [Keyframe(time: l.inPoint, value: 0),
                                             Keyframe(time: l.inPoint + 0.13, value: 100)]
            return l
        }
        let title = lettering("NIGHT RAIL", 540, 218, 175, paper,
                              face: "HelveticaNeue-CondensedBlack", tracking: -3)
        let label = lettering("T O K Y O    /    D E P A R T U R E S", 540, 96, 24, mint)
        let footer = lettering("NR     /     35.68 N      139.76 E     /     04", 540, 1252, 25, mint)
        var ticket = plate("Ticket", 540, 776, 896, 742, paper, radius: 46)
        ticket.size = rise(Vec2(896, 200), Vec2(896, 742), hit, 0.55)
        ticket.transform.position = rise(Vec2(540, 505), Vec2(540, 776), hit, 0.55)
        let taps = [0.14, 0.26, 0.33, 0.51, 0.64]
        var word = lettering("KYOTO", 345, 506, 100, ink, tracking: 7)
        word.name = "Destination"
        var type = TextAnimator(name: "Input strokes")
        type.properties.opacity = Animated(0)
        type.selector.start.keyframes = [Keyframe(time: 0, value: 0, interpolation: .hold)]
        var caret = plate("Caret", 175, 505, 7, 99, citrus)
        caret.transform.position.keyframes = [Keyframe(time: 0, value: Vec2(175, 505), interpolation: .hold)]
        for (i, time) in taps.enumerated() {
            let index = Double(i + 1)
            type.selector.start.keyframes.append(Keyframe(time: time, value: index * 20, interpolation: .hold))
            let key = Keyframe(time: time, value: Vec2(175 + index * 67.2, 505), interpolation: .hold)
            caret.transform.position.keyframes.append(key)
        }
        caret.outPoint = hit
        word.text?.animators = [type]
        var button = plate("Find train", 882, 505, 142, 142, citrus, radius: 71)
        button.transform.scale.keyframes = [
            Keyframe(time: hit - 0.09, value: Vec2(100,100), interpolation: .bezier),
            Keyframe(time: hit, value: Vec2(83,83), interpolation: .bezier),
            Keyframe(time: hit + 0.16, value: Vec2(100,100))]
        let arrow = path("Go", 882, 505, Vec2(100,100),
                         [Vec2(-39,-7), Vec2(13,-7), Vec2(-7,-27), Vec2(3,-37),
                          Vec2(41,0), Vec2(3,37), Vec2(-7,27), Vec2(13,7), Vec2(-39,7)], ink)
        var pointer = path("Pointer", 900, 552, Vec2(96,120),
                           [Vec2(-36,-49), Vec2(40,4), Vec2(9,10), Vec2(28,46),
                            Vec2(9,56), Vec2(-10,19), Vec2(-32,43)], paper)
        pointer.stroke.enabled = true
        pointer.stroke.width = Animated(6)
        pointer.stroke.color = Animated(ink)
        pointer.transform.position.keyframes = [
            Keyframe(time: hit - 0.76, value: Vec2(281,1440), interpolation: .bezier,
                     spatialOut: Vec2(-40,-566)),
            Keyframe(time: hit - 0.04, value: Vec2(906,559), spatialIn: Vec2(-140,267)),
            Keyframe(time: hit + 0.06, value: Vec2(906,559), interpolation: .bezier,
                     spatialOut: Vec2(51,192)),
            Keyframe(time: hit + 0.57, value: Vec2(1194,808), spatialIn: Vec2(-145,33))]
        pointer.transform.scale = button.transform.scale
        let rule = plate("Perforation", 540, 613, 758, 4, ink)
        var sun = plate("Sun", 733, 791, 238, 238, citrus)
        sun.content = .shape(.ellipse)
        let mountain = path("Ridge", 540, 813, Vec2(780,248), [
            Vec2(-380,92),Vec2(-197,19),Vec2(-124,35),Vec2(38,-109),Vec2(75,-108),
            Vec2(177,-9),Vec2(278,31),Vec2(380,92)], ink)
        let cap = path("Snow line", 540, 758, Vec2(300,160), [
            Vec2(-31,24),Vec2(38,-43),Vec2(72,-43),Vec2(140,25),Vec2(84,4),
            Vec2(56,26),Vec2(22,4)], paper)
        let origin = lettering("TYO   /   21:06", 320, 1016, 36, ink)
        let destination = lettering("KYO   /   23:15", 759, 1016, 36, ink)
        let route = plate("Route", 540, 1016, 59, 5, citrus)
        let platform = lettering("TRACK  16     /     SEAT  12A", 540, 1092, 25, ink, tracking: 4)
        p.layers = [pointer, arrow, button, caret, word, title, label, footer,
                    reveal(cap, 0.21), reveal(mountain, 0.21), reveal(sun, 0.16),
                    reveal(origin, 0.30), reveal(route, 0.34), reveal(destination, 0.38),
                    reveal(platform, 0.42), reveal(rule, 0.10), ticket]
        return p
    }
}
