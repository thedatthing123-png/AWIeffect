import UIKit
import XCTest
@testable import AWIeffect

final class CinematicEffectsTests: XCTestCase {
    private let transitions = ["awi.emberThorn", "awi.liquidLens", "awi.frameShear", "awi.shutterFold"]
    private let media: (String) -> URL = { URL(fileURLWithPath: $0) }

    private func plate(width: Int, height: Int) -> Project {
        let clear = RGBA(0, 0, 0, 0)
        var artwork = Project.new(name: "Screen Artwork", width: width, height: height, fps: 30, duration: 2, background: clear)
        let w = Double(width), h = Double(height)
        var moon = artwork.makeLayer(name: "Moon", content: .shape(.ellipse), size: Vec2(h * 0.43, h * 0.43))
        moon.fill = Animated(RGBA(0.98, 0.74, 0.38))
        moon.transform.position = Animated(Vec2(w * 0.57, h * 0.31))
        var roof = artwork.makeLayer(name: "Roof", content: .shape(.rectangle), size: Vec2(w * 1.04, h * 0.36))
        roof.fill = Animated(RGBA(0.055, 0.15, 0.21))
        roof.transform.rotation = Animated(-12)
        roof.transform.position = Animated(Vec2(w * 0.48, h * 0.78))
        var glass = artwork.makeLayer(name: "Glass", content: .shape(.rectangle), size: Vec2(w * 0.16, h * 0.37))
        glass.fill = Animated(RGBA(0.23, 0.58, 0.64))
        glass.transform.position = Animated(Vec2(w * 0.23, h * 0.69))
        var sky = artwork.makeLayer(name: "Sky", content: .solid, size: Vec2(w, h))
        sky.fill = Animated(RGBA(0.18, 0.32, 0.49))
        artwork.layers = [moon, glass, roof, sky]

        var project = Project.new(name: "Cinematic Effects", width: width, height: height, fps: 30, duration: 2, background: clear)
        project.precomps = [artwork]
        project.layers = [project.makeLayer(name: "Artwork", content: .precomp(id: artwork.id), size: Vec2(w, h))]
        return project
    }

    private func plainEffect(_ id: String) throws -> EffectInstance {
        try XCTUnwrap(EffectRegistry.definition(id)).makeInstance()
    }

    private func difference(_ a: [UInt8], _ b: [UInt8]) -> Double {
        zip(a, b).reduce(0) { $0 + Double(abs(Int($1.0) - Int($1.1))) } / Double(max(1, a.count))
    }

    @MainActor func testTransitionsHaveExactEndpointsAndDistinctAnimatedLooks() throws {
        let renderer = try XCTUnwrap(Renderer.shared)
        let folder = try reviewFolder()
        for (width, height) in [(384, 216), (144, 256)] {
            var project = plate(width: width, height: height)
            func pixels(_ t: Double) throws -> [UInt8] {
                try XCTUnwrap(renderer.renderPixels(project: project, time: t, preserveAlpha: true, mediaURL: media)).rgba
            }
            let source = try pixels(0)
            var middles: [[UInt8]] = []
            for id in transitions {
                var effect = try plainEffect(id)
                var progress = Animated(0.0)
                progress.keyframes = [Keyframe(time: 0, value: 0, interpolation: .linear),
                                      Keyframe(time: 1.5, value: 100, interpolation: .linear)]
                effect.params["progress"] = .number(progress)
                project.layers[0].effects = [effect]
                XCTAssertEqual(try pixels(0), source, id)
                let mid = try pixels(0.68)
                XCTAssertGreaterThan(difference(try pixels(0.37), mid), 2, id)
                for distinct in middles { XCTAssertGreaterThan(difference(mid, distinct), 2, id) }
                middles.append(mid)
                let end = try pixels(1.5)
                XCTAssertTrue(stride(from: 3, to: end.count, by: 4).allSatisfy { end[$0] == 0 }, id)
                if width > height {
                    var review = project
                    review.background = RGBA(0.08, 0.097, 0.14)
                    for (frame, t) in [0.32, 0.64, 0.92, 1.18].enumerated() {
                        try writeFrame(review, renderer, t, "\(id)-\(frame)", folder)
                    }
                }
            }
        }
    }

    @MainActor func testCRTShowsMediaAndChangesWithOrbitAndPower() throws {
        let renderer = try XCTUnwrap(Renderer.shared)
        let folder = try reviewFolder()
        var project = plate(width: 512, height: 288)
        var crt = try plainEffect("awi.deskCRT")
        XCTAssertEqual(EffectSection.of(try XCTUnwrap(EffectRegistry.definition(crt.typeID))), .threeD)
        var orbit = Animated(4.0)
        orbit.keyframes = [Keyframe(time: 0, value: -19, interpolation: .linear),
                           Keyframe(time: 1.5, value: 52, interpolation: .linear)]
        crt.params["orbit"] = .number(orbit)
        project.layers[0].effects = [crt]
        let initial = try XCTUnwrap(renderer.renderPixels(project: project, time: 0.05, preserveAlpha: true, mediaURL: media)).rgba
        let oblique = try XCTUnwrap(renderer.renderPixels(project: project, time: 1.45, preserveAlpha: true, mediaURL: media)).rgba
        XCTAssertGreaterThan(difference(initial, oblique), 3)
        for (frame, time) in [0.05, 0.55, 1.05, 1.45].enumerated() {
            try writeFrame(project, renderer, time, "crt-\(frame)", folder)
        }
        crt.params["power"] = .number(Animated(0))
        project.layers[0].effects = [crt]
        let dark = try XCTUnwrap(renderer.renderPixels(project: project, time: 0.05, preserveAlpha: true, mediaURL: media)).rgba
        XCTAssertGreaterThan(difference(initial, dark), 2)
        crt.params["backdrop"] = .choice(1)
        project.layers[0].effects = [crt]
        let alpha = try XCTUnwrap(renderer.renderPixels(project: project, time: 0.05, preserveAlpha: true, mediaURL: media)).rgba
        XCTAssertEqual(alpha[3], 0)
        XCTAssertEqual(alpha[(144 * 512 + 256) * 4 + 3], 255)
    }

    @MainActor func testExportAnimatedEffectSequence() async throws {
        let folder = try reviewFolder()
        var project = plate(width: 384, height: 216)
        let template = try XCTUnwrap(project.layers.first)
        let ids = transitions + ["awi.deskCRT"]
        let length = 1.0
        project.duration = length * Double(ids.count)
        project.background = RGBA(0.095, 0.11, 0.15)
        let underlay = project.makeLayer(name: "Underlay", content: .solid, size: Vec2(384, 216))
        project.layers = try ids.enumerated().map { index, id in
            let start = Double(index) * length
            var layer = template
            layer.id = UUID()
            layer.name = id
            layer.inPoint = start
            layer.outPoint = start + length
            var effect = try plainEffect(id)
            let camera = id == "awi.deskCRT"
            var animation = Animated(0.0)
            animation.keyframes = [Keyframe(time: start, value: camera ? -13 : 0, interpolation: .linear),
                                   Keyframe(time: start + length - 1.0 / 30, value: camera ? 47 : 100, interpolation: .linear)]
            effect.params[camera ? "orbit" : "progress"] = .number(animation)
            layer.effects = [effect]
            return layer
        }
        var base = underlay
        base.fill = Animated(RGBA(0.095, 0.11, 0.15))
        project.layers.append(base)
        let file = try await Exporter().export(project: project, settings: ExportSettings(format: .mp4), mediaURL: media) { _ in }
        defer { try? FileManager.default.removeItem(at: file) }
        let data = try Data(contentsOf: file)
        XCTAssertGreaterThan(data.count, 8000)
        try data.write(to: folder.appendingPathComponent("cinematic-effects.mp4"), options: .atomic)
    }

    private func reviewFolder() throws -> URL {
        let folder = URL(fileURLWithPath: "/tmp/awi-authoring/cinematic-effects", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    @MainActor private func writeFrame(_ project: Project, _ renderer: Renderer, _ time: Double,
                                       _ name: String, _ folder: URL) throws {
        let image = try XCTUnwrap(renderer.renderImage(project: project, time: time, maxDimension: Double(project.width), mediaURL: media))
        try XCTUnwrap(image.pngData()).write(to: folder.appendingPathComponent(name + ".png"))
    }
}
