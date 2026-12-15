/// An editable patch for short gaps in line art. A scan visits each pixel once
/// per direction. Two opaque, unselected endpoints must bracket the entire gap.
enum InkRepair {
    static func patch(_ source: [UInt8], mask: [UInt8], width: Int, height: Int) -> [UInt8]? {
        guard width > 1, height > 1, width <= 8192, height <= 8192,
              width * height <= 12_000_000, mask.count == width * height,
              source.count == mask.count * 4 else { return nil }
        var patch = [UInt8](repeating: 0, count: source.count)
        var best = [UInt16](repeating: .max, count: mask.count)
        var painted = false
        func scan(_ x0: Int, _ y0: Int, _ dx: Int, _ dy: Int) {
            var x = x0, y = y0, length = 0
            let stride = dy * width + dx
            while x >= 0 && x < width && y < height {
                let i = y * width + x
                if mask[i] > 0 { length += 1 }
                else if length > 0 {
                    let n = length + 1
                    length = 0
                    let left = i - n * stride
                    if n <= 129, x - n * dx >= 0, x - n * dx < width, y - n * dy >= 0,
                       source[left * 4 + 3] == 255, source[i * 4 + 3] == 255 {
                        let a = left * 4, b = i * 4
                        var mismatch = 0
                        for c in 0..<3 { mismatch += abs(Int(source[a+c]) - Int(source[b+c])) }
                        // Prefer matching endpoints and short spans. In tied directions
                        // keep the darker stroke running through a uniform paper field.
                        let ink = Int(source[a]) + Int(source[a+1]) + Int(source[a+2])
                        let cost = UInt16(16 * mismatch + n * (dx != 0 && dy != 0 ? 7 : 5) + ink / 3)
                        for offset in 1..<n {
                            let index = left + stride * offset
                            guard cost < best[index] else { continue }
                            best[index] = cost
                            let m = Int(mask[index])
                            for c in 0..<3 {
                                let u = Int(source[a+c]) * (n - offset) + Int(source[b+c]) * offset
                                patch[index * 4 + c] = UInt8((u * m + 127 * n) / (255 * n))
                            }
                            patch[index * 4 + 3] = mask[index]
                            painted = true
                        }
                    }
                }
                x += dx
                y += dy
            }
        }
        for y in 0..<height {
            if Task.isCancelled { return nil }
            scan(0, y, 1, 0)
            if y > 0 { scan(0, y, 1, 1); scan(width - 1, y, -1, 1) }
        }
        for x in 0..<width {
            if Task.isCancelled { return nil }
            scan(x, 0, 0, 1)
            scan(x, 0, 1, 1)
            scan(x, 0, -1, 1)
        }
        return painted ? patch : nil
    }
}
