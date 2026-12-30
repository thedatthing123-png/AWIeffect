import CoreGraphics
import CoreVideo
import Foundation

extension PaperMatte {
    // A colour frame should not pay for an extra full-size bitmap before Vision.
    // Use nearest-neighbour sampling so a fine ink line isn't averaged to grey.
    private static func possiblyInk(_ image: CGImage) -> Bool {
        let side = 48, count = side*side
        var pixels = [UInt8](repeating: 0, count: count*4)
        guard pixels.withUnsafeMutableBytes({ bytes -> Bool in
            guard let context = CGContext(data: bytes.baseAddress, width: side, height: side, bitsPerComponent: 8,
                                          bytesPerRow: side*4, space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.interpolationQuality = .none
            context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
            return true
        }) else { return false }
        var neutral = 0, white = 0
        for i in stride(from: 0, to: pixels.count, by: 4) where pixels[i+3] >= 240 {
            let lo = min(pixels[i], pixels[i+1], pixels[i+2])
            if lo >= 229 { white += 1 }
            if max(pixels[i], pixels[i+1], pixels[i+2]) - lo < 24 { neutral += 1 }
        }
        return neutral*10 >= count*9 && white*8 >= count
    }

    static func buffer(_ image: CGImage, pick: CGPoint? = nil, box: CGRect? = nil,
                       touched: [UInt8]? = nil, previous: [UInt8]? = nil, marks: [BoxedSubject.Mark] = [],
                       prior: BoxedSubject.Prior? = nil, inkScan: Bool = false) -> CVPixelBuffer? {
        guard image.width > 0, image.height > 0, !Task.isCancelled else { return nil }
        if inkScan && !possiblyInk(image) { return nil }
        let scale = min(1.0, 2048.0 / Double(max(image.width, image.height)),
                        sqrt(2_400_000.0 / (Double(image.width) * Double(image.height))))
        let w = Int(Double(image.width) * scale), h = Int(Double(image.height) * scale)
        guard w >= 12, h >= 12 else { return nil }
        var rgba = [UInt8](repeating: 0, count: w*h*4)
        let prepared = rgba.withUnsafeMutableBytes { bytes -> Bool in
            guard let ctx = CGContext(data: bytes.baseAddress, width: w, height: h, bitsPerComponent: 8,
                                      bytesPerRow: 4*w, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            ctx.interpolationQuality = .high
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard prepared else { return nil }
        var pixel: Int?, region: (Int, Int, Int, Int)?
        if let box {
            guard box.minX.isFinite, box.maxX.isFinite, box.minY.isFinite, box.maxY.isFinite else { return nil }
            region = (Int(floor(max(0, min(1, box.minX)) * CGFloat(w))),
                      Int(floor(max(0, min(1, box.minY)) * CGFloat(h))),
                      Int(ceil(max(0, min(1, box.maxX)) * CGFloat(w))),
                      Int(ceil(max(0, min(1, box.maxY)) * CGFloat(h))))
        } else if let pick {
            guard (0...1).contains(pick.x), (0...1).contains(pick.y) else { return nil }
            pixel = min(h - 1, Int(pick.y * CGFloat(h))) * w + min(w - 1, Int(pick.x * CGFloat(w)))
        }
        var brush = touched, before = previous
        if let touched, let previous, w != image.width || h != image.height {
            guard touched.count == image.width * image.height, previous.count == touched.count else { return nil }
            var smaller = [UInt8](repeating: 0, count: w*h)
            for y in 0..<image.height {
                if Task.isCancelled { return nil }
                for x in 0..<image.width {
                    let i = y*image.width+x
                    if touched[i] > previous[i] { smaller[(y*h/image.height)*w+x*w/image.width] = 255 }
                }
            }
            brush = smaller
            before = [UInt8](repeating: 0, count: w*h)
        }
        guard let alpha = extract(rgba, width: w, height: h, pick: pixel, box: region,
                                  touched: brush, previous: before, marks: marks, prior: prior, inkScan: inkScan) else { return nil }
        var output: CVPixelBuffer?
        guard CVPixelBufferCreate(nil, w, h, kCVPixelFormatType_OneComponent8, nil, &output) == kCVReturnSuccess,
              let output, CVPixelBufferLockBaseAddress(output, []) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(output, []) }
        guard let base = CVPixelBufferGetBaseAddress(output) else { return nil }
        let row = CVPixelBufferGetBytesPerRow(output)
        alpha.withUnsafeBytes { bytes in
            if let start = bytes.baseAddress {
                for y in 0..<h { (base + y*row).copyMemory(from: start + y*w, byteCount: w) }
            }
        }
        return output
    }
}
