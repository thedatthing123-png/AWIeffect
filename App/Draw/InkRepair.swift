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
        var starts = [Int](), ends = [Int]()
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
                        // Remember only narrow-gap boundaries while scanning.
                        // Highly fragmented masks fall back to the linear scan.
                        if n >= 3, dx == 0 || dy == 0 {
                            if starts.count <= 2048 && source[a+1] < 180 { starts.append(left) }
                            if ends.count <= 2048 && source[b+1] < 180 { ends.append(i) }
                        }
                        var mismatch = 0
                        for c in 0..<3 { mismatch += abs(Int(source[a+c]) - Int(source[b+c])) }
                        // Prefer matching endpoints and short spans. In tied directions
                        // keep the darker stroke running through a uniform paper field.
                        let ink = Int(source[a]) + Int(source[a+1]) + Int(source[a+2])
                        var cost = UInt16(16 * mismatch + n * (dx != 0 && dy != 0 ? 7 : 5) + ink / 3)
                        // A diagonal across two parallel outlines can look like a
                        // match. Prefer nearby paper when both tangents disagree.
                        var first = a, last = b
                        if n >= 3, ink < 630, mismatch < 350 {
                            func paperBeyond(_ direction: Int) -> Int? {
                                let origin = direction < 0 ? -n : 0
                                // Even one strip of paper can separate close outlines.
                                // A longer lookahead catches shallow slopes.
                                for distance in 2...5 {
                                    let step = origin + distance * direction
                                    let px = x + step * dx, py = y + step * dy
                                    if px < 0 || py < 0 || px >= width || py >= height { return nil }
                                    let j = i + step * stride
                                    if mask[j] > 0 || source[j*4+3] != 255 { return nil }
                                    if source[j*4+1] >= 236 { return j * 4 }
                                }
                                return nil
                            }
                            if let p = paperBeyond(-1), let q = paperBeyond(1) {
                                cost += 2600
                                // Only infer paper for a narrow, neutral ink crossing.
                                // Use the actual paper colours and allow better
                                // supported strokes to redraw across this base.
                                if (6...16).contains(n), abs(Int(source[a])-Int(source[a+1])) <= 12,
                                   abs(Int(source[b])-Int(source[b+1])) <= 12,
                                   abs(Int(source[a+2])-Int(source[a+1])) <= 12,
                                   abs(Int(source[b+2])-Int(source[b+1])) <= 12,
                                   min(source[p], source[p+2], source[q], source[q+2]) >= 236 {
                                    first = p
                                    last = q
                                }
                            }
                        }
                        for offset in 1..<n {
                            let index = left + stride * offset
                            guard cost < best[index] else { continue }
                            best[index] = cost
                            let m = Int(mask[index])
                            var nearTip = offset == 1 || offset == n - 1
                            if nearTip, first != a {
                                // A fading outline just grazed the selection. If
                                // both ends already have confirmed paper beyond
                                // them, don't extend this fringe into the gap.
                                let outside = offset == 1 ? left - stride : i + stride
                                let tip = offset == 1 ? a : b
                                if mask[outside] == 0, source[outside*4+3] == 255,
                                   Int(source[outside*4+1]) + 15 <= Int(source[tip+1]) {
                                    nearTip = false
                                }
                            }
                            let start = nearTip ? a : first, end = nearTip ? b : last
                            for c in 0..<3 {
                                let u = Int(source[start+c]) * (n - offset) + Int(source[end+c]) * offset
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
        }
        let rows = (starts, ends)
        starts = []
        ends = []
        for x in 0..<width {
            if Task.isCancelled { return nil }
            scan(x, 0, 0, 1)
        }
        // Break equal costs by direction, independent of whether a diagonal
        // starts at the top or side of the cropped repair region.
        for dx in [1, -1] {
            for y in 1..<height {
                if Task.isCancelled { return nil }
                scan(dx > 0 ? 0 : width - 1, y, dx, 1)
            }
            for x in 0..<width {
                if Task.isCancelled { return nil }
                scan(x, 0, dx, 1)
            }
        }
        guard painted else { return nil }
        let vertical = starts + ends
        let horizontal = rows.0 + rows.1
        // On a round boundary even a mostly horizontal line can enter from
        // the top or bottom. Keep the extra search bounded on dense textures.
        let crossV = vertical.count <= 128 ? vertical : []
        let crossH = horizontal.count <= 128 ? horizontal : []
        continueLines(source, mask, width: width, height: height, horizontal: true,
                      edges: (rows.0 + crossV, rows.1 + crossV), patch: &patch)
        continueLines(source, mask, width: width, height: height, horizontal: false,
                      edges: (starts + crossH, ends + crossH), patch: &patch)
        return Task.isCancelled ? nil : patch
    }
}


// Infer narrow strokes from visible ink on both sides of a gap. Work in each
// stroke's major axis, so a shallow slope doesn't need to be rounded to 0 degrees
// or 45 degrees. A candidate needs a narrow dark profile, visible continuation and
// a partner whose direction agrees. Unsupported material keeps the base patch.
private extension InkRepair {
    struct Tip {
        let u: Int
        let v: Double
        let slope: Double
        let width: Double
        let ink: Int
    }

    static func continueLines(_ src: [UInt8], _ mask: [UInt8], width: Int, height: Int,
                              horizontal: Bool, edges: ([Int], [Int]), patch: inout [UInt8]) {
        let w = horizontal ? width : height, h = horizontal ? height : width
        let du = horizontal ? 1 : width, dv = horizontal ? width : 1
        guard w >= 14, h >= 9 else { return }
        func index(_ u: Int, _ v: Int) -> Int { u * du + v * dv }
        func grey(_ i: Int) -> Int {
            (Int(src[4*i]) + 2 * Int(src[4*i+1]) + Int(src[4*i+2])) / 4
        }
        // Measure the centroid including antialiased ink, using white paper
        // only. Reject photos, transparent paper and broad regions of solid ink.
        func profile(_ u: Int, _ v: Int) -> (center: Double, mass: Double, ink: Int)? {
            guard u >= 0, u < w, v >= 1, v < h-1 else { return nil }
            var k = v
            for j in max(0,v-1)...min(h-1,v+1) where grey(index(u,j)) < grey(index(u,k)) { k = j }
            let core = index(u,k)
            if mask[core] != 0 || src[4*core+3] != 255 || grey(core) > 169 { return nil }
            var low = k, high = k
            while low > 0 && k-low < 6 && grey(index(u,low)) < 236 { low -= 1 }
            while high < h-1 && high-k < 6 && grey(index(u,high)) < 236 { high += 1 }
            guard high-low <= 7, grey(index(u,low)) >= 236, grey(index(u,high)) >= 236 else { return nil }
            var mass = 0, moment = 0, darkest = core
            for j in low...high {
                let i = index(u,j)
                guard mask[i] == 0, src[4*i+3] == 255 else { return nil }
                if grey(i) < grey(darkest) { darkest = i }
                let weight = 255-grey(i)
                mass += weight
                moment += weight*j
            }
            guard mass > 100 else { return nil }
            return (Double(moment)/Double(mass),Double(mass)/255, darkest)
        }
        func tip(_ u: Int, _ v: Int, _ sign: Int) -> Tip? {
            // A circular brush may cover half the line profile at the rim.
            // Step back to uncut paper before estimating the tangent.
            for back in 0...6 {
                let start = u-back*sign
                for j in (v-back-1)...(v+back+1) {
                    guard let edge = profile(start,j), Int(edge.center.rounded()) == j else { continue }
                    var center = edge.center
                    var ink = edge.ink
                    var supported = true
                    for step in 1...5 {
                        guard let sample = profile(start-step*sign, Int(center.rounded())),
                              abs(sample.mass-edge.mass) < 1.2, abs(sample.center-center) <= 1.35 else {
                            supported = false
                            break
                        }
                        center = sample.center
                        if grey(sample.ink) < grey(ink) { ink = sample.ink }
                    }
                    let slope = (edge.center-center) / Double(5*sign)
                    let projected = edge.center + slope * Double(back*sign)
                    guard supported, abs(slope) <= 1.1, projected >= 0, projected <= Double(h-1),
                          abs(projected - Double(v)) <= min(2.75, edge.mass * 0.5 + 0.85) else { continue }
                    // A round mask can hit the side of an oblique stroke several
                    // columns before its centre enters the hole. Walk the fitted
                    // tangent to the first masked centre instead of assuming the
                    // contact pixel is the centre of the visible ink profile.
                    for step in 1...(back+6) {
                        let x = start + sign*step
                        let y = edge.center + slope * Double(step*sign)
                        guard x >= 0, x < w, y >= 0, y <= Double(h-1) else { break }
                        let k = index(x, Int(y.rounded()))
                        if mask[k] > 0 {
                            return Tip(u: x-sign, v: y-slope*Double(sign), slope: slope, width: edge.mass, ink: ink)
                        }
                        if src[k*4+3] != 255 || grey(k) > 195 { break }
                    }
                }
            }
            return nil
        }
        guard !Task.isCancelled, !edges.0.isEmpty, !edges.1.isEmpty,
              edges.0.count <= 2048, edges.1.count <= 2048 else { return }
        func candidate(_ index: Int, sign: Int) -> Tip? {
            let x = index % width, y = index / width
            return tip(horizontal ? x : y, horizontal ? y : x, sign)
        }
        func tips(_ pixels: [Int], _ sign: Int) -> [Tip] {
            var known = Set<Int>()
            var result = [Tip]()
            for pixel in pixels {
                if Task.isCancelled { return [] }
                if let t = candidate(pixel, sign: sign), known.insert(index(t.u,Int(t.v.rounded()))).inserted {
                    result.append(t)
                }
            }
            return result.sorted { $0.v < $1.v }
        }
        let starts = tips(edges.0, 1)
        let ends = tips(edges.1, -1)
        guard !starts.isEmpty, !ends.isEmpty, starts.count*ends.count <= 262144 else { return }
        var left = Array(repeating: -1, count: starts.count)
        var right = Array(repeating: -1, count: ends.count)
        var lCost = Array(repeating: Double.infinity, count: starts.count)
        var rCost = Array(repeating: Double.infinity, count: ends.count)
        // A short arc can have good pen tips even when its chord is a poor
        // tangent at either end. Keep the established straight-line fit first.
        func needsArc(_ a: Tip, _ b: Tip) -> Bool {
            let m = (b.v - a.v) / Double(b.u - a.u)
            return abs(m - a.slope) > 0.18 || abs(m - b.slope) > 0.18
        }
        // Cubic Hermite interpolation in the stroke's major axis. Check the
        // actual curve against the selection before pairing the endpoints.
        func centerline(_ a: Tip, _ b: Tip, _ t: Double) -> Double {
            let chord = a.v + (b.v - a.v) * t
            guard needsArc(a, b) else { return chord }
            let span = Double(b.u - a.u)
            let m = (b.v - a.v) / span
            let bend = (1 - t) * (a.slope - m) - t * (b.slope - m)
            // Each slope averages five pixels beyond its tip, so it samples
            // the tangent 2.5 px farther out on a quadratic arc.
            return chord + span * t * (1 - t) * bend * (span / (span + 5))
        }
        for (i,a) in starts.enumerated() {
            if Task.isCancelled { return }
            for (j,b) in ends.enumerated() {
                let n = b.u-a.u
                guard (3...129).contains(n), abs(a.width-b.width) < 1.25 else { continue }
                let m = (b.v-a.v)/Double(n)
                guard abs(m) <= 1.001 else { continue }
                let curved = needsArc(a, b)
                if curved {
                    let l = a.slope - m, r = b.slope - m
                    guard n <= 24, max(abs(l), abs(r)) <= 0.50, l * r < 0,
                          abs(l + r) <= 0.18, abs(a.width - b.width) <= 0.8 else { continue }
                }
                // Valid straight matches cost less than one. An arc can
                // supply a missing match but cannot displace a straight one.
                let cost = (curved ? 1.0 : 0.0) + abs(m-a.slope)+abs(m-b.slope)+0.1*abs(a.width-b.width)+0.001*Double(n)
                guard cost < lCost[i] || cost < rCost[j] else { continue }
                // Never join two different selections through a gap in the mask.
                guard (1..<n).allSatisfy({ step in
                    let v = curved ? centerline(a, b, Double(step) / Double(n)) : a.v+m*Double(step)
                    guard v >= 0, v <= Double(h - 1) else { return false }
                    let center = Int(v.rounded())
                    if mask[index(a.u+step,center)] > 0 { return true }
                    if abs(v-Double(center)) < 0.45 { return false }
                    let other = center + (v > Double(center) ? 1 : -1)
                    return other >= 0 && other < h && mask[index(a.u+step,other)] > 0
                }) else { continue }
                if cost < lCost[i] { lCost[i] = cost; left[i] = j }
                if cost < rCost[j] { rCost[j] = cost; right[j] = i }
            }
        }
        // Two parallel strokes can trick a diagonal scan into joining the
        // upper line to the lower one. Clear only the supported paper between
        // adjacent pairs with aligned ends. Preserve any intervening ink.
        let pairs = left.indices.filter {
            left[$0] >= 0 && right[left[$0]] == $0 && !needsArc(starts[$0], ends[left[$0]])
        }
        for (i,j) in zip(pairs, pairs.dropFirst()) {
            let a = starts[i], b = ends[left[i]], c = starts[j], d = ends[left[j]]
            let start = min(a.u, c.u), end = max(b.u, d.u)
            guard abs(a.u-c.u) <= 10, abs(b.u-d.u) <= 10,
                  max(a.u,c.u) < min(b.u,d.u) else { continue }
            func projected(_ first: Tip, _ last: Tip, _ u: Int) -> Double {
                first.v+(last.v-first.v)*Double(u-first.u)/Double(last.u-first.u)
            }
            let ls = projected(a,b,start), le = projected(a,b,end)
            let rs = projected(c,d,start), re = projected(c,d,end)
            guard abs((rs-ls)-(re-le)) < 1.0, rs-ls <= 16, re>le else { continue }
            let v0 = Int(ls.rounded()), v1 = Int(rs.rounded())
            let w0 = Int(le.rounded()), w1 = Int(re.rounded())
            guard v0 >= 0, w0 >= 0, v1 < h, w1 < h, v0 < v1, w0 < w1 else { continue }
            func whiteGap(_ u: Int, _ first: Int, _ last: Int) -> Bool {
                var paper = 0, ended = false
                for v in first...last {
                    let k = index(u,v)
                    if mask[k] != 0 || src[k*4+3] != 255 { return false }
                    if grey(k) >= 236 {
                        if ended { return false }
                        paper += 1
                    } else if paper > 0 { ended = true }
                }
                return paper >= 2
            }
            guard whiteGap(start,v0,v1), whiteGap(end,w0,w1) else { continue }
            // A curved brush cuts the two strokes at different columns. Keep the
            // paper clear through the tapered ends as well. Outside either
            // measured span, protect its full projected ink and antialias fringe.
            let upperGuard = 0.5 * max(a.width, b.width) + 0.5
            let lowerGuard = 0.5 * max(c.width, d.width) + 0.5
            for u in (start+1)..<end {
                let upper = projected(a,b,u) + (u <= a.u || u >= b.u ? upperGuard : 0)
                let lower = projected(c,d,u) - (u <= c.u || u >= d.u ? lowerGuard : 0)
                let top = max(0, Int(upper.rounded(.up)))
                let bottom = min(h-1, Int(lower.rounded(.down)))
                guard top <= bottom else { continue }
                for v in top...bottom {
                    let k = index(u,v)
                    guard mask[k] != 0, patch[4*k+3] == mask[k] else { continue }
                    for component in 0...2 { patch[4*k+component] = mask[k] }
                }
            }
        }
        for (i,j) in left.enumerated() where j >= 0 && right[j] == i {
            let a = starts[i], b = ends[j]
            // The earlier directional scan can leave a second, straight
            // stroke between curved tips. Rebuild its narrow footprint
            // only when all recorded contacts belong to one dark arc.
            func contact(_ k: Int, at tip: Tip) -> Bool {
                let x = k % width, y = k / width
                let u = horizontal ? x : y, v = horizontal ? y : x
                let delta = u - tip.u
                let line = tip.v + tip.slope * Double(delta)
                return abs(delta) <= 4 && abs(Double(v) - line) <= tip.width * 0.5 + 1.0
            }
            let isolated = needsArc(a, b) && starts.count == 1 && ends.count == 1 &&
                max(grey(a.ink), grey(b.ink)) <= 48 &&
                edges.0.count + edges.1.count <= 64 &&
                (edges.0 + edges.1).allSatisfy { contact($0, at: a) || contact($0, at: b) }
            for u in (a.u+1)..<b.u {
                let t = Double(u-a.u)/Double(b.u-a.u)
                let center = centerline(a, b, t)
                let chord = a.v + (b.v - a.v) * t
                let mass = a.width+(b.width-a.width)*t
                let density = Double(255-min(grey(a.ink),grey(b.ink)))/255
                let radius = 0.5*mass/density
                for v in max(0,Int(center)-4)...min(h-1,Int(center)+5) {
                    let k = index(u,v)
                    let alpha = Int(mask[k])
                    guard alpha > 0, patch[4*k+3] > 0 else { continue }
                    let replace = isolated && abs(Double(v) - chord) <= radius + 0.75
                    let coverage = min(1,max(0,radius+0.5-abs(Double(v)-center)))
                    for c in 0..<3 {
                        let l = Double(src[4*a.ink+c]), r = Double(src[4*b.ink+c])
                        let color = 255 + coverage * ((1-t)*l+t*r-255)
                        let component = UInt8(clamping: Int((color*Double(alpha)/255).rounded()))
                        patch[4*k+c] = replace ? component : min(patch[4*k+c],component)
                    }
                }
            }
        }
    }
}
