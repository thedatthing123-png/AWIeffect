import Foundation

/// Independent radii in layer pixels. The shape panel's ordinary inner/outer
/// ratio cannot represent two independently timed source curves.
struct RadialProfile: Codable, Equatable {
    var outer = Animated(100.0)
    var inner = Animated(50.0)
    var innerRoundness = Animated(0.0)

    mutating func traverse(_ v: inout AnimationTraversal) {
        v.apply(&outer); v.apply(&inner); v.apply(&innerRoundness)
    }

    func path(at time: Double, points: Double, star: Bool, roundness: Double) -> BezierPath {
        Self.outline(points: points, outer: outer.value(at: time), inner: star ? inner.value(at: time) : nil,
                     outerCurve: roundness, innerCurve: innerRoundness.value(at: time))
    }

    // The handle is proportional to half the chord between successive tips.
    // A fixed multiplier matches triangles but over-rounds higher point counts.
    // See shape_source_rect_probe.json and the py-aep shape bounds resolver.
    static func outline(points: Double, outer: Double, inner: Double?,
                        outerCurve: Double, innerCurve: Double) -> BezierPath {
        guard points.isFinite, outer.isFinite, (inner ?? 0).isFinite,
              outerCurve.isFinite, innerCurve.isFinite else { return BezierPath(vertices: []) }
        let star = inner != nil
        let count = min(4096, max(star ? 2 : 3, points))
        let n = Int(ceil(count)) * (star ? 2 : 1)
        let stride = (star ? Double.pi : 2 * Double.pi) / count
        let fraction = count - floor(count)
        let handleScale = 0.5522847498307936 * sin(Double.pi / count)
        var vertices: [PathVertex] = []
        vertices.reserveCapacity(n)
        for index in 0..<n {
            let valley = star && index % 2 == 1
            let tip = index == 0 && fraction > 0
            let radius = valley ? (inner ?? 0) : outer
            // A new point first emerges from the inner ring. Hold all the other
            // angles on their normal spacing on both sides of the seam.
            let phase = tip ? (1 - fraction) * (star ? 1 : 0.5) : Double(index)
            let theta = stride * phase - Double.pi / 2
            let direction = Vec2(cos(theta), sin(theta))
            var distance = radius
            var handleRadius = radius
            if tip, let inner {
                distance = inner * (1 - fraction) + outer * fraction
                handleRadius *= fraction
            } else if tip {
                // The polygon's opening tip divides the gap between its
                // neighbors. Follow their chord as the new corner grows.
                distance *= cos(stride * phase)
                handleRadius = distance * (1 - phase)
            }
            let curve = (valley ? innerCurve : outerCurve) * 0.01
            let reach = handleRadius * curve * handleScale
            let handle = Vec2(-direction.y, direction.x) * reach
            vertices.append(PathVertex(point: direction * distance, inTangent: handle * -1, outTangent: handle))
        }
        return BezierPath(vertices: vertices)
    }
}
