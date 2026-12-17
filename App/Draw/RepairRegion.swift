enum RepairMode: String, Sendable {
    case ink = "Ink repair"
    case texture = "Texture repair"
    case smooth = "Smooth repair"
    case edge = "Edge repair"
}

/// Bound CPU work to the damaged region plus the largest donor footprint.
/// The only full-canvas CPU buffer a small repair needs is the selection.
struct RepairRegion: Equatable {
    let x, y, width, height: Int

    static func enclosing(_ mask: [UInt8], width w: Int, height h: Int, mode: RepairMode) -> Self? {
        guard w > 1, h > 1, max(w, h) <= 8192, w*h <= 12_000_000, w*h == mask.count else { return nil }
        var left = w, right = -1, top = h, bottom = -1
        for y in 0..<h {
            if y & 63 == 0 && Task.isCancelled { return nil }
            let row = y * w
            var first = 0
            while first < w && mask[row+first] == 0 { first += 1 }
            guard first < w else { continue }
            var last = w - 1
            while last > first && mask[row+last] == 0 { last -= 1 }
            left = min(left, first)
            right = max(right, last)
            top = min(top, y)
            bottom = y
        }
        guard right >= left else { return nil }
        if mode == .smooth || mode == .edge {
            // Reject oversized or open contours before reading any paint.
            let limit = mode == .edge ? 24 : 128
            guard left > 0, top > 0, right < w-1, bottom < h-1,
                  right-left < limit, bottom-top < limit else { return nil }
            return Self(x: left-1, y: top-1, width: right-left+3, height: bottom-top+3)
        }
        let texture = mode == .texture
        guard !texture || (right-left < 1024 && bottom-top < 1024) else { return nil }
        // Texture propagates offsets up to 144px with 4px neighborhoods.
        // Ink searches for line tips just beyond the edges of the mask.
        let margin = texture ? 150 : 40
        let x = max(0, left-margin), y = max(0, top-margin)
        return Self(x: x, y: y, width: min(w, right+1+margin)-x, height: min(h, bottom+1+margin)-y)
    }

    func croppedMask(_ bytes: [UInt8], stride: Int) -> [UInt8] {
        if x == 0, y == 0, width == stride, width*height == bytes.count { return bytes }
        var crop = [UInt8]()
        crop.reserveCapacity(width*height)
        for row in y..<(y+height) {
            let offset = row*stride + x
            crop.append(contentsOf: bytes[offset..<(offset+width)])
        }
        return crop
    }
}
