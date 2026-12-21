import Foundation

/// A binary ownership map avoids washing out semitransparent ink on assembly.
/// Order is front to back. Every covered source pixel has exactly one owner.
struct ArtPartition: Sendable {
    struct Region: Decodable, Sendable {
        let name: String
        let points: [[Double]]
        var inkOnWhite: Bool? = nil
        // Even-odd contours. Nested rings cut holes and separate rings add islands.
        var rings: [[[Double]]]? = nil
    }
    enum Problem: String, LocalizedError {
        case invalid = "Provide named polygons with at least three source-pixel points inside the canvas."
        case empty = "An outline contains no visible pixels after nearer parts. Check the coordinates and order."
        case memory = "These parts would need too much canvas memory. Use fewer regions or a smaller source."
        var errorDescription: String? { rawValue }
    }
    let inkIDs: Set<UInt16>
    let owner: [UInt16]
    let counts: [Int]
    let seamPixels: [Int]
    let width: Int
    let height: Int

    init(width w: Int, height h: Int, rgba: [UInt8], regions: [Region]) throws {
        guard w > 0, h > 0, w <= 8192, h <= 8192, rgba.count == w*h*4,
              !regions.isEmpty, regions.count < 65535 else { throw Problem.invalid }
        guard (regions.count + 1) * rgba.count <= 220 * 1024 * 1024 else { throw Problem.memory }
        width = w
        height = h
        let ink = Set(regions.indices.compactMap { regions[$0].inkOnWhite == true ? UInt16($0+1) : nil })
        inkIDs = ink
        var labels = [UInt16](repeating: 0, count: w*h)
        var sizes = [Int](repeating: 0, count: regions.count + 1)
        for (index, region) in regions.enumerated() {
            let rings = [region.points] + (region.rings ?? [])
            guard !region.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  rings.count <= 1024, rings.reduce(0, { $0 + $1.count }) <= 16384 else { throw Problem.invalid }
            // Bucket each non-horizontal edge into just the scanlines it touches.
            var crossings = [[Int]](repeating: [], count: h)
            var remaining = 4_000_000
            for p in rings {
                guard (3...4096).contains(p.count), p.allSatisfy({ $0.count == 2 &&
                    (0...Double(w)).contains($0[0]) && (0...Double(h)).contains($0[1]) }) else { throw Problem.invalid }
                for k in p.indices {
                    if k % 256 == 0 { try Task.checkCancellation() }
                    let a = p[k], b = p[(k+1)%p.count]
                    let start = Int(ceil(min(a[1], b[1]) - 0.5))
                    let end = Int(ceil(max(a[1], b[1]) - 0.5))
                    remaining -= end - start
                    guard remaining >= 0 else { throw Problem.memory }
                    for y in start..<end {
                        let fraction = (Double(y) + 0.5 - a[1]) / (b[1] - a[1])
                        let x = Int(ceil(a[0] + fraction * (b[0]-a[0]) - 0.5))
                        crossings[y].append(max(0, min(w, x)))
                    }
                }
            }
            for y in crossings.indices where !crossings[y].isEmpty {
                if y % 64 == 0 { try Task.checkCancellation() }
                var xs = crossings[y]
                xs.sort()
                for j in stride(from: 1, to: xs.count, by: 2) {
                    for x in xs[j-1]..<xs[j] {
                        let i = y*w+x
                        if labels[i] == 0 && rgba[i*4+3] != 0 {
                            if region.inkOnWhite == true {
                                let j = i*4
                                let darkest = min(rgba[j],rgba[j+1],rgba[j+2])
                                if rgba[j+3] != 255 || darkest == 255 { continue }
                            }
                            labels[i] = UInt16(index+1)
                            sizes[index+1] += 1
                        }
                    }
                }
            }
            guard sizes[index+1] > 0 else { throw Problem.empty }
        }
        var seams = sizes.map { _ in 0 }
        for i in labels.indices where rgba[i*4+3] != 0 {
            let id = Int(labels[i])
            if id == 0 || ink.contains(labels[i]) { sizes[0] += 1 }
            if (i%w > 0 && labels[i-1] != labels[i] && rgba[4*i-1] != 0) ||
                (i%w < w-1 && labels[i+1] != labels[i] && rgba[4*i+7] != 0) ||
                (i >= w && labels[i-w] != labels[i] && rgba[4*(i-w)+3] != 0) ||
                (i < labels.count-w && labels[i+w] != labels[i] && rgba[4*(i+w)+3] != 0) {
                seams[id] += 1
            }
        }
        owner = labels
        counts = sizes
        seamPixels = seams
    }

    func pixels(_ id: Int, from source: [UInt8]) -> [UInt8] {
        var plane = [UInt8](repeating: 0, count: source.count)
        for i in owner.indices {
            let j = 4*i
            if id == 0 && inkIDs.contains(owner[i]) {
                plane[j] = 255
                plane[j+1] = 255
                plane[j+2] = 255
                plane[j+3] = 255
                continue
            }
            guard owner[i] == UInt16(id) else { continue }
            if inkIDs.contains(owner[i]) {
                // Unmatte antialiased ink against white. In premultiplied space,
                // the white plate below contributes exactly the removed amount.
                let paper = min(source[j],source[j+1],source[j+2])
                plane[j] = source[j] - paper
                plane[j+1] = source[j+1] - paper
                plane[j+2] = source[j+2] - paper
                plane[j+3] = 255 - paper
                continue
            }
            plane[j] = source[j]
            plane[j+1] = source[j+1]
            plane[j+2] = source[j+2]
            plane[j+3] = source[j+3]
        }
        return plane
    }
}
