import XCTest
import AVFoundation
@testable import AWIeffect

final class VisionTests: XCTestCase {
    /// Black video with a white square moving left -> right over 2 s.
    private func movingSquareVideo() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mov")
        let w = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 320, AVVideoHeightKey: 240])
        let ad = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: 320, kCVPixelBufferHeightKey as String: 240])
        w.add(input); w.startWriting(); w.startSession(atSourceTime: .zero)
        for f in 0..<30 {
            while !input.isReadyForMoreMediaData { Thread.sleep(forTimeInterval: 0.005) }
            var pb: CVPixelBuffer?
            CVPixelBufferCreate(nil, 320, 240, kCVPixelFormatType_32BGRA, nil, &pb)
            CVPixelBufferLockBaseAddress(pb!, [])
            let base = CVPixelBufferGetBaseAddress(pb!)!.assumingMemoryBound(to: UInt8.self)
            let bpr = CVPixelBufferGetBytesPerRow(pb!)
            let sx = 40 + f * 6
            for y in 0..<240 { for x in 0..<320 {
                let o = y * bpr + x * 4
                // Textured square (checker) so the tracker has features.
                let inside = x >= sx && x < sx + 50 && y >= 95 && y < 145
                let v: UInt8 = inside ? (((x / 5 + y / 5) % 2 == 0) ? 255 : 120) : 10
                base[o] = v; base[o + 1] = v; base[o + 2] = v; base[o + 3] = 255
            } }
            CVPixelBufferUnlockBaseAddress(pb!, [])
            ad.append(pb!, withPresentationTime: CMTime(value: CMTimeValue(f), timescale: 15))
        }
        input.markAsFinished()
        let e = expectation(description: "w"); w.finishWriting { e.fulfill() }; wait(for: [e], timeout: 10)
        return url
    }

    func testCutoutTracksNativeFramesAndIgnoresOppositeSilhouettes() {
        for fps in [15.0, 23.976, 24, 29.97, 30, 59.94, 60, 120] {
            let clock = MatteTiming(fps: fps, duration: 240 / fps)
            XCTAssertEqual(clock.last, 239)
            for f in 0...239 {
                XCTAssertEqual(clock.frame(at: Double(f) / fps), f)
                XCTAssertEqual(clock.frame(at: clock.sample(f)), f)
            }
            XCTAssertEqual(clock.frame(at: 1000), 239)
            XCTAssertEqual(clock.frame(at: -.infinity), 0)
        }
        var filter = MatteStabilizer([0, 255, 36, 172, 90])
        filter.add([255, 0, 221, 190, 90], weight: 0.7)
        filter.add([255, 0, 255, 184, 90], weight: 0.7)
        filter.add([0], weight: 1)
        let result = filter.resolve()
        XCTAssertEqual(Array(result.prefix(3)), [0, 255, 36])
        XCTAssertTrue((173...183).contains(result[3]))
        XCTAssertEqual(result[4], 90)
    }

    func testTrackerFollowsMovingSquare() throws {
        let url = try movingSquareVideo()
        let box = CGRect(x: 40.0 / 320, y: 95.0 / 240, width: 50.0 / 320, height: 50.0 / 240)
        let samples = MotionTracker.track(url: url, box: box, start: 0, end: 1.8, fps: 15) { _ in }
        guard samples.count > 5 else { throw XCTSkip("Vision tracking unavailable in this simulator (\(samples.count) samples)") }
        let firstX = samples.first!.1.x, lastX = samples.last!.1.x
        XCTAssertGreaterThan(lastX - firstX, 0.3, "tracker did not follow the square: \(samples.map { $0.1.x })")
        XCTAssertEqual(Double(samples.last!.1.y), 0.5, accuracy: 0.08)
    }

    func testPaperMattePreservesHollowInkAndRespectsSelection() throws {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(size: CGSize(width: 144, height: 120), format: format).image { ctx in
            UIColor.white.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 144, height: 120))
            UIColor.black.setFill()
            ctx.fill(CGRect(x: 12, y: 8, width: 45, height: 40))
            ctx.fill(CGRect(x: 90, y: 70, width: 44, height: 36))
            UIColor.white.setFill()
            ctx.fill(CGRect(x: 14, y: 10, width: 41, height: 36))
        }
        let cg = try XCTUnwrap(image.cgImage)
        let pb = try XCTUnwrap(PaperMatte.buffer(cg, pick: CGPoint(x: 0.22, y: 0.21)))
        XCTAssertEqual(CVPixelBufferLockBaseAddress(pb, .readOnly), kCVReturnSuccess)
        defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
        let base = try XCTUnwrap(CVPixelBufferGetBaseAddress(pb)?.assumingMemoryBound(to: UInt8.self))
        let row = CVPixelBufferGetBytesPerRow(pb)
        XCTAssertEqual(base[22*row + 32], 255)
        XCTAssertEqual(base[8*row + 12], 255)
        XCTAssertEqual(base[80*row + 112], 0)
        XCTAssertEqual(base[0], 0)
        XCTAssertNil(PaperMatte.buffer(cg, pick: CGPoint(x: 0.5, y: 0.5)))
        XCTAssertNil(PaperMatte.extract([UInt8](repeating: 255, count: 1600), width: 20, height: 20))
        XCTAssertNil(PaperMatte.extract([], width: Int.max, height: 4000))
        var gradient = [UInt8](repeating: 255, count: 1600)
        for i in 0..<400 { gradient[4*i] = UInt8(10 * (i % 20)) }
        XCTAssertNil(PaperMatte.extract(gradient, width: 20, height: 20))
    }

    func testDrawnPortraitKeepsAnOpenWhiteCollarAndSendsGrayOrColoredFramesToVision() throws {
        let w = 120, h = 120
        var pixels = [UInt8](repeating: 255, count: 4*w*h)
        for y in 0..<h {
            for x in 0..<w {
                let hair = y < 35 && x >= 45 && x < 75
                let shirt = y >= 35 && (x == 0 || x == w-1 || (x > 22 && x < 97))
                let collar = y >= 60 && x >= 50 && x < 70
                if hair || (shirt && !collar) {
                    for c in 0..<3 { pixels[(y*w+x)*4+c] = 0 }
                }
            }
        }
        XCTAssertNil(PaperMatte.extract(pixels, width: w, height: h))
        let alpha = try XCTUnwrap(PaperMatte.extract(pixels, width: w, height: h, pick: 103*w+60, inkScan: true))
        XCTAssertEqual(alpha[5*w+60], 255)
        XCTAssertEqual(alpha[119*w+59], 255)
        XCTAssertEqual(alpha[119*w+4], 0)
        XCTAssertNil(PaperMatte.extract(pixels, width: w, height: h, pick: 33, inkScan: true))
        for y in 0..<h { for x in 0..<w { pixels[(y*w+x)*4] = UInt8(x*2) } }
        XCTAssertNil(PaperMatte.extract(pixels, width: w, height: h, inkScan: true))
    }

    func testObjectCutoutProducesMatteWithOrWithoutVision() throws {
        // A bright subject on a flat background (subject lift); people segmentation needs a real person.
        let size = CGSize(width: 256, height: 256)
        let img = UIGraphicsImageRenderer(size: size).image { ctx in
            UIColor(white: 0.9, alpha: 1).setFill(); ctx.fill(CGRect(origin: .zero, size: size))
            UIColor.systemPurple.setFill(); ctx.cgContext.fillEllipse(in: CGRect(x: 70, y: 50, width: 120, height: 160))
        }
        let cg = try XCTUnwrap(img.cgImage)
        let pb = try XCTUnwrap(CutoutEngine.mask(cg, mode: .object))
        let w = CVPixelBufferGetWidth(pb), h = CVPixelBufferGetHeight(pb)
        XCTAssertGreaterThan(w, 0)
        XCTAssertGreaterThan(h, 0)
        let mask = DrawEngine.rasterSelectionMask(pb, width: w, height: h)
        XCTAssertGreaterThan(mask[(h/2)*w+w/2], 128)
        XCTAssertLessThan(mask[0], 40)
    }

    func testCutoutSettingsDecodeOptional() throws {
        var p = Project.new(name: "c", width: 10, height: 10, fps: 30)
        p.layers = [p.makeLayer(name: "i", content: .image(fileName: "a.png", pixelWidth: 10, pixelHeight: 10), size: Vec2(10, 10))]
        p.layers[0].cutout = CutoutSettings(mode: .drawn, choke: 2, feather: 3, invert: true)
        let back = try JSONDecoder().decode(Project.self, from: JSONEncoder().encode(p))
        XCTAssertEqual(back.layers[0].cutout, p.layers[0].cutout)
    }
    func testReverseTrackerReturnsCompositionTimes() throws {
        let url = try movingSquareVideo()
        defer { try? FileManager.default.removeItem(at: url) }
        let normalBox = CGRect(x: 40.0 / 320, y: 95.0 / 240, width: 50.0 / 320, height: 50.0 / 240)
        let probe = MotionTracker.track(url: url, box: normalBox, start: 0, end: 1.8, fps: 15) { _ in }
        guard probe.count > 5 else { throw XCTSkip("Vision tracker unavailable for the known moving-square probe") }
        let lastBox = CGRect(x: 202.0 / 320, y: 95.0 / 240, width: 50.0 / 320, height: 50.0 / 240)
        let reversed = MotionTracker.track(url: url, box: lastBox, start: 5, end: 6.8, fps: 15, sourceTime: { 6.8 - $0 }) { _ in }
        XCTAssertGreaterThan(reversed.count, 5)
        XCTAssertEqual(reversed.first?.0 ?? 0, 5, accuracy: 0.001)
        XCTAssertGreaterThan((reversed.first?.1.x ?? 0) - (reversed.last?.1.x ?? 0), 0.3)
    }

}
