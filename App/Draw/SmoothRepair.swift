/// Interpolate soft colour from an opaque rim. Each connected hole gets its
/// own starting colour. Never sample selected pixels, even beneath feathering.
enum SmoothRepair {
    static func patch(_ source: [UInt8], mask: [UInt8], width w: Int, height h: Int) -> [UInt8]? {
        // The region includes one pixel of context on every side.
        guard (3...130).contains(w), (3...130).contains(h),
              mask.count == w*h, source.count == mask.count*4 else { return nil }
        var colors = [SIMD3<Float>](repeating: .zero, count: mask.count)
        var visited = [Bool](repeating: false, count: mask.count)
        var selected = [Int]()
        let steps = [-w, -1, 1, w]
        for first in mask.indices where mask[first] > 0 && !visited[first] {
            if Task.isCancelled { return nil }
            let start = selected.count
            var cursor = start
            var sum = SIMD3<Float>.zero, total = 0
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
        }
        guard !selected.isEmpty else { return nil }
        // Successive over-relaxation for the discrete Laplace equation.
        // Bound work on the largest allowed gap, exit early on flat paint.
        for _ in 0..<320 {
            if Task.isCancelled { return nil }
            var change: Float = 0
            for i in selected {
                let average = (colors[i-1] + colors[i+1] + colors[i-w] + colors[i+w]) * 0.25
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
