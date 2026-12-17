import Foundation
import CoreGraphics
import simd

enum MergePathsMode: String, Codable, CaseIterable, Identifiable {
    case merge = "Merge", add = "Add", subtract = "Subtract", intersect = "Intersect", exclude = "Exclude"
    var id: String { rawValue }
}

enum ShapeTrimMode: String, Codable, CaseIterable, Identifiable {
    case simultaneous = "Simultaneously", individual = "Individually"
    var id: String { rawValue }
}

/// Coordinates are in path-local pixels, so gradients follow the path transform.
struct ShapeGradient: Codable, Equatable {
    var radial = false
    var start = Animated(Vec2(-100, 0))
    var end = Animated(Vec2(100, 0))
    var first = Animated(RGBA(hex: 0xB98CFF))
    var last = Animated(RGBA(hex: 0x38DCD0))
    mutating func traverse(_ v: inout AnimationTraversal) {
        v.apply(&start); v.apply(&end); v.apply(&first); v.apply(&last)
    }
}

/// Extra source spaces in inside-out order. The innermost group's editable
/// TRS lives on ShapeComponent. Never collapse a nonuniform parent scale and
/// child rotation into one angle, which would discard the resulting shear.
struct VectorSpace: Codable, Equatable {
    var anchor = Animated(Vec2.zero)
    var position = Animated(Vec2.zero)
    var scale = Animated(Vec2(100, 100))
    var rotation = Animated(0.0)
    var skew = Animated(0.0)
    var axis = Animated(0.0)
    var opacity = Animated(100.0)
    var pathOffset = Animated(Vec2.zero)
    var pathRotation = Animated(0.0)

    mutating func traverse(_ v: inout AnimationTraversal) {
        v.apply(&anchor); v.apply(&position); v.apply(&scale); v.apply(&rotation)
        v.apply(&skew); v.apply(&axis); v.apply(&opacity); v.apply(&pathOffset); v.apply(&pathRotation)
    }

    static func affine(_ position: Vec2, _ scale: Vec2, _ degrees: Double) -> simd_double3x3 {
        let a = degrees * .pi / 180, s = scale * 0.01
        return simd_double3x3(columns: (SIMD3(cos(a) * s.x, sin(a) * s.x, 0),
                                        SIMD3(-sin(a) * s.y, cos(a) * s.y, 0), SIMD3(position.x, position.y, 1)))
    }

    func matrix(at t: Double, position p: Vec2, scale s: Vec2, rotation r: Double) -> simd_double3x3 {
        let unit = Vec2(100, 100)
        let local = Self.affine(pathOffset.value(at: t) - anchor.value(at: t), unit, pathRotation.value(at: t))
        let angle = skew.value(at: t)
        if angle == 0 { return Self.affine(p, s, r) * local }
        let direction = axis.value(at: t)
        var shear = matrix_identity_double3x3
        shear.columns.1.x = -tan(max(-89.99, min(89.99, angle)) * .pi / 180)
        let before = Self.affine(.zero, s, direction) * local
        return Self.affine(p, unit, r - direction) * (shear * before)
    }
}

/// A complete editable path. Primitive properties remain animated after migration.
struct ShapeComponent: Codable, Equatable {
    var vectorSpaces: [VectorSpace]? = nil
    var radial: RadialProfile? = nil
    var radialValues: RadialProfile {
        get { radial ?? RadialProfile() }
        set { radial = newValue }
    }
    var kind: ShapeKind = .path
    var path = Animated(BezierPath(vertices: []))
    var size = Animated(Vec2(200, 200))
    var roundness = Animated(0.0)
    var sides = Animated(6.0)
    var innerRatio = Animated(0.45)
    var position = Animated(Vec2.zero)
    var scale = Animated(Vec2(100, 100))
    var rotation = Animated(0.0)
    var opacity = Animated(100.0)
    var fillOn = true
    var fill = Animated(RGBA(hex: 0x9B5CFF))
    var stroke = ShapeStroke()
    var fillGradient: ShapeGradient? = nil
    var strokeGradient: ShapeGradient? = nil
    var trimMode: ShapeTrimMode = .simultaneous
    var ops: ShapeOps? = nil

    func base(at t: Double) -> BezierPath {
        if let radial, kind == .star || kind == .polygon {
            return radial.path(at: t, points: sides.value(at: t), star: kind == .star,
                               roundness: roundness.value(at: t))
        }
        func sideCount() -> Int {
            let value = sides.value(at: t)
            return value.isFinite ? Int(min(4096, max(3, value.rounded()))) : 3
        }
        switch kind {
        case .path: return path.value(at: t)
        case .ellipse: return .ellipse(size: size.value(at: t))
        case .rectangle:
            return ShapeOpsMath.roundCorners(.rectangle(size: size.value(at: t)), radius: roundness.value(at: t))
        case .polygon: return .polygon(size: size.value(at: t), sides: sideCount(), inner: nil)
        case .star: return .polygon(size: size.value(at: t), sides: sideCount(), inner: innerRatio.value(at: t))
        }
    }
    func matrix(at t: Double) -> simd_double3x3 {
        let p = position.value(at: t), s = scale.value(at: t), r = rotation.value(at: t)
        guard let spaces = vectorSpaces, let inner = spaces.first else {
            return VectorSpace.affine(p, s, r)
        }
        var m = inner.matrix(at: t, position: p, scale: s, rotation: r)
        for parent in spaces.dropFirst() {
            m = parent.matrix(at: t, position: parent.position.value(at: t), scale: parent.scale.value(at: t),
                              rotation: parent.rotation.value(at: t)) * m
        }
        return m
    }
    func effectiveOpacity(at t: Double) -> Double {
        var value = opacity.value(at: t) / 100
        if let spaces = vectorSpaces {
            for parent in spaces.dropFirst() { value *= parent.opacity.value(at: t) / 100 }
        }
        return value
    }
    mutating func traverse(_ v: inout AnimationTraversal) {
        radial?.traverse(&v)
        if vectorSpaces != nil { for i in vectorSpaces!.indices { vectorSpaces![i].traverse(&v) } }
        v.apply(&path); v.apply(&size); v.apply(&roundness); v.apply(&sides); v.apply(&innerRatio)
        v.apply(&position); v.apply(&scale); v.apply(&rotation); v.apply(&opacity); v.apply(&fill)
        stroke.traverse(&v); fillGradient?.traverse(&v); strokeGradient?.traverse(&v); ops?.traverse(&v)
    }
}

/// Paths and Merge Paths share one stack. A merge consumes only the entries above it, never entries below.
struct ShapeContent: Codable, Equatable, Identifiable {
    var id = UUID()
    var name: String
    var visible = true
    var component: ShapeComponent? = nil
    var merge: MergePathsMode? = nil
    /// Adjacent contours of one glyph share a nonzero fill. Moving them
    /// apart in the contents stack separates their paint operations.
    var outlineGroup: UUID? = nil
}

extension Layer {
    /// Stable virtual identity for a legacy single path; no document mutation merely from opening the panel.
    var editableShapeContents: [ShapeContent] {
        if let shapeContents { return shapeContents }
        guard case .shape(let kind) = content else { return [] }
        var c = ShapeComponent()
        c.kind = kind; c.path = path ?? c.path; c.size = size; c.roundness = cornerRadius
        c.sides = sides; c.innerRatio = innerRatio; c.fill = fill; c.stroke = stroke
        return [ShapeContent(id: id, name: "Path 1", component: c)]
    }
}

extension ShapeStroke {
    mutating func traverse(_ v: inout AnimationTraversal) {
        v.apply(&color); v.apply(&width); v.apply(&trimStart); v.apply(&trimEnd); v.apply(&trimOffset)
        if var profile = taperData {
            v.apply(&profile.startLength); v.apply(&profile.endLength)
            v.apply(&profile.startWidth); v.apply(&profile.endWidth)
            taper = profile
        }
    }
}

extension ShapeOps {
    mutating func traverse(_ v: inout AnimationTraversal) {
        v.apply(&offset); v.apply(&pucker); v.apply(&roundCorners)
        if twist != nil { v.apply(&twist!.angle); v.apply(&twist!.center) }
        if repeater != nil {
            v.apply(&repeater!.copies); v.apply(&repeater!.position); v.apply(&repeater!.scale)
            v.apply(&repeater!.rotation); v.apply(&repeater!.startOpacity); v.apply(&repeater!.endOpacity)
        }
        if wiggle != nil { v.apply(&wiggle!.size); v.apply(&wiggle!.detail); v.apply(&wiggle!.speed) }
        if zigzag != nil { v.apply(&zigzag!.size); v.apply(&zigzag!.ridges) }
    }
}

extension BezierPath {
    func mapped(_ m: simd_double3x3) -> BezierPath {
        func map(_ p: Vec2) -> Vec2 { let q = m * SIMD3(p.x, p.y, 1); return Vec2(q.x / q.z, q.y / q.z) }
        var p = self
        for i in vertices.indices {
            let v = vertices[i], q = map(v.point)
            p.vertices[i] = PathVertex(point: q, inTangent: map(v.point + v.inTangent) - q, outTangent: map(v.point + v.outTangent) - q)
        }
        return p
    }
}

/// Polygon clipping uses the system's robust Core Graphics boolean engine on adaptively flattened Béziers.
/// Compound contours stay separate: holes must never acquire a synthetic connecting edge.
enum ShapeBoolean {
    static func cgPath(_ paths: [BezierPath]) -> CGPath {
        let out = CGMutablePath()
        for p in paths {
            guard let first = p.vertices.first else { continue }
            out.move(to: CGPoint(x: first.point.x, y: first.point.y))
            let n = p.vertices.count
            guard n > 1 else { continue }
            for i in 0..<(p.closed ? n : n - 1) {
                let a = p.vertices[i], b = p.vertices[(i + 1) % n]
                out.addCurve(to: CGPoint(x: b.point.x, y: b.point.y),
                             control1: CGPoint(x: a.point.x + a.outTangent.x, y: a.point.y + a.outTangent.y),
                             control2: CGPoint(x: b.point.x + b.inTangent.x, y: b.point.y + b.inTangent.y))
            }
            if p.closed { out.closeSubpath() }
        }
        return out
    }
    static func contours(_ p: CGPath) -> [BezierPath] {
        var out: [BezierPath] = [], vertices: [PathVertex] = []
        func flush(_ closed: Bool) {
            if vertices.count > 1 {
                if closed, vertices.first?.point == vertices.last?.point { vertices.removeLast() }
                out.append(BezierPath(vertices: vertices, closed: closed))
            }
            vertices = []
        }
        p.flattened(threshold: 0.25).applyWithBlock { ptr in
            let e = ptr.pointee
            switch e.type {
            case .moveToPoint: flush(false); vertices.append(PathVertex(point: Vec2(Double(e.points[0].x), Double(e.points[0].y))))
            case .addLineToPoint: vertices.append(PathVertex(point: Vec2(Double(e.points[0].x), Double(e.points[0].y))))
            case .closeSubpath: flush(true)
            default: break // flattened() only emits lines, moves and closes.
            }
        }
        flush(false); return out
    }
    static func combine(_ groups: [[BezierPath]], mode: MergePathsMode) -> [BezierPath] {
        guard let bottom = groups.last else { return [] }
        if mode == .merge { return groups.flatMap { $0 } }
        let inputs = groups.map { cgPath($0).flattened(threshold: 0.25).normalized(using: .winding) }
        guard var result = inputs.last else { return [] }
        // AE Subtract: bottom path minus the union of the paths above it.
        for p in inputs.dropLast().reversed() {
            switch mode {
            case .add: result = result.union(p, using: .winding)
            case .subtract: result = result.subtracting(p, using: .winding)
            case .intersect: result = result.intersection(p, using: .winding)
            case .exclude: result = result.symmetricDifference(p, using: .winding)
            case .merge: break
            }
        }
        _ = bottom
        return contours(result)
    }
}

struct ShapeDraw {
    var paths: [BezierPath]
    var style: ShapeComponent
    var matrix = matrix_identity_double3x3
    var opacity: Double = 1
}

enum ShapeContentsRenderer {
    static func evaluate(_ items: [ShapeContent], time t: Double) -> [ShapeDraw] {
        var out: [ShapeDraw] = []
        var lastGroup: UUID?
        for item in items where item.visible {
            defer { lastGroup = item.component == nil ? nil : item.outlineGroup }
            if let c = item.component {
                let base = c.ops.map { ShapeOpsMath.apply($0, to: c.base(at: t), time: t) } ?? c.base(at: t)
                let copies = c.ops?.repeater.map { ShapeOpsMath.copies($0, time: t) } ?? [(matrix_identity_double3x3, 1.0)]
                for (m, o) in copies.reversed() {
                    let matrix = c.matrix(at: t) * m
                    if let group = item.outlineGroup {
                        let contour = base.mapped(matrix)
                        if lastGroup == group, !out.isEmpty {
                            out[out.count - 1].paths.append(contour)
                        } else {
                            out.append(ShapeDraw(paths: [contour], style: c, opacity: o * c.effectiveOpacity(at: t)))
                        }
                    } else {
                        out.append(ShapeDraw(paths: [base], style: c, matrix: matrix, opacity: o * c.effectiveOpacity(at: t)))
                    }
                }
            } else if let mode = item.merge, let last = out.last {
                let groups = out.map { draw in draw.paths.map { $0.mapped(draw.matrix) } }
                var combined = last
                combined.paths = ShapeBoolean.combine(groups, mode: mode)
                combined.matrix = matrix_identity_double3x3
                // Merge inherits the bottom path's style, measured in that path's original coordinates.
                combined.style.fillGradient = last.style.fillGradient.map { g in var g = g; g.start = Animated(Self.point(g.start.value(at: t), last.matrix)); g.end = Animated(Self.point(g.end.value(at: t), last.matrix)); return g }
                combined.style.strokeGradient = last.style.strokeGradient.map { g in var g = g; g.start = Animated(Self.point(g.start.value(at: t), last.matrix)); g.end = Animated(Self.point(g.end.value(at: t), last.matrix)); return g }
                out = [combined]
            }
        }
        return out
    }
    static func point(_ p: Vec2, _ m: simd_double3x3) -> Vec2 { let q = m * SIMD3(p.x, p.y, 1); return Vec2(q.x, q.y) }
}
