import XCTest
import UIKit
import Metal
import simd
@testable import AWIeffect

final class SpatialRepeaterTests: XCTestCase {
    private func cards() -> Project {
        var p = Project.new(name: "Fold", width: 200, height: 140, fps: 30, duration: 2,
                            background: RGBA(0, 0, 0, 0))
        var card = p.makeLayer(name: "Tile", content: .solid, size: Vec2(28, 24))
        card.is3D = true
        card.fill = Animated(RGBA(1, 0, 0))
        var r = SpatialRepeater()
        r.rows = 1
        r.pitchX = Animated(56)
        r.tiltY = Animated(0)
        card.spatialRepeater = r
        p.layers = [card]
        return p
    }

    private func pixels(_ project: Project, _ time: Double = 0) throws -> [UInt8] {
        guard let r = Renderer.shared else { throw XCTSkip("Metal unavailable") }
        return try XCTUnwrap(r.renderInspectorPixels(project: project, time: time, renderScale: 1,
                                                     mediaURL: { URL(fileURLWithPath: $0) })).rgba
    }

    func testFieldHingesAtRightEdgeAndMovesWithoutRandomHistory() {
        var array = SpatialRepeater()
        array.rows = 1
        array.tiltY = Animated(90)
        array.pivotX = Animated(100)
        array.depthStep = Animated(-20)
        array.pitchX = Animated(40)
        array.width = Animated(25)
        array.field.keyframes = [Keyframe(time: 0, value: 50), Keyframe(time: 1, value: 100)]
        func sample(_ t: Double) -> [simd_double4x4] { array.localTransforms(time: t, halfSize: Vec2(10, 8)) }
        let first = sample(0)
        let hinge = SIMD4<Double>(10, 0, 0, 1)
        XCTAssertLessThan(simd_length(first[1] * hinge - hinge), 1e-8)
        XCTAssertEqual(first[1][3].z, 10, accuracy: 1e-8)
        XCTAssertEqual(first[0][3].z, 20, accuracy: 1e-8)
        XCTAssertEqual(first[2][3].z, -20, accuracy: 1e-8)
        XCTAssertEqual(sample(1)[1][3].z, 0, accuracy: 1e-8)
        array.variation = Animated(55)
        let saved = sample(0.42)
        _ = sample(0.95)
        XCTAssertEqual(saved.map { $0[0] }, sample(0.42).map { $0[0] })
        array.seed += 1
        XCTAssertNotEqual(saved.map { $0[0] }, sample(0.42).map { $0[0] })
    }

    func testCurvedPathHasEvenArcSpacingAndThreeDimensionalTangents() {
        var array = SpatialRepeater()
        array.layout = .path
        array.columns = 7
        array.pitchX = Animated(12)
        array.depthStep = Animated(8)
        array.bend = Animated(30)
        array.tiltY = Animated(0)
        array.alignToPath = true
        let poses = array.localTransforms(time: 0, halfSize: Vec2(10, 8))
        XCTAssertEqual(poses.count, 7)
        XCTAssertLessThan(simd_length(poses[0][3] - SIMD4(-36, 30, -24, 1)), 1e-8)
        XCTAssertLessThan(simd_length(poses[6][3] - SIMD4(36, 30, 24, 1)), 1e-8)
        XCTAssertLessThan(simd_length(poses[3][3] - SIMD4(0, 0, 0, 1)), 1e-8)
        XCTAssertGreaterThan(poses[3][0].z, 0.5)
        XCTAssertLessThan(poses[0][0].y, 0)
        XCTAssertGreaterThan(poses[6][0].y, 0)
        let lengths = (1..<poses.count).map { simd_length(poses[$0][3] - poses[$0 - 1][3]) }
        XCTAssertLessThan((lengths.max() ?? 100) / (lengths.min() ?? 1), 1.04)
        array.columns = Int.max
        XCTAssertEqual(array.count, 25)
        array.layout = .grid
        array.rows = Int.max
        XCTAssertEqual(array.count, 25)
        array.columns = Int.min
        array.rows = Int.min
        array.field = Animated(.nan)
        XCTAssertEqual(array.count, 1)
        XCTAssertTrue(array.localTransforms(time: 0, halfSize: Vec2(12, 8))[0].determinant.isFinite)
    }

    @MainActor func testAddRemoveUndoAndLegacyDecodingLeaveOneEditableSource() throws {
        var p = cards()
        p.layers[0].spatialRepeater = nil
        p.layers[0].is3D = false
        let old = try JSONEncoder().encode(p)
        XCTAssertFalse(String(decoding: old, as: UTF8.self).contains("spatialRepeater"))
        let loaded = try JSONDecoder().decode(Project.self, from: old)
        XCTAssertNil(loaded.layers[0].spatialRepeater)
        let state = EditorState(project: loaded)
        let id = loaded.layers[0].id
        state.addSpatialRepeater(to: id)
        XCTAssertEqual(state.project.layers.count, 1)
        XCTAssertEqual(state.project.layers[0].spatialRepeater?.count, 9)
        XCTAssertTrue(state.project.layers[0].is3D)
        state.undo()
        XCTAssertEqual(state.project.layers, loaded.layers)
        state.redo()
        state.editSpatialRepeater(id, "Sweep") {
            $0.field.keyframes = [Keyframe(time: 0, value: 0), Keyframe(time: 1, value: 100)]
            $0.depthStep.keyframes = [Keyframe(time: 0.25, value: -60)]
        }
        let saved = try JSONDecoder().decode(Project.self, from: JSONEncoder().encode(state.project))
        XCTAssertEqual(saved.layers, state.project.layers)
        var card = saved.layers[0]
        var inspect = AnimationTraversal(operation: .inspect)
        card.traverseAnimations(&inspect)
        XCTAssertEqual(inspect.times.sorted(), [0, 0.25, 1])
        var shift = AnimationTraversal(operation: .shift(2))
        card.traverseAnimations(&shift)
        XCTAssertEqual(card.spatialRepeater?.field.keyframeTimes, [2, 3])
        XCTAssertEqual(card.spatialRepeater?.depthStep.keyframeTimes, [2.25])
        XCTAssertEqual(saved.layers[0].spatialRepeater?.field.keyframeTimes, [0, 1])
        state.removeSpatialRepeater(from: id)
        XCTAssertNil(state.project.layers[0].spatialRepeater)
        state.undo()
        XCTAssertEqual(state.project.layers, saved.layers)
    }

    func testTimelineBudgetAndEchoFallbackAreBoundedBeforeDrawing() throws {
        var p = cards()
        var source = p.layers[0]
        source.spatialRepeater?.columns = 5
        source.spatialRepeater?.rows = 5
        p.layers = (0..<6).map { i in
            var layer = source
            layer.id = UUID()
            layer.transform.positionZ = Animated(Double(i) * 15)
            return layer
        }
        let ids = SpatialDraw.sources(in: p.layers, time: 0)
        XCTAssertEqual(ids, Set(p.layers.prefix(4).map(\.id)))
        let camera = CameraState.defaultCamera(for: p)
        let order = Renderer.drawOrder(p.layers, camera: camera, time: 0)
        let slots = try XCTUnwrap(SpatialDraw.queue(order, sources: ids, camera: camera, time: 0, renderScale: 1))
        XCTAssertEqual(slots.count, 102)
        XCTAssertEqual(slots.filter(\.finalUse).count, 4)
        XCTAssertEqual(slots.filter { $0.pose == nil }.count, 2)
        XCTAssertTrue(slots.map(\.depth) == slots.map(\.depth).sorted(by: >))
        p.layers[0].isVisible = false
        p.layers[1].extrude = Animated(12)
        XCTAssertEqual(SpatialDraw.sources(in: p.layers, time: 0), Set(p.layers.suffix(4).map(\.id)))
        source.timeFX = LayerTimeFX(echoCount: 5)
        p.layers = [source]
        let expanded = Renderer.expandEchoes(p)
        XCTAssertEqual(expanded.layers.count, 6)
        XCTAssertTrue(SpatialDraw.sources(in: expanded.layers, time: 0).isEmpty)
        XCTAssertNotNil(expanded.layers[0].spatialRepeater)
    }

    func testSharedDensityTracksClosestCopyAndProvidedParentPoseIsPreserved() throws {
        var p = cards()
        p.layers[0].transform.anchor = Animated(Vec2(6, 2))
        p.layers[0].transform.sourceParentPose = SourceParentPose(CameraState.translation(SIMD3(50, 80, 0)))
        p.layers[0].spatialRepeater?.depthStep = Animated(80)
        let camera = CameraState.defaultCamera(for: p)
        let ids = SpatialDraw.sources(in: p.layers, time: 0)
        let slots = try XCTUnwrap(SpatialDraw.queue(p.layers, sources: ids, camera: camera, time: 0, renderScale: 1))
        XCTAssertEqual(slots.count, 3)
        let closest = camera.zoom / (camera.zoom - 80)
        for slot in slots { XCTAssertEqual(slot.density, closest, accuracy: 1e-8) }
        let center = SpatialDraw.placed(p.layers[0], pose: slots[1].pose)
        let point = Renderer.layerWorld(center, time: 0) * SIMD4<Double>(6, 2, 0, 1)
        XCTAssertLessThan(simd_length(point - SIMD4(50, 80, 0, 1)), 1e-8)
    }

    func testOneSharedPlateReachesTwentyFiveCardsWithoutPerCopyTextureAllocation() throws {
        guard let r = Renderer.shared else { throw XCTSkip("Metal unavailable") }
        func allocated(_ count: Int, outside: Bool = false) throws -> Int {
            var p = cards()
            if outside { p.layers[0].transform.position = Animated(Vec2(-2000, -2000)) }
            p.layers[0].spatialRepeater?.columns = count
            p.layers[0].spatialRepeater?.rows = count
            p.layers[0].spatialRepeater?.pitchX = Animated(34)
            p.layers[0].spatialRepeater?.pitchY = Animated(26)
            let pool = r.makePool()
            let target = try XCTUnwrap(r.makeCompTexture(width: p.width, height: p.height))
            let cb = try XCTUnwrap(r.queue.makeCommandBuffer())
            r.encodePreview(project: p, time: 0, renderScale: 1, into: target, commandBuffer: cb,
                            pool: pool, mediaURL: { URL(fileURLWithPath: $0) })
            cb.commit()
            cb.waitUntilCompleted()
            XCTAssertEqual(cb.status, .completed)
            XCTAssertFalse(pool.allocationFailed)
            return pool.allocatedThisFrame
        }
        let one = try allocated(1)
        XCTAssertGreaterThan(one, 0)
        XCTAssertEqual(try allocated(5), one)
        XCTAssertEqual(try allocated(5, outside: true), 0)
    }

    func testCardsInterleaveWithArtworkAndShareSourceColor() throws {
        var p = cards()
        let original = try pixels(p)
        for x in [44, 100, 156] { XCTAssertGreaterThan(original[(70 * 200 + x) * 4], 240) }
        XCTAssertEqual(original[(70 * 200 + 72) * 4], 0)
        p.layers[0].fill = Animated(RGBA(0, 0, 1))
        let edited = try pixels(p)
        for x in [44, 100, 156] { XCTAssertGreaterThan(edited[(70 * 200 + x) * 4 + 2], 240) }
        p.layers[0].spatialRepeater?.depthStep = Animated(80)
        var middle = p.makeLayer(name: "Green", content: .solid, size: Vec2(200, 140))
        middle.is3D = true
        middle.fill = Animated(RGBA(0, 1, 0))
        p.layers.insert(middle, at: 0)
        let covered = try pixels(p)
        // Perspective moves the left card to x=21 and the right one to x=143.
        XCTAssertGreaterThan(covered[(70 * 200 + 21) * 4 + 2], 240)
        XCTAssertGreaterThan(covered[(70 * 200 + 143) * 4 + 1], 240)
        p.layers[1].spatialRepeater?.depthStep = Animated(-80)
        let flipped = try pixels(p)
        XCTAssertGreaterThan(flipped[(70 * 200 + 179) * 4 + 2], 240)
        XCTAssertGreaterThan(flipped[(70 * 200 + 57) * 4 + 1], 240)
    }

    @MainActor func testLightingUsesEachPoseAndArraySurvivesOrbitAndExport() throws {
        guard let r = Renderer.shared else { throw XCTSkip("Metal unavailable") }
        var p = cards()
        p.layers[0].spatialRepeater?.tiltY = Animated(65)
        p.layers[0].spatialRepeater?.width = Animated(25)
        p.layers[0].spatialRepeater?.field.keyframes = [Keyframe(time: 0, value: 50), Keyframe(time: 1, value: 0)]
        var sun = p.makeLayer(name: "Sun", content: .light, size: Vec2(1, 1))
        sun.light = LightOptions(type: .parallel, color: Animated(.white), intensity: Animated(80))
        p.layers.append(sun)
        let initial = try pixels(p)
        let left = (70 * 200 + 44) * 4, center = (70 * 200 + 100) * 4
        XCTAssertGreaterThan(Int(initial[left]) - Int(initial[center]), 35)
        let later = try pixels(p, 1)
        XCTAssertGreaterThan(Int(later[center]) - Int(later[left]), 35)
        XCTAssertTrue(try pixels(p) == initial)
        let orbit = OrbitView.scene(p, orbit: OrbitCamera(yaw: 22, pitch: 9), time: 0)
        XCTAssertTrue(try pixels(orbit) != initial)
        let reopened = try JSONDecoder().decode(Project.self, from: JSONEncoder().encode(p))
        let media: (String) -> URL = { URL(fileURLWithPath: $0) }
        let url = try Exporter.renderFrame(project: reopened, time: 1, scale: 1, format: .pngAlpha, mediaURL: media)
        defer { try? FileManager.default.removeItem(at: url) }
        let inspector = try XCTUnwrap(r.renderInspectorImage(project: p, time: 1, renderScale: 1, mediaURL: media))
        XCTAssertEqual(try Data(contentsOf: url), try XCTUnwrap(inspector.pngData()))
    }
}
