// Matching is an explicit edit. No new file format, playback work or changes
// to the interpolation of unmatched paths in existing projects.
extension BezierPath {
    func reordered(start: Int, backwards: Bool) -> BezierPath {
        let n = vertices.count
        guard n > 1 else { return self }
        let origin = (start % n + n) % n
        var result = self
        for i in vertices.indices {
            let j = closed ? (origin + (backwards ? n - i : i)) % n : (backwards ? n - 1 - i : i)
            let v = vertices[j]
            result.vertices[i] = backwards
                ? PathVertex(point: v.point, inTangent: v.outTangent, outTangent: v.inTangent) : v
        }
        return result
    }
}

enum ContourMorph {
    enum Issue: Error {
        case topology, collapsed, budget

        var help: String {
            switch self {
            case .topology: return "Use at least two path keys. All must be open or all closed."
            case .collapsed: return "Check for overlapping points or a collapsed segment. No keys changed."
            case .budget: return "Too many points to match by distance. Try Match all path keys or simplify the outlines."
            }
        }
    }

    // Only coalesce tiny differences between keys, never two authored knots
    // in a single path. A closing edge ends at 1, even for a closed path.
    private static let tolerance = 1e-7

    static func match(_ paths: [BezierPath], align: Bool) throws -> [BezierPath] {
        guard let first = paths.first, paths.count >= 2,
              paths.allSatisfy({ $0.closed == first.closed && $0.vertices.count >= 2 }) else {
            throw Issue.topology
        }
        guard paths.count <= 256, paths.allSatisfy({ $0.vertices.count <= 512 }),
              paths.reduce(0, { $0 + $1.vertices.count }) <= 8192 else { throw Issue.budget }

        var metrics = try paths.map { try Metric($0) }
        var firstReversed = false, firstOrigin = 0.0
        if align {
            // A new point halfway along a curve may itself be the seam of
            // the first key. Start from the sparsest key, then restore the
            // first authored direction and start on every output together.
            let ref = metrics.indices.min { paths[$0].vertices.count < paths[$1].vertices.count } ?? 0
            let guide = metrics[ref].profile(start: 0, reversed: false)
            for i in metrics.indices where i != ref {
                let (start, reverse) = metrics[i].bestOrder(for: guide)
                if start == 0 && !reverse { continue }
                let reordered = paths[i].reordered(start: start, backwards: reverse)
                metrics[i] = try Metric(reordered)
                if i == 0 {
                    firstReversed = reverse
                    if first.closed {
                        let n = first.vertices.count
                        firstOrigin = metrics[0].knots[reverse ? start : (n - start) % n]
                    }
                }
            }
        }

        var marks = [Double]()
        for d in metrics.flatMap(\.knots).sorted() where d - (marks.last ?? -1) > tolerance {
            marks.append(d)
        }
        let count = marks.count - (first.closed ? 1 : 0)
        guard count <= 512, count * paths.count <= 16384 else { throw Issue.budget }
        let start = marks.firstIndex { abs($0 - firstOrigin) <= tolerance } ?? 0
        return try metrics.map { metric in
            let edited = try metric.inserting(marks)
            guard edited.vertices.count == count else { throw Issue.collapsed }
            return start == 0 && !firstReversed ? edited : edited.reordered(start: start, backwards: firstReversed)
        }
    }

    private static func interval(_ values: [Double], _ x: Double) -> Int {
        var lo = 0, hi = values.count - 1
        while hi > lo + 1 {
            let mid = (lo + hi) / 2
            if values[mid] > x { hi = mid } else { lo = mid }
        }
        return lo
    }

    private struct Metric {
        let path: BezierPath
        let arcs: [Arc]
        let knots: [Double]
        let total: Double

        init(_ path: BezierPath) throws {
            self.path = path
            let v = path.vertices
            var sums = [0.0], pieces = [Arc]()
            var length = 0.0
            for i in 0..<(path.closed ? v.count : v.count - 1) {
                let arc = Arc(v[i], v[(i + 1) % v.count])
                length += arc.length
                sums.append(length)
                pieces.append(arc)
            }
            guard length.isFinite, length > 0,
                  pieces.allSatisfy({ $0.length > length * 2 * tolerance }) else { throw Issue.collapsed }
            total = length
            knots = sums.map { $0 / length }
            arcs = pieces
        }

        // Position samples, centered and normalized by perimeter, make the
        // alignment independent of translation, scale and local point density.
        func profile(start: Int, reversed: Bool) -> [Vec2] {
            var samples = [Vec2](), sum = Vec2.zero
            let intervals = 24
            for i in 0..<(path.closed ? intervals : intervals + 1) {
                let offset = Double(i) / Double(intervals)
                var u = path.closed ? knots[start] : (reversed ? 1.0 : 0.0)
                u += reversed ? -offset : offset
                if u < 0 { u += 1 }
                if u > 1 { u -= 1 }
                let j = interval(knots, u)
                let point = arcs[j].sample(at: (u - knots[j]) * total)
                samples.append(point)
                sum = sum + point
            }
            let center = sum * (1 / Double(samples.count))
            return samples.map { ($0 - center) * (1 / total) }
        }

        func bestOrder(for guide: [Vec2]) -> (Int, Bool) {
            var best = Double.infinity, start = 0, reverse = false
            for backwards in [false, true] {
                for i in 0..<(path.closed ? arcs.count : 1) {
                    let candidate = profile(start: i, reversed: backwards)
                    var cost = 0.0
                    for j in guide.indices {
                        let d = guide[j] - candidate[j]
                        cost += d.x * d.x + d.y * d.y
                    }
                    if cost < best { best = cost; start = i; reverse = backwards }
                }
            }
            return (start, reverse)
        }

        func inserting(_ marks: [Double]) throws -> BezierPath {
            var vertices = [path.vertices[0]], next = 1
            for i in arcs.indices {
                let arc = arcs[i]
                var end = path.vertices[(i + 1) % path.vertices.count]
                var p0 = arc.p0, p1 = arc.p1, p2 = arc.p2
                var previous = 0.0
                while next < marks.count && marks[next] < knots[i + 1] - tolerance {
                    let t = arc.parameter(at: (marks[next] - knots[i]) * total)
                    guard t > previous, t < 1 else { throw Issue.collapsed }
                    // Split the remaining cubic, retaining both original
                    // endpoints and the exact shape of every sub-curve.
                    let u = (t - previous) / (1 - previous)
                    let q0 = Vec2.lerp(p0, p1, u), q1 = Vec2.lerp(p1, p2, u), q2 = Vec2.lerp(p2, arc.p3, u)
                    let r0 = Vec2.lerp(q0, q1, u), r1 = Vec2.lerp(q1, q2, u)
                    let cut = Vec2.lerp(r0, r1, u)
                    vertices[vertices.count - 1].outTangent = q0 - p0
                    vertices.append(PathVertex(point: cut, inTangent: r0 - cut, outTangent: r1 - cut))
                    end.inTangent = q2 - arc.p3
                    p0 = cut; p1 = r1; p2 = q2
                    previous = t
                    next += 1
                }
                guard next < marks.count, abs(marks[next] - knots[i + 1]) <= tolerance else { throw Issue.collapsed }
                next += 1
                if path.closed && i == arcs.count - 1 { vertices[0].inTangent = end.inTangent }
                else { vertices.append(end) }
            }
            return BezierPath(vertices: vertices, closed: path.closed)
        }
    }

    private struct Arc {
        let p0, p1, p2, p3: Vec2
        private var lengths = [0.0]
        private static let steps = 16
        var length: Double { lengths[Self.steps] }

        init(_ a: PathVertex, _ b: PathVertex) {
            p0 = a.point
            p1 = a.point + a.outTangent
            p2 = b.point + b.inTangent
            p3 = b.point
            let h = 1.0 / Double(Self.steps)
            for i in 0..<Self.steps {
                let d = integral(Double(i) * h, Double(i + 1) * h)
                lengths.append(lengths[i] + d)
            }
        }

        private func speed(_ t: Double) -> Double {
            let u = 1 - t
            let v = (p1 - p0) * (u * u) + (p2 - p1) * (2 * u * t) + (p3 - p2) * (t * t)
            return 3 * (v.x * v.x + v.y * v.y).squareRoot()
        }

        // Five-point Gaussian quadrature, with a short bisection only for
        // an actual new knot. Alignment uses the cheaper chord estimate.
        private func integral(_ a: Double, _ b: Double) -> Double {
            let h = (b - a) * 0.5, mid = (a + b) * 0.5
            let u = h * 0.5384693101056831, v = h * 0.9061798459386640
            let inner = (speed(mid - u) + speed(mid + u)) * 0.4786286704993665
            let outer = (speed(mid - v) + speed(mid + v)) * 0.2369268850561891
            return h * (speed(mid) * 0.5688888888888889 + inner + outer)
        }

        func parameter(at d: Double) -> Double {
            let i = interval(lengths, d)
            let base = Double(i) / Double(Self.steps)
            var lo = base, hi = Double(i + 1) / Double(Self.steps)
            for _ in 0..<32 {
                let mid = (lo + hi) * 0.5
                if lengths[i] + integral(base, mid) < d { lo = mid } else { hi = mid }
            }
            return (lo + hi) * 0.5
        }

        func sample(at d: Double) -> Vec2 {
            let i = interval(lengths, d)
            let h = 1.0 / Double(Self.steps)
            let span = lengths[i + 1] - lengths[i]
            let f = span > 0 ? (d - lengths[i]) / span : 0
            return Vec2.lerp(point(Double(i) * h), point(Double(i + 1) * h), f)
        }

        private func point(_ t: Double) -> Vec2 {
            let u = 1 - t
            return p0 * (u * u * u) + p1 * (3 * u * u * t) + p2 * (3 * u * t * t) + p3 * (t * t * t)
        }
    }
}

extension Animated where Value == BezierPath {
    mutating func matchContoursByDistance(align: Bool) throws {
        let values = try ContourMorph.match(keyframes.map(\.value), align: align)
        for i in keyframes.indices { keyframes[i].value = values[i] }
    }
}
