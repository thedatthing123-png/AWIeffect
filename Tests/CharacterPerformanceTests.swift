import XCTest
@testable import AWIeffect

/// A one-second native character performance. The head spring moves the two
/// hair locks and their clasp together, then each lock deforms in local space.
@MainActor final class CharacterPerformanceTests: XCTestCase {
    private func track<T: Interpolatable>(_ keys: [(Double, T)]) -> Animated<T> {
        var result = Animated(keys[0].1)
        result.keyframes = keys.map { Keyframe(time: $0.0, value: $0.1, interpolation: .linear) }
        return result
    }

    private func hairEffect() -> EffectInstance {
        var effect = EffectRegistry.puppet18.makeInstance()
        effect.params["localDeform"] = .toggle(true)
        for i in 0..<6 {
            let x = i < 3 ? -21.0 : 21.0
            let rest = Vec2(x, Double(i % 3 - 1) * 20)
            let drive = track([(0, rest), (0.375, rest + Vec2(i < 3 ? 9 : -6, 1)), (0.875, rest)])
            effect.params["pinR\(i)"] = .point(Animated(rest))
            effect.params["pinD\(i)"] = .point(i % 3 == 1 ? drive : Animated(rest))
            effect.params["pinF\(i)"] = .number(Animated(21))
        }
        effect.puppetGroups = [
            PuppetPinGroup(name: "Left", pins: [0, 1, 2], driver: 1, root: 0,
                           motion: FollowMotion(sway: 7, swayDirection: 0), origin: 0, weights: [2: 80]),
            PuppetPinGroup(name: "Right", pins: [3, 4, 5], driver: 4, root: 3,
                           motion: FollowMotion(sway: 5, swayDirection: 180), origin: 0, phase: 35)
        ]
        return effect
    }

    private func character() -> Project {
        var p = Project.new(name: "Salute", width: 192, height: 160, fps: 24, duration: 1)
        p.autoLength = false
        var locks = Project.new(name: "Hair artwork", width: 64, height: 56, fps: 24, duration: 1)
        for x in [11.0, 53.0] {
            var strand = locks.makeLayer(name: "Lock", content: .shape(.ellipse), size: Vec2(14, 54))
            strand.transform.position = Animated(Vec2(x, 28))
            strand.fill = Animated(RGBA(0.1, 0.8, 0.7))
            locks.layers.append(strand)
        }
        p.precomps = [locks]
        func piece(_ name: String, _ size: Vec2, _ position: Vec2, _ z: Double,
                   _ color: RGBA, _ parent: UUID? = nil, content: LayerContent = .solid) -> Layer {
            var layer = p.makeLayer(name: name, content: content, size: size)
            layer.is3D = true
            layer.parentID = parent
            layer.transform.position = Animated(position)
            layer.transform.positionZ = Animated(z)
            layer.fill = Animated(color)
            return layer
        }
        var body = piece("Coat", Vec2(68, 64), .zero, 0, RGBA(0, 0, 1))
        body.transform.position = track([(0, Vec2(88, 104)), (0.5, Vec2(96, 104)), (1, Vec2(104, 104))])
        var shoulder = ArtworkBone(name: "Shoulder", start: Vec2(-32, 0), end: Vec2(-16, 0))
        shoulder.rotation = track([(0, 90.0), (0.5, 0), (1, -40)])
        var elbow = ArtworkBone(name: "Elbow", start: shoulder.end, end: .zero, parentID: shoulder.id)
        elbow.rotation = track([(0, -30.0), (0.5, 0), (1, 70)])
        body.artworkRig = ArtworkRig(bones: [shoulder, elbow])
        var sleeve = piece("Sleeve", Vec2(16, 10), Vec2(-24, 0), -4, RGBA(0, 0.4, 1), body.id)
        sleeve.artworkRigBoneID = shoulder.id
        var arm = piece("Forearm", Vec2(16, 10), Vec2(-8, 0), -6, RGBA(0, 0.6, 1), body.id)
        arm.artworkRigBoneID = elbow.id
        let hand = piece("Glove", Vec2(16, 14), Vec2(8, 0), -4, RGBA(1, 0, 0), arm.id,
                         content: .shape(.ellipse))

        var head = piece("Head", Vec2(48, 48), Vec2(0, -51), -1, RGBA(1, 0.7, 0.4), body.id,
                         content: .shape(.ellipse))
        var crown = ArtworkBone(name: "Crown", start: Vec2(0, -20), end: Vec2(0, -10))
        crown.rotation = track([(0, 0.0), (0.375, 17), (0.875, -8)])
        var tail = ArtworkBone(name: "Hair", start: crown.end, end: Vec2(0, 24), parentID: crown.id)
        tail.follow = FollowMotion(frequency: 2, sway: 3)
        tail.followDriver = .parent
        head.artworkRig = ArtworkRig(bones: [crown, tail])
        var hair = piece("Locks", Vec2(64, 56), Vec2(0, 2), -3, .white, head.id, content: .precomp(id: locks.id))
        hair.artworkRigBoneID = tail.id
        hair.effects = [hairEffect()]
        var clasp = piece("Clasp", Vec2(9, 6), Vec2(21, -18), -5, RGBA(1, 1, 0), head.id)
        clasp.artworkRigBoneID = tail.id
        var eye = piece("Eye", Vec2(8, 9), .zero, -2, .black, head.id, content: .shape(.ellipse))
        eye.transform.position = track([(0, Vec2(-5, 0)), (0.75, Vec2(5, 0))])
        var lid = piece("Lid", Vec2(24, 12), .zero, -3, RGBA(1, 0.7, 0.4), head.id)
        lid.transform.opacity = track([(0, 0.0), (0.375, 0), (0.5, 100), (0.625, 0)])
        p.layers = [clasp, hair, lid, eye, head, hand, arm, sleeve, body]
        return p
    }

    private func layer(_ name: String, _ p: Project) throws -> Layer {
        try XCTUnwrap(p.layers.first { $0.name == name }, name)
    }

    private func bake(_ state: EditorState) throws {
        let head = try layer("Head", state.project)
        let hair = try layer("Locks", state.project)
        state.select(head.id)
        state.bakeBoneSpring(try XCTUnwrap(hair.artworkRigBoneID))
        state.select(hair.id)
        state.bakePuppetGroup(try XCTUnwrap(hair.effects.first?.puppetGroups?.first))
    }

    private func reopened(_ p: Project) throws -> Project {
        try JSONDecoder().decode(Project.self, from: JSONEncoder().encode(p))
    }

    func testLinkedWristAndPinnedClaspSurviveSelectiveBakesReverseScrubAndUndo() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let live = try reopened(character())
        let state = EditorState(project: live, store: ProjectStore(root: root))
        let effect = try XCTUnwrap(layer("Locks", live).effects.first)
        let rig = try XCTUnwrap(layer("Head", live).artworkRig)
        XCTAssertGreaterThan(abs(rig.authoredRotation(rig.bones[1], at: 0.5)), 1)
        try bake(state)
        let baked = try reopened(state.project)
        let fixed = try XCTUnwrap(layer("Locks", baked).effects.first)
        let bakedRig = try XCTUnwrap(layer("Head", baked).artworkRig)
        XCTAssertNil(bakedRig.bones[1].follow)
        XCTAssertEqual(bakedRig.bones[0], rig.bones[0])
        XCTAssertEqual(bakedRig.bones[1].rotation?.keyframes.count, 25)
        XCTAssertNil(fixed.puppetGroups?.first?.motion)
        XCTAssertEqual(fixed.puppetGroups?.last, effect.puppetGroups?.last)
        XCTAssertEqual(fixed.params["pinD1"], effect.params["pinD1"])
        XCTAssertEqual(baked.precomps, live.precomps)
        for name in ["Eye", "Lid", "Glove", "Forearm", "Sleeve", "Coat", "Clasp"] {
            XCTAssertEqual(try layer(name, baked), try layer(name, live), name)
        }

        let start = EffectRegistry.puppetPins(effect, 0.375)
        XCTAssertEqual(start.count, 6)
        guard start.count == 6 else { return }
        XCTAssertGreaterThan(abs(start[2].z - start[2].x), 0.1)
        XCTAssertGreaterThan(abs(start[5].z - start[5].x), 0.1)
        for frame in [0, 9, 12, 21, 18, 15, 12, 9, 3, 0] {
            let t = Double(frame) / 24
            let before = Renderer.resolveParenting(live, time: t)
            let after = Renderer.resolveParenting(baked, time: t)
            let livePins = EffectRegistry.puppetPins(effect, t)
            XCTAssertEqual(EffectRegistry.puppetPins(fixed, t), livePins)
            let gaze = try layer("Eye", after).transform.position.value(at: t)
            let bodyX = 88.0 + 16 * t
            let eyeX = bodyX - 5 + 10 * min(t / 0.75, 1)
            XCTAssertEqual(gaze.x, eyeX, accuracy: 0.001)
            let lid = try layer("Lid", after).transform.opacity.value(at: t)
            XCTAssertEqual(lid, frame == 12 ? 100 : 0, accuracy: 0.001)
            for root in [0, 3] {
                XCTAssertEqual(livePins[root].x, livePins[root].z)
                XCTAssertEqual(livePins[root].y, livePins[root].w)
            }
            let wrist = try layer("Glove", after).transform
            let angle = (90 - 180 * min(t, 0.5) - 80 * max(t - 0.5, 0)) * Double.pi / 180
            let bend = (-30 + 60 * min(t, 0.5) + 140 * max(t - 0.5, 0)) * Double.pi / 180
            let x = bodyX - 32 + 16 * (cos(angle) + cos(angle + bend))
            let y = 104 + 16 * (sin(angle) + sin(angle + bend))
            XCTAssertEqual(wrist.position.value(at: t).x, x, accuracy: 0.001)
            XCTAssertEqual(wrist.position.value(at: t).y, y, accuracy: 0.001)
            XCTAssertEqual(wrist.positionZ.value(at: t), -10, accuracy: 0.001)
            let hair = try layer("Locks", after).transform
            let oldHair = try layer("Locks", before).transform
            XCTAssertEqual(hair.rotation.value(at: t), oldHair.rotation.value(at: t), accuracy: 0.001)
            let turn = rig.authoredRotation(rig.bones[0], at: t) + rig.authoredRotation(rig.bones[1], at: t)
            XCTAssertEqual(hair.rotation.value(at: t), turn, accuracy: 0.001)
            let center = hair.position.value(at: t)
            XCTAssertEqual(center.x, oldHair.position.value(at: t).x, accuracy: 0.001)
            XCTAssertEqual(center.y, oldHair.position.value(at: t).y, accuracy: 0.001)
            let delta = try layer("Clasp", after).transform.position.value(at: t) - center
            let a = hair.rotation.value(at: t) * Double.pi / 180
            XCTAssertEqual(delta.x, 21 * cos(a) + 20 * sin(a), accuracy: 0.001)
            XCTAssertEqual(delta.y, 21 * sin(a) - 20 * cos(a), accuracy: 0.001)
        }
        state.undo()
        XCTAssertEqual(try layer("Locks", state.project).effects.first, effect)
        XCTAssertEqual(try layer("Head", state.project).artworkRig, bakedRig)
        state.undo()
        XCTAssertEqual(state.project.layers, live.layers)
    }

    func testPuppetMovesArtworkAndGloveCrossesCoatInLiveAndBakedPixels() throws {
        guard let gpu = Renderer.shared else { throw XCTSkip("SKIP-GPU: no Metal device available") }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let live = character()
        func pixels(_ p: Project, _ time: Double) throws -> [UInt8] {
            try XCTUnwrap(gpu.renderPixels(project: p, time: time, preserveAlpha: true,
                                           mediaURL: { root.appendingPathComponent($0) })).rgba
        }
        let opening = try pixels(live, 0)
        let moving = try pixels(live, 0.375)
        let salute = try pixels(live, 0.5)
        let chest = (104 * live.width + 96) * 4
        XCTAssertGreaterThan(opening[chest + 2], 200)
        XCTAssertLessThan(opening[chest], 30)
        XCTAssertGreaterThan(salute[chest], 200)
        XCTAssertLessThan(salute[chest + 2], 30)
        var rigid = live
        let hair = try XCTUnwrap(rigid.layers.firstIndex { $0.name == "Locks" })
        rigid.layers[hair].effects = []
        let plain = try pixels(rigid, 0.375)
        let changed = zip(plain, moving).filter { abs(Int($0.0) - Int($0.1)) > 12 }.count
        XCTAssertGreaterThan(changed, 30, "The local pins must visibly bend the linked hair artwork")
        let state = EditorState(project: live, store: ProjectStore(root: root))
        try bake(state)
        let restored = try reopened(state.project)
        for (t, expected) in [(0.5, salute), (0.375, moving), (0.0, opening)] {
            let result = try pixels(restored, t)
            XCTAssertTrue(result == expected, "Baked character differs from its live frame at \(t)")
        }
    }
}
