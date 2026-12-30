import XCTest
@testable import AWIeffect

/// Render checks for the Glow & Light remakes (Effects25 light engine): light adds with falloff,
/// keeps its hue instead of clipping to white, and only bright parts emit.
final class GlowLightRemakeTests: XCTestCase {
    private let size = 128

    private func renderer() throws -> Renderer {
        guard let r = Renderer.shared else { throw XCTSkip("SKIP-GPU") }
        return r
    }

    /// A colored square in the middle of a black frame with one effect on it.
    private func scene(_ id: String, color: RGBA, square: Double = 36, _ set: (inout EffectInstance) -> Void = { _ in }) throws -> Project {
        var p = Project.new(name: "light", width: size, height: size, fps: 30, duration: 2, background: .black)
        var l = p.makeLayer(name: "sq", content: .shape(.rectangle), size: Vec2(square, square))
        l.fill = Animated(color)
        l.transform.position = Animated(Vec2(Double(size) / 2, Double(size) / 2))
        var e = try XCTUnwrap(EffectRegistry.definition(id)).makeInstance()
        set(&e)
        l.effects = [e]
        p.layers = [l]
        return p
    }

    private func pixels(_ r: Renderer, _ p: Project, t: Double = 0.4) throws -> [UInt8] {
        try XCTUnwrap(r.renderPixels(project: p, time: t, mediaURL: { URL(fileURLWithPath: $0) })).rgba
    }

    private func px(_ buf: [UInt8], _ x: Int, _ y: Int) -> (r: Double, g: Double, b: Double) {
        let i = (y * size + x) * 4
        return (Double(buf[i]), Double(buf[i + 1]), Double(buf[i + 2]))
    }

    private func num(_ e: inout EffectInstance, _ k: String, _ v: Double) { e.params[k] = .number(Animated(v)) }

    func testFilteredGlowKeepsBlackInkDarkUnlessAlphaIsChosen() throws {
        let r = try renderer()
        func sample(_ emitter: Int, mix: Double = 100) throws -> [UInt8] {
            let p = try scene("awi.deepGlow", color: .black) { e in
                e.params["emitter"] = .choice(emitter)
                num(&e, "radius", 24)
                num(&e, "mix", mix)
                e.params["glowOnly"] = .toggle(true)
            }
            return try pixels(r, p)
        }
        let off = try sample(0)
        let silhouette = try sample(2)
        XCTAssertLessThan(px(off, 64, 64).r, 2)
        XCTAssertGreaterThan(px(silhouette, 64, 64).r, 60)
        XCTAssertGreaterThan(px(silhouette, 84, 64).r, px(silhouette, 112, 64).r)
        XCTAssertEqual(try sample(2, mix: 0), off)
    }

    func testBeamBlockerAttenuatesWithStableQuality() throws {
        let r = try renderer()
        func sample(_ mode: Int, strength: Double) throws -> Double {
            let p = try scene("awi10.volumetricBeam", color: .black, square: 128) { e in
                e.params["integrator"] = .choice(mode)
                e.params["blocker"] = .choice(3)
                num(&e, "occlusion", strength)
                num(&e, "dust", 0)
                num(&e, "length", 180)
            }
            return px(try pixels(r, p), 64, 65).r
        }
        let clear = try sample(1, strength: 0)
        let fast = try sample(1, strength: 1)
        let fine = try sample(2, strength: 1)
        XCTAssertGreaterThan(clear, fast + 10)
        XCTAssertEqual(fast, fine, accuracy: 2)
    }

    func testStandaloneBeamUsesSourceChannelsAndLinkedGuideCanBeOverridden() throws {
        let r = try renderer()
        for quality in [1,2] {
            var p = try scene("awi10.volumetricBeam",color: .black,square: 128) { e in
                e.params["integrator"] = .choice(quality)
                num(&e,"length",180)
            }
            let partial = px(try pixels(r,p),64,68).r
            p.layers[0].effects[0].params["occlusion"] = .number(Animated(0))
            let clear = px(try pixels(r,p),64,68).r
            XCTAssertGreaterThan(partial,12)
            XCTAssertGreaterThan(clear,partial+10)
            p.layers[0].effects[0].params["occlusion"] = .number(Animated(1))
            let blocked = px(try pixels(r,p),64,68).r
            XCTAssertLessThan(blocked,clear - 10)
            func read(_ channel: Int, _ project: Project) throws -> Double {
                var sample = project
                sample.layers[0].effects[0].params["blocker"] = .choice(channel)
                return px(try pixels(r,sample),64,68).r
            }
            XCTAssertEqual(try read(1,p),blocked,accuracy: 2)
            XCTAssertEqual(try read(2,p),clear,accuracy: 2)
            var guide = p.makeLayer(name: "Clear shaft",content: .solid,size: Vec2(18,24))
            guide.transform.position = Animated(Vec2(20,30))
            guide.isVisible = false
            p.layers.append(guide)
            p.layers[0].effects[0].text = ["layer":guide.id.uuidString]
            XCTAssertEqual(try read(0,p),clear,accuracy: 2)
            XCTAssertEqual(try read(3,p),blocked,accuracy: 2)
            p.layers.removeLast()
            XCTAssertEqual(try read(0,p),blocked,accuracy: 2)
        }
    }

    func testAnimatedHiddenBeamBlockerSurvivesReopenAndSeek() throws {
        let r = try renderer()
        var p = try scene("awi10.volumetricBeam", color: .black, square: 128) { e in
            num(&e,"occlusion",1)
            num(&e,"dust",0)
            num(&e,"length",180)
            e.params["blocker"] = .choice(0)
        }
        var slat = p.makeLayer(name: "Shutter", content: .solid, size: Vec2(28,24))
        slat.fill = Animated(.white)
        slat.isVisible = false
        slat.transform.position.keyframes = [Keyframe(time: 0,value: Vec2(64,30)),
                                             Keyframe(time: 1,value: Vec2(110,30))]
        p.layers[0].effects[0].text = ["layer":slat.id.uuidString]
        p.layers.append(slat)
        let occluded = try pixels(r,p,t: 0)
        let restored = try JSONDecoder().decode(Project.self,from: JSONEncoder().encode(p))
        let clear = try pixels(r,restored,t: 1)
        XCTAssertGreaterThan(px(clear,64,70).r,px(occluded,64,70).r+10)
        XCTAssertEqual(try pixels(r,restored,t: 0),occluded)
        p.layers[0].effects[0].params["blocker"] = .choice(1)
        let whitePasses = try pixels(r,p,t: 0)
        XCTAssertEqual(px(whitePasses,64,70).r,px(clear,64,70).r,accuracy: 2)
        p.layers[0].effects[0].params["blocker"] = .choice(2)
        let whiteBlocks = try pixels(r,p,t: 0)
        XCTAssertEqual(px(whiteBlocks,64,70).r,px(occluded,64,70).r,accuracy: 2)
        p.layers.removeLast()
        let removed = try pixels(r,p,t: 0)
        XCTAssertEqual(px(removed,64,70).r,px(clear,64,70).r,accuracy: 2)
    }

    func testGlowKeepsHueAndFallsOff() throws {
        let r = try renderer()
        let p = try scene("ae.glow", color: RGBA(1, 0.1, 0.05)) { e in
            num(&e, "threshold", 10); num(&e, "radius", 30); num(&e, "intensity", 4)
        }
        let out = try pixels(r, p)
        let mid = size / 2
        // Inside the square: even at high intensity the red stays red (no white sheet).
        let inside = px(out, mid, mid)
        XCTAssertGreaterThan(inside.r, 200)
        XCTAssertLessThan(inside.g, inside.r * 0.6, "glow clipped toward white instead of keeping its hue")
        // Outside: a red halo that falls off with distance.
        let near = px(out, mid + 22, mid), far = px(out, mid + 44, mid)
        XCTAssertGreaterThan(near.r, 20, "no halo next to the shape")
        XCTAssertGreaterThan(near.r, far.r, "halo has no falloff")
        XCTAssertGreaterThan(near.r, near.b * 1.5, "halo lost the source hue")
    }

    func testGlowThresholdOnlyEmitsFromBrightParts() throws {
        let r = try renderer()
        let dark = try pixels(r, try scene("ae.glow", color: RGBA(0.2, 0.2, 0.2)) { e in
            num(&e, "threshold", 60); num(&e, "radius", 30); num(&e, "intensity", 3)
        })
        let bright = try pixels(r, try scene("ae.glow", color: RGBA(1, 1, 1)) { e in
            num(&e, "threshold", 60); num(&e, "radius", 30); num(&e, "intensity", 3)
        })
        let mid = size / 2
        XCTAssertLessThan(px(dark, mid + 26, mid).r, 6, "a dark layer below the threshold must not glow")
        XCTAssertGreaterThan(px(bright, mid + 26, mid).r, 15, "a bright layer above the threshold must glow")
    }

    func testOuterGlowIsBrightestAtTheEdge() throws {
        let r = try renderer()
        let p = try scene("awi.outerGlow", color: RGBA(0.1, 0.1, 0.8)) { e in num(&e, "size", 40); num(&e, "intensity", 2) }
        let out = try pixels(r, p)
        let mid = size / 2
        let edge = px(out, mid + 21, mid), outer = px(out, mid + 40, mid)
        XCTAssertGreaterThan(edge.r + edge.g + edge.b, outer.r + outer.g + outer.b, "outer glow has no falloff")
        XCTAssertLessThan(edge.g, 250, "outer glow blew out to white")
    }

    func testStarStreaksRunAlongTheirRays() throws {
        let r = try renderer()
        // 4 points at 0° rotation: rays along the horizontal and vertical axes, not the diagonals.
        let p = try scene("awi8.starStreaks", color: RGBA(1, 1, 1), square: 8) { e in
            num(&e, "rotation", 0); num(&e, "length", 50); num(&e, "intensity", 4); num(&e, "threshold", 40)
        }
        let out = try pixels(r, p)
        let mid = size / 2
        let onRay = px(out, mid + 18, mid), offRay = px(out, mid + 13, mid + 13)
        XCTAssertGreaterThan(onRay.r, offRay.r + 5, "streak light is not concentrated along the rays")
    }

    func testLensFlareAddsLightWithoutWhiteSheet() throws {
        let r = try renderer()
        let base = try pixels(r, try scene("ae.lensFlare", color: RGBA(0.3, 0.3, 0.35)) { e in num(&e, "brightness", 0) })
        let out = try pixels(r, try scene("ae.lensFlare", color: RGBA(0.3, 0.3, 0.35)) { e in num(&e, "brightness", 200) })
        var diff = 0.0, sum = 0.0
        for i in stride(from: 0, to: out.count, by: 4) {
            diff += abs(Double(out[i]) - Double(base[i])); sum += Double(out[i])
        }
        let n = Double(out.count / 4)
        XCTAssertGreaterThan(diff / n, 1, "lens flare added no light")
        XCTAssertLessThan(sum / n, 200, "lens flare washed the frame out to white")
    }

    func testLightSweepMovesOverTime() throws {
        let r = try renderer()
        let p = try scene("awi10.lightSweep", color: RGBA(0.4, 0.3, 0.6), square: 100)
        let a = try pixels(r, p, t: 0.2), b = try pixels(r, p, t: 0.9)
        var d = 0.0
        for i in 0..<min(a.count, b.count) { d += abs(Double(a[i]) - Double(b[i])) }
        XCTAssertGreaterThan(d / Double(a.count), 0.3, "the sweep band does not travel")
        let mid = size / 2
        XCTAssertLessThan(px(a, mid, mid).g, 252, "sweep clipped to white")
    }

    func testSavedGlowWithoutNewControlsStillRenders() throws {
        let r = try renderer()
        // A project saved before the remake has no "falloff" / "burn" values: it must still glow, not go flat.
        let p = try scene("ae.glow", color: RGBA(1, 0.6, 0.1)) { e in
            e.params["falloff"] = nil; e.params["burn"] = nil
            num(&e, "threshold", 20); num(&e, "radius", 30); num(&e, "intensity", 2)
        }
        let out = try pixels(r, p)
        XCTAssertGreaterThan(px(out, size / 2 + 24, size / 2).r, 15)
    }
}
