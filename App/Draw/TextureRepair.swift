/// Exemplar fill for holes in screen tones, cloth, paper and other repeating
/// detail. Only original, unselected pixels supply colour. Completed patches
/// become context for subsequent searches but are never copied as donors.
enum TextureRepair {
    private struct Sample {
        let offset, original: Int
    }

    /// Returns one premultiplied overlay. A missing donor or cancellation
    /// discards the entire result so Undo never has to recover a partial edit.
    static func patch(_ rgba: [UInt8], mask: [UInt8], width w: Int, height h: Int) -> [UInt8]? {
        guard w >= 9, h >= 9, max(w, h) <= 8192, w*h <= 12_000_000,
              mask.count == w*h, rgba.count == 4*mask.count else { return nil }
        var pending = [Int]()
        var left = w, right = 0, top = h, bottom = 0
        for i in mask.indices where mask[i] > 0 {
            if pending.count >= 65536 { return nil }
            pending.append(i)
            left = min(left, i % w); right = max(right, i % w)
            top = min(top, i / w); bottom = max(bottom, i / w)
        }
        guard !pending.isEmpty, !Task.isCancelled else { return nil }
        // Use a padded local lookup for the frontier. Its storage depends on
        // the damaged region, not the resolution of the drawing.
        guard right-left < 1024, bottom-top < 1024 else { return nil }
        let stride = right - left + 9
        var donors = [Int](repeating: -1, count: (bottom - top + 9) * stride)
        func slot(_ x: Int, _ y: Int) -> Int { (y - top + 4)*stride + x - left + 4 }
        let neighbors = [-1,1,-w,w]
        var frontier = [Int]()
        for i in pending {
            let x = i % w, y = i / w
            if neighbors.contains(where: { d in
                let j = i + d
                return mask.indices.contains(j) && abs(j%w - x) <= 1 && mask[j] == 0 && rgba[j*4+3] == 255
            }) {
                frontier.append(i)
                donors[slot(x,y)] = -2
            }
        }
        var head = 0, remaining = pending.count
        var known = [Sample](), needed = [Int](), offsets = [Int]()
        while head < frontier.count && remaining > 0 {
            let target = frontier[head]
            head += 1
            let x = target % w, y = target / w
            if donors[slot(x,y)] >= 0 { continue }
            if Task.isCancelled { return nil }
            known.removeAll(keepingCapacity: true)
            needed.removeAll(keepingCapacity: true)
            offsets.removeAll(keepingCapacity: true)
            for dy in max(-4,-y)...min(4,h-1-y) {
                for dx in max(-4,-x)...min(4,w-1-x) {
                    let off = dy*w + dx, i = target + off
                    if mask[i] == 0 {
                        if rgba[4*i+3] == 255 { known.append(Sample(offset: off, original: i)) }
                    } else {
                        let from = donors[slot(x+dx,y+dy)]
                        if from >= 0 {
                            known.append(Sample(offset: off, original: from))
                            if !offsets.contains(from-i) { offsets.append(from-i) }
                        } else if abs(dx) <= 2 && abs(dy) <= 2 {
                            needed.append(off)
                        }
                    }
                }
            }
            guard known.count >= 4 else { continue }
            var best = -1, bestCost = Int.max
            func consider(_ cx: Int, _ cy: Int) {
                guard cx >= 4, cy >= 4, cx < w-4, cy < h-4 else { return }
                let candidate = cy*w+cx
                guard mask[candidate] == 0, rgba[4*candidate+3] == 255 else { return }
                var score = abs(cx-x) + abs(cy-y)
                for s in known {
                    let a = 4*s.original, j = candidate+s.offset, b = j*4
                    if mask[j] != 0 || rgba[b+3] != 255 { return }
                    let dr = Int(rgba[a]) - Int(rgba[b])
                    let dg = Int(rgba[a+1]) - Int(rgba[b+1])
                    let db = Int(rgba[a+2]) - Int(rgba[b+2])
                    score += dr*dr + 2*dg*dg + db*db
                    if score >= bestCost { return }
                }
                for off in needed {
                    let j = candidate+off
                    if mask[j] != 0 || rgba[4*j+3] != 255 { return }
                }
                best = candidate; bestCost = score
            }
            // Continue a matching motif across a seam before starting a new one.
            for delta in offsets where target+delta >= 0 && target+delta < mask.count {
                let c = target+delta
                if abs(c%w-x) <= 144 && abs(c/w-y) <= 144 { consider(c%w,c/w) }
            }
            if bestCost > 144 {
                for d in 1...96 {
                    consider(x+d,y); consider(x-d,y); consider(x,y+d); consider(x,y-d)
                    if bestCost <= d { break }
                }
            }
            if bestCost > 144 {
                for radius in [5,8,11,15,20,27,36,48,64,84,112] {
                    for step in -6...6 {
                        let t = step*radius/6
                        consider(x+t,y-radius); consider(x+t,y+radius)
                        consider(x-radius,y+t); consider(x+radius,y+t)
                    }
                    if bestCost <= 144 { break }
                }
            }
            guard best >= 0 else { continue }
            for off in needed {
                let i = target+off
                donors[slot(i%w,i/w)] = best+off
                remaining -= 1
                for d in neighbors {
                    let j = i+d
                    guard mask.indices.contains(j), mask[j] > 0, abs(i%w-j%w) <= 1 else { continue }
                    let k = slot(j%w,j/w)
                    if donors[k] == -1 { donors[k] = -2; frontier.append(j) }
                }
            }
        }
        guard remaining == 0, !Task.isCancelled else { return nil }
        var out = [UInt8](repeating: 0, count: rgba.count)
        for i in pending {
            let donor = donors[slot(i%w,i/w)]
            for k in 0..<3 {
                out[i*4+k] = UInt8((Int(rgba[donor*4+k]) * Int(mask[i]) + 127) / 255)
            }
            out[i*4+3] = mask[i]
        }
        return out
    }
}
