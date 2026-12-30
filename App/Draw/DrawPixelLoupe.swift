import UIKit
import Metal

/// A source-pixel crop, independent of the checkerboard, onion-skin overlay
/// and screen orientation. Only a small blit ever crosses back to the CPU.
struct DrawPixelCrop {
    static let side = 13
    let image: CGImage?
    let color: RGBA?

    static func read(engine: DrawEngine, layerOnly: Bool, point: SIMD2<Double>,
                     completion: @escaping (DrawPixelCrop?) -> Void) {
        guard point.x >= 0, point.y >= 0, point.x < Double(engine.width), point.y < Double(engine.height),
              let cb = engine.queue.makeCommandBuffer() else { completion(nil); return }
        let src: MTLTexture
        if layerOnly {
            guard let current = engine.activeLayer else { completion(nil); return }
            src = current.texture
        } else {
            engine.encodeComposite(cb, includeOnion: false)
            src = engine.canvas
        }
        let x = Int(point.x), y = Int(point.y), r = side / 2
        let x0 = max(0, x - r), y0 = max(0, y - r)
        let w = min(engine.width, x + r + 1) - x0, h = min(engine.height, y + r + 1) - y0
        let stride = 256
        guard let buffer = engine.device.makeBuffer(length: h * stride, options: .storageModeShared),
              let blit = cb.makeBlitCommandEncoder() else { completion(nil); return }
        blit.copy(from: src, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOriginMake(x0, y0, 0),
                  sourceSize: MTLSizeMake(w, h, 1), to: buffer, destinationOffset: 0,
                  destinationBytesPerRow: stride, destinationBytesPerImage: stride * h)
        blit.endEncoding()
        cb.addCompletedHandler { complete in
            guard complete.status == .completed else {
                DispatchQueue.main.async { completion(nil) }
                return
            }
            let rowBytes = side * 4
            var pixels = Data(count: rowBytes * side)
            pixels.withUnsafeMutableBytes { (bytes: UnsafeMutableRawBufferPointer) in
                guard let dst = bytes.baseAddress else { return }
                for row in 0..<h {
                    let dest = (row + r - (y - y0)) * rowBytes + (r - (x - x0)) * 4
                    dst.advanced(by: dest).copyMemory(from: buffer.contents().advanced(by: row * stride), byteCount: w * 4)
                }
            }
            let i = r * rowBytes + r * 4
            let rgb = DrawSampleTicket.straightRGB(pixels[i], pixels[i+1], pixels[i+2], pixels[i+3])
            let color = rgb.map { RGBA($0.x, $0.y, $0.z) }
            let image = CGDataProvider(data: pixels as CFData).flatMap {
                CGImage(width: side, height: side, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: rowBytes,
                        space: CGColorSpaceCreateDeviceRGB(),
                        bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                        provider: $0, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
            }
            DispatchQueue.main.async { completion(DrawPixelCrop(image: image, color: color)) }
        }
        cb.commit()
    }
}

final class DrawPixelLoupe: UIView {
    private let picture = CALayer()
    private let old = CALayer()
    private let current = CALayer()
    private let label = UILabel()

    init() {
        super.init(frame: CGRect(x: 0, y: 0, width: 112, height: 132))
        isUserInteractionEnabled = false
        backgroundColor = UIColor(white: 0.08, alpha: 0.96)
        layer.cornerRadius = 14
        layer.borderWidth = 1
        layer.borderColor = UIColor.white.withAlphaComponent(0.5).cgColor
        picture.frame = CGRect(x: 4, y: 4, width: 104, height: 104)
        picture.backgroundColor = UIColor.darkGray.cgColor
        picture.magnificationFilter = .nearest
        picture.cornerRadius = 10
        picture.masksToBounds = true
        layer.addSublayer(picture)
        for (size, color) in [(10, UIColor.black), (8, UIColor.white)] {
            let reticle = CALayer()
            reticle.frame = CGRect(x: 56 - size / 2, y: 56 - size / 2, width: size, height: size)
            reticle.borderWidth = 1
            reticle.borderColor = color.cgColor
            layer.addSublayer(reticle)
        }
        old.frame = CGRect(x: 6, y: 111, width: 49, height: 15)
        current.frame = CGRect(x: 57, y: 111, width: 49, height: 15)
        for bar in [old, current] {
            bar.cornerRadius = 5
            layer.addSublayer(bar)
        }
        label.frame = CGRect(x: 0, y: 109, width: bounds.width, height: 19)
        label.font = .systemFont(ofSize: 11, weight: .semibold)
        label.textAlignment = .center
        label.textColor = .white
        addSubview(label)
        isHidden = true
    }

    required init?(coder: NSCoder) { fatalError() }

    func display(_ crop: DrawPixelCrop?, oldColor: RGBA, at point: CGPoint, in rect: CGRect) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        let y = point.y > 172 ? point.y - 110 : point.y + 110
        center = CGPoint(x: min(max(60, point.x), rect.width - 60), y: min(max(70, y), rect.height - 70))
        picture.contents = crop?.image
        old.backgroundColor = UIColor(red: oldColor.r, green: oldColor.g, blue: oldColor.b, alpha: 1).cgColor
        old.isHidden = crop?.color == nil
        current.isHidden = old.isHidden
        if let c = crop?.color {
            current.backgroundColor = UIColor(red: c.r, green: c.g, blue: c.b, alpha: 1).cgColor
            label.text = nil
        } else {
            label.text = crop == nil ? "No sample" : "Transparent"
        }
        isHidden = false
    }
}
