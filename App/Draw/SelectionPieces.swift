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
        do {
            return try partition(source, mask, width, height, maxPieces, groupNoise: false)
        } catch Problem.tooMany {
            return try partition(source, mask, width, height, maxPieces, groupNoise: true)
        } catch Problem.noSplit where mask.count > 256 {
            // A thin, nearly transparent bridge can join otherwise separate pieces.
            return try partition(source, mask, width, height, maxPieces, groupNoise: true)
        }
    }

    private static func partition(_ source: [UInt8], _ mask: [UInt8], _ width: Int, _ height: Int,
                                  _ maxPieces: Int, groupNoise: Bool) throws -> Plan {
        let weak: UInt8 = 254, seed: UInt8 = 255, pendingID: UInt8 = 253
        var labels = [UInt8](repeating: 0, count: mask.count)
        var remainder = false
        for i in mask.indices {
            if i % 65536 == 0 && Task.isCancelled { throw Problem.cancelled }
            let alpha = source[i * 4 + 3]
            if alpha == 0 { continue }
            // Select Layer writes coverage, including faint antialiased pixels.
            if mask[i] >= min(alpha, 128) { labels[i] = groupNoise && alpha < 64 ? weak : seed }
            else { remainder = true }
        }
        var count = remainder ? 1 : 0
        var pending: [Int32] = []
        func flood(_ target: UInt8) throws {
            var head = 0
            while head < pending.count {
                if head % 16384 == 0 && Task.isCancelled { throw Problem.cancelled }
                let i = Int(pending[head]), x = i % width, y = i / width
                let id = labels[i]
                head += 1
                let left = max(0, x - 1), right = min(width - 1, x + 1)
                for row in max(0,y-1)...min(height-1,y+1) {
                    let base = row * width
                    for n in (base+left)...(base+right) where labels[n] == target {
                        labels[n] = id
                        pending.append(Int32(n))
                    }
                }
            }
        }
        for start in labels.indices where labels[start] == seed {
            pending.removeAll(keepingCapacity: true)
            labels[start] = pendingID
            pending.append(Int32(start))
            try flood(seed)
            if groupNoise && pending.count < 16 {
                for index in pending { labels[Int(index)] = weak }
                continue
            }
            guard count < min(Int(pendingID) - 1, maxPieces) else { throw Problem.tooMany }
            // Use a nonzero label even for the first island until soft pixels
            // have been distributed, so the untouched background cannot grow.
            let label = UInt8(count + 1)
            for index in pending { labels[Int(index)] = label }
            count += 1
        }
        guard count > 1 else { throw Problem.noSplit }
        if groupNoise {
            pending.removeAll(keepingCapacity: true)
            for i in labels.indices where labels[i] > 0 && labels[i] < pendingID {
                pending.append(Int32(i))
            }
            // Simultaneous growth assigns a feather to its nearest connected
            // core. Stray pixels stay on the original layer without deletion.
            try flood(weak)
        }
        for i in labels.indices {
            let value = labels[i]
            labels[i] = value > 0 && value < pendingID ? value - 1 : 0
        }
        return Plan(labels: labels, count: count)
    }
}
