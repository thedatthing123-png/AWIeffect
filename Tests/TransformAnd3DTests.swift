import XCTest
import simd
@testable import AWIeffect

@MainActor
final class TransformAnd3DTests: XCTestCase {
    private func state(_ content: LayerContent = .shape(.rectangle)) -> EditorState {
        var p = Project.new(name: "t", width: 200, height: 200, fps: 30, duration: 2, background: .black)
        var l = p.makeLayer(name: "box", content: content, size: Vec2(160, 100))
        l.fill = Animated(.white)
        p.layers = [l]
        let s = EditorState(project: p, store: ProjectStore(root: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)))
        s.select(l.id)
        return s
    }
    private let fit = CGRect(x: 0, y: 0, width: 200, height: 200)

    func testEdgeHandleStretchesOneAxis() throws {
        let s = state()
        let h = CanvasHandles.handles(s.selectedLayer!, project: s.project, time: 0, fit: fit)!
        let right = h.edges[1]
        let d = try XCTUnwrap(s.beginCanvasDrag(at: right, comp: Vec2(right.x, right.y), fit: fit))
        s.updateCanvasDrag(d, comp: Vec2(right.x + 40, right.y))
        s.endCanvasDrag()
        let sc = s.selectedLayer!.transform.scale.value(at: 0)
        XCTAssertEqual(sc.x, 150, accuracy: 1)
        XCTAssertEqual(sc.y, 100, accuracy: 0.01, "edge stretch must not touch height")
    }

    func testLinkedVsStretchScaleTool() throws {
        let s = state()
        s.transformTool = .scale
        s.scaleLinked = true
        var d = try XCTUnwrap(s.beginCanvasDrag(at: CGPoint(x: 120, y: 100), comp: Vec2(120, 100), fit: fit))
        s.updateCanvasDrag(d, comp: Vec2(130, 100)); s.endCanvasDrag()
        var sc = s.selectedLayer!.transform.scale.value(at: 0)
        XCTAssertEqual(sc.x, sc.y, accuracy: 0.01, "linked scale stays uniform")
        XCTAssertGreaterThan(sc.x, 110)
        s.scaleLinked = false
        d = try XCTUnwrap(s.beginCanvasDrag(at: CGPoint(x: 125, y: 110), comp: Vec2(125, 110), fit: fit))
        s.updateCanvasDrag(d, comp: Vec2(125, 110)); s.updateCanvasDrag(d, comp: Vec2(140, 110)); s.endCanvasDrag()
        let before = sc
        sc = s.selectedLayer!.transform.scale.value(at: 0)
        XCTAssertGreaterThan(sc.x, before.x)
        XCTAssertEqual(sc.y, before.y, accuracy: 0.01, "stretch along x keeps y")
    }

    func testPivotMoveKeepsLayerInPlace() throws {
        let s = state()
        s.mutateLayer { $0.transform.rotation.set(30, at: 0) }
        let l0 = s.selectedLayer!
        let corner0 = Renderer.layerMatrix(l0, time: 0, renderScale: 1, includeEffects: false) * SIMD3(80, 50, 1)
        s.transformTool = .pivot
        let d = try XCTUnwrap(s.beginCanvasDrag(at: CGPoint(x: 100, y: 100), comp: Vec2(100, 100), fit: fit))
        s.updateCanvasDrag(d, comp: Vec2(120, 95)); s.endCanvasDrag()
        let l1 = s.selectedLayer!
        XCTAssertNotEqual(l1.transform.anchor.value(at: 0), l0.transform.anchor.value(at: 0), "anchor should move")
        let corner1 = Renderer.layerMatrix(l1, time: 0, renderScale: 1, includeEffects: false) * SIMD3(80, 50, 1)
        XCTAssertEqual(corner1.x, corner0.x, accuracy: 1.5)
        XCTAssertEqual(corner1.y, corner0.y, accuracy: 1.5)
    }

    func testRotateToolTurnsLayer() throws {
        let s = state()
        s.transformTool = .rotate
        let d = try XCTUnwrap(s.beginCanvasDrag(at: CGPoint(x: 130, y: 100), comp: Vec2(130, 100), fit: fit))
        s.updateCanvasDrag(d, comp: Vec2(100, 130)); s.endCanvasDrag()
        XCTAssertEqual(s.selectedLayer!.transform.rotation.value(at: 0), 90, accuracy: 0.5)
    }

    func testExtrusionRoundTripRestoresEditableShape() throws {
        let s = state(.shape(.star))
        s.mutateLayer { layer in
            layer.sides = Animated(7)
            layer.size.insertKeyframe(Keyframe(time: 0, value: Vec2(148, 144)))
            layer.size.insertKeyframe(Keyframe(time: 1, value: Vec2(50, 60)))
        }
        let source = try XCTUnwrap(s.selectedLayer)
        s.makeSelected3DObject()
        let model = try XCTUnwrap(s.selectedLayer)
        XCTAssertEqual(model.id, source.id)
        XCTAssertEqual(model.model3D?.shapePath?.vertices.count, 14)
        let decoded = try JSONDecoder().decode(Layer.self, from: JSONEncoder().encode(model))
        XCTAssertEqual(decoded.model3D?.sourceSize, source.size)
        XCTAssertEqual(decoded.model3D?.source2D, source.content)
        s.restoreExtrudedSource()
        XCTAssertEqual(s.selectedLayer, source)
        s.undo()
        XCTAssertEqual(s.selectedLayer?.content, .model)
    }

    func testLiveGroupAndNestedPrecompAvoidFullFrameExtrusion() throws {
        let s = state(.solid)
        let ownerID = try XCTUnwrap(s.selectedLayer?.id)
        let scene = Project.new(name: "Interior", width: 80, height: 80, fps: 30)
        s.mutate("Setup") { p in
            var child = p.makeLayer(name: "Card", content: .precomp(id: scene.id), size: Vec2(80, 80))
            child.groupID = ownerID
            p.layers[0].isGroup = true
            p.layers[0].transform.rotationY = Animated(15)
            p.layers.append(child)
            p.precomps = [scene]
        }
        let before = s.project.layers
        s.makeSelected3DObject()
        XCTAssertTrue(s.selectedLayer?.is3D == true)
        XCTAssertEqual(s.selectedLayer?.transform, before[0].transform)
        XCTAssertEqual(s.selectedLayer?.extrude.value(at: 0), 0)
        XCTAssertEqual(s.project.layers[1], before[1])
        s.undo()
        XCTAssertEqual(s.project.layers, before)
        s.select(before[1].id)
        s.makeSelected3DObject()
        XCTAssertEqual(s.selectedLayer?.content, .precomp(id: scene.id))
        XCTAssertTrue(s.selectedLayer?.is3D == true)
        XCTAssertEqual(s.selectedLayer?.extrude.value(at: 0), 0)
    }

    func testUnsafeConversionLeavesSourceAlone() throws {
        let s = state(.solid)
        s.mutate("Setup") { p in
            var nested = Project.new(name: "Loop", width: 100, height: 100, fps: 30)
            let loop = nested.makeLayer(name: "Self", content: .precomp(id: nested.id), size: Vec2(100, 100))
            nested.layers = [loop]
            p.precomps = [nested]
            p.layers[0].content = .precomp(id: nested.id)
        }
        let old = s.project.layers
        s.makeSelected3DObject()
        XCTAssertEqual(s.project.layers, old)
        XCTAssertNotNil(s.recoveryNotice)
        let shape = state(.shape(.rectangle))
        shape.mutateLayer { $0.transform.scale = Animated(Vec2(0, 100)) }
        shape.makeSelected3DObject()
        XCTAssertEqual(shape.selectedLayer?.content, .shape(.rectangle))
        XCTAssertNotNil(shape.recoveryNotice)
        var line = BezierPath(vertices: [PathVertex(point: .zero), PathVertex(point: Vec2(2, 2)), PathVertex(point: Vec2(3, 3))])
        XCTAssertFalse(Extrude3D.canExtrude([line]))
        line.vertices[2].point = Vec2(5, 0)
        XCTAssertTrue(Extrude3D.canExtrude([line]))
        line.closed = false
        XCTAssertFalse(Extrude3D.canExtrude([line]))
        XCTAssertEqual(Extrude3D.wallSliceCount(span: .infinity), 3)
        XCTAssertEqual(Extrude3D.wallSliceCount(span: .nan), 3)
        XCTAssertEqual(Extrude3D.wallSliceCount(span: .greatestFiniteMagnitude), 700)
    }

    func testExtrusionHonorsPathOperationsAndVisibleCopies() throws {
        let s = state()
        s.mutateLayer { l in
            var ops = ShapeOps()
            var repeatShape = RepeaterOp()
            repeatShape.copies = Animated(3)
            repeatShape.position = Animated(Vec2(200, 0))
            repeatShape.endOpacity = Animated(0)
            ops.repeater = repeatShape
            ops.offset = Animated(5)
            l.shapeOps = ops
        }
        s.makeSelected3DObject()
        let contours = try XCTUnwrap(s.selectedLayer?.model3D?.shapeContours)
        XCTAssertEqual(contours.count, 2)
        XCTAssertGreaterThan(contours[0].bounds.max.x, 80)
        XCTAssertEqual(contours[1].bounds.max.x - contours[0].bounds.max.x, 200, accuracy: 0.001)
        XCTAssertEqual(ShapeOpsMath.count(.nan, 1, 200), 1)
        XCTAssertEqual(ShapeOpsMath.count(.greatestFiniteMagnitude, 1, 200), 200)
    }

    func testStarOutlineHasAllPoints() {
        var p = Project.new(name: "t", width: 100, height: 100, fps: 30)
        var l = p.makeLayer(name: "s", content: .shape(.star), size: Vec2(80, 80))
        l.sides = Animated(5)
        let o = Extrude3D.outline(l, time: 0)
        XCTAssertEqual(o?.vertices.count, 10)
        _ = p
    }

    func testAlphaOutlineTracesCircle() throws {
        let r = UIGraphicsImageRenderer(size: CGSize(width: 100, height: 100), format: { let f = UIGraphicsImageRendererFormat(); f.scale = 1; f.opaque = false; return f }())
        let img = r.image { c in UIColor.white.setFill(); c.cgContext.fillEllipse(in: CGRect(x: 20, y: 30, width: 60, height: 40)) }
        let out = try XCTUnwrap(Extrude3D.alphaOutline(img.cgImage!))
        XCTAssertEqual(out.crop.width, 60, accuracy: 3)
        XCTAssertEqual(out.crop.height, 40, accuracy: 3)
        XCTAssertEqual(out.path.bounds.width, 60, accuracy: 4)
        XCTAssertFalse(out.path.contains(CGPoint(x: 29, y: 19)), "corner outside the ellipse")
        XCTAssertTrue(out.path.contains(.zero))
    }

    private func coverage(_ px: [UInt8]) -> Int { stride(from: 0, to: px.count, by: 4).filter { px[$0] > 20 || px[$0 + 1] > 20 || px[$0 + 2] > 20 }.count }

    func testShapeBecomesReal3DObject() throws {
        guard let r = Renderer.shared else { throw XCTSkip("SKIP-GPU") }
        let s = state(.shape(.star))
        s.mutateLayer { $0.size = Animated(Vec2(120, 120)) }
        s.makeSelected3DObject()
        let l = try XCTUnwrap(s.selectedLayer)
        XCTAssertEqual(l.content, .model)
        XCTAssertNotNil(l.model3D?.shapePath)
        let px = try XCTUnwrap(r.renderPixels(project: s.project, time: 0, mediaURL: { URL(fileURLWithPath: $0) })).rgba
        XCTAssertGreaterThan(coverage(px), 1500, "extruded star didn't render")
    }

    func testExtrudeThickensTurned3DLayer() throws {
        guard let r = Renderer.shared else { throw XCTSkip("SKIP-GPU") }
        let s = state(.solid)
        s.mutate("3d") { p in
            p.layers[0].is3D = true
            p.layers[0].transform.rotationY = Animated(70)
        }
        let flat = coverage(try XCTUnwrap(r.renderPixels(project: s.project, time: 0, mediaURL: { URL(fileURLWithPath: $0) })).rgba)
        s.mutate("ex") { $0.layers[0].extrude = Animated(80) }
        let thick = coverage(try XCTUnwrap(r.renderPixels(project: s.project, time: 0, mediaURL: { URL(fileURLWithPath: $0) })).rgba)
        XCTAssertGreaterThan(thick, flat + 500, "extrusion should add visible side walls (\(flat) -> \(thick))")
    }

    func testExtrudeDecodesFromOldProjects() throws {
        var p = Project.new(name: "o", width: 10, height: 10, fps: 30)
        p.layers = [p.makeLayer(name: "a", content: .solid, size: Vec2(5, 5))]
        let back = try JSONDecoder().decode(Project.self, from: JSONEncoder().encode(p))
        XCTAssertEqual(back.layers[0].extrude.staticValue, 0)
    }
}
