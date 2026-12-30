import XCTest
import simd
@testable import AWIeffect

/// Imports real After Effects projects (py-aep fixtures, MIT) and checks what comes through.
final class AEPImportTests: XCTestCase {
    private func fixture(_ name: String) throws -> URL {
        let b = Bundle(for: Self.self)
        guard let u = b.url(forResource: name, withExtension: "aep") else { throw XCTSkip("fixture \(name) missing") }
        return u
    }

    private func load(_ name: String) throws -> AEPImportResult { try AEPImporter.load(url: fixture(name)) }

    func testAEPXCompositionAgreesWithRealBinarySettings() throws {
        let binary = try Data(contentsOf: fixture("2_gaussian"))
        let root = try RIFXParser.parse(binary)
        func findComp(_ node: RIFXChunk) -> RIFXChunk? {
            if node.key == "Item", node.child("idta")?.u16(0) == 4 { return node }
            for child in node.children {
                if let comp = findComp(child) { return comp }
            }
            return nil
        }
        let item = try XCTUnwrap(findComp(root))
        let idta = try XCTUnwrap(item.child("idta")).data.map { String(format: "%02x", $0) }.joined()
        let cdta = try XCTUnwrap(item.child("cdta")).data.map { String(format: "%02x", $0) }.joined()
        let source = Data("""
        <?xml version="1.0" encoding="UTF-8"?>
        <AfterEffectsProject xmlns="http://www.adobe.com/products/aftereffects" majorVersion="1" minorVersion="0">
          <Fold><Item><idta bdata="\(idta)"/><string>Night &amp; Day</string><cdta bdata="\(cdta)"/></Item></Fold>
          <ProjectXMPMetadata><![CDATA[Alight Motion <scene/>]]></ProjectXMPMetadata>
        </AfterEffectsProject>
        """.utf8)
        XCTAssertFalse(AMImporter.isAMProject(source))
        let xml = try AEPImporter.importData(source)
        let original = try AEPImporter.importData(binary)
        XCTAssertEqual(xml.report.compName, "Night & Day")
        XCTAssertEqual(xml.report.selectedCompositionID, original.report.selectedCompositionID)
        XCTAssertEqual(xml.project.width, original.project.width)
        XCTAssertEqual(xml.project.height, original.project.height)
        XCTAssertEqual(xml.project.fps, original.project.fps)
        XCTAssertEqual(xml.project.duration, original.project.duration)
        XCTAssertEqual(xml.project.background, original.project.background)
    }

    func testAEPXPayloadKindsAndMalformedInputs() throws {
        let source = Data("""
        <AfterEffectsProject>
          <Pin><Als2><fileReference fullpath="/media/test/card.png"/></Als2></Pin>
          <tdsn><string>Label</string></tdsn>
          <numS><string>42</string></numS><ppSn><string>23.976</string></ppSn>
          <btdk bdata="Ef 01 09 00"/><CHNK bdata="00ff"/>
        </AfterEffectsProject>
        """.utf8)
        let root = try AEPXReader.read(source)
        let ref = try XCTUnwrap(root.child("Pin ")?.child("Als2")?.child("alas"))
        XCTAssertTrue(ref.string.contains("card.png"))
        XCTAssertFalse(ref.string.contains("/media/"))
        XCTAssertEqual(root.child("tdsn")?.child("Utf8")?.string, "Label")
        XCTAssertEqual(root.child("tdsn")?.u32(4), 5)
        XCTAssertEqual(root.child("numS")?.s32(0), 42)
        XCTAssertEqual(root.child("ppSn")?.f64(0), 23.976)
        XCTAssertEqual(root.child("btdk")?.data, Data([239, 1, 9, 0]))
        XCTAssertEqual(root.child("CHNK")?.data, Data([0, 255]))
        for raw in ["ff0", "xx", "1g"] {
            XCTAssertThrowsError(try AEPXReader.read(Data("<AfterEffectsProject><idta bdata=\"\(raw)\"/></AfterEffectsProject>".utf8)))
        }
        XCTAssertThrowsError(try AEPXReader.read(Data("<scene/>".utf8)))
        XCTAssertThrowsError(try AEPXReader.read(Data("<AfterEffectsProject><Fold>".utf8)))
    }

    func testRIFXRejectsBrokenLengthsAndRetainsUnknownData() throws {
        var bytes = Data("RIFX".utf8)
        bytes.append(contentsOf: [0,0,0,14])
        bytes.append(contentsOf: "Egg!zzzz".utf8)
        bytes.append(contentsOf: [0,0,0,1,123,0])
        let chunk = try XCTUnwrap(RIFXParser.parse(bytes).child("zzzz"))
        XCTAssertEqual(chunk.data, Data([123]))
        XCTAssertEqual(chunk.u32(Int.max), 0)
        XCTAssertEqual(chunk.u16(-1), 0)
        XCTAssertEqual(chunk.ratio(Int.max), 0)
        XCTAssertThrowsError(try RIFXParser.parse(Data(bytes.dropLast())))
        bytes[19] = 9
        XCTAssertThrowsError(try RIFXParser.parse(bytes))
    }

    /// Diagnostic dump (visible in CI logs) used to verify the importer against real files.
    func testDumpAllFixtures() throws {
        let names = ["2_gaussian", "2_gaussian_20_30", "2_gaussian_animated", "2_gaussian_expr", "keyframe_LINEAR",
                     "keyframe_HOLD", "keyframe_bezier_ease_in_out_1D", "keyframe_bezier_ease_2D_position", "expression",
                     "effects", "solid_colors", "blendingMode", "layer_timing", "text_ink", "shape_source_rect", "size", "bgColor_custom"]
        for n in names {
            let r = try load(n)
            let p = r.project
            print("AEPDUMP \(n): comp=\(r.report.compName) \(p.width)x\(p.height) fps=\(p.fps) dur=\(p.duration) bg=\(p.background) comps=\(r.report.comps.count) layers=\(p.layers.count)")
            for l in p.layers.prefix(8) {
                let t = l.transform
                print("AEPDUMP   L '\(l.name)' \(l.content) in=\(l.inPoint) out=\(l.outPoint) size=\(l.size.staticValue) fill=\(l.fill.staticValue) blend=\(l.blendMode) pos=\(t.position.staticValue) posKF=\(t.position.keyframes.map { ($0.time, $0.value, $0.interpolation, $0.easeOut, $0.easeIn) }) scale=\(t.scale.staticValue) rot=\(t.rotation.staticValue) rotKF=\(t.rotation.keyframes.map { ($0.time, $0.value, $0.interpolation) }) op=\(t.opacity.staticValue) opKF=\(t.opacity.keyframes.map { ($0.time, $0.value, $0.interpolation, $0.easeOut, $0.easeIn) }) expr=\(t.position.expression ?? t.rotation.expression ?? t.opacity.expression ?? t.scale.expression ?? "-") text=\(l.text?.string ?? "-")")
                for e in l.effects { print("AEPDUMP     FX \(e.typeID) \(e.params.mapValues { "\($0)".prefix(80) })") }
            }
            for e in r.report.entries.prefix(12) { print("AEPDUMP   R \(e.status.rawValue) \(e.layer) / \(e.item) \(e.detail.prefix(50))") }
            print("AEPDUMP   usage \(r.report.effectUsage)")
        }
    }

    func testEveryFixtureImportsWithoutThrowing() throws {
        for n in ["2_gaussian", "keyframe_LINEAR", "effects", "solid_colors", "text_ink", "shape_source_rect", "layer_timing"] {
            let r = try load(n)
            XCTAssertGreaterThan(r.project.width, 0, n)
            XCTAssertGreaterThan(r.project.fps, 0, n)
            XCTAssertFalse(r.report.comps.isEmpty, n)
        }
    }

    func testImportedProjectRenders() throws {
        guard let renderer = Renderer.shared else { throw XCTSkip("SKIP-GPU: no Metal device") }
        let r = try load("2_gaussian")
        XCTAssertNotNil(renderer.renderPixels(project: r.project, time: 0, renderScale: 0.25, mediaURL: { URL(fileURLWithPath: $0) }))
    }

    // MARK: Verified against what each AE sample file contains

    func testGaussianBlurValuesImport() throws {
        let fx = try load("2_gaussian_20_30").project.layers[0].effects
        XCTAssertEqual(fx.compactMap { EffectRegistry.definition($0.typeID)?.id }, fx.map(\.typeID))
        XCTAssertTrue(fx.allSatisfy { $0.typeID.hasPrefix("source.ae.v2.ADBE Gaussian Blur") })
        XCTAssertEqual(fx.map { $0.number("blurriness", 0) }, [20, 30])
    }

    func testAnimatedEffectParamHasKeyframes() throws {
        let fx = try load("2_gaussian_animated").project.layers[0].effects
        let animated = fx.contains { e in if case .number(let a)? = e.params["blurriness"] { return a.isAnimated }; return false }
        XCTAssertTrue(animated, "Gaussian blurriness keyframes did not import")
    }

    func testCompSettingsImport() throws {
        let p = try load("2_gaussian").project
        XCTAssertEqual(p.width, 1920); XCTAssertEqual(p.height, 1080)
        XCTAssertEqual(p.fps, 24, accuracy: 0.001)
        XCTAssertEqual(p.duration, 30, accuracy: 0.001)
    }

    func testSolidColorImports() throws {
        let l = try load("solid_colors").project.layers[0]
        let c = l.fill.staticValue
        XCTAssertGreaterThan(c.b, 0.9, "solid_color_blue should be blue, got \(c)")
        XCTAssertLessThan(c.r, 0.1)
        XCTAssertEqual(c.a, 1, accuracy: 0.01)
    }

    func testBlendModeImports() throws {
        XCTAssertEqual(try load("blendingMode").project.layers[0].blendMode, .add)
    }

    func testExtendedTransferModesInLayerRecord() throws {
        let bytes = try Data(contentsOf: fixture("blendingMode"))
        let record = try XCTUnwrap(bytes.range(of: Data("ldta".utf8)))
        let offset = record.upperBound + 4 + 99
        XCTAssertEqual(bytes[offset], 4)
        let expected: [BlendMode] = [.exclusion, .difference, .colorDodge, .colorBurn,
                                     .linearDodge, .linearBurn, .linearLight, .vividLight, .pinLight,
                                     .hardMix, .lighterColor, .darkerColor, .subtract, .divide]
        for (index, mode) in expected.enumerated() {
            var variant = bytes
            variant[offset] = UInt8(25 + index)
            let result = try AEPImporter.importData(variant)
            XCTAssertEqual(result.project.layers.first?.blendMode, mode, "Binary transfer mode \(25 + index)")
        }
    }

    func testStackMattesRoundTripAndCutOnlyLowerLayers() throws {
        var bytes = try Data(contentsOf: fixture("blendingMode"))
        let record = try XCTUnwrap(bytes.range(of: Data("ldta".utf8)))
        let modes: [TrackMatte] = [.alpha, .luma, .alphaInverted, .lumaInverted]
        for (i, mode) in modes.enumerated() {
            bytes[record.upperBound + 103] = UInt8(17 + i)
            let imported = try AEPImporter.importData(bytes)
            XCTAssertEqual(imported.project.layers.first?.maskBelow, mode)
        }

        guard let renderer = Renderer.shared else { throw XCTSkip("SKIP-GPU") }
        var project = Project.new(name: "Stencil", width: 80, height: 80, fps: 30, duration: 2,
                                  background: RGBA(0, 0, 0, 0))
        var mask = project.makeLayer(name: "Mask", content: .solid, size: Vec2(24, 24))
        mask.fill = Animated(.white)
        var lower = project.makeLayer(name: "Lower", content: .solid, size: Vec2(80, 80))
        lower.fill = Animated(RGBA(1, 0, 0, 1))
        var upper = project.makeLayer(name: "Upper", content: .solid, size: Vec2(12, 12))
        upper.transform.position = Animated(Vec2(10, 10))
        upper.fill = Animated(RGBA(0, 1, 0, 1))
        for mode in modes {
            mask.maskBelow = mode
            project.layers = [upper, mask, lower]
            let copy = try JSONDecoder().decode(Project.self, from: JSONEncoder().encode(project))
            XCTAssertEqual(copy.layers[1].maskBelow, mode)
            let result = try XCTUnwrap(renderer.renderPixels(project: copy, time: 0.5, preserveAlpha: true,
                                                             mediaURL: { URL(fileURLWithPath: $0) }))
            let inverted = mode == .alphaInverted || mode == .lumaInverted
            XCTAssertEqual(result.rgba[(40 * 80 + 40) * 4 + 3] > 230, !inverted)
            XCTAssertEqual(result.rgba[(70 * 80 + 70) * 4 + 3] > 230, inverted)
            XCTAssertGreaterThan(result.rgba[(10 * 80 + 10) * 4 + 1], 230)
        }
    }

    func testLayerStartTimeImports() throws {
        XCTAssertEqual(try load("layer_timing").project.layers[0].inPoint, 5, accuracy: 0.001)
    }

    func testOpacityIsPercent() throws {
        let l = try load("2_gaussian").project.layers[0]
        XCTAssertEqual(l.transform.opacity.staticValue, 100, accuracy: 0.01)
        XCTAssertEqual(l.transform.scale.staticValue, Vec2(100, 100))
    }

    func testHoldAndLinearInterpolation() throws {
        let hold = try load("keyframe_HOLD").project.layers[0].transform.opacity
        XCTAssertTrue(hold.isAnimated)
        XCTAssertTrue(hold.keyframes.contains { $0.interpolation == .hold }, "no hold keyframe: \(hold.keyframes.map(\.interpolation))")
        let lin = try load("keyframe_LINEAR").project.layers[0].transform.position
        XCTAssertGreaterThanOrEqual(lin.keyframes.count, 2)
        XCTAssertEqual(lin.keyframes.first?.interpolation, .linear)
    }

    func testBezierEaseImportsAsEase() throws {
        let op = try load("keyframe_bezier_ease_in_out_1D").project.layers[0].transform.opacity
        XCTAssertEqual(op.keyframes.first?.interpolation, .bezier)
        // Ease in/out: slow at the start of the segment.
        let k0 = op.keyframes[0], k1 = op.keyframes[1]
        XCTAssertEqual(k0.easeOut.x, 0.75, accuracy: 1e-6)
        XCTAssertEqual(k1.easeIn.x, 0.25, accuracy: 1e-6)
        let early = op.value(at: k0.time + (k1.time - k0.time) * 0.1)
        let linearEarly = k0.value + (k1.value - k0.value) * 0.1
        XCTAssertLessThan(abs(early - k0.value), abs(linearEarly - k0.value))
    }

    func testSourceTimingAcrossWholeCompositions() throws {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "aeTiming24", withExtension: "json"))
        let values = try JSONDecoder().decode([String: [[Double]]].self, from: Data(contentsOf: url))
        XCTAssertEqual(values.count, 5)
        for name in values.keys.sorted() {
            let frames = try XCTUnwrap(values[name])
            XCTAssertEqual(frames.count, 240)
            let tr = try XCTUnwrap(load(name).project.layers.first).transform
            var peak = 0.0, at = 0
            for (i, expected) in frames.enumerated() {
                let t = Double(i) / 24
                let difference: Double
                if expected.count == 1 {
                    difference = abs(tr.opacity.value(at: t) - expected[0])
                } else {
                    let p = tr.position.value(at: t)
                    difference = max(abs(p.x - expected[0]), abs(p.y - expected[1]))
                }
                XCTAssertTrue(difference.isFinite)
                if difference > peak { peak = difference; at = i }
            }
            let tolerance = name == "keyframe_HOLD" ? 0.0 : (frames.first?.count == 1 ? 0.01 : 0.15)
            XCTAssertLessThanOrEqual(peak, tolerance, "\(name) worst frame \(at)")
        }
    }

    func testIncomingHoldSurvivesSplitAxesSaveAndReverse() throws {
        let x = try XCTUnwrap(load("keyframe_HOLD").project.layers.first).transform.opacity
        var y = Animated(0.0)
        y.keyframes = [Keyframe(time: 0, value: 0), Keyframe(time: 1, value: 20),
                       Keyframe(time: 4, value: 80)]
        let joined = AEPImporter.combinedAxes(x, y)
        let data = try JSONEncoder().encode(joined)
        var reversed = try JSONDecoder().decode(Animated<Vec2>.self, from: data)
        reversed.reverseKeys(around: 4)
        for frame in 0...96 {
            let t = Double(frame) / 24
            let expected = frame == 0 || frame == 96 ? 100.0 : 0.0
            for p in [joined.value(at: t), reversed.value(at: 4 - t)] {
                XCTAssertEqual(p.x, expected)
                XCTAssertEqual(p.y, y.value(at: t), accuracy: 1e-8)
            }
        }
    }

    func testThreeDimensionalArcPacesPositionAndDepthTogether() throws {
        // py-aep keyframe_spatial_bezier_3D.json. Reference points below
        // come from an independent 65,536-segment integration of its knots.
        var start = AEValue.Key(time: 0, value: [0,0,0], interpolationOut: 1,
                                inSpeed: 0, inInfluence: 0, outSpeed: 0, outInfluence: 0)
        start.tangentOut = [50, -50, -30]
        var end = start
        end.time = 5
        end.value = [200,200,-200]
        end.tangentIn = [-50,-50,30]
        end.tangentOut = [0,0,0]
        let track = AEValue(staticValue: [0,0,0], keys: [start, end], expression: nil, isColor: false)
        let xy = AEPImporter.animated(track, fallback: Vec2.zero, spatial3D: true) { Array($0.prefix(2)) }
        let z = AEPImporter.animated(track, fallback: 0.0, spatial3D: true) { [$0[2]] }
        var reverseXY = try JSONDecoder().decode(Animated<Vec2>.self, from: JSONEncoder().encode(xy))
        var reverseZ = try JSONDecoder().decode(Animated<Double>.self, from: JSONEncoder().encode(z))
        reverseXY.reverseKeys(around: 5)
        reverseZ.reverseKeys(around: 5)
        let samples: [(Double,Double,Double,Double)] = [
            (0.25,13.22505,-7.47176,-9.45463), (1,50.39788,7.05501,-45.00826),
            (2.5,107.96302,73.29361,-109.02002), (4,160.65304,149.26078,-166.4174),
            (4.75,189.04924,187.73711,-192.35410)]
        for (time, x, y, depth) in samples {
            let point = xy.value(at: time)
            XCTAssertEqual(point.x, x, accuracy: 0.04)
            XCTAssertEqual(point.y, y, accuracy: 0.04)
            XCTAssertEqual(z.value(at: time), depth, accuracy: 0.04)
            XCTAssertEqual(point.x, reverseXY.value(at: 5 - time).x, accuracy: 1e-6)
            XCTAssertEqual(point.y, reverseXY.value(at: 5 - time).y, accuracy: 1e-6)
            XCTAssertEqual(z.value(at: time), reverseZ.value(at: 5 - time), accuracy: 1e-6)
        }
        reverseXY.reverseKeys(around: 5)
        reverseZ.reverseKeys(around: 5)
        XCTAssertEqual(reverseXY.keyframes.map(\.spatialArc), xy.keyframes.map(\.spatialArc))
        XCTAssertEqual(reverseZ.keyframes.map(\.spatialArc), z.keyframes.map(\.spatialArc))
    }

    func testDepthScaleHasItsOwnSignedVelocity() {
        var start = AEValue.Key(time: 0, value: [1,1,2], interpolationOut: 2,
                                inSpeed: 0, inInfluence: 0.5, outSpeed: 0, outInfluence: 0.5)
        start.zEase = (0,0.25,-2,0.25)
        var end = start
        end.time = 1
        end.interpolationIn = 2
        end.value = [8,3,1]
        let track = AEValue(staticValue: [1,1,2], keys: [start,end], expression: nil, isColor: false)
        XCTAssertEqual(AEPImporter.scaleDepthTrack(track).value(at: 0.5), 131.25, accuracy: 0.001)
    }

    func testImportedSpatialArcMatchesAfterEffectsFrameSamples() throws {
        let position = try load("keyframe_spatial_bezier_arc").project.layers[0].transform.position
        XCTAssertEqual(position.keyframeTimes, [0, 5])
        XCTAssertNotNil(position.keyframes.first?.spatialOut)
        let samples = [(0.25, 7.5133, 90.5215), (1.0, 33.3771, 65.1496), (2.5, 100.0002, 40.0),
                       (4.0, 166.6239, 65.1505), (4.75, 192.4862, 90.5208)]
        var reverse = position
        reverse.reverseKeys(around: 5)
        for (time, x, y) in samples {
            let p = position.value(at: time)
            let q = reverse.value(at: 5 - time)
            XCTAssertEqual(p.x, q.x, accuracy: 0.001)
            XCTAssertEqual(p.y, q.y, accuracy: 0.001)
            XCTAssertEqual(p.x, x, accuracy: 0.15, "X at \(time)s")
            XCTAssertEqual(p.y, y, accuracy: 0.15, "Y at \(time)s")
        }
    }

    func testRealLayerStretchAndRemapUseCompSecondsAndPreserveSourceValues() throws {
        // Each stretch case is its own one-layer comp, independent of the default comp.
        let url = try fixture("layer_timing")
        func firstLayer(in name: String) throws -> Layer {
            let result = try AEPImporter.load(url: url, compName: name)
            XCTAssertEqual(result.report.compName, name)
            return try XCTUnwrap(result.project.layers.first)
        }
        let stretchedLayer = try firstLayer(in: "stretch_200")
        XCTAssertEqual(stretchedLayer.outPoint, 120, accuracy: 0.00001)
        let preroll = try firstLayer(in: "stretch_minus100")
        XCTAssertLessThanOrEqual(preroll.outPoint, 0)
        XCTAssertEqual(preroll.outPoint - preroll.inPoint, 60, accuracy: 0.00001)
        XCTAssertLessThan(preroll.inPoint, preroll.outPoint)
        XCTAssertFalse(preroll.isActive(at: 0))
        let text = try AEPImporter.load(url: fixture("text_ink"), compName: "PROBE_MAIN").project
        let nested = try XCTUnwrap(text.layers.first { $0.name == "precomp_layer" })
        XCTAssertEqual(nested.timeRemap?.keyframeTimes, [0,4])
        XCTAssertEqual(nested.sourceTime(at: 2), 2, accuracy: 0.0001)

        var pending = [try RIFXParser.parse(Data(contentsOf: fixture("yuta_edit")))]
        var remaps = 0, reversed = 0, held = 0, stretched = 0
        while let chunk = pending.popLast() {
            guard chunk.key == "Layr", let ld = chunk.child("ldta"), let tdgp = chunk.child("tdgp") else {
                pending.append(contentsOf: chunk.children)
                continue
            }
            let clock = AELayerClock(ld)
            let tree = AEPImporter.walkGroup(tdgp)
            var layer = Layer(name: "Source", content: .precomp(id: UUID()), outPoint: clock.last,
                              transform: LayerTransform(position: Animated(.zero)), size: Animated(Vec2(100,100)))
            layer.inPoint = max(0, clock.first)
            clock.apply(to: &layer, tree: tree, timebase: 30720)
            let rate = Double(ld.s32(8)) / Double(ld.u32(0x6C))
            if rate != 1 { stretched += 1 }
            guard case .value(let stream)? = tree.first(where: { $0.matchName == "ADBE Time Remapping" })?.kind,
                  let list = stream.child("list"), let data = list.child("ldat"), let header = list.child("lhd3") else {
                XCTAssertNil(layer.timeRemap)
                XCTAssertEqual(layer.sourceTime(at: clock.origin + rate * 0.5), 0.5, accuracy: 0.0001)
                continue
            }
            let keys = Int(header.u32(8))
            XCTAssertEqual(layer.timeRemap?.keyframes.count, keys)
            let base = Double(try XCTUnwrap(stream.child("tdb4")).u32(12))
            let zero = ld.ratio(12) + min(0, rate) / 3000
            for index in 0..<keys {
                let offset = index * Int(header.u32(16))
                let t = zero + rate * Double(data.s32(offset)) / base
                XCTAssertEqual(layer.sourceTime(at: t), data.f64(offset+8), accuracy: 0.0001)
            }
            remaps += 1
            if rate < 0 { reversed += 1 }
            if keys == 1 {
                held += 1
                XCTAssertEqual(layer.sourceTime(at: clock.first), layer.sourceTime(at: clock.last))
            }
        }
        XCTAssertEqual(remaps, 36)
        XCTAssertEqual(held, 23)
        XCTAssertEqual(reversed, 3)
        XCTAssertEqual(stretched, 179)
    }

    func testVectorGroupsKeepTheirLocalOriginsPaintSwitchesAndSizeKeys() throws {
        func vectors(_ file: String) throws -> [(String, [ShapeContent])] {
            let root = try RIFXParser.parse(Data(contentsOf: fixture(file)))
            var output: [(String, [ShapeContent])] = []
            var pending = [root]
            while let chunk = pending.popLast() {
                if chunk.key == "Layr" {
                    guard let group = chunk.child("tdgp"),
                          group.children("tdmn").contains(where: { $0.string == "ADBE Root Vectors Group" }) else { continue }
                    let contents = AEPImporter.vectorContents(AEPImporter.walkGroup(group), timebase: 30720, start: 0)
                    output.append((chunk.child("Utf8")?.string ?? "", contents))
                } else { pending.append(contentsOf: chunk.children) }
            }
            return output
        }
        let shapes = try vectors("shape_source_rect")
        func contents(_ name: String) throws -> [ShapeContent] {
            try XCTUnwrap(shapes.first { $0.0 == name }?.1)
        }
        var star = try XCTUnwrap(try contents("rot_round_star").first?.component)
        XCTAssertEqual(star.radial?.outer.staticValue, 50)
        XCTAssertEqual(star.radial?.inner.staticValue, 20)
        XCTAssertEqual(star.roundness.staticValue, 70)
        XCTAssertEqual(star.radial?.innerRoundness.staticValue, 40)
        let tips = star.base(at: 0).vertices
        XCTAssertEqual(tips.count, 12)
        let tip = try XCTUnwrap(tips.first)
        XCTAssertEqual(tip.point.y, -50, accuracy: 0.0001)
        XCTAssertEqual(tip.outTangent.x, 9.664983, accuracy: 0.0001)
        // Unstroked sourceRectAtTime values recorded in After Effects by
        // py-aep's shape_source_rect_probe.json, independent of our path code.
        for (name, width, height) in [
            ("xf_skew", 97.888504, 66.979446),
            ("skew_rot", 96.448479, 94.941658),
            ("rot_round_star", 97.281204, 96.452957),
            ("star5_round_fill", 95.589737, 91.432667),
            ("ps_k2_p3_r100", 91.705044, 90.719044),
            ("ps_k2_p5.5_r50", 95.880600, 94.847569),
            ("ps_k1_p12_r100", 99.291000, 99.291000)
        ] {
            let c = try XCTUnwrap(try contents(name).first?.component)
            let path = c.base(at: 0).mapped(c.matrix(at: 0))
            let box = path.bounds
            XCTAssertEqual(box.max.x - box.min.x, width, accuracy: 0.01, name)
            XCTAssertEqual(box.max.y - box.min.y, height, accuracy: 0.01, name)
        }
        star.radialValues.outer = Animated(80)
        star.sides = Animated(5.5)
        let partial = try XCTUnwrap(star.base(at: 0).vertices.first)
        XCTAssertEqual(hypot(partial.point.x, partial.point.y), 50, accuracy: 0.0001)
        let polygon = try XCTUnwrap(try contents("ps_k2_p5.5_r50").first?.component)
        XCTAssertEqual(polygon.base(at: 0).vertices.count, 6)
        XCTAssertEqual(try JSONDecoder().decode(ShapeComponent.self, from: JSONEncoder().encode(star)), star)
        let pair = try contents("two_groups")
        XCTAssertEqual(pair.count, 2)
        let ellipse = try XCTUnwrap(pair.last?.component)
        XCTAssertEqual(ellipse.kind, .ellipse)
        XCTAssertEqual(ellipse.matrix(at: 0).columns.2.x, 200, accuracy: 0.001)
        XCTAssertEqual(ellipse.matrix(at: 0).columns.2.y, 100, accuracy: 0.001)
        XCTAssertEqual(try contents("disabled_group").map(\.visible), [true, false])
        let nested = try XCTUnwrap(try contents("nested").first?.component)
        let matrix = nested.matrix(at: 0)
        XCTAssertEqual(matrix.columns.0.x, 1.5 * cos(Double.pi / 6), accuracy: 0.00001)
        XCTAssertEqual(matrix.columns.0.y, 0.5, accuracy: 0.00001)
        XCTAssertEqual(matrix.columns.2.x, 20, accuracy: 0.00001)
        let rect = try XCTUnwrap(try contents("animated_rect").first?.component)
        XCTAssertEqual(rect.size.keyframes.map(\.value), [Vec2(100, 50), Vec2(200, 150)])
        let persisted = try JSONDecoder().decode(ShapeComponent.self, from: JSONEncoder().encode(nested))
        XCTAssertEqual(persisted, nested)
        let edit = try vectors("yuta_edit").flatMap { $0.1 }.compactMap(\.component)
        let eye = try XCTUnwrap(edit.first { $0.kind == .ellipse })
        XCTAssertEqual(eye.position.staticValue.x, -269, accuracy: 1e-9)
        XCTAssertEqual(eye.position.staticValue.y, -18, accuracy: 1e-9)
        XCTAssertFalse(eye.fillOn)
        XCTAssertTrue(eye.stroke.enabled)
        XCTAssertEqual(eye.stroke.width.staticValue, 3)
        XCTAssertEqual(eye.size.staticValue.x, 46, accuracy: 1e-9)
        XCTAssertEqual(eye.size.staticValue.y, 46, accuracy: 1e-9)
        XCTAssertTrue(edit.contains { $0.kind == .path && !$0.path.staticValue.vertices.isEmpty })
    }

    func testEqualAngleKeysTravelOutAndBackInRealProject() throws {
        let root = try RIFXParser.parse(Data(contentsOf: fixture("yuta_edit")))
        var matches = 0
        func visit(_ chunk: RIFXChunk) throws {
            if chunk.key == "tdgp", chunk.children("tdmn").contains(where: { $0.string == "ADBE Rotate Y" }) {
                for prop in AEPImporter.walkGroup(chunk) where prop.matchName == "ADBE Rotate Y" {
                    guard case .value(let c) = prop.kind else { continue }
                    let source = AEPImporter.readValue(c, timebase: 30720, layerStart: 0)
                    let track = AEPImporter.animated(source, fallback: 0.0)
                    for k in track.keyframes where abs(k.time - 28.0 / 30.0) < 0.00001 && k.returnControls != nil {
                        matches += 1
                        // Raw keys 28672 and 45568, outgoing influence 41/62
                        // and zero incoming velocity. The peak is at t = 1/3.
                        let fraction = (4.0 / 9.0) * (41.0 / 62.0) + (2.0 / 9.0) * (5.0 / 6.0) + 1.0 / 27.0
                        let when = k.time + 0.55 * fraction
                        let bytes = try JSONEncoder().encode(track)
                        var saved = try JSONDecoder().decode(Animated<Double>.self, from: bytes)
                        XCTAssertEqual(saved.value(at: when), 0.627240143369175, accuracy: 0.00001)
                        saved.reverseKeys(around: 3)
                        XCTAssertEqual(saved.value(at: 3 - when), 0.627240143369175, accuracy: 0.00001)
                    }
                }
            }
            for child in chunk.children { try visit(child) }
        }
        try visit(root)
        XCTAssertEqual(matches, 1)
    }

    func testSameOpacityReturnUsesDisplayedUnitsAndYieldsToNewEndpoints() {
        let start = AEValue.Key(time: 0, value: [0.5], interpolationOut: 2,
                                inSpeed: 0, inInfluence: 0, outSpeed: 0.8, outInfluence: 0.25)
        var end = start
        end.time = 1
        end.interpolationIn = 2
        end.inInfluence = 0.25
        end.inSpeed = -0.8
        let values = AEValue(staticValue: [0.5], keys: [start,end], expression: nil, isColor: false)
        var track = AEPImporter.animated(values, fallback: 0.0) { $0.map { $0 * 100 } }
        XCTAssertEqual(track.value(at: 0.5), 65, accuracy: 0.00001)
        track.keyframes[1].value = 80
        XCTAssertEqual(track.value(at: 0.5), 65, accuracy: 0.00001)
        track.keyframes[1].value = 90
        XCTAssertEqual(track.value(at: 0.5), 70, accuracy: 0.00001)
    }

    func testIndependentShakeClocksSurviveSavingAndReverseInTheRealEdit() throws {
        let root = try RIFXParser.parse(Data(contentsOf: fixture("yuta_edit")))
        var pairs = 0, samples = 0, worst = 0.0
        func visit(_ chunk: RIFXChunk) throws {
            if chunk.key == "tdgp", chunk.children("tdmn").contains(where: { $0.string == "ADBE Position_0" }) {
                let group = AEPImporter.walkGroup(chunk)
                func axis(_ id: String) -> Animated<Double>? {
                    guard case .value(let c)? = group.first(where: { $0.matchName == id })?.kind else { return nil }
                    let value = AEPImporter.readValue(c, timebase: 30720, layerStart: 0)
                    return AEPImporter.animated(value, fallback: 0.0)
                }
                if let x = axis("ADBE Position_0"), let y = axis("ADBE Position_1"), x.isAnimated && y.isAnimated {
                    pairs += 1
                    let tr = AEProp(matchName: "ADBE Transform Group", kind: .group(group))
                    guard case .value(let fallback)? = tr.find("ADBE Position")?.kind else {
                        XCTFail("Missing combined position fallback")
                        return
                    }
                    let combined = AEPImporter.readValue(fallback, timebase: 30720, layerStart: 0)
                    let xy = try XCTUnwrap(AEPImporter.separatedPosition(tr, combined: combined, timebase: 30720, layerStart: 0))
                    let saved = try JSONEncoder().encode(xy)
                    var reversed = try JSONDecoder().decode(Animated<Vec2>.self, from: saved)
                    XCTAssertEqual(reversed, xy)
                    let first = try XCTUnwrap(xy.keyframes.first).time
                    let last = try XCTUnwrap(xy.keyframes.last).time
                    let sum = first + last
                    reversed.reverseKeys(around: sum)
                    XCTAssertEqual(xy.keyframes.count, Set(x.keyframeTimes + y.keyframeTimes).count)
                    for i in 0...240 {
                        let t = first + (last - first) * Double(i) / 240
                        for point in [xy.value(at: t), reversed.value(at: sum - t)] {
                            let dx = point.x - x.value(at: t), dy = point.y - y.value(at: t)
                            worst = max(worst, hypot(dx, dy))
                            samples += 1
                        }
                    }
                }
            }
            for child in chunk.children { try visit(child) }
        }
        try visit(root)
        XCTAssertEqual(pairs, 13)
        XCTAssertEqual(samples, 6266)
        XCTAssertLessThan(worst, 0.0001)
    }

    func testSignedScaleVelocityAndOppositeAxisHold() {
        var first = AEValue.Key(time: 0, value: [2, 1, 1], interpolationOut: 2,
                                inSpeed: 0, inInfluence: 0.25, outSpeed: -2, outInfluence: 0.25)
        first.yEase = (0, 0.25, 0, 0.25)
        var last = AEValue.Key(time: 1, value: [1, 3, 1], interpolationOut: 1,
                               inSpeed: 0, inInfluence: 0.25, outSpeed: 0, outInfluence: 0.25, interpolationIn: 2)
        last.yEase = (4, 0.25, 0, 0.25)
        let scale = AEPImporter.scaleTrack(AEValue(staticValue: [2,1,1], keys: [first, last], expression: nil, isColor: false))
        XCTAssertEqual(scale.value(at: 0.5).x, 131.25, accuracy: 0.001)
        XCTAssertEqual(scale.value(at: 0.5).y, 162.5, accuracy: 0.001)
        var x = Animated(0.0)
        x.keyframes = [Keyframe(time: 0, value: 3, interpolation: .hold), Keyframe(time: 1, value: 9)]
        var y = Animated(0.0)
        y.keyframes = [Keyframe(time: 0, value: 10), Keyframe(time: 1, value: 20)]
        let motion = AEPImporter.combinedAxes(x, y)
        XCTAssertEqual(motion.value(at: 0.5), Vec2(3, 15))
        XCTAssertEqual(motion.value(at: 1), Vec2(9, 20))
    }

    func testExpressionImports() throws {
        XCTAssertEqual(try load("expression").project.layers[0].transform.opacity.expression, "50")
    }

    func testMixedSourceTextUsesUTF16RunLengthsAndEditableLetterIDs() throws {
        // Reduced COS layout observed in py-aep text_ranges and text_writes.
        func string(_ text: String) -> [UInt8] {
            [40, 254, 255] + text.utf16.flatMap { [UInt8($0 >> 8), UInt8($0 & 255)] } + [41]
        }
        func run(_ font: Int, _ size: Int, _ color: String, _ length: Int, visible: Bool = true) -> String {
            "<< /0 << /0 << /0 () /5 0 /6 << /0 \(font) /1 \(size) /53 << /99 /SimplePaint /0 << /0 1 /1 [ 1 \(color) ] >> >> /56 \(visible) /57 false >> >> >> /1 \(length) >> "
        }
        var bytes: [UInt8] = []
        for face in ["Helvetica", "Arial-BoldMT"] {
            bytes += Array("/CoolTypeFont /0 << /0 ".utf8) + string(face) + Array(" >> ".utf8)
        }
        bytes += Array("/1 [ << /0 << /0 ".utf8) + string("ab😀cd\rZ\r")
        bytes += Array(" /5 << /6 << /0 [ ".utf8)
        bytes += Array(run(0, 36, "1 1 1", 2).utf8)
        bytes += Array(run(1, 90, "1 0 0", 2).utf8)
        bytes += Array(run(0, 36, "0 1 0", 3, visible: false).utf8)
        let prefix = bytes
        bytes += Array((run(0, 36, "0 0 1", 2) + "] >>").utf8)
        let source = try XCTUnwrap(AETextDocument.read(bytes))
        XCTAssertEqual(source.runs.map(\.range), [2..<3, 3..<6, 6..<7])
        var data = TextData(string: source.text, fontSize: 36)
        data.fill = Animated(.white)
        source.applyCharacterRuns(to: &data)
        XCTAssertEqual(data.string, "ab😀cd\nZ")
        XCTAssertNil(data.charStyle(at: 1))
        XCTAssertEqual(data.charStyle(at: 2)?.fontName, "Arial-BoldMT")
        XCTAssertEqual(data.charStyle(at: 2)?.sizePercent, 250)
        XCTAssertEqual(data.baseColor(forCharacter: 2, time: 0), RGBA(1,0,0))
        XCTAssertEqual(data.baseColor(forCharacter: 3, time: 0).a, 0)
        XCTAssertEqual(data.baseColor(forCharacter: 6, time: 0), RGBA(0,0,1))
        data.edit(replacing: 0..<2, with: "A")
        let saved = try JSONDecoder().decode(TextData.self, from: JSONEncoder().encode(data))
        XCTAssertEqual(saved.charStyle(at: 1)?.sizePercent, 250)
        XCTAssertEqual(saved.baseColor(forCharacter: 5, time: 0), RGBA(0,0,1))
        let broken = prefix + Array((run(0, 36, "0 0 1", Int.max) + "] >>").utf8)
        XCTAssertTrue(try XCTUnwrap(AETextDocument.read(broken)).runs.isEmpty)
    }

    func testAuthoredFontIndexFillAndOutlineInRealDocuments() throws {
        func documents(_ name: String) throws -> [AETextDocument] {
            let root = try RIFXParser.parse(Data(contentsOf: fixture(name), options: .mappedIfSafe))
            var result: [AETextDocument] = []
            func walk(_ chunk: RIFXChunk) {
                if chunk.key == "btdk", let doc = AETextDocument.read(Array(chunk.data)) { result.append(doc) }
                chunk.children.forEach(walk)
            }
            walk(root)
            return result
        }
        let ink = try documents("text_ink")
        let first = try XCTUnwrap(ink.first { $0.text == "First value" })
        XCTAssertEqual(first.font, "MyriadPro-Regular")
        XCTAssertEqual(first.size, 36)
        let edit = try documents("yuta_edit")
        let search = try XCTUnwrap(edit.first { $0.text == "Search" })
        XCTAssertEqual(search.size, 39)
        XCTAssertEqual(search.fill, RGBA(0.8, 0.03765, 0.03765))
        XCTAssertTrue(edit.contains { $0.fill == nil && $0.stroke == .white && $0.strokeWidth == 5 })
        XCTAssertTrue(edit.contains { $0.fill == nil && $0.strokeWidth == 7 })
        XCTAssertNil(AETextDocument.read([40,254,255,92]))
    }

    func testRealAEPSourceSoundHasItsOwnTimingAndDefaults() throws {
        let root = try RIFXParser.parse(Data(contentsOf: fixture("yuta_edit")))
        let names = ["ADBE Aud Reverb", "ADBE Aud BT"]
        var sounds: [EffectInstance] = []
        var report = ImportReport()
        func visit(_ chunk: RIFXChunk) {
            if chunk.key == "tdgp", chunk.children("tdmn").contains(where: { names.contains($0.string) }) {
                for prop in AEPImporter.walkGroup(chunk) where names.contains(prop.matchName) {
                    sounds.append(AEPImporter.importEffect(prop, timebase: 24576, layerStart: 0, layer: "Audio", report: &report))
                }
            }
            for child in chunk.children { visit(child) }
        }
        visit(root)
        let rooms = sounds.filter { $0.typeID == "source.ae.v2.ADBE Aud Reverb" }
        let tones = sounds.filter { $0.typeID == "source.ae.v2.ADBE Aud BT" }
        XCTAssertEqual(rooms.count, 23)
        XCTAssertEqual(tones.count, 9)
        XCTAssertTrue(rooms.contains { $0.number("time",0) == 100 && $0.number("dry",0) == 90 })
        XCTAssertTrue(tones.contains { $0.number("bass",0) == -36 && $0.number("treble",0) == -62 })
        XCTAssertEqual(try JSONDecoder().decode([EffectInstance].self, from: JSONEncoder().encode(sounds)), sounds)
    }

    func testDisabledEffectsKeepTheirIndividualSwitchAndSourceData() throws {
        let root = try RIFXParser.parse(Data(contentsOf: fixture("yuta_edit")))
        var off: [EffectInstance] = []
        var count = 0
        var report = ImportReport()
        func visit(_ chunk: RIFXChunk) {
            if chunk.key == "tdgp", chunk.child("sspc") != nil {
                for prop in AEPImporter.walkGroup(chunk) where prop.sourceChunk?.key == "sspc" {
                    count += 1
                    let effect = AEPImporter.importEffect(prop, timebase: 30720, layerStart: 0, layer: "FX", report: &report)
                    if !effect.isEnabled { off.append(effect) }
                }
            }
            for child in chunk.children { visit(child) }
        }
        visit(root)
        XCTAssertEqual(count, 917)
        XCTAssertEqual(off.count, 51)
        XCTAssertEqual(off.filter { $0.imported?.matchName == "ADBE Brightness & Contrast 2" }.count, 26)
        let tile = try XCTUnwrap(off.first { $0.imported?.matchName == "ADBE Tile" })
        let saved = try JSONDecoder().decode(EffectInstance.self, from: JSONEncoder().encode(tile))
        XCTAssertFalse(saved.isEnabled)
        XCTAssertEqual(saved.imported, tile.imported)
        XCTAssertFalse(saved.params.isEmpty)
    }

    func testLumetriReadsSparseSourceFieldsAndPreservesTheArchive() throws {
        let root = try RIFXParser.parse(Data(contentsOf: fixture("yuta_edit")))
        let match = "ADBE Lumetri"
        var grades: [EffectInstance] = []
        var report = ImportReport()
        func visit(_ chunk: RIFXChunk) {
            if chunk.key == "tdgp", chunk.children("tdmn").contains(where: { $0.string == match }) {
                for prop in AEPImporter.walkGroup(chunk) where prop.matchName == match {
                    grades.append(AEPImporter.importEffect(prop, timebase: 24576, layerStart: 0, layer: "Grade", report: &report))
                }
            }
            for child in chunk.children { visit(child) }
        }
        visit(root)
        XCTAssertEqual(grades.count, 13)
        let reopened = try JSONDecoder().decode([EffectInstance].self, from: JSONEncoder().encode(grades))
        XCTAssertEqual(reopened, grades)
        XCTAssertTrue(reopened.allSatisfy { $0.typeID == "source.ae.v2.ADBE Lumetri" && $0.imported?.support == .approximation })
        XCTAssertEqual(reopened.filter { $0.number("temperature", 0) == -16 }.count, 9)
        let warm = try XCTUnwrap(reopened.first { $0.number("temperature", 0) == 8 })
        XCTAssertEqual(warm.number("tint", 0), 5.1202, accuracy: 0.0001)
        XCTAssertEqual(warm.number("contrast", 0), 10)
        XCTAssertEqual(warm.number("shadows", 0), -18)
        XCTAssertEqual(warm.number("whites", 0), -13)
        XCTAssertEqual(warm.number("saturation", 0), 100)
        // These creative adjustments belong to two other grades. The warm
        // grade omits those fields and must not inherit its neighbour's values.
        XCTAssertEqual(warm.number("creativeSat", 0), 100)
        XCTAssertEqual(warm.number("sharpen", 0), 0)
        let sharpened = reopened.filter { $0.number("sharpen", 0) == 100 }
        XCTAssertEqual(sharpened.count, 2)
        XCTAssertEqual(reopened.filter { $0.number("creativeSat", 0) == 99 }.count, 2)
        XCTAssertTrue(sharpened.allSatisfy { $0.number("creativeSat", 0) == 99 && $0.number("temperature", 0) == 0 })
    }

    func testAEAlongPathProjectionsAtStartBetweenKeysAndAfterStopping() throws {
        // py-aep samples/models/layer/auto_orient_probe.json, p00. The sampled
        // AE path has a small subpixel interpolation deviation from a line.
        var p = Project.new(name: "Path", width: 1920, height: 1080, fps: 24, duration: 2)
        p.importedFormat = .afterEffects
        var card = p.makeLayer(name: "Path", content: .solid, size: Vec2(100, 100))
        card.transform.autoOrient = true
        card.transform.position.keyframes = [Keyframe(time: 0, value: Vec2(200, 200)),
                                              Keyframe(time: 1, value: Vec2(800, 500))]
        let flat = [Vec2(177.6393,132.918), Vec2(327.6406,207.9186), Vec2(477.644,282.9203),
                    Vec2(777.6393,432.918), Vec2(777.6393,432.918)]
        let spatial = [Vec2(251.9328,158.266), Vec2(378.6629,220.5647), Vec2(515.5432,287.8531),
                       Vec2(825.0369,439.9956), Vec2(825.0369,439.9956)]
        for is3D in [false, true] {
            card.is3D = is3D
            if is3D {
                card.transform.sourcePath3D = true
                card.transform.positionZ.keyframes = [Keyframe(time: 0, value: 0), Keyframe(time: 1, value: -400)]
            }
            p.layers = [card]
            let project = try JSONDecoder().decode(Project.self, from: JSONEncoder().encode(p))
            for (i, time) in [0.0,0.25,0.5,1,1.5].enumerated().reversed() {
                let frame = Renderer.resolveParenting(project, time: time)
                let lens = Renderer.activeCamera(frame, time: time)
                let m = is3D ? Renderer.layerHomography(frame.layers[0], camera: lens, time: time, renderScale: 1)
                             : Renderer.layerMatrix(frame.layers[0], time: time, renderScale: 1)
                let point = m * SIMD3<Double>(-50,-50,1)
                let expected = is3D ? spatial[i] : flat[i]
                XCTAssertEqual(point.x / point.z, expected.x, accuracy: 0.01)
                XCTAssertEqual(point.y / point.z, expected.y, accuracy: 0.01)
            }
        }
    }

    func testSourceChildrenRespectAnimatedAnchorHoldBeforeAndAfterReload() throws {
        var p = Project.new(name: "Moving pivot", width: 200, height: 200, fps: 24, duration: 2)
        p.importedFormat = .afterEffects
        var parent = p.makeLayer(name: "Pivot", content: .solid, size: Vec2(50, 50))
        parent.transform.position = Animated(Vec2(100, 100))
        parent.transform.scale = Animated(Vec2(200, 50))
        parent.transform.sourceChildrenUseOrigin = true
        var key = Keyframe(time: 0, value: Vec2(0, 0))
        key.interpolation = .hold
        parent.transform.anchor.keyframes = [key, Keyframe(time: 1, value: Vec2(20, 8))]
        var subject = p.makeLayer(name: "Type", content: .solid, size: Vec2(12, 12))
        subject.parentID = parent.id
        subject.transform.position = Animated(Vec2(4, 8))
        p.layers = [subject, parent]
        var saved = try JSONDecoder().decode(Project.self, from: JSONEncoder().encode(p))
        for spatial in [false, true] {
            saved.layers[0].is3D = spatial
            saved.layers[1].is3D = spatial
            for (time, expected) in [(0.0, Vec2(108, 104)), (0.999, Vec2(108, 104)),
                                     (1.0, Vec2(68, 100)), (0.5, Vec2(108, 104))] {
                let resolved = Renderer.resolveParenting(saved, time: time)
                let pos = resolved.layers[0].transform.position.value(at: time)
                XCTAssertEqual(pos.x, expected.x, accuracy: 0.0001)
                XCTAssertEqual(pos.y, expected.y, accuracy: 0.0001)
                let basis = try XCTUnwrap(Renderer.parentAffine(parent.id, in: saved, time: time))
                let hit = basis.m * SIMD3<Double>(4, 8, 1)
                XCTAssertEqual(hit.x, expected.x, accuracy: 0.0001)
                XCTAssertEqual(hit.y, expected.y, accuracy: 0.0001)
            }
        }
        saved.layers[1].transform.sourceChildrenUseOrigin = nil
        let legacy = Renderer.resolveParenting(saved, time: 1)
        XCTAssertEqual(legacy.layers[0].transform.position.value(at: 1), Vec2(108, 104))
    }

    func testIndexRangeFollowsLettersAfterRewriteAndSmoothnessIsEditable() throws {
        func scalar(_ name: String, _ value: Double) -> AEProp {
            var header = Data(count: 124)
            header[3] = 1
            var data = Data(count: 40)
            withUnsafeBytes(of: value.bitPattern.bigEndian) { data.replaceSubrange(0..<8, with: $0) }
            return AEProp(matchName: "ADBE Text " + name, kind: .value(RIFXChunk(
                id: "LIST", listType: "tdbs", data: Data(), children: [
                    RIFXChunk(id: "tdb4", listType: nil, data: header, children: []),
                    RIFXChunk(id: "cdat", listType: nil, data: data, children: [])])))
        }
        let range = AEProp(matchName: "ADBE Text Selector", kind: .group([
            scalar("Range Units", 2), scalar("Index Start", 1), scalar("Index End", 3.25),
            scalar("Index Offset", 1), scalar("Percent End", 100), scalar("Selector Smoothness", 0)
        ]))
        let properties = AEProp(matchName: "ADBE Text Animator Properties", kind: .group([scalar("Opacity", 0)]))
        let group = AEProp(matchName: "ADBE Text Animator", kind: .group([properties, range]))
        let animator = try XCTUnwrap(TextAnimatorImport.animator(group, timebase: 24, layerStart: 0))
        let saved = try JSONEncoder().encode(animator.selector)
        var s = try JSONDecoder().decode(TextSelector.self, from: saved)
        XCTAssertEqual(s.indexUnits, true)
        for count in [5, 17, 100] {
            let amounts = (0..<count).map { SelectorMath.amount(s, index: $0, count: count, time: 0) }
            XCTAssertEqual(amounts.indices.filter { amounts[$0] > 0 }, [2, 3])
        }
        s.edgeSmoothness = Animated(100)
        XCTAssertEqual(SelectorMath.amount(s, index: 4, count: 17, time: 0), 0.25, accuracy: 0.0001)
        s.edgeSmoothness = Animated(50)
        XCTAssertEqual(SelectorMath.amount(s, index: 4, count: 17, time: 0), 0, accuracy: 0.0001)
    }

    func testSetMatteResolvesForwardLinkWithoutMovingOrRevealingSource() throws {
        guard let renderer = Renderer.shared else { throw XCTSkip("SKIP-GPU") }
        var project = Project.new(name: "Stencil", width: 96, height: 96, fps: 30, duration: 2,
                                  background: RGBA(0, 0, 0, 0))
        var art = project.makeLayer(name: "Art", content: .solid, size: Vec2(80, 80))
        art.fill = Animated(.white)
        var guide = project.makeLayer(name: "Red", content: .solid, size: Vec2(20, 20))
        guide.isVisible = false
        guide.fill = Animated(RGBA(1, 0, 0))
        guide.transform.position = Animated(Vec2(500, 500))
        var data = Data(count: 40)
        withUnsafeBytes(of: Double(2).bitPattern.bigEndian) { data.replaceSubrange(0..<8, with: $0) }
        var header = Data(count: 124)
        header[3] = 1
        let prop = RIFXChunk(id: "LIST", listType: "tdbs", data: Data(), children: [
            RIFXChunk(id: "tdb4", listType: nil, data: header, children: []),
            RIFXChunk(id: "cdat", listType: nil, data: data, children: [])])
        let input = AEProp(matchName: "ADBE Set Matte3-0001", kind: .value(prop))
        let group = AEProp(matchName: "ADBE Set Matte3", kind: .group([input]))
        var report = ImportReport()
        art.effects = [AEPImporter.importEffect(group, timebase: 24, layerStart: 0, layer: "Art", report: &report)]
        project.layers = [art, guide]
        AEPImporter.resolveLayerControls(&project.layers, slots: [2: guide.id])
        var matte = try XCTUnwrap(project.layers.first?.effects.first)
        XCTAssertEqual(matte.text?["layer"], guide.id.uuidString)
        XCTAssertEqual(matte.choice("channel"), 3)
        func alpha(_ x: Int) throws -> UInt8 {
            project.layers[0].effects = [matte]
            let pixels = try XCTUnwrap(renderer.renderPixels(project: project, time: 0.5, preserveAlpha: true,
                                                              mediaURL: { URL(fileURLWithPath: $0) }))
            return pixels.rgba[(48 * 96 + x) * 4 + 3]
        }
        XCTAssertEqual(try alpha(20), 255)
        matte.params["stretch"] = .toggle(false)
        XCTAssertEqual(try alpha(20), 0)
        XCTAssertEqual(try alpha(48), 255)
        matte.params["channel"] = .choice(1)
        XCTAssertEqual(try alpha(48), 0)
        matte.params["invert"] = .toggle(true)
        XCTAssertEqual(try alpha(48), 255)
        matte.params["channel"] = .choice(0)
        XCTAssertEqual(try alpha(48), 0)
        matte.text = nil
        XCTAssertEqual(try alpha(48), 255)
        XCTAssertFalse(project.layers[1].isVisible)
    }

    func testSavedOperatorEnvelopesAndPickedScreens() throws {
        let root = try RIFXParser.parse(Data(contentsOf: fixture("yuta_edit")))
        let ids: Set<String> = ["Keylight 906", "Videocopilot Twitch"]
        var effects: [EffectInstance] = []
        var report = ImportReport()
        func visit(_ chunk: RIFXChunk) {
            if chunk.key == "tdgp", chunk.children("tdmn").contains(where: { ids.contains($0.string) }) {
                for prop in AEPImporter.walkGroup(chunk) where ids.contains(prop.matchName) {
                    effects.append(AEPImporter.importEffect(prop, timebase: 30720, layerStart: 1.5,
                                                            layer: "Plate", report: &report))
                }
            }
            for child in chunk.children { visit(child) }
        }
        visit(root)
        let saved = try JSONDecoder().decode([EffectInstance].self, from: JSONEncoder().encode(effects))
        XCTAssertEqual(effects, saved)
        let keys = saved.filter { $0.typeID == "source.ae.v2.Keylight 906" }
        XCTAssertEqual(keys.count, 44)
        XCTAssertTrue(keys.contains { $0.number("balance", 0) == 0 })
        XCTAssertTrue(keys.contains { abs($0.color("screen", 0).g * 255 - 215) < 0.01 })
        let bursts = saved.filter { $0.typeID == "source.ae.v2.Videocopilot Twitch" }
        XCTAssertEqual(bursts.count, 80)
        let burst = try XCTUnwrap(bursts.first { item in
            guard case .number(let a)? = item.params["amount"] else { return false }
            return a.keyframes.map(\.value) == [180, 0]
        })
        XCTAssertEqual(burst.imported?.phaseOrigin, 1.5)
        XCTAssertTrue(burst.bool("slide"))
        XCTAssertTrue(burst.bool("blur"))
        XCTAssertTrue(bursts.contains { $0.number("direction", 0) == 25 })
        XCTAssertTrue(saved.allSatisfy { $0.imported?.support == .approximation })
    }

    func testKeyedPlateAndBurstAreSeekableAndPreserveCoverage() throws {
        guard let renderer = Renderer.shared else { throw XCTSkip("SKIP-GPU") }
        var project = Project.new(name: "Plate", width: 96, height: 96, fps: 30, duration: 2,
                                  background: RGBA(0, 0, 0, 0))
        var plate = project.makeLayer(name: "Green", content: .solid, size: Vec2(64, 64))
        plate.fill = Animated(RGBA(0, 1, 0, 1))
        func pixels(_ e: EffectInstance?, _ time: Double = 0) throws -> [UInt8] {
            plate.effects = e.map { [$0] } ?? []
            project.layers = [plate]
            return try XCTUnwrap(renderer.renderPixels(project: project, time: time, preserveAlpha: true,
                                                        mediaURL: { URL(fileURLWithPath: $0) })).rgba
        }
        let alpha = (48 * 96 + 48) * 4 + 3
        let original = try pixels(nil)
        var key = ImportedEffectRenderers.sourceScreenKey.makeInstance()
        key.params["screen"] = .color(Animated(RGBA(0, 1, 0)))
        XCTAssertEqual(try pixels(key)[alpha], 0)
        key.params["softness"] = .number(Animated(3))
        XCTAssertEqual(try pixels(key)[alpha], 0)
        key.params["screen"] = .color(Animated(RGBA(0, 0, 1)))
        XCTAssertEqual(try pixels(key)[alpha], 255)
        XCTAssertEqual(try pixels(key)[3], 0)
        var burst = ImportedEffectRenderers.sourceTwitch.makeInstance()
        burst.params["slide"] = .toggle(true)
        XCTAssertEqual(try pixels(burst), original)
        // Mirroring a constant green field cannot reveal the displacement.
        // Use interior edges and nonzero red and blue for the channel split.
        plate.content = .shape(.star)
        plate.sides = Animated(5)
        plate.fill = Animated(RGBA(1,0.45,0.8))
        let stationary = try pixels(nil)
        XCTAssertEqual(try pixels(burst), stationary)
        burst.params["amount"] = .number(Animated(100))
        burst.params["distance"] = .number(Animated(18))
        burst.params["split"] = .number(Animated(20))
        let first = try pixels(burst, 0.1)
        XCTAssertTrue(first != stationary, "Slide must move the subject")
        XCTAssertTrue(try pixels(burst, 0.7) != first, "Source phase must advance")
        XCTAssertEqual(try pixels(burst, 0.1), first)
    }

    func testImportedOpticsKeepSourceControlsAndRealOverRangeKeys() throws {
        let root = try RIFXParser.parse(Data(contentsOf: fixture("yuta_edit")))
        var effects = [EffectInstance]()
        var report = ImportReport()
        let ids: Set<String> = ["BCC3Directional Blur", "PEDG", "S_BlurMoCurves",
                                "S_DropShadow", "S_Invert", "S_EdgeDetect", "S_Vignette",
                                "Universe_Generators_Gradient_Ra", "Universe_Utilities_Unmult_Premi",
                                "CC Jaws", "CC Toner"]
        func visit(_ chunk: RIFXChunk) {
            if chunk.key == "tdgp", chunk.children("tdmn").contains(where: { ids.contains($0.string) }) {
                for prop in AEPImporter.walkGroup(chunk) where ids.contains(prop.matchName) {
                    effects.append(AEPImporter.importEffect(prop, timebase: 30720, layerStart: 0,
                                                            layer: "Optics", report: &report))
                }
            }
            for child in chunk.children { visit(child) }
        }
        visit(root)
        XCTAssertEqual(effects.count, 190)
        let saved = try JSONDecoder().decode([EffectInstance].self, from: JSONEncoder().encode(effects))
        XCTAssertEqual(saved, effects)
        let toner = saved.filter { $0.typeID == "source.ae.v2.CC Toner" }
        XCTAssertEqual(toner.count, 2)
        XCTAssertTrue(toner.contains { abs($0.number("blend", 0) - 97) < 0.01 })
        let jaws = try XCTUnwrap(saved.first { $0.typeID == "source.ae.v2.CC Jaws" })
        XCTAssertEqual(jaws.number("height", 0), 0)
        guard case .number(let completion)? = jaws.params["progress"] else { return XCTFail("Missing jaws animation") }
        XCTAssertEqual(completion.keyframes.count, 19)
        XCTAssertEqual(try XCTUnwrap(completion.keyframes.first).value, 39, accuracy: 0.01)
        let ramps = saved.filter { $0.typeID == "source.ae.v2.Universe_Generators_Gradient_Ra" }
        XCTAssertEqual(ramps.count, 13)
        XCTAssertTrue(ramps.contains { $0.point("to", 0).x > 1.2 })
        XCTAssertTrue(ramps.contains { $0.point("to", 0).y < -0.09 })
        let keys = saved.filter { $0.typeID == "source.ae.v2.Universe_Utilities_Unmult_Premi" }
        XCTAssertEqual(keys.count, 9)
        XCTAssertTrue(keys.contains { $0.bool("invert") })
        let shadows = saved.filter { $0.typeID == "source.ae.v2.S_DropShadow" }
        XCTAssertEqual(shadows.count, 11)
        XCTAssertTrue(shadows.contains { abs($0.number("opacity", 0) - 0.56) < 0.001 && $0.number("blur", 0) == 75 })
        let vignettes = saved.filter { $0.typeID == "source.ae.v2.S_Vignette" }
        XCTAssertEqual(vignettes.count, 5)
        XCTAssertTrue(vignettes.contains {
            if case .number(let radius)? = $0.params["radius"] { return !radius.keyframes.isEmpty }
            return false
        })
        XCTAssertTrue(vignettes.contains { abs($0.number("width", 0) - 0.84) < 0.001 })
        let edges = saved.filter { $0.typeID == "source.ae.v2.S_EdgeDetect" }
        XCTAssertEqual(edges.count, 6)
        XCTAssertTrue(edges.contains { $0.choice("mode") == 2 && abs($0.number("threshold", 0) - 0.03) < 0.001 })
        let negatives = saved.filter { $0.typeID == "source.ae.v2.S_Invert" }
        XCTAssertEqual(negatives.count, 4)
        XCTAssertTrue(negatives.allSatisfy { $0.bool("luma") && $0.bool("chroma") })
        XCTAssertTrue(saved.allSatisfy { $0.imported?.support == .approximation })
        let moves = saved.filter { $0.typeID == "source.ae.v2.S_BlurMoCurves" }
        XCTAssertEqual(moves.count, 26)
        for effect in moves {
            XCTAssertEqual(effect.imported?.support, .approximation)
            XCTAssertEqual(effect.choice("wrapX"), 2)
            XCTAssertEqual(effect.choice("wrapY"), 2)
            XCTAssertEqual(effect.number("z", 0), 1)
            guard case .number(let x)? = effect.params["x"] else { return XCTFail("Missing Shift X") }
            XCTAssertEqual(x.keyframes.map(\.value), [200,-50,10,0])
        }
        let glows = saved.filter { $0.typeID == "source.ae.v2.PEDG" }
        XCTAssertEqual(glows.count, 61)
        XCTAssertTrue(glows.allSatisfy { $0.imported?.support == .approximation })
        let warm = try XCTUnwrap(glows.first { $0.number("radius", 0) == 260 && abs($0.number("exposure", 0) - 0.49) < 0.001 })
        XCTAssertEqual(warm.number("threshold", 0), 50)
        XCTAssertTrue(glows.contains { $0.bool("tintOn") })
        let streaks = saved.filter { $0.typeID == "source.ae.v2.BCC3Directional Blur" }
        XCTAssertEqual(streaks.count, 52)
        XCTAssertTrue(streaks.contains { item in
            guard case .number(let amount)? = item.params["amount"] else { return false }
            return amount.keyframes.map(\.value) == [211, 0]
        })
    }

    func testCurveExposureFollowsSourceFrameRateAndLeavesStaticPoseSharp() throws {
        var e = ImportedEffectRenderers.sourceMotionCurves.makeInstance()
        func taps() -> [SIMD4<Float>] {
            ImportedEffectRenderers.motionCurveTaps(e, time: 0.5, size: SIMD2(640,360), origin: SIMD2(10,9), unit: 1)
        }
        XCTAssertEqual(taps(), [SIMD4(1,0,0,0)])
        e.params["x"] = .number(Animated(50))
        XCTAssertEqual(taps(), [SIMD4(1,0,-50,0)])
        var x = Animated(0.0)
        x.keyframes = [Keyframe(time: 0, value: 0), Keyframe(time: 1, value: 600)]
        e.params["x"] = .number(x)
        e.text = ["ae.sourceFPS": "60"]
        let samples = taps()
        XCTAssertGreaterThan(samples.count, 1)
        XCTAssertEqual((samples.first!.z + samples.last!.z) / 2, -300, accuracy: 0.001)
        e.params["mode"] = .choice(1)
        let blur = taps()
        XCTAssertEqual(blur.first!.z, -blur.last!.z, accuracy: 0.001)
        e.text = ["ae.sourceFPS": "30"]
        XCTAssertGreaterThan(taps().first!.z, blur.first!.z * 1.8)
        e.params["offset"] = .number(Animated(0.5))
        XCTAssertLessThan(taps().first!.z, 0)
        e.params["shutter"] = .number(Animated(0))
        XCTAssertEqual(taps(), [SIMD4(1,0,0,0)])
        e.params["shutter"] = .number(Animated(2))
        e.params["offset"] = .number(Animated(0))
        // A reversal can have identical endpoints but still produce an exposure.
        x.keyframes = [Keyframe(time: 0.48, value: 0), Keyframe(time: 0.49, value: 150),
                       Keyframe(time: 0.5, value: 0)]
        e.params["x"] = .number(x)
        XCTAssertEqual(taps().count, 48)
        XCTAssertLessThan(taps().map(\.z).min()!, -120)
    }

    func testCurveExposureUsesSourceEdgesOnMetal() throws {
        guard let renderer = Renderer.shared else { throw XCTSkip("SKIP-GPU") }
        var p = Project.new(name: "Travel", width: 96, height: 96, fps: 30, duration: 2, background: RGBA(0,0,0,0))
        var item = p.makeLayer(name: "Card", content: .solid, size: Vec2(64,64))
        item.fill = Animated(RGBA(0.4,0.6,1,1))
        var e = ImportedEffectRenderers.sourceMotionCurves.makeInstance()
        func pixels() throws -> [UInt8] {
            item.effects = [e]
            p.layers = [item]
            return try XCTUnwrap(renderer.renderPixels(project: p, time: 0.5, preserveAlpha: true,
                                                       mediaURL: { URL(fileURLWithPath: $0) })).rgba
        }
        let initial = try pixels()
        let index = (48*96+24)*4+3
        XCTAssertEqual(initial[index], 255)
        e.params["x"] = .number(Animated(16))
        XCTAssertEqual(try pixels()[index], 0)
        e.params["wrapX"] = .choice(2)
        XCTAssertEqual(try pixels()[index], 255)
        e.params["mode"] = .choice(1)
        XCTAssertEqual(try pixels(), initial)
    }

    func testGradientAndBlocksUseSourceScaleAndRetainArtworkCoverage() throws {
        // effect_param_defaults.aep and its AE property dump pair a normalized
        // start position with (100,200) on a 1920 by 1080 source.
        var data = Data(count: 40)
        for (i, value) in [100.0 / 1920, 200.0 / 1080].enumerated() {
            withUnsafeBytes(of: value.bitPattern.bigEndian) { data.replaceSubrange(i*8..<(i*8 + 8), with: $0) }
        }
        var header = Data(count: 124)
        header[3] = 2
        let child = RIFXChunk(id: "LIST", listType: "tdbs", data: Data(), children: [
            RIFXChunk(id: "tdb4", listType: nil, data: header, children: []),
            RIFXChunk(id: "cdat", listType: nil, data: data, children: [])])
        let property = AEProp(matchName: "ADBE Ramp-0001", kind: .value(child))
        let group = AEProp(matchName: "ADBE Ramp", kind: .group([property]))
        var report = ImportReport()
        let ramp = AEPImporter.importEffect(group, timebase: 24, layerStart: 0, layer: "Ramp", report: &report)
        XCTAssertEqual(ramp.point("from", 0).x * 1920, 100, accuracy: 1e-6)
        XCTAssertEqual(ramp.point("from", 0).y * 1080, 200, accuracy: 1e-6)
        XCTAssertEqual(ramp.point("to", 0), Vec2(0.5, 1))

        let renderer = try XCTUnwrap(Renderer.shared)
        var project = Project.new(name: "Mask", width: 80, height: 80, fps: 30, duration: 1,
                                  background: RGBA(0,0,0,0))
        var dot = project.makeLayer(name: "Circle", content: .shape(.ellipse), size: Vec2(60,60))
        dot.fill = Animated(.white)
        func pixels(_ fx: [EffectInstance], _ time: Double = 0) throws -> [UInt8] {
            dot.effects = fx
            project.layers = [dot]
            return try XCTUnwrap(renderer.renderPixels(project: project, time: time, preserveAlpha: true,
                                                        mediaURL: { URL(fileURLWithPath: $0) })).rgba
        }
        let result = try pixels([ramp])
        XCTAssertEqual(result[(13 * 80 + 13) * 4 + 3], 0)
        XCTAssertGreaterThan(result[(60 * 80 + 40) * 4], result[(20 * 80 + 40) * 4])
        var blocks = ImportedEffectRenderers.sourceBlockDissolve.makeInstance()
        blocks.params["width"] = .number(Animated(5))
        blocks.params["height"] = .number(Animated(3))
        XCTAssertEqual(try pixels([ramp, blocks]), result)
        blocks.params["progress"] = .number(Animated(45))
        let mid = try pixels([ramp, blocks])
        XCTAssertEqual(try pixels([ramp, blocks], 0.5), mid)
        let alpha = stride(from: 3, to: mid.count, by: 4).filter { mid[$0] > 128 }.count
        XCTAssertTrue((800...2150).contains(alpha))
        blocks.params["progress"] = .number(Animated(100))
        XCTAssertTrue(try pixels([ramp, blocks]).allSatisfy { $0 == 0 })
    }

    func testSourceWipesUseLayerSpaceAndRemovePremultipliedColor() throws {
        let renderer = try XCTUnwrap(Renderer.shared)
        var project = Project.new(name: "Wipes", width: 112, height: 80, fps: 30, duration: 1,
                                  background: RGBA(0,0,0,0))
        var card = project.makeLayer(name: "Plate", content: .solid, size: Vec2(80,48))
        card.fill = Animated(.white)
        func pixels(_ fx: EffectInstance) throws -> [UInt8] {
            card.effects = [fx]
            project.layers = [card]
            return try XCTUnwrap(renderer.renderPixels(project: project, time: 0, preserveAlpha: true,
                                                       mediaURL: { URL(fileURLWithPath: $0) })).rgba
        }
        func alpha(_ frame: [UInt8], _ x: Int, _ y: Int) -> UInt8 { frame[(y * 112 + x) * 4 + 3] }
        for source in ["ADBE Linear Wipe", "ADBE Radial Wipe", "ADBE Venetian Blinds"] {
            let def = try XCTUnwrap(ImportedEffectRenderers.afterEffects(source))
            var fx = def.makeInstance()
            XCTAssertEqual(fx.typeID, ImportedEffectRenderers.afterEffectsTypeID(source))
            XCTAssertEqual(alpha(try pixels(fx), 55, 38), 255)
            fx.params["progress"] = .number(Animated(50))
            if source == "ADBE Linear Wipe" {
                let frame = try pixels(fx)
                XCTAssertEqual(alpha(frame, 30, 40), 0)
                XCTAssertEqual(alpha(frame, 75, 40), 255)
                fx.params["feather"] = .number(Animated(24))
                let soft = try pixels(fx)
                XCTAssertTrue((1...126).contains(Int(alpha(soft, 51, 40))))
                XCTAssertTrue((129...254).contains(Int(alpha(soft, 60, 40))))
            } else if source == "ADBE Radial Wipe" {
                fx.params["center"] = .point(Animated(Vec2(0.25, 0.5)))
                let clockwise = try pixels(fx)
                XCTAssertEqual(alpha(clockwise, 26, 36), 255)
                XCTAssertEqual(alpha(clockwise, 46, 36), 0)
                fx.params["direction"] = .choice(1)
                XCTAssertEqual(alpha(try pixels(fx), 46, 36), 255)
                fx.params["direction"] = .choice(2)
                let both = try pixels(fx)
                XCTAssertEqual(alpha(both, 26, 30), 0)
                XCTAssertEqual(alpha(both, 46, 50), 255)
            } else {
                fx.params["width"] = .number(Animated(10))
                let stripes = try pixels(fx)
                for x in 0..<8 {
                    XCTAssertEqual(alpha(stripes, 18 + 10 * x, 40), 0)
                    XCTAssertEqual(alpha(stripes, 23 + 10 * x, 40), 255)
                }
                fx.params["width"] = .number(Animated(1))
                XCTAssertEqual(Double(alpha(try pixels(fx), 52, 40)), 128, accuracy: 2)
            }
            fx.params["progress"] = .number(Animated(100))
            XCTAssertTrue(try pixels(fx).allSatisfy { $0 == 0 })
        }
    }

    func testPlanarArtworkAndAdjustmentsDivideSourceDepthRuns() throws {
        var p = Project.new(name: "Order", width: 96, height: 96, fps: 30, duration: 1,
                            background: RGBA(0, 0, 0, 0))
        p.importedFormat = .afterEffects
        var back = p.makeLayer(name: "Behind title", content: .solid, size: Vec2(96,96))
        back.fill = Animated(RGBA(1,0,0))
        back.is3D = true
        back.transform.positionZ = Animated(-30)
        var title = p.makeLayer(name: "Flat", content: .solid, size: Vec2(96,96))
        title.fill = Animated(RGBA(0,1,0))
        var front = p.makeLayer(name: "Above title", content: .solid, size: Vec2(96,96))
        front.is3D = true
        front.transform.positionZ = Animated(30)
        front.fill = Animated(RGBA(0,0,1))
        p.layers = [front, title, back]
        let camera = Renderer.activeCamera(p, time: 0)
        func order(_ layers: [Layer]) -> [UUID] {
            Renderer.drawOrderAE(layers, camera: camera, time: 0).filter { !$0.isNull }.map(\.id)
        }
        XCTAssertEqual(order(p.layers), [back.id, title.id, front.id])
        XCTAssertEqual(order([front, back]), [front.id, back.id])
        var control = title
        control.isNull = true
        XCTAssertEqual(order([front, control, back]), [front.id, back.id])
        title.content = .adjustment
        title.is3D = true
        let bins = Renderer.compositionBins([front, title, back], time: 0)
        XCTAssertNotEqual(bins[front.id], bins[back.id])
        XCTAssertEqual(order([front, title, back]), [back.id, title.id, front.id])
        let native = Renderer.drawOrder(p.layers, camera: camera, time: 0)
        XCTAssertEqual(native.last?.id, back.id)
        guard let renderer = Renderer.shared else { throw XCTSkip("SKIP-GPU") }
        func center(_ scene: Project) throws -> [UInt8] {
            let rendered = try XCTUnwrap(renderer.renderPixels(project: scene, time: 0, preserveAlpha: true,
                                                               mediaURL: { URL(fileURLWithPath: $0) }))
            let i = (48 * 96 + 48) * 4
            return Array(rendered.rgba[i..<(i + 4)])
        }
        let separated = try center(p)
        XCTAssertGreaterThan(separated[2], 240)
        XCTAssertLessThan(separated[0], 10)
        p.layers = [front, back]
        let connected = try center(p)
        XCTAssertGreaterThan(connected[0], 240)
        XCTAssertLessThan(connected[2], 10)
    }

    func testRealCCSphereUsesSourceDefaultsAndRotatesAllSixWays() throws {
        let root = try RIFXParser.parse(Data(contentsOf: fixture("effects")))
        var report = ImportReport()
        var spheres = [EffectInstance]()
        func visit(_ chunk: RIFXChunk) {
            if chunk.key == "tdgp", chunk.children("tdmn").contains(where: { $0.string == "CC Sphere" }) {
                for prop in AEPImporter.walkGroup(chunk) where prop.matchName == "CC Sphere" {
                    spheres.append(AEPImporter.importEffect(prop, timebase: 30720, layerStart: 0,
                                                            layer: "Sphere", report: &report))
                }
            }
            for child in chunk.children { visit(child) }
        }
        visit(root)
        let sphere = try XCTUnwrap(spheres.first)
        XCTAssertEqual(sphere.typeID, "source.ae.v2.CC Sphere")
        XCTAssertEqual(sphere.number("radius", 0), 200)
        XCTAssertEqual(sphere.number("direction", 0), -85)
        XCTAssertEqual(sphere.point("offset", 0), Vec2(0.5, 0.5))
        XCTAssertEqual(try JSONDecoder().decode(EffectInstance.self, from: JSONEncoder().encode(sphere)), sphere)
        var seen = [SIMD4<Float>]()
        for order in 0..<6 {
            let inverse = ImportedEffectRenderers.sphereInverse(x: 0.4, y: -1.2, z: 0.79, order: order)
            let normal = inverse * SIMD4<Float>(0, 0, 1, 0)
            XCTAssertEqual(simd_length(normal), 1, accuracy: 0.00001)
            XCTAssertTrue(seen.allSatisfy { simd_distance($0, normal) > 0.00001 })
            seen.append(normal)
        }
    }

    func testSourceSphereSamplesBothSidesAndKeepsTheOffsetInLayerSpace() throws {
        guard let renderer = Renderer.shared else { throw XCTSkip("SKIP-GPU") }
        var p = Project.new(name: "Wrap", width: 96, height: 96, fps: 30, duration: 1,
                            background: RGBA(0, 0, 0, 0))
        var strip = p.makeLayer(name: "Strip", content: .solid, size: Vec2(48, 96))
        strip.fill = Animated(.white)
        p.layers = [strip]
        var scene = Project.new(name: "Sphere", width: 96, height: 96, fps: 30, duration: 1,
                                background: RGBA(0, 0, 0, 0))
        scene.precomps = [p]
        var globe = scene.makeLayer(name: "Globe", content: .precomp(id: p.id), size: Vec2(96, 96))
        var fx = ImportedEffectRenderers.sourceSphere.makeInstance()
        fx.params["radius"] = .number(Animated(22))
        fx.params["offset"] = .point(Animated(Vec2(0.25,0.5)))
        func alpha(_ face: Int, _ rotation: Double, _ x: Int = 24) throws -> UInt8 {
            fx.params["render"] = .choice(face)
            fx.params["ry"] = .number(Animated(rotation))
            globe.effects = [fx]
            scene.layers = [globe]
            let pixels = try XCTUnwrap(renderer.renderPixels(project: scene, time: 0, preserveAlpha: true,
                                                               mediaURL: { URL(fileURLWithPath: $0) }))
            return pixels.rgba[(48 * 96 + x) * 4 + 3]
        }
        XCTAssertEqual(try alpha(1, 0), 255)
        XCTAssertEqual(try alpha(2, 0), 0)
        XCTAssertEqual(try alpha(1, 180), 0)
        XCTAssertEqual(try alpha(2, 180), 255)
        XCTAssertEqual(try alpha(0, 180), 255)
        XCTAssertEqual(try alpha(0, 0, 48), 0)
    }

    func testSourceFinishingRespectsOpacityCenterAndMode() throws {
        guard let renderer = Renderer.shared else { throw XCTSkip("SKIP-GPU") }
        var project = Project.new(name: "Finishing", width: 96, height: 96, fps: 30, duration: 1,
                                  background: RGBA(0, 0, 0, 0))
        var layer = project.makeLayer(name: "Plate", content: .solid, size: Vec2(96, 96))
        layer.fill = Animated(.white)
        func pixels(_ effect: EffectInstance) throws -> [UInt8] {
            layer.effects = [effect]
            project.layers = [layer]
            return try XCTUnwrap(renderer.renderPixels(project: project, time: 0.5, preserveAlpha: true,
                                                        mediaURL: { URL(fileURLWithPath: $0) })).rgba
        }
        let center = (48 * 96 + 48) * 4
        var jaws = ImportedEffectRenderers.sourceJaws.makeInstance()
        jaws.params["progress"] = .number(Animated(50))
        jaws.params["height"] = .number(Animated(0))
        let split = try pixels(jaws)
        XCTAssertEqual(split[center + 3], 0)
        XCTAssertEqual(split[3], 255)
        XCTAssertEqual(split[(48 * 96 + 2) * 4 + 3], 0)
        jaws.params["angle"] = .number(Animated(90))
        let rotated = try pixels(jaws)
        XCTAssertEqual(rotated[(48 * 96 + 2) * 4 + 3], 255)
        var toner = ImportedEffectRenderers.sourceToner.makeInstance()
        toner.params["high"] = .color(Animated(RGBA(0,1,0)))
        let mapped = try pixels(toner)
        XCTAssertEqual(mapped[center], 0)
        XCTAssertEqual(mapped[center + 1], 255)
        var key = ImportedEffectRenderers.sourceUnmult.makeInstance()
        let opaque = try pixels(key)
        XCTAssertEqual(opaque[center + 3], 255)
        key.params["invert"] = .toggle(true)
        let clear = try pixels(key)
        XCTAssertEqual(clear[center + 3], 0)
        var ramp = ImportedEffectRenderers.sourceColorRamp.makeInstance()
        ramp.params["colors"] = .choice(1)
        ramp.params["middleAlpha"] = .number(Animated(0))
        let mask = try pixels(ramp)
        XCTAssertLessThan(mask[center + 3], 10)
        XCTAssertGreaterThan(mask[3], 240)
        var vignette = ImportedEffectRenderers.sourceVignette.makeInstance()
        vignette.params["soft"] = .number(Animated(0.1))
        vignette.params["radius"] = .number(Animated(0.3))
        let v = try pixels(vignette)
        XCTAssertGreaterThan(v[center], 240)
        XCTAssertLessThan(v[0], 10)
        XCTAssertEqual(v[3], 255)
        var negative = ImportedEffectRenderers.sourceNegative.makeInstance()
        let n = try pixels(negative)
        XCTAssertLessThan(n[center], 5)
        negative.params["red"] = .toggle(true)
        let r = try pixels(negative)
        XCTAssertGreaterThan(r[center], 245)
        XCTAssertLessThan(r[center + 1], 5)
        var shadow = ImportedEffectRenderers.sourceShadow.makeInstance()
        shadow.params["x"] = .number(Animated(24))
        shadow.params["y"] = .number(Animated(0))
        shadow.params["blur"] = .number(Animated(0))
        shadow.params["opacity"] = .number(Animated(0.5))
        shadow.params["fg"] = .number(Animated(0))
        let s = try pixels(shadow)
        XCTAssertLessThan(s[3], 5)
        XCTAssertTrue((125...130).contains(Int(s[center + 3])))
        var edges = ImportedEffectRenderers.sourceEdges.makeInstance()
        edges.params["smooth"] = .number(Animated(0))
        edges.params["mode"] = .choice(2)
        let flat = try pixels(edges)
        XCTAssertLessThan(flat[center], 5)
        layer = project.makeLayer(name: "Shape", content: .shape(.star), size: Vec2(64, 64))
        layer.fill = Animated(.white)
        edges.params["opacity"] = .choice(0)
        let lines = try pixels(edges)
        XCTAssertTrue(stride(from: 0, to: lines.count, by: 4).contains { lines[$0] > 30 })
    }

    func testSourceStreakAxesAndGlowCoverage() throws {
        guard let renderer = Renderer.shared else { throw XCTSkip("SKIP-GPU") }
        var project = Project.new(name: "Optics", width: 96, height: 96, fps: 30, duration: 1,
                                  background: RGBA(0, 0, 0, 0))
        var dot = project.makeLayer(name: "Dot", content: .solid, size: Vec2(8, 8))
        dot.fill = Animated(.white)
        func pixels(_ effect: EffectInstance) throws -> [UInt8] {
            dot.effects = [effect]
            project.layers = [dot]
            return try XCTUnwrap(renderer.renderPixels(project: project, time: 0.5, preserveAlpha: true,
                                                        mediaURL: { URL(fileURLWithPath: $0) })).rgba
        }
        let x = (48 * 96 + 58) * 4 + 3, y = (58 * 96 + 48) * 4 + 3
        var horizontal = ImportedEffectRenderers.sourceBCCDirection.makeInstance()
        horizontal.params["amount"] = .number(Animated(18))
        let h = try pixels(horizontal)
        XCTAssertGreaterThan(h[x], h[y])
        var vertical = ImportedEffectRenderers.sourceDirectionalBlur.makeInstance()
        vertical.params["length"] = .number(Animated(36))
        let v = try pixels(vertical)
        XCTAssertGreaterThan(v[y], v[x])
        var glow = ImportedEffectRenderers.sourceDeepGlow.makeInstance()
        glow.params["radius"] = .number(Animated(24))
        let g = try pixels(glow)
        XCTAssertGreaterThan(g[x], 0)
        XCTAssertLessThan(abs(Int(g[x]) - Int(g[y])), 4)
        glow.params["exposure"] = .number(Animated(0))
        XCTAssertEqual(try pixels(glow)[x], 0)
    }

    func testRealWarpEffectsRetainStyleKeysAndSourceIdentity() throws {
        let root = try RIFXParser.parse(Data(contentsOf: fixture("yuta_edit")))
        let match = "ADBE WRPMESH"
        var warps: [EffectInstance] = []
        var report = ImportReport()
        func visit(_ chunk: RIFXChunk) {
            if chunk.key == "tdgp", chunk.children("tdmn").contains(where: { $0.string == match }) {
                for prop in AEPImporter.walkGroup(chunk) where prop.matchName == match {
                    warps.append(AEPImporter.importEffect(prop, timebase: 24576, layerStart: 0, layer: "Warp", report: &report))
                }
            }
            for child in chunk.children { visit(child) }
        }
        visit(root)
        XCTAssertEqual(warps.count, 26)
        let saved = try JSONDecoder().decode([EffectInstance].self, from: JSONEncoder().encode(warps))
        XCTAssertEqual(saved, warps)
        XCTAssertTrue(saved.allSatisfy { $0.typeID == "source.ae.v2.ADBE WRPMESH" && $0.imported?.support == .approximation })
        XCTAssertTrue(saved.contains { effect in
            guard effect.choice("style") == 11, case .number(let amount)? = effect.params["bend"] else { return false }
            return amount.keyframes.count >= 2 && amount.keyframes.first?.value == -100
        })
    }

    func testCurvesReadActualSamplesAndKeepEditsSeparate() throws {
        let root = try RIFXParser.parse(Data(contentsOf: fixture("yuta_edit")))
        var curves: [EffectInstance] = []
        var report = ImportReport()
        func visit(_ chunk: RIFXChunk) {
            if chunk.key == "tdgp", chunk.children("tdmn").contains(where: { $0.string == SourceCurves.match }) {
                for prop in AEPImporter.walkGroup(chunk) where prop.matchName == SourceCurves.match {
                    curves.append(AEPImporter.importEffect(prop, timebase: 24576, layerStart: 0, layer: "Grade", report: &report))
                }
            }
            for child in chunk.children { visit(child) }
        }
        visit(root)
        XCTAssertEqual(curves.count, 2)
        for var effect in curves {
            let original = try XCTUnwrap(effect.imported?.sourceCurves)
            XCTAssertEqual(original.count, 1280)
            XCTAssertEqual((0..<5).map { original[$0 * 256 + 128] }, [127,129,131,137,165])
            var values = original
            SourceCurves.draw(&values, channel: 2, from: (220,130), to: (16,232))
            XCTAssertEqual(values[630], 181)
            XCTAssertEqual(values[..<528], original[..<528])
            XCTAssertEqual(values[733...], original[733...])
            effect.imported?.editedCurves = values
            let saved = try JSONEncoder().encode(effect)
            let reopened = try JSONDecoder().decode(EffectInstance.self, from: saved)
            XCTAssertEqual(reopened.imported?.editedCurves, values)
            XCTAssertEqual(reopened.imported?.sourceCurves, original)
        }
        let empty = AEPImporter.importEffect(AEProp(matchName: SourceCurves.match, kind: .group([])),
                                              timebase: 24576, layerStart: 0, layer: "Grade", report: &report)
        XCTAssertEqual(empty.imported?.support, .unavailable)
    }

    func testPackedHueRangesIncludeNestedSourceFolders() throws {
        let root = try RIFXParser.parse(Data(contentsOf: fixture("yuta_edit")))
        var effects: [EffectInstance] = []
        var report = ImportReport()
        func visit(_ chunk: RIFXChunk) {
            if chunk.key == "tdgp", chunk.children("tdmn").contains(where: { $0.string == SourceHueRanges.match }) {
                for prop in AEPImporter.walkGroup(chunk) where prop.matchName == SourceHueRanges.match {
                    effects.append(AEPImporter.importEffect(prop, timebase: 24576, layerStart: 0, layer: "Grade", report: &report))
                }
            }
            for child in chunk.children { visit(child) }
        }
        visit(root)
        // Six instances at the project root and five inside two Sfdr groups.
        XCTAssertEqual(effects.count, 11)
        XCTAssertEqual(effects.map { $0.number("band0.hue", 0) }.sorted(), [-65,-65,0,0,0,0,0,0,0,378,378])
        XCTAssertEqual(effects.map { $0.number("band0.sat", 0) }.sorted(), [-100,-100,-100,-100,-30,-30,-12,0,0,0,0])
        XCTAssertEqual(effects.map { $0.number("band0.light", 0) }.sorted(), [-5,-5,0,0,0,0,0,0,0,0,0])
        var first = try XCTUnwrap(effects.first)
        XCTAssertEqual(first.number("band1.start", 0), 315)
        XCTAssertEqual(first.number("band1.high", 0), 15)
        XCTAssertEqual(first.number("band6.end", 0), 345)
        first.params["channel"] = .choice(2)
        XCTAssertTrue(ReferenceFragmentControls.isVisible("band2.light", effect: first))
        XCTAssertFalse(ReferenceFragmentControls.isVisible("band1.light", effect: first))
        let missing = AEPImporter.importEffect(AEProp(matchName: SourceHueRanges.match, kind: .group([])),
                                              timebase: 24576, layerStart: 0, layer: "Grade", report: &report)
        XCTAssertEqual(missing.imported?.support, .unavailable)
    }

    func testTextCoordinatesAndFontReferencesSurviveReopening() throws {
        let layers = try load("text_ink").project.layers
        func document(_ name: String) throws -> TextData {
            let t = try XCTUnwrap(layers.first { $0.name == name }?.text, name)
            let copy = try JSONDecoder().decode(TextData.self, from: JSONEncoder().encode(t))
            XCTAssertEqual(copy.importedFontReference, t.importedFontReference)
            XCTAssertEqual(copy.importedBaseline, Vec2.zero)
            return copy
        }
        let left = try document("Hello_36")
        XCTAssertEqual(left.alignment, .left)
        XCTAssertEqual(try document("Hello_36_center").alignment, .center)
        XCTAssertEqual(try document("Hello_36_right").alignment, .right)
        XCTAssertEqual(try document("Hello_36_track100").tracking.staticValue, 3.6, accuracy: 0.0001)
        let layout = TextEngine.shared.layout(left, time: 0)
        XCTAssertEqual(try XCTUnwrap(layout.glyphs.first).origin.y, 0, accuracy: 0.001)
        var native = left
        native.importedBaseline = nil
        let centered = TextEngine.shared.layout(native, time: 0)
        XCTAssertGreaterThan(try XCTUnwrap(centered.glyphs.first).origin.y, 0)
        for (name, line) in [("two_lines_36", 43.2), ("two_lines_lead50", 50.0)] {
            let layout = TextEngine.shared.layout(try document(name), time: 0)
            let next = try XCTUnwrap(layout.glyphs.first { $0.lineIndex == 1 })
            XCTAssertEqual(next.origin.y, line, accuracy: 0.001)
        }
        let main = try AEPImporter.load(url: fixture("text_ink"), compName: "PROBE_MAIN").project
        let box = try XCTUnwrap(main.layers.first { $0.name == "text_box" }?.text)
        XCTAssertEqual(box.boxWidth, 220)
        XCTAssertEqual(try XCTUnwrap(box.importedBaseline).y, -44.44031, accuracy: 0.001)
    }

    func testTextImportsStringNotFontName() throws {
        let layers = try load("text_ink").project.layers
        let hello = try XCTUnwrap(layers.first { $0.name == "ArialMT_Hello" })
        let s = try XCTUnwrap(hello.text?.string)
        XCTAssertTrue(s.hasPrefix("Hello"), "got \(s)")
        let style = try XCTUnwrap(hello.text)
        XCTAssertEqual(style.importedFontReference, "ArialMT")
        XCTAssertEqual(style.fontSize, 100)
        XCTAssertEqual(style.fill.staticValue.r, 0.92157, accuracy: 0.0001)
        XCTAssertNotEqual(s, "ArialMT", "imported the font name instead of the text")
    }

    func testCameraRigsImportAsCameraLayers() throws {
        let data = try Data(contentsOf: fixture("camera_rigs"))
        let report = try AEPImporter.importData(data).report
        let cameras = try report.compositions.flatMap { comp in
            try AEPImporter.importData(data, compositionID: comp.id).project.layers.filter { $0.content == .camera }
        }
        let camera = try XCTUnwrap(cameras.first { $0.name == "cam1" })
        let orientation = try XCTUnwrap(camera.transform.sourceOrientation)
        XCTAssertEqual(orientation.x.staticValue, 5)
        XCTAssertEqual(orientation.y.staticValue, 15)
        XCTAssertEqual(orientation.z.staticValue, 0)
        let saved = try JSONEncoder().encode(camera.transform)
        XCTAssertEqual(try JSONDecoder().decode(LayerTransform.self, from: saved), camera.transform)
        XCTAssertTrue(cameras.allSatisfy { $0.is3D && ($0.camera?.zoom.staticValue ?? 0) > 0 })
        let twoNode = try XCTUnwrap(cameras.first { $0.name == "cam2" })
        XCTAssertEqual(twoNode.camera?.pointOfInterest?.staticValue, Vec2(700, 450))
        XCTAssertEqual(twoNode.camera?.pointOfInterestZ?.staticValue, 100)
    }

    func testDefaultLensMatchesAfterEffectsSourcePointProbe() throws {
        // py-aep samples/models/layer/camera_rigs_probe.json, no_camera / conv / t0.
        // The three offsets are measured from the middle of the source plane.
        let data = try Data(contentsOf: fixture("camera_rigs"))
        let report = try AEPImporter.importData(data).report
        var matched = false
        for comp in report.compositions {
            let project = try AEPImporter.importData(data, compositionID: comp.id).project
            guard !project.layers.contains(where: { $0.content == .camera }),
                  let card = project.layers.first(where: {
                      $0.transform.position.staticValue == Vec2(600, 400) && $0.transform.positionZ.staticValue == 150
                  }) else { continue }
            matched = true
            let lens = Renderer.activeCamera(project, time: 0)
            XCTAssertEqual(lens.zoom, 2666.6666666, accuracy: 1e-5)
            let matrix = Renderer.layerHomography(card, camera: lens, time: 0, renderScale: 1)
            let anchor = card.transform.anchor.value(at: 0)
            let samples: [(Double, Double, Double)] = [(-1, 565.00463867, 317.36068726),
                                                       (0, 619.17156982, 407.45562744),
                                                       (1, 673.51373291, 497.84194946)]
            for (offset, x, y) in samples {
                let point = matrix * SIMD3(anchor.x + offset * 100, anchor.y + offset * 50, 1)
                XCTAssertEqual(point.x / point.z, x, accuracy: 0.001)
                XCTAssertEqual(point.y / point.z, y, accuracy: 0.001)
            }
        }
        XCTAssertTrue(matched, "Expected the source plane in the no-camera composition")
    }

    func testLocalOrientationAndRotationUseDistinctAxes() {
        var tr = LayerTransform(position: Animated(.zero))
        tr.rotationX = Animated(15)
        tr.rotationY = Animated(-10)
        tr.rotation = Animated(5)
        let native = CameraState.rotation(x: 15, y: -10, z: 5)
        let original = CameraState.layerRotation(tr, at: 0)
        for c in 0..<4 { XCTAssertEqual(original[c], native[c]) }
        tr.sourceOrientation = SourceOrientation(x: Animated(10), y: Animated(20), z: Animated(30))
        let actual = CameraState.layerRotation(tr, at: 0)
        // Unit vectors turned about Z, Y, X in the two nested coordinate systems.
        let expected = [[0.8447305661, 0.5350357567, -0.0129232228],
                        [-0.4406151523, 0.7089573311, 0.5506703099],
                        [0.3037903195, -0.4594738748, 0.8346227891]]
        for c in 0..<3 {
            for r in 0..<3 { XCTAssertEqual(actual[c][r], expected[c][r], accuracy: 1e-8) }
        }
    }

    func testOrientationUsesShortArcUntilAnAxisIsEditedIndependently() {
        func ramp(_ end: Double) -> Animated<Double> {
            var a = Animated(0.0)
            a.keyframes = [Keyframe(time: 0, value: 0), Keyframe(time: 2, value: end)]
            return a
        }
        var tr = LayerTransform(position: Animated(.zero))
        tr.sourceOrientation = SourceOrientation(x: ramp(90), y: ramp(90), z: ramp(0))
        // Rx(90) Ry(90) is a 120-degree turn about (1,1,1).
        // The halfway pose is 60 degrees about that same diagonal.
        let halfway = CameraState.layerRotation(tr, at: 1)
        XCTAssertEqual(halfway[0].x, 2.0 / 3.0, accuracy: 1e-8)
        XCTAssertEqual(halfway[0].y, 2.0 / 3.0, accuracy: 1e-8)
        XCTAssertEqual(halfway[0].z, -1.0 / 3.0, accuracy: 1e-8)
        tr.sourceOrientation?.y.keyframes[0].interpolation = .hold
        let edited = CameraState.layerRotation(tr, at: 1)
        XCTAssertEqual(edited[0].x, 1, accuracy: 1e-8)
        XCTAssertEqual(edited[1].z, sqrt(0.5), accuracy: 1e-8)
    }

    func testSourceArtworkFacesDefaultLensAndFollowsParentedLens() throws {
        var p = Project.new(name: "Billboard", width: 1920, height: 1080, fps: 24, duration: 2)
        p.importedFormat = .afterEffects
        var card = p.makeLayer(name: "Card", content: .solid, size: Vec2(100,100))
        card.is3D = true
        card.transform.position = Animated(Vec2(400,300))
        card.transform.positionZ = Animated(200)
        card.transform.sourceFacesCamera = true
        p.layers = [card]
        let saved = try JSONDecoder().decode(Project.self, from: JSONEncoder().encode(p))
        let frame = Renderer.resolveParenting(saved, time: 0)
        let lens = Renderer.activeCamera(frame, time: 0)
        let m = Renderer.layerHomography(frame.layers[0], camera: lens, time: 0, renderScale: 1)
        // AE ORIENT_3D/towards_default_cam, opposite sides of the artwork.
        let a = m * SIMD3<Double>(-50,-50,1), b = m * SIMD3<Double>(50,0,1)
        XCTAssertEqual(a.x / a.z, 391.4530, accuracy: 0.001)
        XCTAssertEqual(a.y / a.z, 269.1031, accuracy: 0.001)
        XCTAssertEqual(b.x / b.z, 486.3026, accuracy: 0.001)
        XCTAssertEqual(b.y / b.z, 317.4883, accuracy: 0.001)
        var root = p.makeLayer(name: "Mount", content: .solid, size: Vec2(1,1))
        root.is3D = true
        root.isNull = true
        root.transform.position.keyframes = [Keyframe(time: 0, value: Vec2(30,40)),
                                             Keyframe(time: 1, value: Vec2(900,80))]
        var cam = p.makeLayer(name: "Camera", content: .camera, size: Vec2(1,1))
        cam.is3D = true
        cam.camera = CameraOptions()
        cam.transform.position = Animated(Vec2(200,100))
        cam.transform.positionZ = Animated(-1500)
        cam.camera?.pointOfInterest = Animated(Vec2(900,600))
        p.layers = [card, cam]
        // The fixture logs default projection of the pose facing the custom eye.
        // Render through the active camera separately when composing the shot.
        let facing = Renderer.resolveParenting(p, time: 0)
        let check = Renderer.layerHomography(facing.layers[0], camera: lens, time: 0, renderScale: 1)
        let left = check * SIMD3<Double>(-50,-50,1), right = check * SIMD3<Double>(50,0,1)
        XCTAssertEqual(left.x / left.z, 395.79144, accuracy: 0.001)
        XCTAssertEqual(left.y / left.z, 271.63324, accuracy: 0.001)
        XCTAssertEqual(right.x / right.z, 484.29337, accuracy: 0.001)
        XCTAssertEqual(right.y / right.z, 316.28827, accuracy: 0.001)
        cam.parentID = root.id
        cam.transform.position = Animated(Vec2(50,40))
        cam.transform.positionZ = Animated(-400)
        p.layers = [card, cam, root]
        for time in [1.0, 0.125, 0.0] {
            let snap = Renderer.resolveParenting(p, time: time)
            let eye = Renderer.activeCamera(snap, time: time).world[3]
            let pose = try XCTUnwrap(snap.layers[0].transform.sourceParentPose).world
            let expected = simd_normalize(SIMD3<Double>(400 - eye.x, 300 - eye.y, 200 - eye.z))
            XCTAssertEqual(simd_distance(pose[2], SIMD4(expected, 0)), 0, accuracy: 1e-8)
        }
        XCTAssertNil(p.layers[0].transform.sourceParentPose)
    }

    func testSteepTiltRetainsAzimuthUntilAtPole() {
        for sign in [-1.0, 1.0] {
            let steep = CameraState.aimBasis(.zero, target: Vec2(1, sign * 10000), z: 0)
            XCTAssertEqual(steep[0].z, -1, accuracy: 1e-10)
            let pole = CameraState.aimBasis(.zero, target: Vec2(0, sign), z: 0)
            XCTAssertEqual(pole[0].x, 1, accuracy: 1e-10)
            XCTAssertEqual(pole[1].z, -sign, accuracy: 1e-10)
        }
    }

    func testSpatialParentCarriesCameraLightAndArtworkThroughDepth() throws {
        var project = Project.new(name: "Local axes", width: 200, height: 200, fps: 24, duration: 5)
        project.importedFormat = .afterEffects
        var root = project.makeLayer(name: "Turn", content: .solid, size: Vec2(1, 1))
        root.is3D = true
        root.isNull = true
        root.transform.position = Animated(Vec2(100, 50))
        root.transform.positionZ = Animated(20)
        root.transform.rotationY = Animated(90)
        root.transform.sourceDepth = SourceDepth(anchor: Animated(5), scale: Animated(200))
        var mount = project.makeLayer(name: "Mount", content: .solid, size: Vec2(1, 1))
        mount.is3D = true
        mount.isNull = true
        mount.parentID = root.id
        mount.transform.position = Animated(Vec2(10, 0))
        mount.transform.positionZ = Animated(15)
        var cam = project.makeLayer(name: "Camera", content: .camera, size: Vec2(1, 1))
        cam.camera = CameraOptions()
        cam.camera?.pointOfInterest = Animated(.zero)
        cam.camera?.pointOfInterestZ = Animated(100)
        var light = project.makeLayer(name: "Spot", content: .light, size: Vec2(1, 1))
        light.light = LightOptions()
        light.light?.type = .spot
        light.light?.pointOfInterest = Animated(.zero)
        light.light?.pointOfInterestZ = Animated(100)
        let card = project.makeLayer(name: "Card", content: .solid, size: Vec2(40, 20))
        project.layers = [cam, light, card, mount, root]
        for i in 0...2 {
            project.layers[i].is3D = true
            project.layers[i].parentID = mount.id
            project.layers[i].transform.position = Animated(.zero)
            project.layers[i].transform.positionZ = Animated(0)
        }
        let frame = Renderer.resolveParenting(project, time: 0)
        let lens = Renderer.activeCamera(frame, time: 0)
        XCTAssertEqual(lens.world[3].x, 120, accuracy: 1e-6)
        XCTAssertEqual(lens.world[3].y, 50, accuracy: 1e-6)
        XCTAssertEqual(lens.world[3].z, 10, accuracy: 1e-6)
        XCTAssertEqual(lens.world[2].x, 1, accuracy: 1e-6)
        let target = try XCTUnwrap(frame.layers[1].light?.pointOfInterest?.staticValue)
        XCTAssertEqual(target.x, 320, accuracy: 1e-6)
        let world = Renderer.layerWorld(frame.layers[2], time: 0)
        XCTAssertEqual(world[0].z, -1, accuracy: 1e-6)
        XCTAssertEqual(world[3].x, 120, accuracy: 1e-6)
        XCTAssertEqual(project.layers[0].parentID, mount.id)
        let encoded = try JSONEncoder().encode(frame.layers[0].transform)
        XCTAssertNil(try JSONDecoder().decode(LayerTransform.self, from: encoded).sourceParentPose)

        project.importedFormat = nil
        let legacy = Renderer.resolveParenting(project, time: 0)
        XCTAssertNil(legacy.layers[0].transform.sourceParentPose)
        XCTAssertEqual(legacy.layers[0].transform.positionZ.staticValue, 35)
        project.importedFormat = .afterEffects
        project.layers[4].parentID = mount.id
        XCTAssertTrue(Renderer.sourceParentFrames(project, time: 0).isEmpty)
    }

    func testOrientationWrapAndRetime() throws {
        func chunk(_ name: String, _ payload: Data = Data(), _ children: [RIFXChunk] = []) -> RIFXChunk {
            RIFXChunk(id: children.isEmpty ? name : "LIST", listType: children.isEmpty ? nil : name,
                      data: payload, children: children)
        }
        func sample(_ x: Double) -> RIFXChunk {
            var bytes = Data(count: 24)
            withUnsafeBytes(of: x.bitPattern.bigEndian) { bytes.replaceSubrange(0..<8, with: $0) }
            return chunk("otda", bytes)
        }
        var metadata = Data(count: 124), header = Data(count: 20), data = Data(count: 160)
        metadata[15] = 24
        header[11] = 2
        header[19] = 80
        data[83] = 48
        data[4] = 1
        data[5] = 1
        data[84] = 1
        data[85] = 1
        let list = chunk("list", Data(), [chunk("lhd3", header), chunk("ldat", data)])
        let stream = chunk("tdbs", Data(), [chunk("tdb4", metadata), list])
        let keys = chunk("otky", Data(), [sample(350), sample(10)])
        let block = chunk("otst", Data(), [stream, keys])
        let angles = try XCTUnwrap(AEPImporter.orientation(block, timebase: 60, start: 1))
        XCTAssertEqual(angles.x.value(at: 2), 360, accuracy: 0.001)
        var p = Project.new(name: "Orbit", width: 100, height: 100, fps: 24, duration: 10)
        var layer = p.makeLayer(name: "Camera", content: .camera, size: Vec2(1, 1))
        layer.transform.sourceOrientation = angles
        var shift = AnimationTraversal(operation: .shift(2))
        layer.traverseAnimations(&shift)
        let lane = try XCTUnwrap(layer.propertyLanes().first { $0.id == "3d.orientationX" })
        XCTAssertEqual(lane.times, [3, 5])
        keys.children.removeLast()
        XCTAssertNil(AEPImporter.orientation(block, timebase: 60, start: 1))
    }

    func testLightControlsUseSourceDefaultsColorsAndReach() throws {
        // lightType.aep omits unchanged spot controls that are present in
        // its exported property list. They must use AE's own defaults.
        let spot = AEPImporter.lightOptions(.spot, group: nil, timebase: 24, start: 0)
        XCTAssertEqual(spot.color.staticValue, .white)
        XCTAssertEqual(spot.coneAngle.staticValue, 90)
        XCTAssertEqual(spot.shadowDarkness, 100)
        XCTAssertEqual(spot.falloffRadius.staticValue, 0)
        func value(_ name: String, _ values: [Double]) -> AEProp {
            var stream = Data(count: 120)
            stream[3] = 1
            if values.count == 4 { stream[0x3B] = 1 }
            var payload = Data()
            for value in values {
                var big = value.bitPattern.bigEndian
                withUnsafeBytes(of: &big) { payload.append(contentsOf: $0) }
            }
            let meta = RIFXChunk(id: "tdb4", listType: nil, data: stream, children: [])
            let data = RIFXChunk(id: "cdat", listType: nil, data: payload, children: [])
            return AEProp(matchName: name, kind: .value(RIFXChunk(id: "LIST", listType: "tdbs",
                                                                 data: Data(), children: [meta, data])))
        }
        for mode in [1.0, 2.0, 3.0] {
            let group = AEProp(matchName: "ADBE Light Options Group", kind: .group([
                value("ADBE Light Intensity", [135]), value("ADBE Light Color", [255, 204, 51, 0]),
                value("ADBE Light Cone Angle", [45]), value("ADBE Light Cone Feather 2", [15]),
                value("ADBE Light Falloff Type", [mode]), value("ADBE Light Falloff Start", [80]),
                value("ADBE Light Falloff Distance", [125]), value("ADBE Casts Shadows", [1]),
                value("ADBE Light Shadow Darkness", [63]), value("ADBE Light Shadow Diffusion", [8])
            ]))
            let light = AEPImporter.lightOptions(.spot, group: group, timebase: 24, start: 2)
            XCTAssertEqual(light.intensity.staticValue, 135)
            XCTAssertEqual(light.color.staticValue, RGBA(0.8, 0.2, 0))
            XCTAssertEqual(light.coneFeather.staticValue, 15)
            XCTAssertEqual(light.coneAngle.staticValue, 45)
            XCTAssertEqual(light.shadowDarkness, 63)
            XCTAssertEqual(light.shadowBlur, 8)
            XCTAssertTrue(light.castsShadows)
            XCTAssertEqual(light.reachGuide(at: 2), mode == 1 ? 0 : mode == 2 ? 205 : 80)
            XCTAssertEqual(try JSONDecoder().decode(LightOptions.self, from: JSONEncoder().encode(light)), light)
        }
    }

    func testLightTargetTravelsWithKeysAndAcceptsManualAimOffsets() throws {
        var p = Project.new(name: "Look at", width: 100, height: 100, fps: 24, duration: 5)
        var spot = p.makeLayer(name: "Targeted", content: .light, size: Vec2(1, 1))
        spot.transform.position = Animated(.zero)
        spot.transform.positionZ = Animated(-100)
        var light = LightOptions(type: .spot)
        var target = Animated(Vec2(50, 50))
        target.keyframes = [Keyframe(time: 0, value: Vec2(50, 50)), Keyframe(time: 2, value: Vec2(0, 0))]
        light.pointOfInterest = target
        light.pointOfInterestZ = Animated(0)
        spot.light = light
        let original = spot
        var move = AnimationTraversal(operation: .shift(1))
        spot.traverseAnimations(&move)
        XCTAssertEqual(original.light?.pointOfInterest?.keyframeTimes, [0, 2])
        XCTAssertEqual(spot.light?.pointOfInterest?.keyframeTimes, [1, 3])
        p.layers = [spot]
        let reopened = try JSONDecoder().decode(Project.self, from: JSONEncoder().encode(p))
        let first = try XCTUnwrap(Renderer.lightsGPU(reopened, time: 1).first)
        XCTAssertEqual(Double(first.dirCone.x), 1 / sqrt(6.0), accuracy: 1e-5)
        XCTAssertEqual(Double(first.dirCone.y), 1 / sqrt(6.0), accuracy: 1e-5)
        XCTAssertEqual(try XCTUnwrap(Renderer.lightsGPU(reopened, time: 3).first).dirCone.z, 1, accuracy: 1e-5)
        let offset = try XCTUnwrap(Aim.lightAngles(spot, at: 1, toward: SIMD3(-10, 40, 0)))
        spot.transform.rotationX = Animated(offset.x)
        spot.transform.rotationY = Animated(offset.y)
        let hit = try XCTUnwrap(Aim.planeHit(spot, time: 1))
        XCTAssertEqual(hit.x, -10, accuracy: 1e-6)
        XCTAssertEqual(hit.y, 40, accuracy: 1e-6)
        XCTAssertEqual(spot.light?.pointOfInterest?.keyframeTimes, [1, 3])
    }

    func testShapeTrackPairsLayerPixelsAndNormalizedMasksWithSourceTiming() throws {
        func chunk(_ name: String, _ data: Data = Data(), _ children: [RIFXChunk] = []) -> RIFXChunk {
            RIFXChunk(id: children.isEmpty ? name : "LIST", listType: children.isEmpty ? nil : name,
                      data: data, children: children)
        }
        func shape(_ x: Float) -> RIFXChunk {
            var bounds = Data([0, 0, 0, 8]) // open path
            for v in [x, 0, x + 0.25, 1] {
                withUnsafeBytes(of: v.bitPattern.bigEndian) { bounds.append(contentsOf: $0) }
            }
            var points = Data()
            for v: Float in [0, 0, 0.25, 0, 0.75, 1, 1, 1, 1, 1, 0, 0] {
                withUnsafeBytes(of: v.bitPattern.bigEndian) { points.append(contentsOf: $0) }
            }
            return chunk("shap", Data(), [chunk("shph", bounds), chunk("list", Data(), [chunk("ldat", points)])])
        }
        var header = Data(count: 20), meta = Data(count: 124)
        meta[15] = 24
        header[11] = 2
        header[19] = 64
        func block(_ mode: UInt8, truncate: Bool = false) -> RIFXChunk {
            var data = Data(count: 128)
            data[4] = 1
            data[5] = mode
            data[67] = 48
            data[68] = mode == 2 ? 2 : 1
            data[69] = 1
            for (index, v) in [(48, 0.9), (96, 0.2)] {
                withUnsafeBytes(of: v.bitPattern.bigEndian) { data.replaceSubrange(index..<(index + 8), with: $0) }
            }
            if truncate { data.removeLast() }
            let list = chunk("list", Data(), [chunk("lhd3", header), chunk("ldat", data)])
            let stream = chunk("tdbs", Data(), [chunk("tdb4", meta), list])
            return chunk("om-s", Data(), [stream, chunk("omks", Data(), [shape(0), shape(0.5)])])
        }
        let masks = try XCTUnwrap(AEPImporter.pathTrack(block(1), timebase: 60, start: -1,
                                                       scale: Vec2(400, 300), offset: Vec2(200, 150)))
        XCTAssertEqual(masks.keyframes.map(\.time), [-1, 1])
        XCTAssertEqual(masks.value(at: 0).vertices.first?.point, Vec2(-100, -150))
        XCTAssertEqual(masks.value(at: 0).vertices.first?.outTangent, Vec2(25, 0))
        XCTAssertFalse(masks.staticValue.closed)
        let held = try XCTUnwrap(AEPImporter.pathTrack(block(3), timebase: 60, start: 0))
        XCTAssertEqual(held.value(at: 1.99).vertices.first?.point, .zero)
        XCTAssertEqual(held.value(at: 2).vertices.first?.point, Vec2(0.5, 0))
        let eased = try XCTUnwrap(AEPImporter.pathTrack(block(2), timebase: 60, start: 0))
        XCTAssertLessThan(try XCTUnwrap(eased.value(at: 1).vertices.first).point.x, 0.25)
        XCTAssertNil(AEPImporter.pathTrack(block(1, truncate: true), timebase: 60, start: 0))
    }

    func testRejectsNonAEP() {
        XCTAssertThrowsError(try AEPImporter.importData(Data("hello world, not a project".utf8)))
    }
}
