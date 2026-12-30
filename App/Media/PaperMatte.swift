/// Conservative fallback for scans, stickers and graphic elements on plain paper.
/// Never select on a failed gesture by returning every subject. The caller may
/// request one component by point or box, or several with an additive stroke.
enum PaperMatte {
    static func extract(_ rgba: [UInt8], width w: Int, height h: Int,
                        pick: Int? = nil, box: (Int, Int, Int, Int)? = nil,
                        touched: [UInt8]? = nil, previous: [UInt8]? = nil, marks: [BoxedSubject.Mark] = [],
                        prior: BoxedSubject.Prior? = nil, inkScan: Bool = false) -> [UInt8]? {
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
        // A cropped manga panel can have hair against the top and a wide
        // collar crossing the whole lower edge. Keep this opt-in, requiring
        // bright, neutral paper and a strongly bimodal interior before flood.
        var reference = rim
        if inkScan {
            func isPaper(_ i: Int) -> Bool {
                let j = i*4
                return rgba[j+3] >= 253 && min(rgba[j], rgba[j+1], rgba[j+2]) >= 239
            }
            let sides = [(0, 1, w), (count-w, 1, w), (0, w, h), (w-1, w, h)]
            var openSides = 0
            for (start, step, length) in sides {
                let n = (0..<length).reduce(0) { $0 + (isPaper(start + $1*step) ? 1 : 0) }
                if n * 4 >= length { openSides += 1 }
            }
            reference = rim.filter(isPaper)
            guard openSides >= 2, reference.count * 3 >= rim.count else { return nil }
            var sampled = 0, neutral = 0, paper = 0, ink = 0
            for y in stride(from: 0, to: h, by: max(1, h / 48)) {
                for x in stride(from: 0, to: w, by: max(1, w / 48)) {
                    let j = (y*w+x)*4
                    sampled += 1
                    guard rgba[j+3] >= 253 else { continue }
                    let low = min(rgba[j],rgba[j+1],rgba[j+2])
                    let high = max(rgba[j],rgba[j+1],rgba[j+2])
                    if high - low < 15 { neutral += 1 }
                    if low >= 235 { paper += 1 }
                    if high <= 42 { ink += 1 }
                }
            }
            guard neutral * 100 >= sampled * 97, (paper + ink)*100 >= sampled*85,
                  paper * 5 >= sampled, ink*100 >= sampled else { return nil }
        }
        func median(_ c: Int) -> Int { Int(reference.map { rgba[4*$0+c] }.sorted()[reference.count/2]) }
        let r = median(0), g = median(1), b = median(2)
        func distance(_ i: Int) -> Int {
            max(abs(Int(rgba[4*i])-r), abs(Int(rgba[4*i+1])-g), abs(Int(rgba[4*i+2])-b))
        }
        let flat = reference.filter { rgba[4*$0+3] >= 253 && distance($0) <= (inkScan ? 16 : 8) }
        guard flat.count * 100 >= reference.count * 94 else { return nil }
        // A white garment bounded by ink on both sides at the foot of
        // a portrait is often open at the crop. Seed only the other sides
        // then allow the exterior to reach the bottom around the silhouette.
        let keepHem = inkScan && distance(count - w) >= 200 && distance(count - 1) >= 200

        // Four-connected exterior cannot leak through a diagonal one-pixel pen line.
        var labels = [UInt8](repeating: 255, count: count)
        var queue = [Int32]()
        queue.reserveCapacity(count)
        func visit(_ i: Int, _ id: UInt8) {
            guard labels[i] == 255 else { return }
            if id == 0 && distance(i) > (inkScan ? 22 : 13) { return }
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
        for i in flat where !keepHem || i < count - w { visit(i, 0) }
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
