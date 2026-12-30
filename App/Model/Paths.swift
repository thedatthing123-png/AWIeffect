import Foundation

/// One bezier vertex. Tangents are relative to the point (AE/Lottie convention).
struct PathVertex: Codable, Equatable {
    var point: Vec2
    var inTangent: Vec2 = .zero
    var outTangent: Vec2 = .zero
}

/// A cubic bezier path in layer-local pixels (origin = layer center). Animatable when vertex counts match.
struct BezierPath: Interpolatable {
    var vertices: [PathVertex]
    var closed: Bool = true

    static func lerp(_ a: BezierPath, _ b: BezierPath, _ t: Double) -> BezierPath {
        guard a.vertices.count == b.vertices.count else { return t < 0.5 ? a : b }
        let v = zip(a.vertices, b.vertices).map { x, y in
            PathVertex(point: .lerp(x.point, y.point, t), inTangent: .lerp(x.inTangent, y.inTangent, t),
                       outTangent: .lerp(x.outTangent, y.outTangent, t))
        }
        return BezierPath(vertices: v, closed: t < 0.5 ? a.closed : b.closed)
    }

    /// Flattens to line segments (x0, y0, x1, y1) for GPU rasterization.
    func segments(stepsPerCurve: Int = 16) -> [SIMD4<Float>] {
        guard vertices.count >= 2 else { return [] }
        var out: [SIMD4<Float>] = []
        let n = vertices.count
        let count = closed ? n : n - 1
        for i in 0..<count {
            let a = vertices[i], b = vertices[(i + 1) % n]
            let p0 = a.point, p1 = a.point + a.outTangent, p2 = b.point + b.inTangent, p3 = b.point
            let straight = a.outTangent == .zero && b.inTangent == .zero
            let steps = straight ? 1 : stepsPerCurve
            var prev = p0
            for s in 1...steps {
                let t = Double(s) / Double(steps), u = 1 - t
                let q = p0 * (u * u * u) + p1 * (3 * u * u * t) + p2 * (3 * u * t * t) + p3 * (t * t * t)
                out.append(SIMD4(Float(prev.x), Float(prev.y), Float(q.x), Float(q.y)))
                prev = q
            }
        }
        return out
    }

    /// Extrema of each cubic in local pixels. Bounds are requested before
    /// allocating a layer texture, so never flatten into a temporary buffer
    /// here. A sampled bound can cut off the tip of a strongly bent curve.
    var bounds: (min: Vec2, max: Vec2) {
        guard vertices.count >= 2 else { return (.zero, .zero) }
        var lo = vertices[0].point, hi = lo
        for v in vertices.dropFirst() {
            lo.x = min(lo.x, v.point.x); hi.x = max(hi.x, v.point.x)
            lo.y = min(lo.y, v.point.y); hi.y = max(hi.y, v.point.y)
        }
        let n = vertices.count
        for i in 0..<(closed ? n : n - 1) {
            let a = vertices[i], b = vertices[i + 1 == n ? 0 : i + 1]
            if a.outTangent == .zero && b.inTangent == .zero { continue }
            let c = a.point + a.outTangent, d = b.point + b.inTangent
            Self.extend(a.point.x, c.x, d.x, b.point.x, &lo.x, &hi.x)
            Self.extend(a.point.y, c.y, d.y, b.point.y, &lo.y, &hi.y)
        }
        guard lo.x.isFinite, lo.y.isFinite, hi.x.isFinite, hi.y.isFinite else { return (.zero, .zero) }
        return (lo, hi)
    }

    private static func extend(_ p0: Double, _ p1: Double, _ p2: Double, _ p3: Double,
                               _ low: inout Double, _ high: inout Double) {
        // A cubic cannot escape its control hull.
        if min(p1, p2) >= low && max(p1, p2) <= high { return }
        let u = p1 - p0, v = p2 - p1, w = p3 - p2
        let a = u - 2 * v + w, h = v - u
        func include(_ t: Double) {
            guard t > 0, t < 1 else { return }
            let s = 1 - t
            let value = s*s*(s*p0 + 3*t*p1) + t*t*(3*s*p2 + t*p3)
            low = min(low, value); high = max(high, value)
        }
        if a == 0 {
            if h != 0 { include(-u / (2 * h)) }
            return
        }
        let discriminant = h*h - a*u
        guard discriminant > 0 else { return }
        let root = discriminant.squareRoot()
        let q = h < 0 ? root - h : -root - h
        include(q / a)
        if q != 0 { include(u / q) }
    }

    // MARK: Builders

    /// Bezier circle/ellipse (4 vertices, kappa tangents).
    static func ellipse(size: Vec2) -> BezierPath {
        let rx = size.x / 2, ry = size.y / 2, k = 0.5522847498
        return BezierPath(vertices: [
            PathVertex(point: Vec2(0, -ry), inTangent: Vec2(-rx * k, 0), outTangent: Vec2(rx * k, 0)),
            PathVertex(point: Vec2(rx, 0), inTangent: Vec2(0, -ry * k), outTangent: Vec2(0, ry * k)),
            PathVertex(point: Vec2(0, ry), inTangent: Vec2(rx * k, 0), outTangent: Vec2(-rx * k, 0)),
            PathVertex(point: Vec2(-rx, 0), inTangent: Vec2(0, ry * k), outTangent: Vec2(0, -ry * k)),
        ])
    }

    static func rectangle(size: Vec2) -> BezierPath {
        let x = size.x / 2, y = size.y / 2
        return BezierPath(vertices: [Vec2(-x, -y), Vec2(x, -y), Vec2(x, y), Vec2(-x, y)].map { PathVertex(point: $0) })
    }

    /// Smooths freehand points into a bezier path (Catmull-Rom -> bezier).
    static func smoothed(_ pts: [Vec2], closed: Bool, tolerance: Double = 3) -> BezierPath {
        // Drop points closer than `tolerance` to keep the path light.
        var p: [Vec2] = []
        for q in pts where p.last.map({ hypot($0.x - q.x, $0.y - q.y) >= tolerance }) ?? true { p.append(q) }
        guard p.count >= 2 else { return BezierPath(vertices: p.map { PathVertex(point: $0) }, closed: closed) }
        var v: [PathVertex] = []
        let n = p.count
        for i in 0..<n {
            let prev = p[closed ? (i - 1 + n) % n : max(0, i - 1)]
            let next = p[closed ? (i + 1) % n : min(n - 1, i + 1)]
            let t = (next - prev) * (1.0 / 6.0)
            v.append(PathVertex(point: p[i], inTangent: t * -1, outTangent: t))
        }
        return BezierPath(vertices: v, closed: closed)
    }
}

enum MaskMode: String, Codable, CaseIterable, Identifiable {
    case add, subtract, intersect, lighten, darken, difference, none
    var id: String { rawValue }
    var title: String { rawValue.capitalized }
    var shaderIndex: UInt32 { UInt32(Self.allCases.firstIndex(of: self)!) }
    var symbol: String {
        switch self {
        case .add: return "plus.square.fill"
        case .subtract: return "minus.square.fill"
        case .intersect: return "square.on.square.intersection.dashed"
        case .lighten: return "sun.max"
        case .darken: return "moon"
        case .difference: return "circle.lefthalf.filled"
        case .none: return "eye.slash"
        }
    }
    /// What the mode does, in plain words.
    var help: String {
        switch self {
        case .add: return "Show what's inside this mask."
        case .subtract: return "Cut this shape out (hide what's inside)."
        case .intersect: return "Show only where this mask overlaps the masks above it."
        case .lighten: return "Overlapping masks keep the more visible one."
        case .darken: return "Overlapping masks keep the less visible one."
        case .difference: return "Show where masks don't overlap; overlaps become holes."
        case .none: return "Mask is off (kept, but does nothing)."
        }
    }
}

struct LayerMask: Codable, Equatable, Identifiable {
    var id = UUID()
    var name: String = "Mask"
    var path: Animated<BezierPath>
    var mode: MaskMode = .add
    var inverted = false
    var feather = Animated(0.0)       // full symmetric width, retained for older projects
    /// Optional second full width. When split, half the first width fades
    /// toward the path interior, half the second toward its exterior.
    var outsideFeatherStore: Animated<Double>? = nil
    var outsideFeather: Animated<Double> {
        get { outsideFeatherStore ?? feather }
        set { outsideFeatherStore = newValue }
    }
    func coverageBand(at time: Double) -> (width: Double, shift: Double) {
        let raw = feather.value(at: time), grow = expansion.value(at: time)
        let a = raw.isFinite ? max(0,raw) : 0
        let e = grow.isFinite ? grow : 0
        guard let outsideFeatherStore else { return (a,e) }
        let outside = outsideFeatherStore.value(at: time)
        let b = outside.isFinite ? max(0,outside) : a
        // The shader uses a symmetric ramp. Re-centering the same ramp
        // gives exact independent reaches without an extra texture/pass.
        return (a*0.5 + b*0.5, e + (b-a)*0.25)
    }
    var opacity = Animated(100.0)     // %
    var expansion = Animated(0.0)     // px
    /// AE effect-mask style: the mask doesn't cut the layer; it limits the layer's effects to its area.
    var effectsOnlyStore: Bool? = nil
    var effectsOnly: Bool { get { effectsOnlyStore ?? false } set { effectsOnlyStore = newValue ? true : nil } }
}

extension Layer {
    var textGuideMask: LayerMask? {
        guard let text = text ?? outlineText, text.onPath == true else { return nil }
        if let id = text.pathMaskID { return masks.first { $0.id == id } }
        return masks.first
    }
}

/// Stroke for shape/path layers.
struct ShapeStroke: Codable, Equatable {
    var enabled = false
    var color = Animated(RGBA.white)
    var width = Animated(8.0)
    /// Trim Paths (AE "ADBE Vector Filter - Trim"): start/end in %, offset in degrees.
    var trimStart = Animated(0.0)
    var trimEnd = Animated(100.0)
    var trimOffset = Animated(0.0)
    var taperData: StrokeTaper? = nil
    var taper: StrokeTaper {
        get { taperData ?? StrokeTaper() }
        set { taperData = newValue == StrokeTaper() ? nil : newValue }
    }
}

/// Taper follows visible arc length after trim and drawing effects. Overlapping
/// lengths meet proportionally, so the full pen width is reached even on short paths.
struct StrokeTaper: Codable, Equatable {
    var startLength = Animated(0.0)
    var endLength = Animated(0.0)
    var startWidth = Animated(0.0)
    var endWidth = Animated(0.0)

    func profile(at time: Double) -> StrokeProfile? {
        StrokeProfile(start: startLength.value(at: time), end: endLength.value(at: time),
                      head: startWidth.value(at: time), tail: endWidth.value(at: time))
    }
}

struct StrokeProfile {
    let start, end, head, tail: Float
    init?(start: Double, end: Double, head: Double, tail: Double) {
        func unit(_ v: Double) -> Float { v.isFinite ? Float(min(100, max(0, v)) / 100) : 0 }
        self.head = unit(head)
        self.tail = unit(tail)
        let a: Float = self.head == 1 ? 0 : unit(start)
        let b: Float = self.tail == 1 ? 0 : unit(end)
        guard a + b > 0 else { return nil }
        self.start = a / max(1, a + b)
        self.end = b / max(1, a + b)
    }

    private func width(_ u: Float) -> Float {
        if start > 0 && u < start { return head + (1 - head) * max(0, u) / start }
        if end > 0 && u > 1 - end { return tail + (1 - tail) * max(0, 1 - u) / end }
        return 1
    }

    /// Split only where the slope changes. A straight two-point path needs both
    /// shoulders even though the original curve has no intermediate vertices.
    func append(_ input: [SIMD4<Float>], to segments: inout [SIMD4<Float>], widths: inout [SIMD4<Float>]) {
        let lengths = input.map { s in
            let x = s.z - s.x, y = s.w - s.y
            return (x * x + y * y).squareRoot()
        }
        let total = lengths.reduce(0, +)
        guard total.isFinite && total > 0 else { return }
        var distance: Float = 0
        for (i, s) in input.enumerated() where lengths[i] > 0 {
            let a = distance / total
            distance += lengths[i]
            let b = distance / total
            guard b > a else { continue }
            var u = a, x = s.x, y = s.y
            func emit(_ v: Float) {
                let f = (v - a) / (b - a)
                let xx = v == b ? s.z : s.x + (s.z - s.x) * f
                let yy = v == b ? s.w : s.y + (s.w - s.y) * f
                segments.append(SIMD4(x, y, xx, yy))
                widths.append(SIMD4(width(u), width(v), 0, 0))
                x = xx
                y = yy
                u = v
            }
            if start > a && start < b { emit(start) }
            if 1 - end > u + 0.000001 && 1 - end < b { emit(1 - end) }
            emit(b)
        }
    }
}
