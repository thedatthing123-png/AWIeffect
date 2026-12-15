import CoreGraphics
import Foundation

/// Residual regression trained by scripts/train_matte_edges.py. Only adjusts partial alpha.
/// Classification belongs to the subject mask and manual corrections always run last.
enum IllustrationEdgeModel {
    private static let weights: [Float] = [0.35101622, 0.62407845, -1.71887722,
                                            0.86560614, 0.13364550, 0.09426486, -0.26942158]
    private static let neighbors = [(1,0),(-1,0),(0,1),(0,-1),(1,1),(-1,-1),(1,-1),(-1,1)]

    static func refine(_ bytes: [UInt8], image: CGImage, width: Int, height: Int) -> [UInt8] {
        guard width > 0, height > 0, width <= 8192, height <= 8192,
              width * height == bytes.count, !Task.isCancelled else { return bytes }
        // Avoid an extra full-resolution RGBA copy on large Art Studio canvases.
        let divisor = max(1, Int(ceil(Double(max(width, height)) / 2048)))
        let w = (width + divisor - 1) / divisor, h = (height + divisor - 1) / divisor
        var rgba = [UInt8](repeating: 0, count: w * h * 4)
        let ok = rgba.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: w, height: h, bitsPerComponent: 8,
                                          bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.interpolationQuality = .high
            context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard ok else { return bytes }
        return predict(bytes, rgba: rgba, width: width, height: height, divisor: divisor)
    }

    static func predict(_ bytes: [UInt8], rgba: [UInt8], width: Int, height: Int, divisor: Int = 1) -> [UInt8] {
        guard (1...8192).contains(width), (1...8192).contains(height), (1...4).contains(divisor),
              bytes.count == width * height else { return bytes }
        let row = (width + divisor - 1) / divisor
        guard rgba.count == 4 * row * ((height + divisor - 1) / divisor) else { return bytes }
        var out = bytes
        for y in 0..<height {
            if y % 16 == 0 && Task.isCancelled { return bytes }
            for x in 0..<width {
                let i = y * width + x
                let a = bytes[i]
                guard a > 6, a < 249 else { continue }
                let base = Float(a) / 255
                var low = base, high = base
                let offset = ((y / divisor) * row + x / divisor) * 4
                var correction = (2 * base - 1) * weights[0]
                var gate: Float = 1
                for k in 0..<3 {
                    let radius = k == 0 ? 1 : k * 3
                    var near: Float = 0, far: Float = 0, mass: Float = 0
                    for (dx,dy) in neighbors {
                        let xx = min(width - 1, max(0, x + dx * radius))
                        let yy = min(height - 1, max(0, y + dy * radius))
                        let j = ((yy / divisor) * row + xx / divisor) * 4
                        let alpha = Float(bytes[yy * width + xx]) / 255
                        if k == 0 { low = min(low, alpha); high = max(high, alpha) }
                        let r = Float(rgba[offset]) - Float(rgba[j])
                        let g = Float(rgba[offset+1]) - Float(rgba[j+1])
                        let b = Float(rgba[offset+2]) - Float(rgba[j+2])
                        let affinity: Float = 2400 / (2400 + r*r + g*g + b*b)
                        mass += affinity
                        near += affinity * (alpha - base)
                        far += (1 - affinity) * (alpha - base)
                    }
                    if k == 0 {
                        gate = min(1, max(0, (0.65 - (high - low)) / 0.32))
                        if gate == 0 { break }
                    }
                    correction += weights[k*2+1] * near / (mass + 1) + weights[k*2+2] * far / (9 - mass)
                }
                let delta = min(0.23, max(-0.23, correction * gate * 4 * base * (1 - base)))
                let estimate = (base + delta) * 255
                let safe = a >= 128 ? max(128, estimate) : min(127, estimate)
                if abs(safe - Float(a)) >= 1 { out[i] = UInt8(clamping: Int(safe.rounded())) }
            }
        }
        return out
    }
}
