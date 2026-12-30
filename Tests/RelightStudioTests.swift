import UIKit
import ImageIO
import XCTest
@testable import AWIeffect

final class RelightStudioTests: XCTestCase {
    private let width = 160
    private let height = 112

    func testEstimatedDepthDampsFlickerWithoutTrailingMovingEdges() {
        var sequence = RelightDepthSequence()
        var frame: [Float] = (0..<1024).map { Float($0 % 32) / 31 }
        frame[300] = 0.5
        frame[301] = 0.9
        XCTAssertTrue(sequence.normalize(&frame, width: 32))
        var energy: Float = 0
        var last = frame[300]
        for step in 0..<10 {
            frame[300] = step.isMultiple(of: 2) ? 0.51 : 0.49
            frame[301] = step.isMultiple(of: 2) ? 0.1 : 0.9
            let edge = frame[301]
            XCTAssertTrue(sequence.normalize(&frame, width: 32))
            XCTAssertEqual(frame[301], edge, accuracy: 0.0001)
            energy += abs(frame[300] - last)
            last = frame[300]
        }
        XCTAssertLessThan(energy, 0.10, "Unfiltered stationary-pixel energy is 0.19")
    }

    func testCroppedDepthVideoDoesNotPulseAsACombMovesOnePixel() {
        for width in [221, 442] {
            var sequence = RelightDepthSequence()
            for frame in 0..<6 {
                let stripe = frame % 2
                // The stationary ramp should survive even if the depth estimator
                // returns a narrow moving foreground strand every 13 columns.
                let row: [Float] = (0..<width).map { x in
                    let column = x % 13
                    return column == stripe ? 1 : Float(max(0, column - 1)) / 11
                }
                var depth = Array(repeating: row, count: 48).flatMap { $0 }
                XCTAssertTrue(sequence.normalize(&depth, width: width))
                XCTAssertEqual(depth[6], Float(5) / 11, accuracy: 0.0001)
                XCTAssertEqual(depth[1 - stripe], 0, accuracy: 0.0001)
                XCTAssertEqual(depth[stripe], 1, accuracy: 0.0001)
            }
        }
    }

    func testEstimatedDepthResetsOnCutAndRejectsInvalidSamples() {
        var sequence = RelightDepthSequence()
        var ramp: [Float] = (0..<1024).map { Float($0 % 32) / 31 }
        XCTAssertTrue(sequence.normalize(&ramp, width: 32))
        var shot = ramp.map { 100 + $0 * 5 }
        XCTAssertTrue(sequence.normalize(&shot, width: 32))
        XCTAssertEqual(shot[8], ramp[8], accuracy: 0.0001)
        XCTAssertEqual(shot[31], 1)
        var reverse = ramp.map { 105 - $0 * 5 }
        reverse[300] = 100 + (shot[300] + 0.01) * 5
        reverse[301] = .nan
        XCTAssertTrue(sequence.normalize(&reverse, width: 32))
        XCTAssertEqual(reverse[300], shot[300] + 0.01, accuracy: 0.0001,
                       "A same-range cut must also discard pixel history")
        XCTAssertEqual(reverse[301], 0)
        XCTAssertTrue(reverse.allSatisfy { $0.isFinite && (0...1).contains($0) })
        var invalid = [Float](repeating: .nan, count: 64)
        XCTAssertFalse(sequence.normalize(&invalid, width: 8))
    }

    @MainActor func testLocalLightRendersOnlyOnItsOwnerAndKeepsAnimationOnReopen() throws {
        guard let renderer = Renderer.shared else { throw XCTSkip("Metal unavailable") }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        var project = try fixture(in: root)
        var owner = project.layers[2]
        owner.transform.position = Animated(Vec2(85, 70))
        var spot = RelightLocalLight.starter(type: .spot, size: owner.size.staticValue, number: 1)
        spot.position.insertKeyframe(Keyframe(time: 0, value: Vec2(-55, -12)))
        spot.position.insertKeyframe(Keyframe(time: 1, value: Vec2(44, -12)))
        spot.target.insertKeyframe(Keyframe(time: 0, value: Vec2(-38, 4)))
        spot.target.insertKeyframe(Keyframe(time: 1, value: Vec2(32, 4)))
        owner.relight?.localLights = [spot]
        owner.relight?.sceneLights = false
        owner.relight?.edgeRefinement = 0.65
        owner.relight?.depthRange = 1.12
        owner.relight?.reliefSoftness = 0.4
        var neighbor = project.makeLayer(name: "Neighbor", content: .solid, size: Vec2(22, 22))
        neighbor.transform.position = Animated(Vec2(182, 70))
        neighbor.fill = Animated(RGBA(0.3, 0.6, 0.85))
        neighbor.is3D = true
        neighbor.receivesLightOverride = true
        project.layers = [neighbor, owner]
        let reopened = try JSONDecoder().decode(Project.self, from: JSONEncoder().encode(project))
        XCTAssertEqual(reopened.layers[1].relight?.localLights, [spot])
        var shifted = reopened.layers[1]
        var edit = AnimationTraversal(operation: .shift(2))
        shifted.traverseAnimations(&edit)
        XCTAssertEqual(shifted.relight?.localLights?.first?.target.keyframeTimes, [2, 3])
        let media: (String) -> URL = { root.appendingPathComponent($0) }
        func render(_ time: Double) throws -> [UInt8] {
            try XCTUnwrap(renderer.renderPixels(project: reopened, time: time, preserveAlpha: true, mediaURL: media)).rgba
        }
        let first = try render(0)
        let last = try render(1)
        let neighborPixel = (70 * 200 + 182) * 4
        XCTAssertGreaterThan(first[neighborPixel + 3], 245)
        XCTAssertEqual(Array(first[neighborPixel..<neighborPixel + 4]), Array(last[neighborPixel..<neighborPixel + 4]))
        let change = zip(first, last).reduce(0) { $0 + abs(Int($1.0) - Int($1.1)) }
        XCTAssertGreaterThan(change, 1500)
        XCTAssertTrue(stride(from: 3, to: first.count, by: 4).allSatisfy { first[$0] == last[$0] })
    }

    @MainActor func testEstimatedDepthCleanupReducesTerracesWithoutChangingCoverage() throws {
        guard let renderer = Renderer.shared else { throw XCTSkip("Metal unavailable") }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        var scene = try fixture(in: root)
        scene.layers[2].relight?.maps[.depth] = RelightMedia(file: "stepped.png", name: "Estimated Depth", isVideo: false)
        scene.layers[2].relight?.maps[.normal] = nil
        scene.layers[2].relight?.maps[.alpha] = nil
        scene.layers[2].relight?.preview = .depth
        func render(_ cleanup: Double) throws -> [UInt8] {
            scene.layers[2].relight?.depthCleanup = cleanup
            return try XCTUnwrap(renderer.renderPixels(project: scene, time: 0, preserveAlpha: true,
                                                        mediaURL: { root.appendingPathComponent($0) })).rgba
        }
        func ridgeEnergy(_ pixels: [UInt8]) -> Int {
            (30..<170).reduce(0) { sum, x in
                let i = (70 * 200 + x) * 4
                return sum + abs(Int(pixels[i - 4]) - 2 * Int(pixels[i]) + Int(pixels[i + 4]))
            }
        }
        let coarse = try render(0)
        let refined = try render(1)
        XCTAssertLessThan(ridgeEnergy(refined), ridgeEnergy(coarse))
        XCTAssertTrue(stride(from: 3, to: coarse.count, by: 4).allSatisfy { coarse[$0] == refined[$0] })
        scene.layers[2].relight?.preview = .normals
        let output = URL(fileURLWithPath: "/tmp/awi-authoring/relight-cleanup", isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        // Compare Surface Fit independently from the earlier cleanup pass.
        // The authored ramp rises one unit across its width. Its red normal
        // channel should be near 101 (at depth 25) instead of cycling every
        // nine pixels, and it must not be flattened all the way to 128.
        func record(_ name: String) throws {
            let frame = try XCTUnwrap(renderer.renderImage(project: scene, time: 0, maxDimension: 200,
                                                           mediaURL: { root.appendingPathComponent($0) }))
            try XCTUnwrap(frame.pngData()).write(to: output.appendingPathComponent(name+".png"))
        }
        for amount in [0.0, 1.0] {
            scene.layers[2].relight?.depthCleanup = amount
            try record("normals-\(Int(amount))")
        }
        var deviations = [Double]()
        for fit in [0.0, 0.72, 1.0] {
            scene.layers[2].relight?.formSmoothing = fit
            let pixels = try render(1)
            try record("surface-fit-\(Int((fit*100).rounded()))")
            let row = (40..<160).map { Double(pixels[(70*200+$0)*4]) }
            let mean = row.reduce(0,+)/Double(row.count)
            let variance = row.reduce(0.0) { $0 + ($1-mean)*($1-mean) } / Double(row.count)
            print("Surface Fit \(fit) mean \(mean) sigma \(sqrt(variance))")
            deviations.append(sqrt(variance))
            if fit > 0 {
                XCTAssertEqual(mean,102,accuracy: 7)
                XCTAssertLessThan(sqrt(variance),2.5)
            }
        }
        XCTAssertLessThan(deviations[2],deviations[0]*0.60)
        scene.layers[2].relight?.maps[.depth] = RelightMedia(file: "ledge.png",name: "Estimated Depth",isVideo: false)
        let sides = try render(1)
        try record("surface-fit-ledge")
        // Two opposing slopes separated by a true gap. Require the directions
        // near the lip as well as a strong depth step over only five pixels.
        XCTAssertLessThan(sides[(70*200+93)*4],121)
        XCTAssertGreaterThan(sides[(70*200+106)*4],134)
        scene.layers[2].relight?.preview = .depth
        let ledge = try render(1)
        XCTAssertGreaterThan(Int(ledge[(70*200+102)*4])-Int(ledge[(70*200+97)*4]),96)
        XCTAssertTrue(stride(from: 3,to: ledge.count,by: 4).allSatisfy { ledge[$0] == coarse[$0] })
    }

    @MainActor func testSurfaceFitInspectionAndLegacyDecoding() throws {
        let legacy = RelightSurface(formSmoothing: nil)
        let decoded = try JSONDecoder().decode(RelightSurface.self, from: JSONEncoder().encode(legacy))
        XCTAssertNil(decoded.formSmoothing)
        guard let renderer = Renderer.shared else { throw XCTSkip("Metal unavailable") }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        var scene = try fixture(in: root)
        scene.layers[2].relight?.maps[.normal] = nil
        scene.layers[2].relight?.maps[.depth] = RelightMedia(file: "stepped.png", name: "Estimated Depth", isVideo: false)
        func inspect(_ view: RelightPreview, _ amount: Double) throws -> [UInt8] {
            scene.layers[2].relight?.preview = view
            scene.layers[2].relight?.formSmoothing = amount
            return try XCTUnwrap(renderer.renderPixels(project: scene, time: 0, preserveAlpha: true,
                                                        mediaURL: { root.appendingPathComponent($0) })).rgba
        }
        XCTAssertEqual(try inspect(.rawDepth, 0), try inspect(.rawDepth, 1))
        let before = try inspect(.normals, 0)
        let after = try inspect(.normals, 1)
        XCTAssertFalse(before == after)
        XCTAssertTrue(stride(from: 3, to: after.count, by: 4).allSatisfy { before[$0] == after[$0] })
        let diffuse = try inspect(.diffuse, 1)
        let specular = try inspect(.specular, 1)
        XCTAssertFalse(diffuse == specular)
        XCTAssertTrue(stride(from: 3, to: after.count, by: 4).allSatisfy { diffuse[$0] == specular[$0] })
    }

    @MainActor func testRelightComparisonLeavesAuthoredProjectIntact() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let project = try fixture(in: directory.appendingPathComponent("source"))
        let editor = EditorState(project: project, store: ProjectStore(root: directory.appendingPathComponent("projects")))
        let layer = try XCTUnwrap(project.layers.last)
        editor.select(layer.id)
        editor.panel = .relight
        editor.relightComparisonLayer = layer.id
        let comparison = editor.projectComparingRelight(project)
        XCTAssertNil(comparison.layers.last?.activeRelight)
        XCTAssertNotNil(editor.project.layers.last?.activeRelight)
        editor.panel = .threeD
        XCTAssertEqual(editor.projectComparingRelight(project), project)
    }

    private func fixture(in folder: URL, comb: Bool = false) throws -> Project {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        func write(_ name: String, pixel: (Double, Double) -> SIMD3<Double>) throws {
            var data: [UInt8] = []
            data.reserveCapacity(width * height * 4)
            for y in 0..<height {
                for x in 0..<width {
                    let c = pixel((Double(x) + 0.5) / Double(width), (Double(y) + 0.5) / Double(height))
                    func byte(_ n: Double) -> UInt8 { UInt8((255 * min(1, max(0, n))).rounded()) }
                    data += [byte(c.x), byte(c.y), byte(c.z), 255]
                }
            }
            let provider = try XCTUnwrap(CGDataProvider(data: Data(data) as CFData))
            let image = try XCTUnwrap(CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                                             bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                             bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue), provider: provider,
                                             decode: nil, shouldInterpolate: false, intent: .defaultIntent))
            try XCTUnwrap(UIImage(cgImage: image).pngData()).write(to: folder.appendingPathComponent(name))
        }

        func field(_ x: Double, _ y: Double) -> Double {
            func dome(_ cx: Double, _ cy: Double, _ rx: Double, _ ry: Double) -> Double {
                let r = pow((x - cx) / rx, 2) + pow((y - cy) / ry, 2)
                return max(0, 1 - r)
            }
            let palm = dome(0.46, 0.60, 0.25, 0.31)
            let index = dome(0.64, 0.37, 0.09, 0.28)
            let middle = dome(0.51, 0.32, 0.09, 0.28)
            let ring = dome(0.375, 0.34, 0.085, 0.24)
            let thumb = dome(0.70, 0.62, 0.17, 0.10)
            return min(1, palm * 0.60 + index * 0.46 + middle * 0.55 + ring * 0.4 + thumb * 0.42)
        }

        try write("plate.png") { _, _ in SIMD3(0.68, 0.31, 0.20) }
        try write("base.png") { x, y in
            let crease = y > 0.45 && abs(y - (0.48 + (x - 0.47) * 0.6)) < 0.012
            return crease ? SIMD3(0.29, 0.10, 0.14) : SIMD3(0.75, 0.40, 0.27)
        }
        try write("alpha.png") { x, y in SIMD3(repeating: min(1, field(x, y) * 55)) }
        try write("depth.png") { x, y in SIMD3(repeating: field(x, y)) }
        try write("stepped.png") { x, _ in SIMD3(repeating: floor(x * 18) / 18) }
        try write("ledge.png") { x, _ in
            SIMD3(repeating: x < 0.5 ? 0.14 + 0.5*x : 0.94 - 0.5*(x-0.5))
        }
        if comb {
            // Eight narrow teeth, with a real slope across each visible surface.
            // Only the depth behind the transparent gaps changes between maps.
            func tooth(_ x: Double) -> Bool { (4..<16).contains(Int(x * Double(width)) % 20) }
            try write("comb-alpha.png") { x, _ in SIMD3(repeating: tooth(x) ? 1 : 0) }
            for (name, background) in [("comb-far.png", 0.0), ("comb-near.png", 1.0)] {
                try write(name) { x, y in
                    SIMD3(repeating: tooth(x) ? 0.25 + 0.32 * x + 0.16 * y : background)
                }
            }
        }
        try write("normal.png") { x, y in
            let d = 0.004
            let nx = (field(x - d, y) - field(x + d, y)) * 35
            let ny = (field(x, y + d) - field(x, y - d)) * 40
            let norm = sqrt(nx * nx + ny * ny + 1)
            return SIMD3(0.5 + nx / norm * 0.5, 0.5 + ny / norm * 0.5, 0.5 + 0.5 / norm)
        }

        var project = Project.new(name: "Relight pass review", width: 200, height: 140, fps: 30, duration: 1.6, background: RGBA(0, 0, 0, 0))
        var layer = project.makeLayer(name: "Relief", content: .image(fileName: "plate.png", pixelWidth: width, pixelHeight: height),
                                      size: Vec2(Double(width), Double(height)))
        var material = RelightSurface()
        for (pass, name) in [(RelightPass.baseColor, "base.png"), (.alpha, "alpha.png"), (.normal, "normal.png"), (.depth, "depth.png")] {
            material.maps[pass] = RelightMedia(file: name, name: name, isVideo: false)
        }
        material.depth = 25
        layer.relight = material
        var light = project.makeLayer(name: "Blue sweep", content: .light, size: Vec2(1, 1))
        light.light = LightOptions(type: .point, color: Animated(RGBA(0.42, 0.70, 1)), intensity: Animated(200))
        light.transform.positionZ = Animated(-48)
        light.transform.position.keyframes = [Keyframe(time: 0, value: Vec2(21, 51), interpolation: .bezier),
                                              Keyframe(time: 1.5, value: Vec2(180, 79))]
        var bounce = project.makeLayer(name: "Fill", content: .light, size: Vec2(1, 1))
        bounce.light = LightOptions(type: .ambient, color: Animated(RGBA(1, 0.85, 0.82)), intensity: Animated(27))
        project.layers = [light, bounce, layer]
        return project
    }

    @MainActor
    func testImportedReliefRespondsToTheSceneLightAndPreservesAlpha() async throws {
        guard let render = Renderer.shared else { throw XCTSkip("Metal unavailable") }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("relight-tests-\(UUID())", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        var project = try fixture(in: root)
        let media: (String) -> URL = { root.appendingPathComponent($0) }
        func pixels(_ project: Project, at time: Double) throws -> [UInt8] {
            try XCTUnwrap(render.renderPixels(project: project, time: time, preserveAlpha: true, mediaURL: media)).rgba
        }
        func difference(_ a: [UInt8], _ b: [UInt8]) -> Double {
            zip(a, b).reduce(0.0) { $0 + Double(abs(Int($1.0) - Int($1.1))) } / Double(a.count)
        }
        let early = try pixels(project, at: 0.25)
        let late = try pixels(project, at: 1.25)
        XCTAssertGreaterThan(difference(early, late), 1)
        XCTAssertEqual(early[(30 * 200 + 24) * 4 + 3], 0)
        XCTAssertGreaterThan(early[(85 * 200 + 95) * 4 + 3], 240)
        XCTAssertEqual(stride(from: 3, to: early.count, by: 4).filter { early[$0] != late[$0] }.count, 0)
        var withoutNormals = project
        withoutNormals.layers[2].relight?.maps[.normal] = nil
        XCTAssertGreaterThan(difference(early, try pixels(withoutNormals, at: 0.25)), 0.15)
        var withoutDepth = project
        withoutDepth.layers[2].relight?.depth = 0
        XCTAssertGreaterThan(difference(early, try pixels(withoutDepth, at: 0.25)), 0.10)

        let output = URL(fileURLWithPath: "/tmp/awi-authoring/relight-studio", isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        project.background = RGBA(0.16, 0.13, 0.18)
        for (i, time) in [0.12, 0.42, 0.78, 1.12, 1.45].enumerated() {
            let shot = try XCTUnwrap(render.renderImage(project: project, time: time, maxDimension: 200, mediaURL: media))
            try XCTUnwrap(shot.pngData()).write(to: output.appendingPathComponent("relight-\(i).png"))
        }
        let video = try await Exporter().export(project: project, settings: ExportSettings(format: .mp4), mediaURL: media) { _ in }
        defer { try? FileManager.default.removeItem(at: video) }
        try Data(contentsOf: video).write(to: output.appendingPathComponent("blue-light-sweep.mp4"), options: .atomic)
    }

    @MainActor func testGeneratedReliefAndInspectionUseTheMaskedSource() throws {
        guard let renderer = Renderer.shared else { throw XCTSkip("Metal unavailable") }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        var scene = try fixture(in: root)
        let ownAlpha = scene.layers[2].relight?.maps[.alpha]
        let base = scene.layers[2].relight?.maps[.baseColor]
        scene.layers[2].relight = RelightSurface(maps: [.alpha: try XCTUnwrap(ownAlpha), .baseColor: try XCTUnwrap(base)],
                                                generated: GeneratedRelief(), inkProtection: 80)
        let render: (Project) throws -> [UInt8] = { project in
            try XCTUnwrap(renderer.renderPixels(project: project, time: 0.25, preserveAlpha: true,
                                              mediaURL: { root.appendingPathComponent($0) })).rgba
        }
        let image = try render(scene)
        let editor = EditorState(project: scene, store: ProjectStore(root: root.appendingPathComponent("projects")))
        editor.select(scene.layers[2].id)
        editor.panel = .relight
        editor.relightPreview = .normals
        let normals = try render(editor.projectComparingRelight(scene))
        XCTAssertEqual(normals[(30 * 200 + 24) * 4 + 3], 0)
        let opaque = (85 * 200 + 95) * 4
        XCTAssertGreaterThan(normals[opaque + 3], 240)
        XCTAssertGreaterThan(normals[opaque + 2], normals[opaque])
        XCTAssertNotEqual(Array(normals[opaque..<(opaque + 3)]), Array(image[opaque..<(opaque + 3)]))
        XCTAssertNil(editor.project.layers[2].relight?.preview)
        let roundTrip = try JSONDecoder().decode(Project.self, from: JSONEncoder().encode(scene))
        XCTAssertEqual(roundTrip.layers[2].relight, scene.layers[2].relight)
    }

    @MainActor func testEstimatedNormalsIgnoreDepthBehindMatteTeethWithoutFlatteningTheirFaces() throws {
        guard let renderer = Renderer.shared else { throw XCTSkip("Metal unavailable") }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        var scene = try fixture(in: root, comb: true)
        var surface = try XCTUnwrap(scene.layers[2].relight)
        surface.maps[.alpha] = RelightMedia(file: "comb-alpha.png", name: "Matte", isVideo: false)
        surface.maps[.normal] = nil
        surface.depth = 45
        surface.depthCleanup = 0.72
        surface.reliefSoftness = 0.5
        surface.reliefShadows = false
        func render(_ map: String, preview: RelightPreview?, strength: Double) throws -> [UInt8] {
            surface.maps[.depth] = RelightMedia(file: map, name: "Depth", isVideo: false, estimatedDepth: true)
            surface.preview = preview
            surface.normalStrength = strength
            scene.layers[2].relight = surface
            return try XCTUnwrap(renderer.renderPixels(project: scene, time: 0, preserveAlpha: true,
                                                        mediaURL: { root.appendingPathComponent($0) })).rgba
        }
        let far = try render("comb-far.png", preview: .normals, strength: 180)
        let near = try render("comb-near.png", preview: .normals, strength: 180)
        let flat = try render("comb-far.png", preview: .normals, strength: 0)
        let litFar = try render("comb-far.png", preview: nil, strength: 180)
        let litNear = try render("comb-near.png", preview: nil, strength: 180)
        for result in [near, flat, litFar, litNear] {
            guard result.count == far.count else { return XCTFail("Relight changed the image dimensions") }
            for index in stride(from: 3, to: far.count, by: 4) where far[index] != result[index] {
                return XCTFail("Relight changed alpha at byte \(index)")
            }
        }
        var noise = 0, lightNoise = 0, relief = 0, count = 0
        for y in stride(from: 40, through: 100, by: 10) {
            for tooth in 0..<8 {
                let start = (y * scene.width + 20 + tooth * 20) * 4
                XCTAssertEqual(far[start + 3], 0)
                // Check both subpixel edge taps and interiors. The derivative
                // reaches 4.5 source pixels each way, across the gap.
                for x in 4..<16 {
                    let i = start + x * 4
                    XCTAssertGreaterThan(far[i + 3], 245)
                    for channel in i..<(i + 3) {
                        noise += abs(Int(far[channel]) - Int(near[channel]))
                        lightNoise += abs(Int(litFar[channel]) - Int(litNear[channel]))
                    }
                    relief += abs(Int(far[i]) - Int(flat[i]))
                    count += 1
                }
            }
        }
        XCTAssertLessThan(noise, count * 6, "Hidden depth must not emboss a matte comb in the normals preview")
        XCTAssertLessThan(lightNoise, count * 8, "The light must see the same protected slopes as the preview")
        XCTAssertGreaterThan(relief, count * 6, "A one-sided gradient should retain the visible X slope")
    }

    @MainActor func testEstimatedDepthChangesLightWrapAtSameLightPosition() throws {
        guard let render = Renderer.shared else { throw XCTSkip("Metal unavailable") }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        var project = try fixture(in: root)
        project.layers[2].relight?.maps[.normal] = nil
        project.layers[2].relight?.maps[.depth]?.estimatedDepth = true
        project.layers[2].relight?.depth = 45
        project.layers[2].relight?.reliefShadows = false
        project.layers[2].relight?.specular = 0
        let media: (String) -> URL = { root.appendingPathComponent($0) }
        let framed = try XCTUnwrap(render.renderPixels(project: project, time: 0.6, preserveAlpha: true, mediaURL: media)).rgba
        project.layers[2].relight?.normalStrength = 0
        let flat = try XCTUnwrap(render.renderPixels(project: project, time: 0.6, preserveAlpha: true, mediaURL: media)).rgba
        var changed = 0
        for pixel in stride(from: 0, to: framed.count, by: 4) {
            XCTAssertEqual(framed[pixel + 3], flat[pixel + 3])
            if framed[pixel + 3] > 240, abs(Int(framed[pixel + 2]) - Int(flat[pixel + 2])) >= 8 { changed += 1 }
        }
        XCTAssertGreaterThan(changed, 100)
    }

    func testBundledEstimatorWritesAnAlignedDepthImage() async throws {
        guard RelightDepthAuthoring.available else { throw XCTSkip("Depth model resource is missing in this local build") }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        _ = try fixture(in: directory)
        let depth = try await RelightDepthAuthoring.generate(source: directory.appendingPathComponent("normal.png"),
                                                             video: false) { _ in }
        defer { try? FileManager.default.removeItem(at: depth) }
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(depth as CFURL, nil))
        let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        XCTAssertEqual(image.bitsPerComponent, 16)
        XCTAssertGreaterThan(image.width, 64)
        XCTAssertGreaterThan(image.height, 64)
        XCTAssertEqual(Double(image.width) / Double(image.height), Double(width) / Double(height), accuracy: 0.025)
        let data = try XCTUnwrap(image.dataProvider?.data)
        let pixels = try XCTUnwrap(CFDataGetBytePtr(data))
        let count = CFDataGetLength(data)
        XCTAssertTrue((0..<count).contains { pixels[$0] != pixels[0] })
    }

    func testFiniteReachShowsCrossSectionAtReceiverDepth() {
        XCTAssertNil(LightReachGeometry.section(radius: 0, lightZ: -60, planeZ: 0))
        XCTAssertNil(LightReachGeometry.section(radius: 59, lightZ: -60, planeZ: 0))
        XCTAssertEqual(LightReachGeometry.section(radius: 100, lightZ: -60, planeZ: 0) ?? 0, 80, accuracy: 0.01)
    }

    func testLocalLightReachTracksScaleAndAnimatedFadeAfterReopening() throws {
        var project = Project.new(name: "Studio", width: 300, height: 200, fps: 30)
        let size = Vec2(100, 80)
        var layer = project.makeLayer(name: "Card", content: .image(fileName: "a.png", pixelWidth: 100, pixelHeight: 80), size: size)
        layer.is3D = true
        layer.transform.scale = Animated(Vec2(200, 50))
        layer.transform.rotationY = Animated(34)
        var spot = RelightLocalLight.starter(type: .spot, size: size, number: 1)
        spot.position = Animated(.zero)
        spot.elevation = Animated(60)
        spot.options.falloffProfile = .smooth
        spot.options.falloffRadius = Animated(50)
        spot.options.fadeDistance.insertKeyframe(Keyframe(time: 0, value: 5))
        spot.options.fadeDistance.insertKeyframe(Keyframe(time: 1, value: 50))
        var surface = RelightSurface()
        surface.generated = GeneratedRelief()
        surface.localLights = [spot]
        layer.relight = surface
        let saved = try JSONDecoder().decode(Layer.self, from: JSONEncoder().encode(layer))
        let light = try XCTUnwrap(saved.relight?.localLights?.first)
        XCTAssertTrue(RelightReach.outline(light, layer: saved, time: 0).isEmpty)
        let ring = RelightReach.outline(light, layer: saved, time: 1)
        XCTAssertEqual(ring.count, 37)
        XCTAssertEqual(try XCTUnwrap(ring.first).x, 40, accuracy: 0.0001)
        XCTAssertEqual(try XCTUnwrap(ring.dropFirst(9).first).y, 160, accuracy: 0.0001)
        let gpu = try XCTUnwrap(Renderer.relightLights(for: saved, scene: [], time: 1).first)
        XCTAssertEqual(gpu.profile.x, 1)
        XCTAssertEqual(gpu.profile.y, 50)
        XCTAssertEqual(gpu.falloff.x, 50)
        layer.transform.scale = Animated(Vec2(0, 100))
        XCTAssertTrue(RelightReach.outline(light, layer: layer, time: 1).isEmpty)
    }

    func testLightingStudioRoutesOnlySceneLightsAndPreservesBypassedPreference() throws {
        var project = Project.new(name: "Studio", width: 200, height: 200, fps: 30)
        let size = Vec2(100, 100)
        var layer = project.makeLayer(name: "Relief", content: .image(fileName: "a.png", pixelWidth: 100, pixelHeight: 100), size: size)
        layer.receivesLightOverride = false
        var local = RelightLocalLight.starter(type: .point, size: size, number: 1)
        local.options.falloffProfile = .inverseSquare
        local.options.falloffRadius = Animated(100)
        var surface = RelightSurface()
        surface.generated = GeneratedRelief()
        surface.localLights = [local]
        surface.localFill = 0
        layer.relight = surface
        var sun = project.makeLayer(name: "Sun", content: .light, size: Vec2(1, 1))
        sun.light = LightOptions(type: .parallel)
        project.layers = [sun, layer]
        let scene = Renderer.lightsGPU(project, time: 0)
        XCTAssertFalse(layer.receivesSceneLight)
        layer.receivesSceneLight = true
        let combined = Renderer.relightLights(for: layer, scene: scene, time: 0)
        XCTAssertEqual(combined.map { $0.posType.w }, [0, 2])
        XCTAssertEqual(try XCTUnwrap(combined.first).profile.x, 2)
        XCTAssertEqual(layer.receivesLightOverride, false)
        layer.receivesSceneLight = false
        XCTAssertEqual(Renderer.relightLights(for: layer, scene: scene, time: 0).map { $0.posType.w }, [0])
        layer.relight?.enabled = false
        layer.receivesSceneLight = true
        XCTAssertTrue(layer.receivesLight)
        layer.relight?.enabled = true
        XCTAssertFalse(layer.receivesSceneLight)
    }

    func testPointLightFiniteRadiusGoesDarkAndRecoversWithoutChangingAlpha() throws {
        guard let renderer = Renderer.shared else { throw XCTSkip("Metal unavailable") }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        var scene = try fixture(in: root)
        scene.layers.remove(at: 1)
        let pixel = (75 * 200 + 100) * 4
        func sample(_ radius: Double) throws -> [UInt8] {
            scene.layers[0].light?.falloffRadius = Animated(radius)
            let image = try XCTUnwrap(renderer.renderPixels(project: scene, time: 0.25, preserveAlpha: true,
                                                          mediaURL: { root.appendingPathComponent($0) }))
            return Array(image.rgba[pixel..<(pixel + 4)])
        }
        let unlimited = try sample(0)
        let outOfReach = try sample(12)
        let expanded = try sample(350)
        XCTAssertGreaterThan(Int(unlimited[0]) + Int(unlimited[1]) + Int(unlimited[2]), 20)
        XCTAssertEqual(Array(outOfReach.prefix(3)), [0, 0, 0])
        XCTAssertGreaterThan(Int(expanded[0]) + Int(expanded[1]) + Int(expanded[2]), 15)
        XCTAssertEqual(outOfReach[3], unlimited[3])
        XCTAssertEqual(try sample(0), unlimited)
        // The selected pixel is more than 48px from the source but well
        // inside a 350px core. The shader must keep the two radii distinct.
        scene.layers[0].light?.falloffProfile = .smooth
        scene.layers[0].light?.fadeDistance = Animated(5)
        XCTAssertEqual(try sample(12), outOfReach)
        XCTAssertEqual(try sample(350), unlimited)
        scene.layers[0].light?.fadeDistance = Animated(500)
        let soft = try sample(12)
        XCTAssertGreaterThan(Int(soft[0]) + Int(soft[1]) + Int(soft[2]), 10)
        XCTAssertEqual(soft[3], unlimited[3])
        scene.layers[0].light?.falloffProfile = .inverseSquare
        XCTAssertEqual(try sample(350), unlimited)
        let far = try sample(24)
        XCTAssertLessThan(Int(far[0]) + Int(far[1]) + Int(far[2]), Int(soft[0]) + Int(soft[1]) + Int(soft[2]))
        XCTAssertEqual(far[3], unlimited[3])
    }

    func testRelightMapsSurviveProjectCodingAndClipboardTransfer() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("relight-clipboard-\(UUID())", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let project = try fixture(in: root)
        let restored = try JSONDecoder().decode(Project.self, from: JSONEncoder().encode(project))
        XCTAssertEqual(project.layers[2].relight, restored.layers[2].relight)
        let original = restored.layers[2]
        let payload = try LayerClipboardFiles.snapshot(layers: [original], precomps: [], source: root)
        let destination = root.appendingPathComponent("pasted", isDirectory: true)
        let pasted = try XCTUnwrap(LayerClipboardFiles.imported(payload, destination: destination).layers.first)
        for pass in RelightPass.allCases {
            let old = try XCTUnwrap(original.relight?.maps[pass])
            let new = try XCTUnwrap(pasted.relight?.maps[pass])
            XCTAssertNotEqual(old.file, new.file)
            XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent(old.file)), try Data(contentsOf: destination.appendingPathComponent(new.file)))
        }
    }
}
