import Foundation

/// The pane is split, never scattered with overlapping decorative polygons.
/// Coordinates are in texture pixels so an oblique crack keeps its angle on portrait layers.
struct GlassPane: Hashable {
    typealias V = SIMD2<Double>
    var size: V
    var origin: V
    var spokes: Int
    var bands: Int
    var seed: Int
    var branching: Double

    struct Shard {
        var vertices: [V]
        var center: V
        var release: Double
        var spin: Double
        var depth: Double
        var area: Double
    }

    private struct Stream {
        var bits: UInt32
        mutating func next() -> Double {
            bits = bits &* 1664525 &+ 1013904223
            return Double(bits >> 8) / 16777216
        }
    }

    private func cut(_ points: [V], normal: V, at limit: Double) -> ([V],[V]) {
        guard var a = points.last else { return ([],[]) }
        func distance(_ p: V) -> Double {
            let d = p-origin
            return d.x*normal.x + d.y*normal.y - limit
        }
        var inside = [V](), outside = [V]()
        var da = distance(a)
        for b in points {
            let db = distance(b)
            if da * db < 0 {
                let cross = a + (b-a) * (da/(da-db))
                inside.append(cross)
                outside.append(cross)
            }
            if db <= 0 { inside.append(b) }
            if db >= 0 { outside.append(b) }
            a = b
            da = db
        }
        return (inside,outside)
    }

    func shards() -> [Shard] {
        guard size.x > 0, size.y > 0, origin.x.isFinite, origin.y.isFinite else { return [] }
        let rays = min(48,max(4,spokes))
        let count = min(18,max(2,bands))
        let corners = [V.zero,V(size.x,0),size,V(0,size.y)]
        func length(_ v: V) -> Double { sqrt(v.x*v.x + v.y*v.y) }
        let reach = max(1,corners.map { length($0-origin) }.max() ?? 1)
        let unit = min(size.x,size.y)
        var stream = Stream(bits: UInt32(truncatingIfNeeded:seed) &* 747796405 &+ 2891336453)
        let turn = stream.next()*2*Double.pi
        let stride = 2*Double.pi/Double(rays)
        var angles = [Double]()
        for index in 0..<rays {
            let jitter = (stream.next()-0.5)*0.79
            angles.append(turn+stride*(Double(index)+jitter))
        }
        angles.append(angles[0]+2*Double.pi)
        var pieces = [Shard]()
        func centroid(_ points: [V]) -> V {
            points.reduce(V.zero,+) / Double(max(1,points.count))
        }
        func emit(_ polygon: [V]) {
            guard polygon.count >= 3 else { return }
            let center = centroid(polygon)
            var area = 0.0
            for i in polygon.indices {
                let a = polygon[i]-center, b = polygon[(i+1)%polygon.count]-center
                area += abs(a.x*b.y-a.y*b.x)*0.5
            }
            guard area > 1e-8 else { return }
            let distance = length(center-origin)/reach
            let release = 0.10 + distance*0.43 + stream.next()*0.16
            pieces.append(Shard(vertices: polygon, center: center, release: release,
                                spin: 2*stream.next()-1, depth: stream.next(), area: area))
        }
        for i in 0..<rays {
            let a = angles[i], b = angles[i+1], mid = (a+b)*0.5
            let direction = V(cos(mid),sin(mid))
            let tangent = V(-direction.y,direction.x)
            var rest = cut(corners,normal: V(sin(a),-cos(a)),at: 0).0
            rest = cut(rest,normal: V(-sin(b),cos(b)),at: 0).0
            // Denser fractures around impact. Independently tilted crosscuts
            // meet neighboring radial cracks at T junctions instead of rings.
            for band in 0...count {
                guard rest.count >= 3 else { break }
                let phase = (Double(band)+0.4+0.63*stream.next())/Double(count)
                let limit = unit*0.76*phase*sqrt(phase)
                let tilt = (stream.next()-0.5)*1.35
                let split = cut(rest,normal: direction+tangent*tilt,at: limit)
                rest = split.1
                let cell = split.0
                guard cell.count >= 3 else { continue }
                if stream.next() < branching {
                    let pivot = centroid(cell)-origin
                    let n = tangent + direction*((stream.next()-0.5)*0.86)
                    let fork = cut(cell,normal: n,at: pivot.x*n.x+pivot.y*n.y)
                    emit(fork.0)
                    emit(fork.1)
                } else {
                    emit(cell)
                }
            }
            emit(rest)
        }
        return pieces.sorted { $0.depth < $1.depth }
    }
}
