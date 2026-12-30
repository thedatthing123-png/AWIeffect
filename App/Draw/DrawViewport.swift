import CoreGraphics
import simd

/// The same transform drives GPU corners, input coordinates, and tool overlays.
struct DrawViewport {
    var size: CGSize
    var zoom: CGFloat
    var rotation: CGFloat
    var offset: CGPoint

    var transform: CGAffineTransform {
        CGAffineTransform(translationX: offset.x + size.width * zoom / 2,
                          y: offset.y + size.height * zoom / 2)
            .rotated(by: rotation).scaledBy(x: zoom, y: zoom)
            .translatedBy(x: -size.width / 2, y: -size.height / 2)
    }

    func canvas(_ point: CGPoint) -> SIMD2<Double> {
        let p = point.applying(transform.inverted())
        return SIMD2(Double(p.x), Double(p.y))
    }

    func view(_ point: SIMD2<Double>) -> CGPoint {
        CGPoint(x: point.x, y: point.y).applying(transform)
    }
}

/// Resolve pan, zoom and rotation from one pair, in the original document space.
/// Repeated events with identical contact positions therefore cannot accumulate drift.
struct DrawNavigation {
    let start: DrawViewport
    let a: CGPoint
    let b: CGPoint

    func view(a newA: CGPoint, b newB: CGPoint) -> DrawViewport {
        let mid = CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
        let current = CGPoint(x: (newA.x + newB.x) / 2, y: (newA.y + newB.y) / 2)
        let anchor = start.canvas(mid)
        let length = hypot(b.x - a.x, b.y - a.y)
        let distance = hypot(newB.x - newA.x, newB.y - newA.y)
        var result = start
        if length > 1, distance > 1 {
            result.zoom = min(40, max(min(start.zoom, 0.015), start.zoom * distance / length))
            result.rotation += atan2(newB.y - newA.y, newB.x - newA.x) - atan2(b.y - a.y, b.x - a.x)
        }
        let projected = result.view(anchor)
        result.offset.x += current.x - projected.x
        result.offset.y += current.y - projected.y
        return result
    }
}
