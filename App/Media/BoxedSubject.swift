/// Select a single instance from the *whole* user or tracker rectangle.
/// Label numbers can change from frame to frame. Do not track them by ID.
enum BoxedSubject {
    struct Mark: Codable, Equatable {
        let x, y: Double
        let exclude: Bool
    }

    /// Labels can be much smaller than the artwork. Sample all new paint,
    /// including strokes too fine to hit a label pixel's upper-left corner.
    static func brushed(_ labels: UnsafeBufferPointer<UInt8>, width w: Int, height h: Int, stride: Int,
                        touched: [UInt8], previous: [UInt8], canvasWidth cw: Int, canvasHeight ch: Int) -> [Int] {
        guard w > 0, h > 0, stride >= w, h <= labels.count / stride,
              cw > 0, ch > 0, ch <= touched.count / cw,
              cw * ch == touched.count, previous.count == touched.count else { return [] }
        var hits = [Bool](repeating: false, count: 256)
        let cols = max(w, cw), rows = max(h, ch)
        for y in 0..<rows {
            if y & 31 == 0 && Task.isCancelled { return [] }
            let source = ((2 * y + 1) * ch / (2 * rows)) * cw
            let row = ((2 * y + 1) * h / (2 * rows)) * stride
            for x in 0..<cols {
                let i = source + (cols == cw ? x : (2 * x + 1) * cw / (2 * cols))
                if touched[i] > previous[i] {
                    let column = cols == w ? x : (2 * x + 1) * w / (2 * cols)
                    hits[Int(labels[row + column])] = true
                }
            }
        }
        return (1...255).filter { hits[$0] }
    }

    private struct Bounds {
        var left = Int.max, top = Int.max, right = -1, bottom = -1
        var inside = 0, total = 0
    }

    static func select(_ labels: UnsafeBufferPointer<UInt8>, width: Int, height: Int, stride: Int,
                       left: Int, top: Int, right: Int, bottom: Int, marks: [Mark] = []) -> Int? {
        guard width > 0, height > 0, stride >= width, height <= labels.count / stride,
              left >= 0, top >= 0, right <= width, bottom <= height, left < right, top < bottom,
              marks.count <= 8 else { return nil }
        // Resolve prompts against this exact label map. Never retain Vision
        // IDs across frames, guess a nearby label, or ignore conflicting taps.
        var required: Int?
        var excluded = Set<Int>()
        for mark in marks {
            guard (0...1).contains(mark.x), (0...1).contains(mark.y) else { return nil }
            let x = min(width-1, Int(mark.x*Double(width)))
            let y = min(height-1, Int(mark.y*Double(height)))
            guard x >= left, x < right, y >= top, y < bottom else { return nil }
            let id = Int(labels[y*stride+x])
            guard id > 0 else { return nil }
            if mark.exclude { excluded.insert(id) }
            else if required == nil || required == id { required = id }
            else { return nil }
        }
        if let required { return excluded.contains(required) ? nil : required }
        var bounds = [Bounds](repeating: Bounds(), count: 256)
        for y in 0..<height {
            let row = y * stride
            for x in 0..<width {
                let id = Int(labels[row+x])
                guard id != 0 else { continue }
                if x >= left && x < right && y >= top && y < bottom { bounds[id].inside += 1 }
                bounds[id].total += 1
                if x < bounds[id].left { bounds[id].left = x }
                if x > bounds[id].right { bounds[id].right = x }
                if y < bounds[id].top { bounds[id].top = y }
                bounds[id].bottom = y
            }
        }
        // Box agreement helps with hollow or thin objects. Visible area breaks
        // ties between overlapping boxes without favoring a tiny central speck.
        let area = Double(right-left) * Double(bottom-top)
        var best: Int?, score = 0.0
        for id in 1..<bounds.count where bounds[id].inside > 0 && !excluded.contains(id) {
            let b = bounds[id]
            let intersection = Double(min(right,b.right+1) - max(left,b.left))
                             * Double(min(bottom,b.bottom+1) - max(top,b.top))
            let coverage = Double(b.right-b.left+1) * Double(b.bottom-b.top+1)
            let overlap = intersection / (area + coverage - intersection)
            let pixels = Double(b.inside) / (area + Double(b.total - b.inside))
            let value = overlap + pixels
            if value > score { score = value; best = id }
        }
        return best
    }
}
