import CoreGraphics
import Foundation

/// Residual regression trained by scripts/train_matte_edges.py. Only adjusts partial alpha.
/// Classification belongs to the subject mask and manual corrections always run last.
enum IllustrationEdgeModel {
    private static let weights: [Float] = [0.35101622, 0.62407845, -1.71887722,
                                            0.86560614, 0.13364550, 0.09426486, -0.26942158]
    // Three responses fit on the same pixels as the baseline. Use SIMD so
    // evaluating all four shares the same taps, color distances and alphas.
    private static let adaptive: [Float] = [
         0.25458507, -1.24943587, -4.24838973, 0.60032919, -0.78725280, 0.42032870, -0.22091874,
         0.22291598,  0.81781705,  0.39398606, 0.99963507,  0.31849159, 0.17007425,  0.13553090,
         0.82683693,  1.25892009, -1.41077089, 1.06690572,  0.79882402,-0.34361735, -0.66811108
    ]
    // Fit by scripts/fit_ink_residual.py. Share all taps. The additional
    // correction is bounded, never flips sides and is off for soft mattes.
    private static let residual: [Float] = [
         0.52849021, 1.02240668, 0.31552105, -0.32609840, -0.73607700, -1.99817320,
        -0.42519209, 0.57214555, 0.04748082, -0.60379465, 0.31961172, -0.53188184,
        -0.25699070, -0.06221678, 0.10215236
    ]
    private static let bank: [SIMD4<Float>] = (0..<7).map { i in
        SIMD4(weights[i], adaptive[i], adaptive[i+7], adaptive[i+14])
    }
    private static let neighbors = [(1,0),(-1,0),(0,1),(0,-1),(1,1),(-1,-1),(1,-1),(-1,1)]

    static func refine(_ bytes: [UInt8], image: CGImage, width: Int, height: Int, preserveSoft: Bool = false) -> [UInt8] {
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
        return predict(bytes, rgba: rgba, width: width, height: height, divisor: divisor, preserveSoft: preserveSoft)
    }

    static func predict(_ bytes: [UInt8], rgba: [UInt8], width: Int, height: Int, divisor: Int = 1, preserveSoft: Bool = false) -> [UInt8] {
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
                let signed = 2 * base - 1
                var responses = bank[0] * signed
                var inkDelta: Float = 0
                var low3 = base, high3 = base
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
                        if k == 1 { low3 = min(low3, alpha); high3 = max(high3, alpha) }
                        mass += affinity
                        near += affinity * (alpha - base)
                        far += (1 - affinity) * (alpha - base)
                    }
                    if k == 0 {
                        gate = min(1, max(0, (0.65 - (high - low)) / 0.32))
                        if gate == 0 { break }
                    }
                    // No third ring is needed if the final support will be zero.
                    if k == 1 && preserveSoft && high3 - low3 <= 0.53 {
                        gate = 0
                        break
                    }
                    let same = near / (mass + 1), other = far / (9 - mass)
                    responses += bank[k*2+1] * same
                    responses += bank[k*2+2] * other
                    if !preserveSoft {
                        inkDelta += same * residual[9+k*2] + other * residual[10+k*2]
                        if k == 0 { inkDelta += residual[8] * signed * (1 - mass / 8) }
                    }
                }
                if gate == 0 { continue }
                let close = min(1, max(0, (high - low - 0.13) / 0.36))
                let medium = min(1, max(0, (high3 - low3 - 0.36) / 0.50))
                let soft = responses.y + medium * (responses.z - responses.y)
                let detail = soft + close * (responses.w - soft)
                // A broad, uncertain boundary lacks evidence for a new contour.
                let trust = min(1, max(0, (high3 - low3 - 0.51) / 0.25))
                var correction = responses.x + trust * (detail - responses.x)
                if !preserveSoft {
                    let narrow = residual[0] + residual[1]*close + residual[2]*medium + residual[3]*trust
                    let wide = residual[4] + residual[5]*close + residual[6]*medium + residual[7]*trust
                    inkDelta += signed * (narrow + abs(signed) * wide)
                    correction += min(0.10, max(-0.10, inkDelta))
                }
                // Without a nearby foreground/background boundary, partial
                // alpha may be real transmission. Leave that coverage alone.
                let support: Float = preserveSoft ? min(1, max(0, (high3 - low3 - 0.53) / 0.32)) : 1
                let delta = support * min(0.23, max(-0.23, correction * gate * 4 * base * (1 - base)))
                let estimate = (base + delta) * 255
                let safe = a >= 128 ? max(128, estimate) : min(127, estimate)
                if abs(safe - Float(a)) >= 1 { out[i] = UInt8(clamping: Int(safe.rounded())) }
            }
        }
        return out
    }
}
