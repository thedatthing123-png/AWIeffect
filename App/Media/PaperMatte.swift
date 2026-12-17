/// Conservative fallback for scans, stickers and graphic elements on plain paper.
/// Never select on a failed gesture by returning every subject. The caller may
/// request one component by point or box, or several with an additive stroke.
enum PaperMatte {
    static func extract(_ rgba: [UInt8], width w: Int, height h: Int,
                        pick: Int? = nil, box: (Int, Int, Int, Int)? = nil,
                        touched: [UInt8]? = nil, previous: [UInt8]? = nil, marks: [BoxedSubject.Mark] = [],
                        prior: BoxedSubject.Prior? = nil) -> [UInt8]? {
        guard w >= 12, h >= 12, w <= 4096, h <= 4096, w*h <= 2_400_000,
              rgba.count == w*h*4 else { return nil }
        let count = w*h
        if let pick, !(0..<count).contains(pick) { return nil }
        if let touched, touched.count != count || previous?.count != count { return nil }

        // A median on all four edges is insensitive to a narrow protruding line.
        // Reject photographs with gradients or transparent margins rather than
        // falling back to a guess based only on the corners.
        var rim: [Int] = []
        for x in 0..<w { rim.append(x); rim.append(count-w+x) }
        for y in 1..<(h-1) { rim.append(y*w); rim.append(y*w+w-1) }
        func median(_ c: Int) -> Int { Int(rim.map { rgba[4*$0+c] }.sorted()[rim.count/2]) }
        let r = median(0), g = median(1), b = median(2)
        func distance(_ i: Int) -> Int {
            max(abs(Int(rgba[4*i])-r), abs(Int(rgba[4*i+1])-g), abs(Int(rgba[4*i+2])-b))
        }
        let flat = rim.filter { rgba[4*$0+3] >= 253 && distance($0) <= 8 }
        guard flat.count * 100 >= rim.count * 94 else { return nil }

        // Four-connected exterior cannot leak through a diagonal one-pixel pen line.
        var labels = [UInt8](repeating: 255, count: count)
        var queue = [Int32]()
        queue.reserveCapacity(count)
        func visit(_ i: Int, _ id: UInt8) {
            guard labels[i] == 255 else { return }
            if id == 0 && distance(i) > 13 { return }
            labels[i] = id
            queue.append(Int32(i))
        }
        func flood(_ id: UInt8) -> Bool {
            var j = 0
            while j < queue.count {
                if j & 16383 == 0 && Task.isCancelled { return false }
                let i = Int(queue[j])
                j += 1
                let x = i % w
                if x > 0 { visit(i-1, id) }
                if x+1 < w { visit(i+1, id) }
                for next in [i-w, i+w] where next >= 0 && next < count {
                    visit(next, id)
                    if id != 0 {
                        if x > 0 { visit(next-1, id) }
                        if x+1 < w { visit(next+1, id) }
                    }
                }
            }
            return true
        }
        for i in flat { visit(i, 0) }
        guard flood(0), queue.count > count/10, queue.count < count-8 else { return nil }
        var n: UInt8 = 0
        var chosen = [Bool](repeating: false, count: 256)
        for i in labels.indices where labels[i] == 255 {
            guard n < 254 else { return nil }
            queue.removeAll(keepingCapacity: true)
            visit(i, n+1)
            guard flood(n+1) else { return nil }
            // Reject tiny compression specks and faint paper shading.
            if queue.count < 6 || !queue.contains(where: { distance(Int($0)) >= 40 }) {
                for j in queue { labels[Int(j)] = 0 }
                continue
            }
            n += 1
            if let touched, let previous {
                chosen[Int(n)] = queue.contains { touched[Int($0)] > previous[Int($0)] }
            } else if pick == nil && box == nil { chosen[Int(n)] = true }
        }
        if let box {
            guard let id = labels.withUnsafeBufferPointer({
                BoxedSubject.select($0, width: w, height: h, stride: w,
                                    left: box.0, top: box.1, right: box.2, bottom: box.3, marks: marks, prior: prior)
            }) else { return nil }
            chosen[id] = true
        } else if let pick, labels[pick] != 0 { chosen[Int(labels[pick])] = true }
        guard chosen.contains(true) else { return nil }
        // Keep opaque white inside enclosed outlines. Only exterior antialias
        // samples are allowed to fade according to nearby ink contrast.
        var matte = [UInt8](repeating: 0, count: count)
        for i in labels.indices where chosen[Int(labels[i])] {
            if i & 16383 == 0 && Task.isCancelled { return nil }
            matte[i] = rgba[4*i+3]
            guard i >= w, i < count-w, i % w > 0, i % w < w-1,
                  labels[i-1] == 0 || labels[i+1] == 0 || labels[i-w] == 0 || labels[i+w] == 0 else { continue }
            let d = distance(i)
            let peak = max(distance(i-1), distance(i+1), distance(i-w), distance(i+w))
            if peak > 28, d < peak { matte[i] = UInt8((Int(matte[i])*d + peak/2)/peak) }
        }
        return matte
    }
}
