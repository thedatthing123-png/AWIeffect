import XCTest
@testable import AWIeffect

final class ContourMorphTests: XCTestCase {
    private var rectangle: BezierPath { .rectangle(size: Vec2(200, 40)) }

    private var openCurve: BezierPath {
        BezierPath(vertices: [
            PathVertex(point: .zero, inTangent: Vec2(-1, 2), outTangent: Vec2(0, 140)),
            PathVertex(point: Vec2(180, 30), inTangent: Vec2(-30, 85)),
            PathVertex(point: Vec2(280, 80), inTangent: Vec2(-80, 30), outTangent: Vec2(3, 4))
        ], closed: false)
    }

    private func largestDifference(_ a: BezierPath, _ b: BezierPath) -> Double {
        guard a.vertices.count == b.vertices.count && a.closed == b.closed else { return .infinity }
        var error = 0.0
        for (u, v) in zip(a.vertices, b.vertices) {
            for d in [u.point - v.point, u.inTangent - v.inTangent, u.outTangent - v.outTangent] {
                error = max(error, hypot(d.x, d.y))
            }
        }
        return error
    }

    func testEquivalentPathsKeepPointsAndHandlesAcrossInsertedKnotsSeamsAndReversals() throws {
        var worst = 0.0, count = 0
        for original in [rectangle, BezierPath.ellipse(size: Vec2(170, 110)), openCurve] {
            for segment in 0..<original.segmentCount {
                for t in [0.001, 0.017, 0.13, 0.27, 0.55, 0.81, 0.93, 0.999] {
                    var split = original
                    split.insertVertex(onSegment: segment, t: t)
                    for backwards in [false, true] {
                        for start in 0..<(original.closed ? split.vertices.count : 1) {
                            let b = split.reordered(start: start, backwards: backwards)
                            for pair in [[original, b], [b, original]] {
                                let matched = try ContourMorph.match(pair, align: true)
                                XCTAssertEqual(matched[0].vertices.count, split.vertices.count)
                                XCTAssertEqual(matched[0].vertices.first?.point, pair[0].vertices.first?.point)
                                worst = max(worst, largestDifference(matched[0], matched[1]))
                                count += 1
                            }
                        }
                    }
                }
            }
        }
        XCTAssertEqual(count, 1344)
        XCTAssertLessThan(worst, 0.000001)
    }

    func testShortSideSplitDoesNotBendAtMidpointOrChangeLegacyPlayback() throws {
        var b = rectangle
        b.insertVertex(onSegment: 1, t: 0.27)
        var path = Animated(rectangle)
        path.keyframes = [Keyframe(time: 0, value: rectangle), Keyframe(time: 1, value: b)]
        XCTAssertEqual(path.value(at: 0.49), rectangle)
        XCTAssertEqual(path.value(at: 0.5), b)
        try path.matchContoursByDistance(align: true)
        let mid = path.value(at: 0.5)
        for j in 0..<mid.segmentCount {
            for i in 0...100 {
                let q = try XCTUnwrap(mid.point(onSegment: j, t: Double(i) / 100))
                XCTAssertLessThan(min(abs(100 - abs(q.x)), abs(20 - abs(q.y))), 1e-6)
            }
        }
        let once = path
        try path.matchContoursByDistance(align: true)
        XCTAssertEqual(path, once)
    }

    func testUnionAcrossThreeKeysKeepsClosingCurveAndTimingAfterReopen() throws {
        let a = BezierPath.ellipse(size: Vec2(180, 120))
        var b = a, c = a
        b.insertVertex(onSegment: 3, t: 0.25)
        c.insertVertex(onSegment: 3, t: 0.68)
        var path = Animated(a)
        path.keyframes = [
            Keyframe(time: 0, value: a, interpolation: .bezier, easeOut: EaseHandle(x: 0.2, y: 0.9)),
            Keyframe(time: 1.0 / 120, value: b, interpolation: .hold),
            Keyframe(time: 1, value: c.reordered(start: 3, backwards: true))
        ]
        let original = path
        try path.matchContoursByDistance(align: true)
        for i in path.keyframes.indices {
            var metadata = path.keyframes[i]
            XCTAssertEqual(metadata.value.vertices.count, 6)
            XCTAssertLessThan(largestDifference(metadata.value, path.keyframes[0].value), 1e-6)
            metadata.value = original.keyframes[i].value
            XCTAssertEqual(metadata, original.keyframes[i])
        }
        XCTAssertEqual(path.staticValue, original.staticValue)
        let reopened = try JSONDecoder().decode(Animated<BezierPath>.self, from: JSONEncoder().encode(path))
        XCTAssertEqual(reopened, path)
        for time in [1, 0.5, 1.0 / 240, 0] {
            XCTAssertLessThan(largestDifference(reopened.value(at: time), path.keyframes[0].value), 1e-6)
        }
    }

    func testTranslatedScaledOpenPathKeepsItsEndpointsAndPredictableMidpoint() throws {
        var destination = openCurve
        destination.insertVertex(onSegment: 0, t: 0.31)
        let translation = Vec2(50, -80)
        for i in destination.vertices.indices {
            let v = destination.vertices[i]
            destination.vertices[i] = PathVertex(point: v.point * 2 + translation,
                                                  inTangent: v.inTangent * 2, outTangent: v.outTangent * 2)
        }
        let pair = try ContourMorph.match([openCurve, destination.reordered(start: 0, backwards: true)], align: true)
        XCTAssertEqual(pair[1], destination)
        let mid = BezierPath.lerp(pair[0], pair[1], 0.5)
        XCTAssertFalse(mid.closed)
        for i in pair[0].vertices.indices {
            let expected = pair[0].vertices[i].point * 1.5 + translation * 0.5
            XCTAssertEqual(mid.vertices[i].point.x, expected.x, accuracy: 1e-6)
            XCTAssertEqual(mid.vertices[i].point.y, expected.y, accuracy: 1e-6)
        }
    }

    func testManualOrderKeepsSelectedStartAndOpenDirection() throws {
        let b = rectangle.reordered(start: 2, backwards: true)
        let locked = try ContourMorph.match([rectangle, b], align: false)
        // Long and short edges alternate in opposite order. Both need an
        // extra pair of cuts to preserve those chosen starts and directions.
        XCTAssertEqual(locked.map { $0.vertices.count }, [6, 6])
        XCTAssertEqual(locked[0].vertices[0].point, rectangle.vertices[0].point)
        XCTAssertEqual(locked[1].vertices[0].point, b.vertices[0].point)
        XCTAssertEqual(locked[1].vertices[1].point, b.vertices[1].point)
        XCTAssertEqual(try ContourMorph.match(locked, align: false), locked)
        XCTAssertEqual(try ContourMorph.match([rectangle, b], align: true), [rectangle, rectangle])
        let reverse = openCurve.reordered(start: 0, backwards: true)
        var split = openCurve
        split.insertVertex(onSegment: 0, t: 0.45)
        let open = try ContourMorph.match([split, reverse], align: false)
        XCTAssertEqual(open[1].vertices.first?.point, reverse.vertices.first?.point)
        XCTAssertEqual(open[1].vertices.last?.point, reverse.vertices.last?.point)
        XCTAssertEqual(open[1].vertices.first?.inTangent, reverse.vertices.first?.inTangent)
        XCTAssertEqual(open[1].vertices.last?.outTangent, reverse.vertices.last?.outTangent)
    }

    func testInvalidTopologyCollapsedEdgesAndExcessiveUnionLeaveEveryKeyUntouched() throws {
        var collapsed = rectangle
        collapsed.vertices[1] = collapsed.vertices[0]
        func line(_ offset: Double) -> BezierPath {
            var v = [PathVertex(point: .zero)]
            for i in 1...260 { v.append(PathVertex(point: Vec2(Double(i) + offset, 0))) }
            v.append(PathVertex(point: Vec2(261, 0)))
            return BezierPath(vertices: v, closed: false)
        }
        for (a, b) in [(rectangle, openCurve), (rectangle, collapsed), (line(0), line(0.5))] {
            var path = Animated(a)
            path.keyframes = [Keyframe(time: 0, value: a), Keyframe(time: 1, value: b)]
            let original = path
            XCTAssertThrowsError(try path.matchContoursByDistance(align: true))
            XCTAssertEqual(path, original)
        }
    }

    @MainActor
    func testEditingOneContourIsUndoableAndLeavesTheHoleAndMergeAlone() throws {
        var p = Project.new(name: "Contour", width: 320, height: 180, fps: 60)
        var layer = p.makeLayer(name: "Badge", content: .shape(.path), size: Vec2(240, 140))
        var outer = ShapeComponent(), hole = ShapeComponent()
        hole.path = Animated(.ellipse(size: Vec2(22, 16)))
        var b = rectangle
        b.insertVertex(onSegment: 1, t: 0.27)
        outer.path = Animated(rectangle)
        outer.path.keyframes = [Keyframe(time: 0, value: rectangle), Keyframe(time: 1, value: b)]
        let ring = ShapeContent(name: "Outer", component: outer)
        let elements = [ShapeContent(name: "Hole", component: hole), ring, ShapeContent(name: "Subtract", merge: .subtract)]
        layer.shapeContents = elements
        p.layers = [layer]
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let state = EditorState(project: p, store: ProjectStore(root: folder))
        state.select(layer.id)
        var edited = outer.path
        try edited.matchContoursByDistance(align: true)
        state.editShapeContent(ring.id, "Map Shape Morph") { $0.component?.path = edited }
        let result = try XCTUnwrap(state.project.layers[0].shapeContents)
        XCTAssertEqual(result[0], elements[0])
        XCTAssertEqual(result[1].component?.path, edited)
        XCTAssertEqual(result[2], elements[2])
        state.undo()
        XCTAssertEqual(state.project.layers[0].shapeContents, elements)
    }
}
