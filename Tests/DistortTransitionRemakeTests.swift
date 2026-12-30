import XCTest
import UIKit
@testable import AWIeffect

/// Render checks for the batch 28 Distort & Transitions remakes.
final class DistortTransitionRemakeTests: XCTestCase {
    private func renderer() throws -> Renderer {
        guard let r = Renderer.shared else { throw XCTSkip("SKIP-GPU: no Metal device available; effect tests not run") }
        return r
    }

    private func scene(_ effect: EffectInstance?) -> Project {
        var p = Project.new(name: "fx28", width: 160, height: 160, fps: 30, duration: 2, background: RGBA(0.08, 0.06, 0.12))
        var star = p.makeLayer(name: "star", content: .shape(.star), size: Vec2(110, 110))
        star.fill = Animated(RGBA(1, 0.95, 0.8))
        star.sides = Animated(5)
        var rect = p.makeLayer(name: "rect", content: .shape(.rectangle), size: Vec2(160, 160))
        rect.fill = Animated(RGBA(0.6, 0.2, 0.9))
        if let effect { star.effects = [effect] }
        p.layers = [star, rect]
        return p
    }

    private func instance(_ id: String, _ edit: (inout EffectInstance) -> Void = { _ in }) throws -> EffectInstance {
        var e = try XCTUnwrap(EffectRegistry.definition(id)).makeInstance()
        edit(&e)
        return e
    }

    private func num(_ e: inout EffectInstance, _ k: String, _ v: Double) { e.params[k] = .number(Animated(v)) }

    private func render(_ r: Renderer, _ p: Project, t: Double = 0.4) throws -> [UInt8] {
        try XCTUnwrap(r.renderPixels(project: p, time: t, mediaURL: { URL(fileURLWithPath: $0) })).rgba
    }

    private func diff(_ a: [UInt8], _ b: [UInt8]) -> Double {
        var s = 0.0
        for i in 0..<min(a.count, b.count) { s += Double(abs(Int(a[i]) - Int(b[i]))) }
        return s / Double(max(1, a.count))
    }

    func testLatticeClocksInterpolateStopAndSeekBackAcrossSamplingModes() throws {
        let r = try renderer()
        for (id, rate) in [("awi14.meshJitter","rate"), ("awi14.earthquake","frequency"), ("awi18.scanTear","speed")] {
            for aa in (rate == "speed" ? [0] : [0,1]) {
                var e = try instance(id)
                XCTAssertEqual(e.choice("timing"), 1)
                if rate != "speed" { e.params["aa"] = .choice(aa) }
                var speed = Animated(2.0)
                speed.keyframes = [Keyframe(time: 0, value: 2, interpolation: .hold),
                                   Keyframe(time: 0.6, value: 0)]
                e.params[rate] = .number(speed)
                let plate = scene(e)
                let start = try render(r, plate, t: 0.03)
                XCTAssertGreaterThan(diff(start,try render(r,plate,t: 0.24)),0.05,id)
                let stopped = try render(r,plate,t: 0.75)
                XCTAssertEqual(try render(r,plate,t: 1.42),stopped,id)
                XCTAssertEqual(try render(r,plate,t: 0.03),start,id)
                if rate != "speed" {
                    e.params["timing"] = .choice(2)
                    let held = scene(e)
                    XCTAssertEqual(try render(r,held,t: 0.03),try render(r,held,t: 0.24),id)
                }
            }
        }
    }

    func testElasticRecoveryHasFiniteSupportAndASelectableAxis() throws {
        let r = try renderer()
        var e = try instance("awi14.elasticBounce")
        num(&e,"hit",0.4)
        num(&e,"release",0.65)
        num(&e,"attack",150)
        let base = try render(r,scene(nil))
        for aa in [0,1] {
            e.params["aa"] = .choice(aa)
            num(&e,"axis",0)
            let plate = scene(e)
            XCTAssertEqual(try render(r,plate,t: 0.18),base)
            XCTAssertEqual(try render(r,plate,t: 1.10),base)
            let hit = try render(r,plate,t: 0.4)
            num(&e,"axis",90)
            XCTAssertGreaterThan(diff(hit,try render(r,scene(e),t: 0.4)),1.0)
        }
    }

    @MainActor func testElementalTransitionsReachCleanEndpointsAndAnimateDifferently() throws {
        let renderer = try renderer()
        var plate = scene(nil)
        plate.layers = [plate.layers[0]]
        plate.layers[0].size = Animated(Vec2(160, 160))
        plate.background = RGBA(0, 0, 0, 0)
        let media: (String) -> URL = { URL(fileURLWithPath: $0) }
        func pixels(_ p: Project) throws -> [UInt8] {
            try XCTUnwrap(renderer.renderPixels(project: p, time: 0.5, preserveAlpha: true, mediaURL: media)).rgba
        }
        let plain = try pixels(plate)
        let output = URL(fileURLWithPath: "/tmp/awi-authoring/elemental-effects", isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        var results: [[UInt8]] = []
        for id in ["awi.waterlineReveal", "awi.leafGustReveal"] {
            var project = plate
            var effect = try instance(id) { num(&$0, "progress", 0) }
            project.layers[0].effects = [effect]
            XCTAssertEqual(try pixels(project), plain)
            num(&effect, "progress", 51)
            project.layers[0].effects = [effect]
            let middle = try pixels(project)
            XCTAssertGreaterThan(diff(middle, plain), 1)
            results.append(middle)
            num(&effect, "progress", 100)
            project.layers[0].effects = [effect]
            let clear = try pixels(project)
            XCTAssertTrue(stride(from: 3, to: clear.count, by: 4).allSatisfy { clear[$0] == 0 })
            var animated = Animated(0.0)
            animated.keyframes = [Keyframe(time: 0, value: 0, interpolation: .linear), Keyframe(time: 1.5, value: 100)]
            effect.params["progress"] = .number(animated)
            project.layers[0].effects = [effect]
            project.background = RGBA(0.045, 0.075, 0.095)
            for (index, time) in [0.25, 0.60, 0.95, 1.30].enumerated() {
                let frame = try XCTUnwrap(renderer.renderImage(project: project, time: time, maxDimension: 160, mediaURL: media))
                try XCTUnwrap(frame.pngData()).write(to: output.appendingPathComponent("\(id)-\(index).png"))
            }
        }
        XCTAssertGreaterThan(diff(results[0], results[1]), 0.25)
        var backlit = plate
        var light = try instance("awi.volumetricBacklight")
        backlit.layers[0].effects = [light]
        let haze = try pixels(backlit)
        XCTAssertTrue(stride(from: 3, to: haze.count, by: 4).contains { plain[$0] == 0 && haze[$0] > 4 })
        let extended = try XCTUnwrap(renderer.renderImage(project: backlit, time: 0.5, maxDimension: 160, mediaURL: media))
        try XCTUnwrap(extended.pngData()).write(to: output.appendingPathComponent("backlight-extended.png"))
        light.params["extend"] = .toggle(false)
        backlit.layers[0].effects = [light]
        let confined = try pixels(backlit)
        XCTAssertTrue(stride(from: 3, to: haze.count, by: 4).allSatisfy { plain[$0] == confined[$0] })
        let image = try XCTUnwrap(renderer.renderImage(project: backlit, time: 0.5, maxDimension: 160, mediaURL: media))
        try XCTUnwrap(image.pngData()).write(to: output.appendingPathComponent("backlight-confined.png"))
    }

    @MainActor func testKeyedWavePhaseRepeatGlowAndScopedSmoothingSurviveRetiming() async throws {
        let r = try renderer()
        var repeatLine = EffectRegistry.repeatLine11.makeInstance()
        num(&repeatLine, "count", 3)
        num(&repeatLine, "spacing", 22)
        var glow = try instance("ae.glow")
        num(&glow, "intensity", 1.5)
        var wave = EffectRegistry.waveWarp.makeInstance()
        num(&wave, "speed", 0)
        num(&wave, "height", 24)
        num(&wave, "width", 47)
        var phase = Animated(0.0)
        phase.keyframes = [Keyframe(time: 0.25, value: 0, interpolation: .linear), Keyframe(time: 1, value: 120)]
        wave.params["phase"] = .number(phase)
        var shot = scene(nil)
        shot.layers[0].effects = [repeatLine, glow, wave]
        var movement = Animated(shot.layers[0].transform.position.staticValue)
        let center = movement.staticValue
        movement.keyframes = [Keyframe(time: 0, value: center), Keyframe(time: 1, value: center + Vec2(27, 0))]
        shot.layers[0].transform.position = movement
        shot.layers[0].motionBlur = true
        shot.motionBlurEnabled = true
        shot.shutterAngle = 240
        var adjust = shot.makeLayer(name: "Smooth Scene", content: .adjustment, size: Vec2(160, 160))
        adjust.smoothSceneStrength = 65
        shot.layers.insert(adjust, at: 0)
        var camera = shot.makeLayer(name: "Camera", content: .camera, size: Vec2(160, 160))
        camera.transform.position.keyframes = [Keyframe(time: 0, value: Vec2(80, 80)),
                                               Keyframe(time: 1.5, value: Vec2(90, 83))]
        var options = CameraOptions()
        options.affects2D = true
        camera.camera = options
        shot.layers.insert(camera, at: 0)
        let ordered = try render(r, shot, t: 0.55)
        var reordered = shot
        reordered.layers[2].effects = [wave, glow, repeatLine]
        XCTAssertGreaterThan(diff(ordered, try render(r, reordered, t: 0.55)), 0.3)
        var raw = scene(wave)
        XCTAssertGreaterThan(diff(try render(r, raw, t: 0.25), try render(r, raw, t: 1)), 0.5)
        var visit = AnimationTraversal(operation: .shift(0.25))
        raw.layers[0].traverseAnimations(&visit)
        XCTAssertEqual(raw.layers[0].effects[0].params["phase"]?.keyframeTimes, [0.5, 1.25])
        let output = URL(fileURLWithPath: "/tmp/awi-authoring/core-effects", isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let url = try await Exporter().export(project: shot, settings: ExportSettings(format: .mp4),
                                             mediaURL: { URL(fileURLWithPath: $0) }) { _ in }
        defer { try? FileManager.default.removeItem(at: url) }
        let data = try Data(contentsOf: url)
        XCTAssertGreaterThan(data.count, 1000)
        try data.write(to: output.appendingPathComponent("repeat-glow-warp.mp4"), options: .atomic)
    }

    func testLandmarkMorphAlignsBothFeaturesBeforeBlending() throws {
        let r = try renderer()
        var p = Project.new(name: "Alignment", width: 160, height: 100, fps: 60, duration: 2, background: .black)
        var first = p.makeLayer(name: "Left", content: .shape(.ellipse), size: Vec2(16, 16))
        first.fill = Animated(.white)
        first.transform.position = Animated(Vec2(52, 50))
        var second = first
        second.id = UUID()
        second.name = "Right"
        second.transform.position = Animated(Vec2(108, 50))
        second.isVisible = false
        var adjustment = p.makeLayer(name: "Join", content: .adjustment, size: Vec2(160, 100))
        var e = try instance(LandmarkMorph.id)
        e.text = ["layer": second.id.uuidString]
        e.params["pairs"] = .choice(0)
        e.params["from0"] = .point(Animated(Vec2(0.325, 0.5)))
        e.params["to0"] = .point(Animated(Vec2(0.675, 0.5)))
        var progress = Animated(0.0)
        progress.insertKeyframe(Keyframe(time: 0, value: 0))
        progress.insertKeyframe(Keyframe(time: 1, value: 100))
        e.params["progress"] = .number(progress)
        adjustment.effects = [e]
        p.layers = [adjustment, first, second]
        func peak(_ pixels: [UInt8], _ x: Int, _ y: Int = 50) -> Int {
            Int(pixels[(y * 160 + x) * 4])
        }
        let a = try render(r, p, t: 0)
        let b = try render(r, p, t: 1)
        XCTAssertGreaterThan(peak(a, 52), 240)
        XCTAssertLessThan(peak(a, 108), 10)
        XCTAssertGreaterThan(peak(b, 108), 240)
        XCTAssertLessThan(peak(b, 52), 10)
        let mid = try render(r, p, t: 0.5)
        XCTAssertGreaterThan(peak(mid, 80), 230)
        XCTAssertLessThan(peak(mid, 52), 16)
        XCTAssertLessThan(peak(mid, 108), 16)
        num(&p.layers[0].effects[0], "bend", 50)
        let arc = try render(r, p, t: 0.5)
        XCTAssertGreaterThan(peak(arc, 80, 64), 230)
        num(&p.layers[0].effects[0], "bend", 0)
        XCTAssertEqual(try render(r, p, t: 0.5), mid)
        p.layers.removeLast()
        XCTAssertEqual(try render(r, p, t: 0.5), a)
    }

    func testMorphPreviewUsesLiveLandmarksAndSurvivesReopen() throws {
        let r = try renderer()
        let def = try XCTUnwrap(EffectRegistry.definition(LandmarkMorph.id))
        var project = EffectThumbnails.previewProject(effect: EffectThumbnails.showcase(def))
        EffectThumbnails.animateReveal(&project, definition: def)
        let reopened = try JSONDecoder().decode(Project.self, from: JSONEncoder().encode(project))
        let start = try render(r, reopened, t: 0.1)
        let mid = try render(r, reopened, t: 0.64)
        let end = try render(r, reopened, t: 1.2)
        XCTAssertGreaterThan(diff(start, mid), 2)
        XCTAssertGreaterThan(diff(mid, end), 2)
        var loose = reopened
        num(&loose.layers[0].effects[0], "fit", 0)
        XCTAssertGreaterThan(diff(mid, try render(r, loose, t: 0.64)), 0.4)
        XCTAssertEqual(mid, try render(r, reopened, t: 0.64))
        var stationary = reopened
        for i in 0..<4 {
            let startPoint = stationary.layers[0].effects[0].params["from" + String(i)]
            stationary.layers[0].effects[0].params["to" + String(i)] = startPoint
        }
        let neutral = try render(r, stationary, t: 0.64)
        XCTAssertGreaterThan(diff(mid, neutral), 0.4)
        num(&stationary.layers[0].effects[0], "fit", 0)
        XCTAssertEqual(neutral, try render(r, stationary, t: 0.64))
        let folder = URL(fileURLWithPath: "/tmp/awi-authoring/morph", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for frame in 0...6 {
            let time = 0.1 + Double(frame) * 13 / 72
            let image = try XCTUnwrap(r.renderImage(project: reopened, time: time, maxDimension: 360,
                                                    mediaURL: { URL(fileURLWithPath: $0) }))
            try XCTUnwrap(image.pngData()).write(to: folder.appendingPathComponent("turn-\(frame).png"))
        }
    }

    func testMorphDestinationGuardsAndLocalLayerBounds() throws {
        let r = try renderer()
        var p = Project.new(name: "Local", width: 160, height: 100, fps: 60, duration: 2, background: .black)
        var first = p.makeLayer(name: "From", content: .solid, size: Vec2(120, 80))
        first.fill = Animated(RGBA(1, 0, 0))
        var second = p.makeLayer(name: "To", content: .solid, size: Vec2(120, 80))
        second.fill = Animated(RGBA(0, 1, 0))
        second.isVisible = false
        var e = try instance(LandmarkMorph.id)
        e.text = ["layer": second.id.uuidString]
        num(&e, "progress", 100)
        first.effects = [e]
        p.layers = [first, second]
        let b = try render(r, p)
        let center = (50 * 160 + 80) * 4
        XCTAssertGreaterThan(b[center + 1], 240)
        XCTAssertLessThan(b[center], 8)
        XCTAssertLessThan(b[4], 8)
        p.layers[1].outPoint = 0.3
        let original = try render(r, p)
        XCTAssertGreaterThan(original[center], 240)
        p.layers[1].outPoint = 2
        e.text = ["layer": first.id.uuidString]
        p.layers[1].effects = [e]
        XCTAssertNil(LandmarkMorph.destination(first.effects[0], source: first, project: p, time: 0.4))
        XCTAssertEqual(try render(r, p), original)
    }

    func testNewControlsDefaultToPreviousBehavior() throws {
        let td = try instance("ae.turbulentDisplace")
        XCTAssertEqual(td.choice("edge"), 0, "Turbulent Displace keeps Repeat Edge Pixels")
        XCTAssertEqual(td.choice("aa"), 0)
        XCTAssertEqual(try instance("ae.waveWarp").choice("edge"), 0, "Wave Warp keeps transparent edges")
        XCTAssertEqual(try instance("awi9.clockWipe").choice("ease"), 0, "transitions stay linear unless eased")
        XCTAssertEqual(try instance("ae.magnify").number("opacity", 0), 100)
    }

    func testStoppedWarpKeepsItsPhaseWhileHeightCanAnimate() throws {
        let r = try renderer()
        var effect = EffectRegistry.waveWarp.makeInstance()
        var speed = Animated(0.75)
        speed.keyframes = [
            Keyframe(time: 0, value: 0.75, interpolation: .hold),
            Keyframe(time: 1, value: 0)
        ]
        effect.params["speed"] = .number(speed)
        let p = scene(effect)
        let held = try render(r, p, t: 1.03)
        XCTAssertEqual(held, try render(r, p, t: 1.6))
        XCTAssertGreaterThan(diff(held, try render(r, p, t: 0.65)), 0.5)
        var height = Animated(10.0)
        height.keyframes = [Keyframe(time: 1, value: 10), Keyframe(time: 1.6, value: 25)]
        effect.params["height"] = .number(height)
        XCTAssertGreaterThan(diff(held, try render(r, scene(effect), t: 1.6)), 0.5)
    }

    func testTurbulenceAutomaticMotionIsOptional() throws {
        let r = try renderer()
        var effect = EffectRegistry.turbulentDisplace.makeInstance()
        let held = scene(effect)
        XCTAssertEqual(try render(r, held, t: 0.1), try render(r, held, t: 0.8))
        num(&effect, "evolutionSpeed", -0.75)
        let flowing = scene(effect)
        XCTAssertGreaterThan(diff(try render(r, flowing, t: 0.1), try render(r, flowing, t: 0.8)), 0.5)
    }

    func testTurbulentDisplaceTypesAllWarpDifferently() throws {
        let r = try renderer()
        let base = try render(r, scene(nil))
        var outs: [[UInt8]] = []
        for type in 0..<5 {
            let e = try instance("ae.turbulentDisplace") { e in
                e.params["dispType"] = .choice(type); num(&e, "amount", 40); num(&e, "size", 40)
            }
            let o = try render(r, scene(e))
            XCTAssertGreaterThan(diff(base, o), 0.5, "type \(type) should visibly warp")
            outs.append(o)
        }
        XCTAssertGreaterThan(diff(outs[0], outs[2]), 0.2, "Bulge differs from Turbulent")
        XCTAssertGreaterThan(diff(outs[2], outs[3]), 0.2, "Twist differs from Bulge")
    }

    func testTurbulentCycleEvolutionLoops() throws {
        let r = try renderer()
        func at(_ evo: Double) throws -> [UInt8] {
            try render(r, scene(try instance("ae.turbulentDisplace") { e in
                num(&e, "amount", 40); num(&e, "size", 40); e.params["cycle"] = .toggle(true); num(&e, "cycleLen", 1); num(&e, "evolution", evo)
            }))
        }
        let a = try at(0), b = try at(360), mid = try at(180)
        XCTAssertLessThan(diff(a, b), 0.6, "one full cycle returns to the start")
        XCTAssertGreaterThan(diff(a, mid), 0.3, "half a cycle looks different")
    }

    func testTransitionEasingShiftsProgress() throws {
        let r = try renderer()
        func wipe(_ ease: Int) throws -> [UInt8] {
            try render(r, scene(try instance("awi9.diagonalWipe") { e in num(&e, "completion", 30); e.params["ease"] = .choice(ease) }))
        }
        XCTAssertGreaterThan(diff(try wipe(0), try wipe(1)), 0.2, "Ease In lags behind linear at 30%")
    }

    func testPixelDissolveSoftnessFadesBlocks() throws {
        let r = try renderer()
        let hard = try render(r, scene(try instance("awi9.pixelDissolve") { e in num(&e, "completion", 50) }))
        let soft = try render(r, scene(try instance("awi9.pixelDissolve") { e in num(&e, "completion", 50); num(&e, "softness", 60) }))
        XCTAssertGreaterThan(diff(hard, soft), 0.5)
    }

    func testStripesWipeRendersPartialCoverage() throws {
        let r = try renderer()
        let base = try render(r, scene(nil))
        let o = try render(r, scene(try instance("awi9.stripesWipe") { e in num(&e, "completion", 50); num(&e, "feather", 0) }))
        XCTAssertGreaterThan(diff(base, o), 1.0)
    }

    func testMagnifyOpacityAndFeather() throws {
        let r = try renderer()
        let none = try render(r, scene(nil))
        let off = try render(r, scene(try instance("ae.magnify") { e in num(&e, "opacity", 0) }))
        XCTAssertLessThan(diff(none, off), 0.2, "0% opacity leaves the layer untouched")
        let hard = try render(r, scene(try instance("ae.magnify") { e in num(&e, "mag", 300); num(&e, "size", 50) }))
        let soft = try render(r, scene(try instance("ae.magnify") { e in num(&e, "mag", 300); num(&e, "size", 50); num(&e, "feather", 30) }))
        XCTAssertGreaterThan(diff(hard, soft), 0.05)
    }

    func testPolarAndRippleStillRender() throws {
        let r = try renderer()
        let base = try render(r, scene(nil))
        let polar = try render(r, scene(try instance("ae.polarCoordinates")))
        XCTAssertGreaterThan(diff(base, polar), 0.5)
        let ripple = try render(r, scene(try instance("ae.ripple") { e in e.params["conversion"] = .choice(0); num(&e, "height", 20) }))
        XCTAssertGreaterThan(diff(base, ripple), 0.2)
    }

    /// Batch 6 / 14 warps: Low + Default edges matches the original kernel; High antialiasing smooths it;
    /// Mirror edges fill the empty corners a skew leaves.
    func testWarpAntialiasingAndEdgeBehavior() throws {
        let r = try renderer()
        func twist(_ aa: Int) throws -> [UInt8] {
            try render(r, scene(try instance("awi14.twistColumns") { e in e.params["aa"] = .choice(aa) }))
        }
        var legacy = try instance("awi14.twistColumns")
        legacy.params["aa"] = nil; legacy.params["edge"] = nil
        XCTAssertLessThan(diff(try render(r, scene(legacy)), try twist(0)), 0.3, "Low antialiasing keeps the original look")
        XCTAssertGreaterThan(diff(try twist(0), try twist(2)), 0.05, "High antialiasing changes jagged column edges")

        let skewDefault = try render(r, scene(try instance("awi14.skew") { e in num(&e, "skewX", 40) }))
        let skewMirror = try render(r, scene(try instance("awi14.skew") { e in num(&e, "skewX", 40); e.params["edge"] = .choice(4) }))
        XCTAssertGreaterThan(diff(skewDefault, skewMirror), 0.1)
    }
}
