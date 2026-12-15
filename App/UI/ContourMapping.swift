import SwiftUI

// All topology work is performed once, on explicit request. No per-frame matching
// and no changes to serialized projects or their interpolation modes.
extension BezierPath {
    func reordered(start: Int, backwards: Bool) -> BezierPath {
        let n = vertices.count
        guard n > 1 else { return self }
        var result = self
        for i in vertices.indices {
            let j = closed ? (start + (backwards ? n - i : i) + n) % n : (backwards ? n - 1 - i : i)
            let v = vertices[j]
            result.vertices[i] = backwards
                ? PathVertex(point: v.point, inTangent: v.outTangent, outTangent: v.inTangent) : v
        }
        return result
    }

    // Estimate arc length to place new vertices, then split the original cubics exactly.
    func subdividedForMorph(to count: Int) -> BezierPath {
        guard segmentCount > 0, count > vertices.count else { return self }
        var lengths = [[Double]]()
        for i in 0..<segmentCount {
            var table = [0.0], last = vertices[i].point
            for sample in 1...24 {
                guard let p = point(onSegment: i, t: Double(sample) / 24) else { return self }
                let d = p - last
                table.append(table[sample - 1] + hypot(d.x, d.y))
                last = p
            }
            lengths.append(table)
        }
        var divisions = [Int](repeating: 1, count: segmentCount)
        for _ in vertices.count..<count {
            var longest = 0
            for i in divisions.indices where lengths[i][24] / Double(divisions[i]) > lengths[longest][24] / Double(divisions[longest]) {
                longest = i
            }
            divisions[longest] += 1
        }
        var path = self
        for i in divisions.indices.reversed() where divisions[i] > 1 {
            let table = lengths[i]
            var upper = 1.0
            for j in (1..<divisions[i]).reversed() {
                let fraction = Double(j) / Double(divisions[i])
                let distance = table[24] * fraction
                var t = fraction
                if let k = table.firstIndex(where: { $0 >= distance }), k > 0, table[k] > table[k - 1] {
                    let u = (distance - table[k - 1]) / (table[k] - table[k - 1])
                    t = (Double(k - 1) + u) / 24
                }
                path.insertVertex(onSegment: i, t: t / upper)
                upper = t
            }
        }
        return path
    }

    func alignedForMorph(to previous: BezierPath) -> BezierPath {
        let n = vertices.count
        guard n == previous.vertices.count, n > 1, closed == previous.closed else { return self }
        let center = vertexCentroid, target = previous.vertexCentroid
        let a = vertices.map { $0.point - center }
        let b = previous.vertices.map { $0.point - target }
        var best = Double.infinity, start = 0, reverse = false
        for backwards in [false, true] {
            for offset in 0..<(closed ? n : 1) {
                var cost = 0.0
                for i in 0..<n {
                    let index = closed ? (offset + (backwards ? n - i : i)) % n : (backwards ? n - i - 1 : i)
                    let d = a[index] - b[i]
                    cost += d.x * d.x + d.y * d.y
                    if cost >= best { break }
                }
                if cost < best { best = cost; start = offset; reverse = backwards }
            }
        }
        return reordered(start: start, backwards: reverse)
    }
}

extension Animated where Value == BezierPath {
    var canMatchContours: Bool {
        guard let first = keyframes.first, keyframes.count > 1 else { return false }
        let n = keyframes.map { $0.value.vertices.count }.max() ?? 0
        return n <= 512 && n * n * keyframes.count <= 4_000_000 &&
            keyframes.allSatisfy { $0.value.closed == first.value.closed && $0.value.segmentCount > 0 }
    }

    mutating func matchContours() {
        guard canMatchContours, let count = keyframes.map({ $0.value.vertices.count }).max() else { return }
        for i in keyframes.indices {
            var path = keyframes[i].value.subdividedForMorph(to: count)
            if i > 0 { path = path.alignedForMorph(to: keyframes[i - 1].value) }
            keyframes[i].value = path
        }
    }
}

struct ContourMappingControls: View {
    let path: Animated<BezierPath>
    let time: Double
    let apply: (Animated<BezierPath>) -> Void

    var body: some View {
        if path.keyframes.count > 1 {
            HStack {
                Menu {
                    Button("Match all path keys") {
                        var edited = path
                        edited.matchContours()
                        apply(edited)
                    }.disabled(!path.canMatchContours)
                    if let i = path.keyframeIndex(at: time) {
                        Section("This key") {
                            if path.keyframes[i].value.closed {
                                Button("Previous start point") { adjust(i, -1, false) }
                                Button("Next start point") { adjust(i, 1, false) }
                            }
                            Button("Reverse direction") { adjust(i, 0, true) }
                        }
                    }
                } label: {
                    Label("Morph", systemImage: "point.3.connected.trianglepath.dotted")
                        .frame(minHeight: 44)
                }
                Spacer()
                Text(hint).font(.caption).foregroundStyle(Theme.textDim).multilineTextAlignment(.trailing)
            }
        }
    }

    private var hint: String {
        if !path.canMatchContours { return "Use smaller paths with matching open or closed ends." }
        if path.keyframeIndex(at: time) == nil { return "Move to a key to adjust point order." }
        return "Match points across keys or adjust this key."
    }

    private func adjust(_ i: Int, _ shift: Int, _ reverse: Bool) {
        var edited = path
        edited.keyframes[i].value = path.keyframes[i].value.reordered(start: shift, backwards: reverse)
        apply(edited)
    }
}
