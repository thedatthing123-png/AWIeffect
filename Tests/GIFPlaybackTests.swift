import XCTest
import UIKit
import ImageIO
import UniformTypeIdentifiers
@testable import AWIeffect

final class GIFPlaybackTests: XCTestCase {
    func testClockRepeatsUnequalHoldsAtBothSidesOfEverySeam() {
        let clock = GIFPlaybackClock(delays: [0.04, 0.12, 0.08])
        XCTAssertEqual(clock.duration, 0.24, accuracy: 1e-10)
        for loop in [-1000, -3, -1, 0, 1, 2000, 100000] {
            let t = Double(loop) * clock.duration
            for (offset, expected) in [(-0.001,2),(0.0,0),(0.0399,0),(0.04,1),(0.1599,1),(0.16,2),(0.24,0)] {
                XCTAssertEqual(clock.index(at: t + offset), expected)
            }
        }
        XCTAssertEqual(clock.index(at: .nan), 0)
        XCTAssertEqual(clock.index(at: .infinity), 0)
        XCTAssertEqual(GIFPlaybackClock(delays: [0, .nan, -2]).duration, 0.3, accuracy: 1e-8)
        XCTAssertEqual(GIFPlaybackClock(delays: [0.01]).index(at: 900), 0)
    }

    private func fixture() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".gif")
        let dest = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.gif.identifier as CFString, 2, nil))
        // A finite loop count in the file should never limit an extended layer.
        CGImageDestinationSetProperties(dest, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 1]] as CFDictionary)
        for (r, delay) in [(1.0, 0.1), (0.0, 0.2)] {
            let ctx = try XCTUnwrap(CGContext(data: nil, width: 64, height: 64, bitsPerComponent: 8,
                bytesPerRow: 256, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            ctx.setFillColor(red: CGFloat(r), green: 0, blue: CGFloat(1-r), alpha: 1)
            ctx.fill(CGRect(x: 0, y: 0, width: 64, height: 64))
            CGImageDestinationAddImage(dest, try XCTUnwrap(ctx.makeImage()),
                [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: delay]] as CFDictionary)
        }
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        return url
    }

    private func project(_ file: URL) -> Project {
        var p = Project.new(name: UUID().uuidString, width: 64, height: 64, fps: 20, duration: 10)
        p.layers = [p.makeLayer(name: "Loop", content: .image(fileName: file.lastPathComponent,
                  pixelWidth: 64, pixelHeight: 64), size: Vec2(64,64))]
        return p
    }

    func testFrameCacheReverseSeekNestedAndReload() throws {
        let url = try fixture()
        defer { try? FileManager.default.removeItem(at: url) }
        let renderer = try XCTUnwrap(Renderer.shared)
        let p = project(url)
        XCTAssertTrue(p.layers[0].isGIFImage)
        XCTAssertFalse(p.layers[0].hasAudio)
        func red(_ p: Project, _ t: Double) throws -> Int {
            let render = try XCTUnwrap(renderer.renderPixels(project: p, time: t, preserveAlpha: true, mediaURL: { _ in url }))
            return Int(render.rgba[(32 * 64 + 32) * 4])
        }
        XCTAssertGreaterThan(try red(p, 0.05), 220)
        XCTAssertLessThan(try red(p, 0.15), 30)
        XCTAssertGreaterThan(try red(p, 9.05), 220)
        XCTAssertLessThan(try red(p, 0.25), 30)
        let af = try XCTUnwrap(renderer.imageTexture(url: url, sourceTime: 0.05))
        XCTAssertTrue(af === renderer.imageTexture(url: url, sourceTime: 90.05))
        XCTAssertFalse(af === renderer.imageTexture(url: url, sourceTime: -0.05))
        var child = p
        child.layers[0].speed = 0.5
        child.layers[0].inPoint = 0.1
        var parent = project(url)
        parent.precomps = [child]
        parent.layers = [parent.makeLayer(name: "Child", content: .precomp(id: child.id), size: Vec2(64, 64))]
        XCTAssertTrue(PrecompRenderCache.signature(parent, library: [child]).hasPrefix("gif1-"))
        let reopened = try JSONDecoder().decode(Project.self, from: JSONEncoder().encode(parent))
        renderer.clearImageCache()
        XCTAssertGreaterThan(try red(reopened, 0.25), 220)
        XCTAssertLessThan(try red(reopened, 0.45), 30)
        XCTAssertGreaterThan(try red(reopened, 0.75), 220)
    }

    func testRealExportContainsRepeatedHolds() async throws {
        let url = try fixture()
        defer { try? FileManager.default.removeItem(at: url) }
        var settings = ExportSettings()
        settings.format = .gif
        settings.fps = 10
        settings.end = 0.9
        let movie = try await Exporter().export(project: project(url), settings: settings, mediaURL: { _ in url }) { _ in }
        defer { try? FileManager.default.removeItem(at: movie) }
        let gif = try XCTUnwrap(GIFPlaybackSource(url: movie))
        for i in 0..<9 {
            let index = gif.clock.index(at: (Double(i) + 0.5) / 10)
            let frame = try XCTUnwrap(gif.image(at: index))
            let pixel = CutoutBake.pixels(of: frame, width: 1, height: 1)
            XCTAssertEqual(pixel[0] > pixel[2], i % 3 == 0, "Exported sample \(i)")
        }
    }
}
