import XCTest
import UIKit
import AVFoundation
@testable import AWIeffect

/// Offline authoring exercises. Each XCTest activity actually executes its
/// stated edit with native AWI functions. No network, model call or taste score.
/// Asset runs import a real lossless plate into an isolated project. Empty runs
/// check the unavailable-source path and build editable replacements instead.
@MainActor final class CatBriefPracticeTests: XCTestCase {
    private typealias Row = [String: Any]

    private struct Brief {
        let variant: Int
        let original: Project
        let store: ProjectStore
        let media: Layer?
        let pixels: [UInt8]?
        var supplied: Bool { media != nil }
        var accent: String { supplied ? "#185588" : "#A44421" }
        var mark: Row {
            if let media { return ["id": "mark", "kind": "media", "source": media.id.uuidString] }
            return ["id": "mark", "kind": "rectangle", "corner": 4, "color": accent, "size": [32, 24]]
        }
    }

    /// The supplied plate contains opaque color, two disconnected features,
    /// a continuous stroke with one missing pixel, and a white background.
    private func plate() throws -> Data {
        let format = UIGraphicsImageRendererFormat()
        format.opaque = true
        format.scale = 1
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 32, height: 24), format: format)
        return renderer.pngData { context in
            UIColor.white.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 32, height: 24))
            UIColor(red: 24 / 255.0, green: 85 / 255.0, blue: 136 / 255.0, alpha: 1).setFill()
            context.fill(CGRect(x: 3, y: 3, width: 6, height: 4))
            context.fill(CGRect(x: 23, y: 3, width: 6, height: 4))
            UIColor.black.setFill()
            context.fill(CGRect(x: 1, y: 16, width: 15, height: 1))
            context.fill(CGRect(x: 17, y: 16, width: 14, height: 1))
        }
    }

    private func exercise(_ requests: [String], _ build: (Brief) throws -> Project) throws {
        XCTAssertEqual(requests.count, 4)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ProjectStore(root: root)
        let artwork = try plate()
        var completed = 0
        for (variant, request) in requests.enumerated() {
            for supplied in [false, true] {
                let name = "\(request) · \(supplied ? "with plate" : "no asset")"
                try XCTContext.runActivity(named: name) { _ in
                    var p = Project.new(name: request, width: 320, height: 180, fps: 30, duration: 4)
                    var guide = p.makeLayer(name: "Hand edit", content: .shape(.ellipse), size: Vec2(6, 6))
                    guide.isLocked = true
                    guide.transform.position = Animated(Vec2(17, 21))
                    guide.transform.rotation.insertKeyframe(Keyframe(time: 0.75, value: 17))
                    p.layers = [guide]
                    var source: Layer?
                    var pixels: [UInt8]?
                    if supplied {
                        let file = try store.importMedia(data: artwork, ext: "png", into: p.id)
                        let url = store.mediaURL(file, projectID: p.id)
                        let image = try XCTUnwrap(UIImage(contentsOfFile: url.path)?.cgImage)
                        XCTAssertEqual(image.width, 32)
                        XCTAssertEqual(image.height, 24)
                        pixels = CutoutBake.pixels(of: image, width: 32, height: 24)
                        var layer = p.makeLayer(name: "Source", content: .image(fileName: file, pixelWidth: 32, pixelHeight: 24),
                                                size: Vec2(32, 24))
                        layer.isVisible = false
                        p.layers.append(layer)
                        source = layer
                    } else {
                        let bad: [Row] = [["id": "preview", "kind": "solid"],
                                          ["id": "missing", "kind": "media", "source": UUID().uuidString]]
                        XCTAssertThrowsError(try SceneRecipe.prepare(["layers": bad], in: p))
                        XCTAssertEqual(p.layers, [guide], "A failed batch leaked its first layer")
                    }
                    let brief = Brief(variant: variant, original: p, store: store, media: source, pixels: pixels)
                    let result = try build(brief)
                    XCTAssertEqual(result.id, p.id)
                    XCTAssertGreaterThan(result.layers.count, p.layers.count)
                    XCTAssertEqual(Set(result.layers.map(\.id)).count, result.layers.count)
                    let saved = try JSONEncoder().encode(result)
                    let restored = try JSONDecoder().decode(Project.self, from: saved)
                    XCTAssertEqual(restored.layers.map(\.id), result.layers.map(\.id))
                    for original in p.layers {
                        XCTAssertEqual(restored.layers.first(where: { $0.id == original.id }), original,
                                       "An unrelated hand edit or the supplied source changed")
                    }
                    if let file = source?.mediaFile {
                        XCTAssertEqual(try Data(contentsOf: store.mediaURL(file, projectID: p.id)), artwork)
                    }
                    completed += 1
                }
            }
        }
        XCTAssertEqual(completed, 8)
    }

    /// Exercise the same JSON field conversion as an actual offline tool call.
    private func scene(_ b: Brief, _ rows: [Row]) throws -> Project {
        let data = try JSONSerialization.data(withJSONObject: ["layers": rows])
        let input = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? Row)
        let draft = try SceneRecipe.prepare(input, in: b.original)
        let id = try XCTUnwrap(draft.ids["mark"])
        let mark = try XCTUnwrap(draft.project.layers.first { $0.id == id })
        if let source = b.media {
            XCTAssertEqual(mark.content, source.content)
            XCTAssertNotEqual(mark.id, source.id)
            XCTAssertTrue(mark.isVisible)
        } else {
            XCTAssertNil(mark.mediaFile)
        }
        return draft.project
    }

    private func layer(_ name: String, _ p: Project) throws -> Layer {
        try XCTUnwrap(p.layers.first { $0.name == name })
    }

    func testStillDesign() throws {
        try exercise(["Leave the print completely still", "Group the emblem under the title",
                      "Move the stamp to the opposite corner", "Bleed the backing, keep the mark inset"]) { b in
            var stamp = b.mark
            let title: Row = ["id": "title", "kind": "text", "text": b.supplied ? "NORTH" : "SOUTH",
                              "fontSize": 22, "position": [90, 44]]
            var back: Row = ["id": "stock", "kind": "solid", "color": "#101923"]
            stamp["position"] = [40, 130]
            switch b.variant {
            case 0: break
            case 1: stamp["parent"] = "title"
            case 2: stamp["position"] = [280, 50]
            default: back["size"] = [344, 204]
            }
            let p = try scene(b, [back, title, stamp])
            let mark = try layer("mark", p)
            let position = mark.transform.position
            switch b.variant {
            case 0:
                for row in p.layers.prefix(3) {
                    XCTAssertTrue(row.transform.position.keyframes.isEmpty)
                    XCTAssertTrue(row.transform.rotation.keyframes.isEmpty)
                    XCTAssertTrue(row.effects.isEmpty)
                }
                XCTAssertEqual(position.value(at: 0), position.value(at: 3.99))
            case 1:
                XCTAssertEqual(mark.parentID, try layer("title", p).id)
                XCTAssertEqual(try layer("title", p).text?.fontSize, 22)
            case 2:
                XCTAssertEqual(position.value(at: 0), Vec2(280, 50))
                XCTAssertEqual(try layer("title", p).transform.position.staticValue, Vec2(90, 44))
            default:
                let stock = try layer("stock", p)
                XCTAssertGreaterThan(stock.size.staticValue.x, Double(p.width))
                XCTAssertGreaterThan(stock.size.staticValue.y, Double(p.height))
                XCTAssertGreaterThan(position.staticValue.x - mark.size.staticValue.x / 2, 0)
                XCTAssertLessThan(position.staticValue.y + mark.size.staticValue.y / 2, Double(p.height))
            }
            return p
        }
    }

    func testProductInteraction() throws {
        try exercise(["Press then release the tile", "Slide the selection along its rail",
                      "Keep the badge attached when I drag the tile", "Switch views on one clean frame"]) { b in
            var mark = b.mark
            var rows: [Row] = []
            switch b.variant {
            case 0:
                mark["keys"] = ["scale": [[0.0, 100, 100], [0.12, 89, 89], [0.32, 100, 100]]]
            case 1:
                rows.append(["id": "rail", "kind": "rectangle", "size": [192, 36], "corner": 18])
                mark["keys"] = ["position": [[0, 88, 90], [1, 232, 90]]]
                mark["ease"] = [0.2, 0.0, 0.7, 1.0]
            case 2:
                rows.append(["id": "tile", "kind": "rectangle", "position": [90, 72]])
                mark["drive"] = ["position": "@{tile}.position"]
            default:
                mark["start"] = 1
                rows.append(["id": "old", "kind": "rectangle", "end": 1])
            }
            var p = try scene(b, rows + [mark])
            let item = try layer("mark", p)
            switch b.variant {
            case 0:
                let scale = item.transform.scale
                XCTAssertEqual(scale.value(at: 0.12), Vec2(89, 89))
                XCTAssertGreaterThan(scale.value(at: 0.22).x, 89)
                XCTAssertEqual(scale.value(at: 0.4), Vec2(100, 100))
            case 1:
                let x = item.transform.position.value(at: 0.5).x
                XCTAssertGreaterThan(x, 88)
                XCTAssertLessThan(x, 232)
                XCTAssertEqual(item.transform.position.value(at: 1), Vec2(232, 90))
                XCTAssertEqual(item.transform.position.keyframes.first?.easeOut.x, 0.2)
            case 2:
                let idx = try XCTUnwrap(p.layers.firstIndex(where: { $0.name == "tile" }))
                p.layers[idx].name = "Edited by hand"
                p.layers[idx].transform.position = Animated(Vec2(147, 41))
                p.layers.reverse()
                XCTAssertEqual(try layer("mark", ExpressionResolver.resolve(p, time: 1)).transform.position.staticValue,
                               Vec2(147, 41))
            default:
                let previous = try layer("old", p)
                XCTAssertTrue(previous.isActive(at: 29.0 / 30))
                XCTAssertFalse(item.isActive(at: 29.0 / 30))
                XCTAssertFalse(previous.isActive(at: 1))
                XCTAssertTrue(item.isActive(at: 1))
            }
            return p
        }
    }

    func testTypography() throws {
        try exercise(["Fit the title after a longer copy change", "Cascade then land on clean type",
                      "Animate tracking without resizing the letters", "Tilt into depth, no decorative effects"]) { b in
            var title: Row = ["id": "title", "kind": "text", "fontSize": 24, "text": b.supplied ? "WAVE" : "MINT"]
            if b.variant == 2 { title["drive"] = ["tracking": "time * 8"] }
            if b.variant == 3 { title["keys"] = ["rotationY": [[0, 65], [1, 0]]] }
            var p = try scene(b, [b.mark, title])
            let i = try XCTUnwrap(p.layers.firstIndex(where: { $0.name == "title" }))
            var type = try XCTUnwrap(p.layers[i].text)
            switch b.variant {
            case 0:
                let before = try XCTUnwrap(Renderer.textBounds(p.layers[i], time: 0))
                type.string += " AFTER DARK"
                p.layers[i].text = type
                let longer = try XCTUnwrap(Renderer.textBounds(p.layers[i], time: 0))
                XCTAssertGreaterThan(longer.width, before.width)
                let fit = min(1, 136 / Double(longer.width)) * 100
                p.layers[i].transform.scale = Animated(Vec2(fit, fit))
                XCTAssertLessThanOrEqual(Double(longer.width) * fit / 100, 136.001)
            case 1:
                type.ensureCharIDs()
                type.animators = [TextCascade.make(start: 0, end: 1)]
                p.layers[i].text = type
                let layout = TextEngine.shared.layout(type, time: 0)
                let before = TextEngine.glyphStates(type, layout: layout, time: 0)
                let middle = TextEngine.glyphStates(type, layout: layout, time: 0.5)
                let end = TextEngine.glyphStates(type, layout: layout, time: 1)
                XCTAssertEqual(before.count, 4)
                XCTAssertNotEqual(middle.first?.scale, middle.last?.scale)
                XCTAssertTrue(end.allSatisfy { $0.scale == Vec2(1, 1) && $0.offset == .zero })
            case 2:
                let timed = ExpressionResolver.resolve(p, time: 1)
                XCTAssertEqual(timed.layers[i].text?.tracking.staticValue, 8)
                XCTAssertEqual(timed.layers[i].text?.fontSize, 24)
            default:
                XCTAssertTrue(p.layers[i].is3D)
                XCTAssertGreaterThan(p.layers[i].transform.rotationY.value(at: 0.5), 0)
                XCTAssertEqual(p.layers[i].transform.rotationY.value(at: 1), 0)
                XCTAssertTrue(p.layers[i].effects.isEmpty)
            }
            return p
        }
    }

    func testDrawnArt() throws {
        try exercise(["Trace a curved open brow with no fill", "Close a cut-paper diamond silhouette",
                      "Thicken only the ink on the second beat", "Reshape the crest without moving its endpoints"]) { b in
            let height = b.supplied ? -12 : -16
            var ink: Row = ["kind": "path", "id": "ink", "color": b.accent, "closed": false, "stroke": 2,
                            "points": [[-12, 0, 0, 0, 8, height], [12, 0, -8, height, 0, 0]]]
            if b.variant == 1 {
                ink["closed"] = true
                ink["points"] = [[0, -9], [12, 0], [0, 9], [-12, 0]]
            }
            if b.variant == 2 { ink["keys"] = ["stroke": [[0, 2], [1, 6]]] }
            var p = try scene(b, [b.mark, ink])
            let layer = try self.layer("ink", p)
            let path = try XCTUnwrap(layer.path?.staticValue)
            switch b.variant {
            case 0:
                XCTAssertFalse(path.closed)
                XCTAssertEqual(path.bounds.min.y, Double(height) * 0.75, accuracy: 0.00001)
                XCTAssertEqual(layer.fill.staticValue.a, 0)
                XCTAssertTrue(layer.stroke.enabled)
            case 1:
                XCTAssertTrue(path.closed)
                let lines = path.segments()
                XCTAssertEqual(lines.count, 4)
                XCTAssertEqual(lines.first?.x, lines.last?.z)
                XCTAssertEqual(lines.first?.y, lines.last?.w)
                XCTAssertEqual(layer.fill.staticValue.a, 1)
            case 2:
                XCTAssertEqual(layer.stroke.width.value(at: 0), 2)
                XCTAssertEqual(layer.stroke.width.value(at: 1), 6)
                XCTAssertTrue(layer.transform.scale.keyframes.isEmpty)
                XCTAssertGreaterThan(layer.stroke.width.value(at: 0.5), 2)
            default:
                var flat = path
                flat.vertices[0].outTangent.y = 0
                flat.vertices[1].inTangent.y = 0
                var track = Animated(path)
                track.insertKeyframe(Keyframe(time: 0, value: path, interpolation: .linear))
                track.insertKeyframe(Keyframe(time: 1, value: flat, interpolation: .linear))
                p.layers[0].path = track
                let mid = track.value(at: 0.5)
                XCTAssertEqual(mid.vertices.map(\.point), path.vertices.map(\.point))
                XCTAssertEqual(mid.bounds.min.y, path.bounds.min.y / 2, accuracy: 0.001)
                XCTAssertEqual(flat.bounds.min.y, 0)
            }
            return p
        }
    }

    private func place(_ rgba: [UInt8], name: String, on p: inout Project, store: ProjectStore) throws {
        let provider = try XCTUnwrap(CGDataProvider(data: Data(rgba) as CFData))
        let image = try XCTUnwrap(CGImage(width: 32, height: 24, bitsPerComponent: 8, bitsPerPixel: 32,
                                           bytesPerRow: 128, space: CGColorSpaceCreateDeviceRGB(),
                                           bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                                           provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
        let data = try XCTUnwrap(UIImage(cgImage: image).pngData())
        let file = try store.importMedia(data: data, ext: "png", into: p.id)
        let layer = p.makeLayer(name: name, content: .image(fileName: file, pixelWidth: 32, pixelHeight: 24),
                                size: Vec2(32, 24))
        p.layers.insert(layer, at: 0)
    }

    func testCutoutAndRedraw() throws {
        try exercise(["Keep both eyes on one plane", "Separate the eyes for independent movement",
                      "Lift just the black ink off the paper", "Patch only the broken line, preserve surrounding pixels"]) { b in
            var p = b.original
            var rgba = b.pixels ?? [UInt8](repeating: 255, count: 32 * 24 * 4)
            if !b.supplied {
                // Construct a new monochrome drawing, not a substitute from disk.
                for y in 3..<7 {
                    for x in 3..<29 where x < 9 || x >= 23 {
                        for c in 0..<3 { rgba[(32*y+x)*4+c] = 52 }
                    }
                }
                for x in 1..<31 where x != 16 {
                    for c in 0..<3 { rgba[(32*16+x)*4+c] = 0 }
                }
            }
            // Measure the actual plate after Apple color conversion and orientation.
            let row = try XCTUnwrap((0..<24).first { rgba[(32*$0+2)*4+1] < 12 })
            let eye = try XCTUnwrap((0..<24).first { (20..<200).contains(Int(rgba[(32*$0+5)*4+1])) })
            let y = Double(eye)
            let left: [[Double]] = [[3,y],[9,y],[9,y+4],[3,y+4]]
            let right: [[Double]] = [[23,y],[29,y],[29,y+4],[23,y+4]]
            if b.variant == 3 {
                let gap = row * 32 + 16
                var mask = [UInt8](repeating: 0, count: 32*24)
                mask[gap] = b.supplied ? 201 : 255
                let patch = try XCTUnwrap(InkRepair.patch(rgba, mask: mask, width: 32, height: 24))
                XCTAssertEqual(patch[gap * 4 + 3], mask[gap])
                XCTAssertLessThan(patch[gap * 4], 3)
                XCTAssertEqual(rgba[gap * 4], 255)
                XCTAssertTrue(patch.indices.allSatisfy { $0 / 4 == gap || patch[$0] == 0 })
                XCTAssertNil(InkRepair.patch([], mask: mask, width: 32, height: 24))
                try place(rgba, name: "Original", on: &p, store: b.store)
                try place(patch, name: "Inferred repair", on: &p, store: b.store)
                return p
            }
            let regions: [ArtPartition.Region]
            switch b.variant {
            case 0: regions = [.init(name: "Pair", points: left, rings: [right])]
            case 1: regions = [.init(name: "L", points: left), .init(name: "R", points: right)]
            default:
                let r = Double(row)
                regions = [.init(name: "Ink", points: [[0,r],[32,r],[32,r+1],[0,r+1]], inkOnWhite: true)]
            }
            let parts = try ArtPartition(width: 32, height: 24, rgba: rgba, regions: regions)
            let base = parts.pixels(0, from: rgba)
            if b.variant == 2 {
                XCTAssertEqual(parts.counts, [768, 29])
                XCTAssertEqual(base[(row * 32 + 10) * 4], 255)
                XCTAssertEqual(parts.owner[row * 32 + 16], 0)
            } else {
                XCTAssertEqual(parts.counts, b.variant == 0 ? [720, 48] : [720, 24, 24])
                XCTAssertEqual(parts.owner[eye * 32 + 4], 1)
                XCTAssertEqual(parts.owner[eye * 32 + 25], b.variant == 0 ? 1 : 2)
                XCTAssertEqual(parts.owner[eye * 32 + 16], 0)
            }
            try place(base, name: "Base", on: &p, store: b.store)
            var composite = base
            for (index, region) in regions.enumerated() {
                let piece = parts.pixels(index + 1, from: rgba)
                try place(piece, name: region.name, on: &p, store: b.store)
                for j in piece.indices {
                    let background = Int(composite[j]) * (255 - Int(piece[(j / 4) * 4 + 3])) / 255
                    composite[j] = UInt8(clamping: Int(piece[j]) + background)
                }
            }
            XCTAssertEqual(composite, rgba, "Separated pieces must reconstruct the original at rest")
            XCTAssertTrue(p.layers.prefix(regions.count + 1).allSatisfy { $0.transform.position.staticValue == p.center })
            return p
        }
    }

    func testCharacterPerformance() throws {
        try exercise(["Turn the shoulder and carry the wrist", "Plant the wrist on the prop with IK",
                      "Unparent the wrist without a pop", "Blink but leave the gaze aimed right"]) { b in
            var p = try scene(b, [b.mark])
            let distance = b.supplied ? 7.0 : 6.0
            let shoulder = ArtworkBone(name: "Shoulder", start: .zero, end: Vec2(distance, 0),
                                       rotation: Animated(b.variant == 1 ? 0.0 : 90.0))
            let wrist = ArtworkBone(name: "Wrist", start: shoulder.end, end: Vec2(2 * distance, 0), parentID: shoulder.id)
            var rig = ArtworkRig(bones: [shoulder, wrist])
            XCTAssertFalse(rig.canParent(shoulder.id, to: wrist.id))
            switch b.variant {
            case 0:
                let tip = try XCTUnwrap(rig.pose(at: 0)[wrist.id]).apply(wrist.end)
                XCTAssertEqual(tip.x, 0, accuracy: 0.00001)
                XCTAssertEqual(tip.y, 2 * distance, accuracy: 0.00001)
            case 1:
                XCTAssertTrue(rig.enableIK(on: wrist.id, time: 0))
                let target = Vec2(distance, distance)
                rig.editIK(on: wrist.id) { $0.target = Animated(target) }
                let tip = try XCTUnwrap(rig.pose(at: 0)[wrist.id]).apply(wrist.end)
                XCTAssertEqual(tip.x, target.x, accuracy: 0.001)
                XCTAssertEqual(tip.y, target.y, accuracy: 0.001)
            case 2:
                let start = try XCTUnwrap(rig.pose(at: 0)[wrist.id]).apply(wrist.end)
                rig.reparent(wrist.id, to: nil)
                XCTAssertNil(rig.bones.last?.parentID)
                let tip = try XCTUnwrap(rig.pose(at: 0)[wrist.id]).apply(wrist.end)
                XCTAssertEqual(tip.x, start.x, accuracy: 0.00001)
                XCTAssertEqual(tip.y, start.y, accuracy: 0.00001)
            default:
                let eye = ArtworkBone(name: "Lid", start: .zero, end: Vec2(distance, 0),
                                      controllerBinding: ArtworkRigBinding(moveX: 8, expressionScaleY: -80))
                var blink = Animated(0.0)
                blink.insertKeyframe(Keyframe(time: 0, value: 0, interpolation: .linear))
                blink.insertKeyframe(Keyframe(time: 0.2, value: 100, interpolation: .linear))
                blink.insertKeyframe(Keyframe(time: 0.4, value: 0, interpolation: .linear))
                let gaze = ArtworkRigController(position: Animated(Vec2(50, 0)), expression: blink)
                rig = ArtworkRig(bones: [eye], controller: gaze)
                let closed = try XCTUnwrap(rig.pose(at: 0.2)[eye.id]).apply(Vec2(0, 10))
                XCTAssertEqual(closed.x, 4, accuracy: 0.0001)
                XCTAssertEqual(closed.y, 2, accuracy: 0.0001)
                let open = try XCTUnwrap(rig.pose(at: 0.4)[eye.id]).apply(Vec2(0, 10))
                XCTAssertEqual(open.y, 10, accuracy: 0.0001)
            }
            rig.bind(halfSize: Vec2(16, 12), artworkID: p.layers[0].id, detail: 8, radius: nil, amount: 100)
            p.layers[0].artworkRig = rig
            XCTAssertEqual(rig.mesh?.boneIDs, [p.layers[0].id] + rig.bones.map(\.id))
            return p
        }
    }

    func testPanelsAndCutTiming() throws {
        try exercise(["Hold the manga panel then snap to the crop", "Punch in and recover without another cut",
                      "Redo the pan only between my keys", "Let a second plane trail the pan without drifting off"]) { b in
            var mark = b.mark
            let end = b.supplied ? 227 : 206
            switch b.variant {
            case 0:
                mark["keys"] = ["position": [[0, 98, 90], [1, end, 90]]]
                mark["interpolation"] = "hold"
            case 1:
                mark["keys"] = ["scale": [[0.0, 100, 100], [0.08, 140, 140], [0.33, 100, 100]]]
            default:
                mark["keys"] = ["position": [[0, 82, 90], [3, end, 90]]]
                mark["interpolation"] = "linear"
            }
            var p = try scene(b, [mark])
            let track = p.layers[0].transform.position
            switch b.variant {
            case 0:
                XCTAssertEqual(track.value(at: 0.999), Vec2(98, 90))
                XCTAssertEqual(track.value(at: 1), Vec2(Double(end), 90))
            case 1:
                let scale = p.layers[0].transform.scale
                XCTAssertGreaterThan(scale.value(at: 0.04).x, 100)
                XCTAssertEqual(scale.value(at: 0.08), Vec2(140, 140))
                XCTAssertEqual(scale.value(at: 0.4), Vec2(100, 100))
            case 2:
                let retake = MotionPathTake.replacing(track, with: [(1, Vec2(111, 84)), (1.5, Vec2(151, 72)),
                                                                   (2, Vec2(176, 86))],
                                                      from: 1, through: 2, fps: 30)
                p.layers[0].transform.position = retake
                XCTAssertEqual(retake.value(at: 1.5), Vec2(151, 72))
                XCTAssertEqual(retake.keyframes.first, track.keyframes.first)
                XCTAssertEqual(retake.keyframes.last, track.keyframes.last)
            default:
                let spring = FollowMotion(limit: 10)
                let bake = try XCTUnwrap(FollowMotion.bake(track, from: 0, to: 3, fps: 30) {
                    spring.position(track, at: $0)
                })
                var near = p.makeLayer(name: "Foreground", content: .shape(.rectangle), size: Vec2(30, 80))
                near.transform.position = bake
                p.layers.insert(near, at: 0)
                XCTAssertLessThan(bake.value(at: 1).x, track.value(at: 1).x)
                for t in [2.5, 1.0, 0.5, 1.0] {
                    XCTAssertEqual(bake.value(at: t).x, spring.position(track, at: t).x, accuracy: 0.00001)
                    XCTAssertLessThanOrEqual(abs(bake.value(at: t).x - track.value(at: t).x), 10.0001)
                }
            }
            return p
        }
    }

    func testCameraAndGeometry() throws {
        try exercise(["Dolly closer without zooming", "Switch lenses at the one-second cut",
                      "Rack focus to the far card", "Separate the two planes by depth"]) { b in
            var mark = b.mark
            mark["is3D"] = true
            let depth = b.supplied ? 110 : 90
            var camera: Row = ["id": "cam", "kind": "camera", "z": -320, "zoom": 320]
            var rows = [mark]
            switch b.variant {
            case 0: camera["keys"] = ["positionZ": [[0, -320], [1, -190]]]
            case 1:
                camera["end"] = 1
                rows.append(["id": "lens", "kind": "camera", "zoom": 480, "start": 1])
            default:
                rows.append(["id": "far", "kind": "rectangle", "z": depth, "size": [32, 24]])
                camera["dof"] = true
                camera["keys"] = ["focusDistance": [[0, 320], [1, 320+depth]]]
            }
            let p = try scene(b, rows + [camera])
            let start = Renderer.activeCamera(p, time: 0)
            let end = Renderer.activeCamera(p, time: 1)
            let near = try layer("mark", p)
            switch b.variant {
            case 0:
                XCTAssertEqual(start.zoom, end.zoom)
                XCTAssertLessThan(Renderer.layerDepth(near, camera: end, time: 1),
                                  Renderer.layerDepth(near, camera: start, time: 0))
            case 1:
                XCTAssertEqual(Renderer.activeCamera(p, time: 0.999).zoom, 320)
                XCTAssertEqual(end.zoom, 480)
            case 2:
                let far = try layer("far", p)
                XCTAssertEqual(Renderer.dofSigma(near, camera: start, time: 0), 0, accuracy: 0.00001)
                XCTAssertGreaterThan(Renderer.dofSigma(far, camera: start, time: 0), 0)
                XCTAssertEqual(Renderer.dofSigma(far, camera: end, time: 1), 0, accuracy: 0.00001)
                XCTAssertGreaterThan(Renderer.dofSigma(near, camera: end, time: 1), 0)
            default:
                let far = try layer("far", p)
                let a = Renderer.layerDepth(near, camera: start, time: 0)
                let z = Renderer.layerDepth(far, camera: start, time: 0)
                XCTAssertEqual(z - a, Double(depth), accuracy: 0.00001)
                let m0 = Renderer.placementMatrix(near, camera: start, time: 0, renderScale: 1)
                let m1 = Renderer.placementMatrix(far, camera: start, time: 0, renderScale: 1)
                XCTAssertLessThan(Renderer.pixelsPerLocal(m1, at: .zero), Renderer.pixelsPerLocal(m0, at: .zero))
            }
            return p
        }
    }

    func testLightingAndColor() throws {
        try exercise(["Warm key with cool fill", "Feather a tight spot without shadows",
                      "Dim the key over one second", "Soften the shadow and limit its reach"]) { b in
            var mark = b.mark
            mark["is3D"] = true
            var light: Row = ["id": "key", "kind": "light", "lightType": "point", "z": -120,
                              "intensity": 100, "color": "#FF9552"]
            var rows = [mark]
            switch b.variant {
            case 0:
                rows.append(["id": "fill", "kind": "light", "lightType": "ambient", "color": "#4884FF",
                             "intensity": b.supplied ? 25 : 35])
            case 1:
                light["lightType"] = "spot"
                light["target"] = [160, 90]
                light["coneAngle"] = 40
                light["coneFeather"] = 75
            case 2: light["drive"] = ["intensity": "100 - 60 * time"]
            default: light["shadows"] = true
            }
            var p = try scene(b, rows + [light])
            if b.variant == 3 {
                var options = try XCTUnwrap(p.layers[0].light)
                options.shadowBlur = 9
                options.falloffRadius = Animated(170)
                options.falloffProfile = .smooth
                options.fadeDistance = Animated(65)
                XCTAssertEqual(options.reachGuide(at: 0), 235)
                p.layers[0].light = options
            }
            let lights = Renderer.lightsGPU(ExpressionResolver.resolve(p, time: 0), time: 0)
            let key = try XCTUnwrap(lights.first)
            switch b.variant {
            case 0:
                XCTAssertEqual(lights.count, 2)
                let fill = try XCTUnwrap(lights.last)
                XCTAssertGreaterThan(key.color.x, key.color.z)
                XCTAssertGreaterThan(fill.color.z, fill.color.x)
                XCTAssertLessThan(fill.color.z, key.color.x)
            case 1:
                XCTAssertEqual(key.dirCone.w, Float(cos(Double.pi / 9)), accuracy: 0.0001)
                XCTAssertEqual(key.color.w, 0.75, accuracy: 0.0001)
                XCTAssertEqual(key.falloff.y, 0)
            case 2:
                let dim = try XCTUnwrap(Renderer.lightsGPU(ExpressionResolver.resolve(p, time: 1), time: 1).first)
                XCTAssertEqual(dim.color.x, key.color.x * 0.4, accuracy: 0.0001)
                XCTAssertEqual(dim.color.z, key.color.z * 0.4, accuracy: 0.0001)
            default:
                XCTAssertEqual(key.profile.x, 1)
                XCTAssertEqual(key.profile.y, 65)
                XCTAssertEqual(key.falloff.z, 9)
                XCTAssertGreaterThan(key.falloff.y, 0)
            }
            return p
        }
    }

    func testCustomEffects() throws {
        try exercise(["Keep the jitter continuous while I scrub", "Give this hit one kick, then let it settle",
                      "Start the shake from rest", "Stop the frequency ramp without a phase jump"]) { b in
            var p = try scene(b, [b.mark])
            let strength: Double = b.supplied ? 40 : 24
            switch b.variant {
            case 0:
                let e = EffectRegistry.jitter.makeInstance()
                guard case .transform(let at) = EffectRegistry.jitter.stage else {
                    XCTFail("Jitter has lost its transform evaluator")
                    return p
                }
                p.layers[0].effects = [e]
                let samples = (0...24).map { at(e, Double($0) / 240).0 }
                for i in (1...24).reversed() {
                    XCTAssertTrue(samples[i].isFinite)
                    XCTAssertNotEqual(samples[i], samples[i-1])
                    XCTAssertEqual(at(e, Double(i) / 240).0, samples[i])
                }
            case 1:
                let e = EffectRegistry.recoilRig.makeInstance()
                guard case .transform(let at) = EffectRegistry.recoilRig.stage else {
                    XCTFail("Missing recoil evaluator")
                    return p
                }
                p.layers[0].effects = [e]
                let hit = at(e, 0.34)
                XCTAssertGreaterThan(hypot(hit.0, hit.1), 20)
                XCTAssertLessThan(at(e, 0.43).0, 0)
                XCTAssertEqual(at(e, 1).0, 0)
                XCTAssertEqual(at(e, 1).3, 1)
            case 2:
                var e = EffectRegistry.shakePro18.makeInstance()
                e.params["amount"] = .number(Animated(strength))
                e.params["mode"] = .choice(0)
                e.params["speed"] = .number(Animated(10))
                e.params["fadeIn"] = .number(Animated(1))
                guard case .transform(let at) = EffectRegistry.shakePro18.stage else {
                    XCTFail("Missing shake evaluator")
                    return p
                }
                p.layers[0].effects = [e]
                XCTAssertEqual(at(e, 0).0, 0, accuracy: 0.000001)
                XCTAssertEqual(at(e, 0).3, 1, accuracy: 0.000001)
                let mid = at(e, 0.37)
                XCTAssertGreaterThan(abs(mid.0) + abs(mid.1), 0.001)
            default:
                var e = EffectRegistry.shake.makeInstance()
                var frequency = Animated(0.0)
                frequency.keyframes = [Keyframe(time: 0, value: 6, interpolation: .linear),
                                       Keyframe(time: 2, value: 0, interpolation: .linear)]
                e.params["frequency"] = .number(frequency)
                p.layers[0].effects = [e]
                func phase(_ time: Double) -> Double { EffectRate.phase(e, key: "frequency", time: time, range: 0...60) }
                XCTAssertEqual(phase(2), 6, accuracy: 0.00001)
                XCTAssertEqual(phase(4), phase(2), accuracy: 0.00001)
                XCTAssertLessThan(abs(phase(2.0001) - phase(1.9999)), 0.001)
            }
            return p
        }
    }

    /// A short mono PCM calibration impulse, not a song or a voice. Captions
    /// below are supplied words or manually authored cues, never guessed speech.
    private func audioFixture(_ b: Brief, on p: inout Project) throws -> Layer {
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 16_000))
        buffer.frameLength = 16_000
        let channel = try XCTUnwrap(buffer.floatChannelData?[0])
        for n in 0..<16_000 { channel[n] = n == 8000 ? 0.1 : 0 }
        let url = b.store.root.appendingPathComponent("\(UUID().uuidString).caf")
        do {
            let writer = try AVAudioFile(forWriting: url, settings: format.settings)
            try writer.write(from: buffer)
            // Seal the packet table before taking a byte snapshot, regardless of ARC lifetime.
            writer.close()
        }
        let original = try Data(contentsOf: url)
        let file = try b.store.importMedia(data: original, ext: "caf", into: p.id)
        let imported = b.store.mediaURL(file, projectID: p.id)
        XCTAssertEqual(try Data(contentsOf: imported), original)
        let reader = try AVAudioFile(forReading: imported)
        XCTAssertEqual(reader.length, 16_000, "Unexpected frame count in finalized calibration file")
        // AVAudioFile may return a short read even when more samples remain.
        var read = [Float]()
        let page = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: reader.processingFormat, frameCapacity: 1024))
        while read.count < 16_000 {
            try reader.read(into: page, frameCount: min(page.frameCapacity, AVAudioFrameCount(16_000 - read.count)))
            guard page.frameLength > 0 else { break }
            let decoded = try XCTUnwrap(page.floatChannelData?[0])
            read.append(contentsOf: UnsafeBufferPointer(start: decoded, count: Int(page.frameLength)))
        }
        guard read.count == 16_000 else {
            XCTFail("Expected 16000 decoded samples, got \(read.count)")
            throw CocoaError(.fileReadCorruptFile)
        }
        XCTAssertEqual(read[15_999], 0)
        XCTAssertEqual(read[8000], 0.1, accuracy: 0.00001)
        let filtered = try XCTUnwrap(AssistantResearch.speechBand(read))
        XCTAssertTrue(filtered.prefix(8000).allSatisfy { $0 == 0 })
        XCTAssertGreaterThan(filtered[8000], 0.1)
        var source = p.makeLayer(name: "Calibration", content: .audio(fileName: file, duration: 1), size: Vec2(1, 1))
        source.inPoint = 1
        source.outPoint = 2
        var mix = LayerAudioFX()
        mix.fadeIn = 0.1
        mix.fadeOut = 0.2
        source.audioFX = mix
        XCTAssertEqual(mix.fadeGain(at: 1, inPoint: 1, outPoint: 2), 0)
        XCTAssertEqual(mix.fadeGain(at: 1.5, inPoint: 1, outPoint: 2), 1)
        XCTAssertEqual(mix.fadeGain(at: 2, inPoint: 1, outPoint: 2), 0)
        p.layers.insert(source, at: 0)
        return source
    }

    func testAudioAndCaptions() throws {
        try exercise(["Land two short phrases between one and two seconds", "Split after the first word",
                      "Move captions higher without duplicating the track", "Mark an uncertain cue or keep an empty interval silent"]) { b in
            var p = try scene(b, [b.mark])
            let sound = b.supplied ? try audioFixture(b, on: &p) : nil
            var track = CaptionTrack()
            track.sourceLayerID = sound?.id
            if sound == nil {
                XCTAssertNil(AssistantResearch.speechBand([Float](repeating: 0, count: 16_000)))
                XCTAssertTrue(p.layers.allSatisfy { !$0.hasAudio })
            }
            track.align("Ready now\nStep back", over: 1...2)
            switch b.variant {
            case 0:
                XCTAssertEqual(track.lines.map(\.text), ["Ready now", "Step back"])
                XCTAssertEqual(track.words.map(\.start), [1, 1.25, 1.5, 1.75])
                XCTAssertEqual(track.words.last?.end, 2)
            case 1:
                let first = try XCTUnwrap(track.lines.first)
                track.split(lineID: first.id, at: 1)
                XCTAssertEqual(track.lines.map(\.text), ["Ready", "now", "Step back"])
                XCTAssertEqual(track.words.last?.end, 2)
            case 2:
                p.applyCaptions(track)
                track = try XCTUnwrap(p.captionTracks?.first)
                track.positionY = 0.25
            default:
                if let sound {
                    var cue = CaptionWord(text: "Step", start: 0.5, end: 0.8)
                    cue.confidence = 0.25
                    cue.originalText = "Step"
                    cue.alternatives = ["Steps"]
                    let words = CaptionTrack.compWords([cue], for: sound)
                    let timed = try XCTUnwrap(words.first)
                    XCTAssertTrue(timed.needsReview)
                    XCTAssertEqual(timed.start, 1.5, accuracy: 0.00001)
                    track.setWords(words)
                } else {
                    track = CaptionTrack()
                    track.align("", over: 1...2)
                    XCTAssertTrue(track.words.isEmpty)
                    XCTAssertTrue(track.makeLayers(in: p).isEmpty)
                    return p
                }
            }
            p.applyCaptions(track)
            XCTAssertEqual(p.captionTracks?.count, 1)
            let applied = try XCTUnwrap(p.captionTracks?.first)
            let made = p.layers.filter { applied.layerIDs.contains($0.id) }
            XCTAssertEqual(made.count, track.lines.count)
            XCTAssertEqual(made.compactMap { $0.text?.string }.sorted(), track.lines.map(\.text).sorted())
            if b.variant == 2 {
                XCTAssertTrue(made.allSatisfy { $0.transform.position.staticValue.y == 45 })
                XCTAssertEqual(p.layers.filter { $0.text != nil }.count, 2)
            }
            return p
        }
    }

    func testInterchangeAndDelivery() throws {
        try exercise(["Keep vertical XML text editable", "Transfer the ordered AE blur stack if supplied",
                      "Save the approved look before fading the stamp", "Deliver only the chosen frame window"]) { b in
            var p = try scene(b, [b.mark])
            switch b.variant {
            case 0:
                let xml = """
                <scene width="320" height="180" totalTime="4000" fps="29.97">
                  <text orientation="vertical"><content><![CDATA[Cut & Run]]></content></text>
                </scene>
                """
                let imported = try AMImporter.load(data: Data(xml.utf8), fallbackName: "Insert").project
                XCTAssertEqual(imported.fps, 29.97, accuracy: 0.0001)
                var title = try XCTUnwrap(imported.layers.first)
                XCTAssertTrue(title.text?.vertical == true)
                XCTAssertEqual(title.text?.string, "Cut & Run")
                title.text?.string = b.supplied ? "Blue" : "Amber"
                p.layers.insert(title, at: 0)
                XCTAssertTrue(p.layers[0].text?.vertical == true)
            case 1:
                if b.supplied {
                    let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "2_gaussian_20_30", withExtension: "aep"))
                    let ae = try AEPImporter.load(url: url)
                    let original = try XCTUnwrap(ae.project.layers.first)
                    p.layers[0].effects = original.effects
                    XCTAssertEqual(p.layers[0].effects.map { $0.number("blurriness", 0) }, [20, 30])
                    XCTAssertTrue(p.layers[0].effects.allSatisfy { EffectRegistry.definition($0.typeID) != nil })
                } else {
                    XCTAssertThrowsError(try AEPImporter.importData(Data()))
                    XCTAssertTrue(p.layers[0].effects.isEmpty)
                }
            case 2:
                let approved = try b.store.saveNamedVersion(p, name: "Approved", thumbnail: nil)
                let before = p.layers[0].transform
                p.layers[0].transform.opacity = Animated(65)
                try b.store.save(p)
                let original = try b.store.loadVersion(approved)
                XCTAssertEqual(original.layers[0].transform, before)
                XCTAssertEqual(try b.store.load(p.id).layers[0].transform.opacity.staticValue, 65)
            default:
                var settings = ExportSettings()
                settings.start = b.supplied ? 1.25 : 1
                settings.end = 2
                XCTAssertEqual(settings.frameCount(duration: p.duration, fps: 60), b.supplied ? 45 : 60)
                settings.end = settings.start
                XCTAssertFalse(settings.hasOutput(in: p.duration))
                XCTAssertEqual(settings.frameCount(duration: p.duration, fps: 60), 0)
                XCTAssertEqual(ExportSettings.clippedRange(3.5, 7, duration: p.duration), 3.5..<4.0)
            }
            return p
        }
    }
}
