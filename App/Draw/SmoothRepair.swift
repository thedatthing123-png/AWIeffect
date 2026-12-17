/// Interpolate soft colour from an opaque rim. Each connected hole gets its
/// own starting colour. Never sample selected pixels, even beneath feathering.
enum SmoothRepair {
    // Contacts on the two opposite sides of one axis. For a closed hole
    // there are equally many positive and negative crossings, even on curves.
    private struct RimAxis {
        var count = 0
        var sum = SIMD3<Float>.zero, delta = SIMD3<Float>.zero
        var squared: Float = 0

        mutating func add(_ c: SIMD3<Float>, square: Float, positive: Bool) {
            count += 1
            sum += c
            delta += positive ? c : -c
            squared += square
        }

        func narrowSupport(total: Int, variance: Float, separation: Float) -> Float {
            // A long cut across an edge has few contacts on its short ends.
            // Let those ends support the fit only when their two mean colors
            // explain at least 90% of the variation between their samples.
            guard count >= 8, count * 3 <= total else { return 0 }
            let n = Float(count), d2 = (delta * delta).sum()
            let spread = max(0, n * squared - (sum * sum).sum())
            // Endpoints of a continuous ramp can be far apart too. In that
            // case the rim has much less variance than two color plateaus.
            guard d2 >= 0.9 * spread, d2 <= 1.5 * n * n * variance else { return 0 }
            return 2 * (min(separation, d2) / (max(0, variance) + 100)).squareRoot() / n
        }
    }

    /// An edge across the gap creates a net RGB change along its normal.
    /// Continue colour along the perpendicular direction, weighting both
    /// sides equally. A weak or conflicting signal keeps the smooth solve.
    private struct Direction {
        let major, minor: Int
        let fraction, strength: Float

        init?(x: RimAxis, y: RimAxis, variance: Float, count: Int, width: Int) {
            let gx = x.delta, gy = y.delta
            let xx = (gx * gx).sum(), yy = (gy * gy).sum(), xy = (gx * gy).sum()
            let difference = xx - yy
            let separation = (difference * difference + 4 * xy * xy).squareRoot()
            let whole = 4 * (separation / (max(0, variance) + 100)).squareRoot() / Float(count)
            let normal = xx >= yy ? x : y
            let confidence = max(whole, normal.narrowSupport(total: count, variance: variance, separation: separation))
            guard confidence > 1.2 else { return nil }
            strength = min(1, (confidence - 1.2) / 0.4) * 0.97
            // Tangent of the dominant colour transition, normalized to
            // advance one pixel on its major axis. No trigonometry needed.
            major = xx >= yy ? width : 1
            minor = (xx >= yy ? 1 : width) * (xy > 0 ? -1 : 1)
            fraction = min(1, 2 * abs(xy) / (separation + abs(difference)))
        }

        func sample(_ i: Int, sign: Int, colors: [SIMD3<Float>], mask: [UInt8]) -> SIMD3<Float> {
            let a = i + sign * major, b = i + sign * minor
            // At a corner, the diagonal can be another disconnected hole
            // or paint beyond the opaque rim. Use only our two known sides.
            if mask[a] == 0 && mask[b] == 0 { return colors[a] }
            return colors[a] * (1 - fraction) + colors[a + sign * minor] * fraction
        }
    }

    static func patch(_ source: [UInt8], mask: [UInt8], width w: Int, height h: Int,
                      followEdge: Bool = false) -> [UInt8]? {
        // The region includes one pixel of context on every side.
        let limit = followEdge ? 26 : 130
        guard (3...limit).contains(w), (3...limit).contains(h),
              mask.count == w*h, source.count == mask.count*4 else { return nil }
        var colors = [SIMD3<Float>](repeating: .zero, count: mask.count)
        var directions = [Direction?](repeating: nil, count: followEdge ? mask.count : 0)
        var visited = [Bool](repeating: false, count: mask.count)
        var selected = [Int]()
        let steps = [-w, -1, 1, w]
        for first in mask.indices where mask[first] > 0 && !visited[first] {
            if Task.isCancelled { return nil }
            let start = selected.count
            var cursor = start
            var sum = SIMD3<Float>.zero, total = 0
            var x = RimAxis(), y = RimAxis(), squared: Float = 0
            selected.append(first)
            visited[first] = true
            while cursor < selected.count {
                let i = selected[cursor]
                cursor += 1
                guard i >= w, i < mask.count-w, i%w > 0, i%w < w-1 else { return nil }
                for d in steps {
                    let j = i+d
                    if mask[j] == 0 {
                        guard source[4*j+3] == 255 else { return nil }
                        let c = SIMD3(Float(source[4*j]), Float(source[4*j+1]), Float(source[4*j+2]))
                        colors[j] = c
                        if followEdge {
                            let square = (c * c).sum()
                            if abs(d) == 1 { x.add(c, square: square, positive: d > 0) }
                            else { y.add(c, square: square, positive: d > 0) }
                            squared += square
                        }
                        sum += c
                        total += 1
                    } else if !visited[j] {
                        visited[j] = true
                        selected.append(j)
                    }
                }
            }
            guard total > 0 else { return nil }
            let mean = sum / Float(total)
            for i in selected[start...] { colors[i] = mean }
            if followEdge {
                let variance = squared / Float(total) - (mean * mean).sum()
                let direction = Direction(x: x, y: y, variance: variance, count: total, width: w)
                for i in selected[start...] { directions[i] = direction }
            }
        }
        guard !selected.isEmpty else { return nil }
        // Successive over-relaxation for the discrete Laplace equation.
        // Bound work on the largest allowed gap, exit early on flat paint.
        for _ in 0..<320 {
            if Task.isCancelled { return nil }
            var change: Float = 0
            for i in selected {
                var average = (colors[i-1] + colors[i+1] + colors[i-w] + colors[i+w]) * 0.25
                if followEdge, let dir = directions[i] {
                    let a = dir.sample(i, sign: -1, colors: colors, mask: mask)
                    let b = dir.sample(i, sign: 1, colors: colors, mask: mask)
                    average += ((a + b) * 0.5 - average) * dir.strength
                }
                let delta = (average - colors[i]) * 1.8
                colors[i] += delta
                change = max(change, abs(delta.x), abs(delta.y), abs(delta.z))
            }
            if change < 0.015 { break }
        }
        var result = [UInt8](repeating: 0, count: source.count)
        for i in selected {
            let alpha = mask[i]
            for c in 0..<3 {
                let value = min(255, max(0, colors[i][c]))
                result[4*i+c] = UInt8((value * Float(alpha) / 255).rounded())
            }
            result[4*i+3] = alpha
        }
        return Task.isCancelled ? nil : result
    }
}
