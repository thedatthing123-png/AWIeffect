/// Partitions painted pixels without compositing a feather a second time.
/// The zero label belongs to the original layer. Thin diagonal ink is connected.
enum SelectionPieces {
    struct Plan {
        let labels: [UInt8]
        let count: Int

        func pixels(for id: Int, source: [UInt8]) -> [UInt8] {
            guard id >= 0, id < count, source.count == labels.count * 4 else { return [] }
            var pixels = [UInt8](repeating: 0, count: source.count)
            for i in labels.indices where labels[i] == UInt8(id) {
                let j = i * 4
                pixels[j] = source[j]
                pixels[j + 1] = source[j + 1]
                pixels[j + 2] = source[j + 2]
                pixels[j + 3] = source[j + 3]
            }
            return pixels
        }
    }

    enum Problem: Error {
        case size, noSplit, tooMany, cancelled
    }

    static func plan(_ source: [UInt8], mask: [UInt8], width: Int, height: Int,
                     maxPieces: Int) throws -> Plan {
        guard width > 0, height > 0, width <= 8192, height <= 8192,
              width * height <= 12_000_000, mask.count == width * height,
              source.count == mask.count * 4 else { throw Problem.size }
        var labels = [UInt8](repeating: 0, count: mask.count)
        var remainder = false
        for i in mask.indices {
            if i % 65536 == 0 && Task.isCancelled { throw Problem.cancelled }
            let alpha = source[i * 4 + 3]
            if alpha == 0 { continue }
            // Select Layer writes coverage, including faint antialiased pixels.
            if mask[i] >= min(alpha, 128) { labels[i] = 255 }
            else { remainder = true }
        }
        var count = remainder ? 1 : 0
        var pending: [Int32] = []
        for start in labels.indices where labels[start] == 255 {
            guard count < min(255, maxPieces) else { throw Problem.tooMany }
            let id = UInt8(count)
            count += 1
            labels[start] = id
            pending.append(Int32(start))
            var visited = 0
            while let raw = pending.popLast() {
                if visited % 16384 == 0 && Task.isCancelled { throw Problem.cancelled }
                visited += 1
                let i = Int(raw), x = i % width, y = i / width
                let left = max(0, x - 1), right = min(width - 1, x + 1)
                for row in max(0,y-1)...min(height-1,y+1) {
                    let base = row * width
                    for n in (base+left)...(base+right) where labels[n] == 255 {
                        labels[n] = id
                        pending.append(Int32(n))
                    }
                }
            }
        }
        guard count > 1 else { throw Problem.noSplit }
        return Plan(labels: labels, count: count)
    }
}
