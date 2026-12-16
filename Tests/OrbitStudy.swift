import Foundation
@testable import AWIeffect

/// The orbital mark settles into the first letter of the word. All timing,
/// geometry, trim, lettering and the brief glint stay live after packaging.
enum OrbitStudy {
    static func make() -> Project {
        var p = Project.new(name: "Orbit", width: 960, height: 540, fps: 60,
                            duration: 3, background: RGBA(hex: 0x101622))
        let paper = RGBA(hex: 0xF5F1E2)
        let citrus = RGBA(hex: 0xFF814F)
        func axis(_ a: Double, _ b: Double, _ t: Double, _ end: Double) -> Animated<Double> {
            var v = Animated(a)
            v.keyframes = [Keyframe(time: t, value: a, interpolation: .bezier, easeOut: EaseHandle(x: 0.28, y: 0.92)),
                           Keyframe(time: end, value: b)]
            return v
        }
        func drift(_ a: Double, _ b: Double, _ t: Double, _ end: Double) -> Animated<Vec2> {
            var v = Animated(Vec2(a,270))
            v.keyframes = [Keyframe(time: t, value: Vec2(a,270), interpolation: .bezier, easeOut: EaseHandle(x: 0.28, y: 0.92)),
                           Keyframe(time: end, value: Vec2(b,270))]
            return v
        }
        // Linked opening and counter, with a separate orange path using the
        // same contour. The eight-point aperture becomes a four-knot ellipse.
        func contour(_ rx: Double, _ ry: Double, _ diameter: Double) -> Animated<BezierPath> {
            let outline = [Vec2(0,-ry), Vec2(rx*0.76,-ry*0.81), Vec2(rx,0), Vec2(rx*0.76,ry*0.81),
                           Vec2(0,ry), Vec2(-rx*0.76,ry*0.81), Vec2(-rx,0), Vec2(-rx*0.76,-ry*0.81)]
            let a = BezierPath(vertices: outline.map { PathVertex(point: $0) }, closed: true)
            var curve = Animated(a)
            curve.keyframes = [Keyframe(time: 0.67, value: a, interpolation: .bezier, easeOut: EaseHandle(x: 0.33,y: 0.9)),
                               Keyframe(time: 1.42, value: BezierPath.ellipse(size: Vec2(diameter,diameter)))]
            curve.matchContours()
            return curve
        }
        var body = ShapeComponent()
        body.path = contour(152, 84, 136)
        body.fill = Animated(paper)
        var counter = ShapeComponent()
        counter.path = contour(118, 51, 76)
        var mark = p.makeLayer(name: "Aperture", content: .shape(.path), size: Vec2(356,240))
        mark.shapeContents = [ShapeContent(name: "Counter", component: counter),
                              ShapeContent(name: "Shell", component: body),
                              ShapeContent(name: "Hole", merge: .subtract)]
        mark.transform.position = drift(480,282,1.02,1.72)
        mark.transform.rotation = axis(-26,0,0.67,1.42)
        mark.transform.opacity = axis(0,100,0.54,0.87)
        var glint = EffectRegistry.edgeCurrent.makeInstance()
        glint.params["speed"] = .number(Animated(0.8))
        glint.params["width"] = .number(Animated(4.0))
        glint.params["intensity"] = .number(axis(124,0,1.13,1.62))
        mark.effects = [glint]

        var trace = p.makeLayer(name: "Nib", content: .shape(.path), size: Vec2(356,240))
        trace.transform.position = mark.transform.position
        trace.transform.rotation = mark.transform.rotation
        trace.path = body.path
        trace.fill = Animated(RGBA(0,0,0,0))
        trace.stroke.enabled = true
        trace.stroke.width = Animated(12.0)
        trace.stroke.color = Animated(citrus)
        trace.stroke.taper.startLength = Animated(48.0)
        trace.stroke.taper.endLength = Animated(8.0)
        trace.stroke.taper.endWidth = Animated(45.0)
        trace.stroke.trimEnd = axis(1,100,0,0.9)
        trace.stroke.trimStart = axis(0,100,0.63,1.35)
        trace.stroke.trimOffset = Animated(-66.0)
        trace.outPoint = 1.36

        var type = p.makeLayer(name: "Word ending", content: .text, size: Vec2(540,240))
        var line = TextData(string: "RBIT", fontSize: 180)
        line.fontName = "HelveticaNeue-Bold"
        line.tracking = Animated(-5.0)
        line.fill = Animated(paper)
        type.text = line
        type.inPoint = 1.20
        type.transform.position = drift(650,558,1.20,1.8)
        type.transform.opacity = axis(0,100,1.20,1.60)
        p.layers = [trace,mark,type]
        return p
    }
}
