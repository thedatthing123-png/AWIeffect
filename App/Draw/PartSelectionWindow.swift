import CoreGraphics
import Foundation

/// Work on a window around the drawn rectangle, so a small accessory on a
/// large canvas still gets most of the encoder's resolution.
struct PartSelectionWindow {
    let rect: CGRect
    let box: CGRect
    let width: Int
    let height: Int

    init?(_ a: SIMD2<Double>, _ b: SIMD2<Double>, width: Int, height: Int) {
        guard width > 0, height > 0,
              a.x.isFinite, a.y.isFinite, b.x.isFinite, b.y.isFinite else { return nil }
        let canvas = CGRect(x: 0, y: 0, width: width, height: height)
        let region = CGRect(x: min(a.x,b.x), y: min(a.y,b.y), width: abs(b.x-a.x),
                            height: abs(b.y-a.y)).integral.intersection(canvas)
        guard !region.isNull, region.width >= 4, region.height >= 4 else { return nil }
        let pad = max(16, max(region.width,region.height) * 0.45)
        rect = region.insetBy(dx: -pad, dy: -pad).integral.intersection(canvas)
        box = region
        self.width = width
        self.height = height
    }

    var guide: CutoutGuide {
        let bounds = CGRect(x: (box.minX - rect.minX)/rect.width, y: (box.minY - rect.minY)/rect.height,
                            width: box.width/rect.width, height: box.height/rect.height)
        return CutoutGuide(box: bounds, marks: [.init(x: Double(bounds.midX), y: Double(bounds.midY), exclude: false)],
                           target: .inside, partSelection: true)
    }

    func predict(_ image: CGImage) throws -> [UInt8] {
        guard let crop = image.cropping(to: rect) else { throw MobileSubjectPredictor.Failure.invalid }
        let factor = min(1.0, 1024.0 / max(rect.width,rect.height))
        let w = max(1,Int((factor*rect.width).rounded())), h = max(1,Int((factor*rect.height).rounded()))
        let input: CGImage
        if factor == 1 {
            input = crop
        } else {
            guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w*4,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
                throw MobileSubjectPredictor.Failure.invalid
            }
            ctx.interpolationQuality = .high
            ctx.draw(crop, in: CGRect(x: 0, y: 0, width: w, height: h))
            guard let fitted = ctx.makeImage() else { throw MobileSubjectPredictor.Failure.invalid }
            input = fitted
        }
        let matte = try MobileSubjectPredictor().predict(input, guide: guide)
        return try placed(matte)
    }

    func placed(_ matte: MatteFrame) throws -> [UInt8] {
        guard matte.width > 0, matte.height > 0, matte.bytes.count == matte.width * matte.height,
              let provider = CGDataProvider(data: Data(matte.bytes) as CFData),
              let mask = CGImage(width: matte.width, height: matte.height, bitsPerComponent: 8, bitsPerPixel: 8,
                                 bytesPerRow: matte.width, space: CGColorSpaceCreateDeviceGray(),
                                 bitmapInfo: [], provider: provider, decode: nil, shouldInterpolate: true,
                                 intent: .defaultIntent) else { throw MobileSubjectPredictor.Failure.invalid }
        var out = [UInt8](repeating: 0, count: width*height)
        try out.withUnsafeMutableBytes { buf in
            guard let ctx = CGContext(data: buf.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
                                      bitmapInfo: CGImageAlphaInfo.none.rawValue) else {
                throw MobileSubjectPredictor.Failure.invalid
            }
            // Drawing buffers count rows from the top. Core Graphics positions
            // the destination rectangle from the bottom.
            ctx.clip(to: CGRect(x: box.minX, y: CGFloat(height)-box.maxY, width: box.width, height: box.height))
            ctx.interpolationQuality = .high
            ctx.draw(mask, in: CGRect(x: rect.minX, y: CGFloat(height)-rect.maxY, width: rect.width, height: rect.height))
        }
        guard out.contains(where: { $0 >= 128 }) else { throw MobileSubjectPredictor.Failure.conflict }
        return out
    }
}
