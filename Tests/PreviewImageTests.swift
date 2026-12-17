import XCTest
import UIKit
@testable import AWIeffect

final class PreviewImageTests: XCTestCase {
    func testBoundedPreviewIsAnActual720PixelCenterCrop() throws {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        for size in [CGSize(width: 2560, height: 256), CGSize(width: 280, height: 800), CGSize(width: 100, height: 100)] {
            let source = UIGraphicsImageRenderer(size: size, format: format).pngData { ctx in
                let side = min(size.width, size.height)
                ctx.cgContext.setFillColor(UIColor.red.cgColor)
                ctx.cgContext.fill(CGRect(origin: .zero, size: size))
                ctx.cgContext.setFillColor(UIColor.green.cgColor)
                ctx.cgContext.fill(CGRect(x: (size.width-side)/2, y: (size.height-side)/2, width: side, height: side))
            }
            let jpeg = try XCTUnwrap(PreviewImage.squareJPEG(source))
            let image = try XCTUnwrap(UIImage(data: jpeg)?.cgImage)
            XCTAssertEqual(image.width, 720)
            XCTAssertEqual(image.height, 720)
            var pixel = [UInt8](repeating: 0, count: 4)
            try pixel.withUnsafeMutableBytes { bytes in
                let ctx = try XCTUnwrap(CGContext(data: bytes.baseAddress, width: 1, height: 1, bitsPerComponent: 8,
                                                   bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
                                                   bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
                ctx.interpolationQuality = .high
                ctx.draw(image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            }
            XCTAssertGreaterThan(pixel[1], 235)
            XCTAssertLessThan(pixel[0], 20)
        }
        XCTAssertNil(PreviewImage.squareJPEG(Data([0, 1, 2])))
    }
}
