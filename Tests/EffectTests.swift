import XCTest
import UIKit
import Metal
@testable import AWIeffect

/// Anti-stub tests: every registered effect must visibly change the image, and every control must do something.
final class EffectTests: XCTestCase {
    func testBlankProjectDefersKernelsAndAllKernelsStillCompile() throws {
        let r = try Renderer()
        XCTAssertEqual(r.fx.compiledCount, 1)
        let p = Project.new(name: "Blank", width: 64, height: 64, fps: 60, duration: 1, background: .black)
        XCTAssertNotNil(r.renderPixels(project: p, time: 0, mediaURL: { URL(fileURLWithPath: $0) }))
        XCTAssertLessThan(r.fx.compiledCount, 5)
        DispatchQueue.concurrentPerform(iterations: 12) { _ in
            _ = try? r.fx.pipeline("fxGaussian")
        }
        let one = try r.fx.pipeline("fxGaussian")
        let two = try r.fx.pipeline("fxGaussian")
        XCTAssertTrue((one as AnyObject) === (two as AnyObject))
        for name in EffectGPU.kernels.sorted() {
            try autoreleasepool { _ = try r.fx.pipeline(name) }
        }
        XCTAssertEqual(r.fx.compiledCount, EffectGPU.kernels.count)
        let failed = try XCTUnwrap(r.queue.makeCommandBuffer())
        let good = try XCTUnwrap(r.queue.makeCommandBuffer())
        let texture = try XCTUnwrap(r.makeCompTexture(width: 16, height: 16))
        r.fx.run("missing-test-kernel", failed, textures: [texture], grid: texture)
        XCTAssertTrue(r.fx.failure(for: failed)?.contains("missing-test-kernel") == true)
        XCTAssertNil(r.fx.failure(for: good))
    }

    func testUnavailableFragmentFailsOnlyItsOwnExportFrame() throws {
        let r = try Renderer()
        let failed = try XCTUnwrap(r.queue.makeCommandBuffer())
        let next = try XCTUnwrap(r.queue.makeCommandBuffer())
        let texture = try XCTUnwrap(r.makeCompTexture(width: 16, height: 16))
        let missing = ReferenceFragmentDefinition(id: "test.unavailable", name: "Missing fragment",
            summary: "", category: .color, function: "missingFragmentForTest", slots: 11,
            parameters: [], images: [])
        let context = EffectContext(gpu: r.fx, cb: failed, input: texture, effect: missing.definition.makeInstance(),
                                    time: 0, unit: 1, pool: r.makePool())
        let output = r.fx.referenceFragments.render(missing, context)
        XCTAssertTrue(output === texture)
        r.fx.recordFailure("secondary failure", for: failed)
        XCTAssertTrue(r.fx.failure(for: failed)?.contains("missingFragmentForTest") == true)
        XCTAssertNil(r.fx.failure(for: next))
    }

    func testAuditionLoopRespectsLayerTrimAndExclusiveEnd() throws {
        let short = try XCTUnwrap(EffectAuditionRange(startTime:0.101,endTime:0.2,playhead:0.18,fps:60))
        XCTAssertEqual(short.start,7)
        XCTAssertEqual(short.count,5)
        XCTAssertEqual(short.time(4.0/60),11.0/60,accuracy:0.000001)
        XCTAssertEqual(short.time(5.0/60),7.0/60,accuracy:0.000001)
        let tail = try XCTUnwrap(EffectAuditionRange(startTime:1,endTime:6,playhead:5.9,fps:30))
        XCTAssertEqual(tail.time(0),4)
        XCTAssertNil(EffectAuditionRange(startTime:1,endTime:1,playhead:1,fps:60))
    }

    @MainActor func testApplyReviewedGlassAsOneUndoableChange() throws {
        let project = scene(effect:nil)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let state = EditorState(project: project, store: ProjectStore(root: folder))
        state.select(project.layers[1].id)
        var draft = EffectRegistry.impactGlass.makeInstance()
        draft.params["origin"] = .point(Animated(Vec2(0.18,0.74)))
        draft.params["progress"] = .number(Animated(37.0))
        draft.params["holdGlass"] = .toggle(true)
        XCTAssertTrue(state.project.layers[1].effects.isEmpty)
        state.addAuditionedEffect(EffectRegistry.impactGlass, instance: draft)
        XCTAssertEqual(state.project.layers[1].effects,[draft])
        state.undo()
        XCTAssertTrue(state.project.layers[1].effects.isEmpty)
        state.redo()
        XCTAssertEqual(state.project.layers[1].effects,[draft])
    }

    @MainActor func testOldImpactGlassUpgradesOnlyOnRequest() throws {
        var old = EffectRegistry.impactGlass.makeInstance()
        for key in ["pieces","holdGlass","fork","tumble","gravity","gauge","lens","keyAngle","shine"] {
            old.params.removeValue(forKey:key)
        }
        old.params["origin"] = .point(Animated(Vec2(0.42,0.46)))
        var progress = Animated(10.0)
        progress.insertKeyframe(Keyframe(time:0.5,value:60.0))
        old.params["progress"] = .number(progress)
        let project = scene(effect:old)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let state = EditorState(project:project, store:ProjectStore(root:folder))
        state.select(project.layers[1].id)
        XCTAssertFalse(EffectRegistry.glassControlVisible("fork", in:old))
        state.setHeldParamR4(old.id,"pieces",value:1,asParam:.toggle(true),label:"Use shards")
        let upgraded = try XCTUnwrap(state.selectedLayer?.effects.first)
        XCTAssertTrue(EffectRegistry.glassControlVisible("fork", in:upgraded))
        XCTAssertEqual(upgraded.number("gravity",0),110)
        XCTAssertEqual(upgraded.params["origin"],old.params["origin"])
        XCTAssertEqual(upgraded.params["progress"],old.params["progress"])
        state.undo()
        XCTAssertEqual(state.project.layers[1].effects,[old])
    }

    func testEdgeCurrentRespectsCountersAndNegativeSpace() throws {
        let r = try renderer()
        let definition = EffectRegistry.edgeCurrent
        var e = definition.makeInstance()
        e.params["spill"] = .number(Animated(0.0))
        e.params["speed"] = .number(Animated(1.0))
        var p = EffectThumbnails.previewProject(effect:e)
        p.background = RGBA(0,0,0,0)
        var raw = p
        // Keep the local raster pass (and its padding) identical. Direct text
        // rendering skips the second sampling pass, changing edge quantization.
        raw.layers[0].effects[0].params["intensity"] = .number(Animated(0.0))
        func bytes(_ shot:Project,_ t:Double) throws -> [UInt8] {
            try XCTUnwrap(r.renderPixels(project:shot,time:t,preserveAlpha:true,mediaURL:{ URL(fileURLWithPath:$0) })).rgba
        }
        let clean = try bytes(raw,0)
        let gaps = stride(from:3,to:clean.count,by:4).filter { clean[$0] == 0 }
        XCTAssertFalse(gaps.isEmpty)
        XCTAssertTrue(clean.indices.contains { $0%4 == 3 && clean[$0] > 220 })
        let baseAlpha = stride(from:3,to:clean.count,by:4).map { clean[$0] }
        var insideChanged = false, hasBloom = false
        for i in 0..<24 {
            try autoreleasepool {
                let time = Double(i)/24
                let hard = try bytes(p,time)
                let alpha = stride(from:3,to:hard.count,by:4).map { hard[$0] }
                XCTAssertTrue(alpha == baseAlpha,"Filament changed the glyph silhouette at sample \(i)")
                if diff(hard,clean)>0.01 { insideChanged = true }
                var lit = p
                lit.layers[0].effects[0].params["spill"] = .number(Animated(58.0))
                let bloom = try bytes(lit,time)
                let maxOutside = gaps.reduce(UInt8(0)) { max($0,bloom[$1]) }
                XCTAssertLessThanOrEqual(maxOutside,150,"Hot spike outside the original glyphs")
                if maxOutside > 2 { hasBloom = true }
            }
        }
        XCTAssertTrue(insideChanged)
        XCTAssertTrue(hasBloom)
    }

    func testImpactGlassCoverageAndFractureHold() throws {
        let r = try renderer()
        var e = EffectRegistry.impactGlass.makeInstance()
        XCTAssertEqual(e.point("origin", 0), Vec2(0.5,0.5))
        for size in [GlassPane.V(1920,1080), GlassPane.V(1170,2532), GlassPane.V(720,720)] {
            for origin in [size*0.5, .zero, GlassPane.V(size.x,size.y*0.3)] {
                let pane = GlassPane(size:size,origin:origin,spokes:14,bands:6,seed:17,branching:0.52)
                let pieces = pane.shards()
                XCTAssertGreaterThan(pieces.count, 4)
                XCTAssertEqual(pieces.reduce(0.0) { $0+$1.area },size.x*size.y,accuracy:0.001)
                XCTAssertEqual(pieces.map(\.vertices),pane.shards().map(\.vertices))
            }
        }
        e.params["holdGlass"] = .toggle(true)
        e.params["progress"] = .number(Animated(100.0))
        let cracked = try render(r,scene(effect:e,onAdjustment:true))
        let clean = try render(r,scene(effect:nil))
        XCTAssertGreaterThan(diff(cracked,clean),0.15)
        e.params["pieces"] = .toggle(false)
        let legacy = try render(r,scene(effect:e,onAdjustment:true))
        XCTAssertGreaterThan(diff(cracked,legacy),0.5)
        e.params["pieces"] = nil
        XCTAssertEqual(legacy,try render(r,scene(effect:e,onAdjustment:true)))
    }

    func testIgnitionUsesSourceAndScrubsIndependently() throws {
        let r = try renderer()
        var e = EffectRegistry.ignition.makeInstance()
        let p = scene(effect: e)
        let a = try render(r,p,t:0.175)
        let b = try render(r,p,t:0.575)
        XCTAssertGreaterThan(diff(a,b),0.15)
        XCTAssertEqual(a,try render(r,p,t:0.175))
        e.params["speed"] = .number(Animated(0.0))
        let held = scene(effect:e)
        XCTAssertEqual(try render(r,held,t:0.175),try render(r,held,t:0.575))
        e.params["heat"] = .number(Animated(0.0))
        assertSamePlate(try render(r,scene(effect:e)),try render(r,scene(effect:nil)),"Cold fire")
        e.params["heat"] = .number(Animated(100.0))
        var dark = scene(effect:e)
        dark.layers[1].fill = Animated(RGBA(0.04,0.04,0.04))
        let noFuel = try render(r,dark)
        e.params["fuel"] = .choice(1)
        dark.layers[1].effects = [e]
        XCTAssertGreaterThan(diff(noFuel,try render(r,dark)),0.5)
    }

    /// Save real GPU frames at identical times for comparison. No overlaid
    /// artwork, simulated particles, or extra effects in the review pass.
    /// Across a thin vertical stroke the exact visibility integral is known.
    /// A sparse radial blur produces sets of bright and dark copies here.
    func testBacklightDoesNotRepeatNarrowStrokes() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("Metal unavailable") }
        let queue = try XCTUnwrap(device.makeCommandQueue())
        let gpu = try EffectGPU(device:device,library:try XCTUnwrap(device.makeDefaultLibrary()))
        let w = 256, h = 64
        func texture(_ format:MTLPixelFormat, _ width:Int, _ height:Int) throws -> MTLTexture {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat:format,width:width,height:height,mipmapped:false)
            d.usage = [.shaderRead,.shaderWrite]
            d.storageMode = .shared
            return try XCTUnwrap(device.makeTexture(descriptor:d))
        }
        let ink = try texture(.rgba16Float,w,h)
        let density = try texture(.r16Float,w/2,h/2)
        let lit = try texture(.rgba16Float,w,h)
        let region = MTLRegionMake2D(0,0,w,h)
        var pixels = [Float16](repeating:0,count:w*h*4)
        for y in 0..<h { for x in 125..<134 { pixels[4*(y*w+x)+3] = 1 } }
        pixels.withUnsafeBytes { ink.replace(region:region,mipmapLevel:0,withBytes:$0.baseAddress!,bytesPerRow:w*8) }
        for origin in [180.0,200.0,216.0,238.0] {
            var p = EffectParams()
            p.a = SIMD4(0,0,Float(w),Float(h))
            p.b = SIMD4(Float(origin)/Float(w),0.5,1,0)
            p.c = SIMD4(1,1,1,1)
            p.d = SIMD4(1,0,0.87,1)
            let cb = try XCTUnwrap(queue.makeCommandBuffer())
            gpu.run("fxBacklightDensity",cb,textures:[ink,density],params:p,grid:density)
            gpu.run("fxBacklightScatter",cb,textures:[ink,lit,density],params:p,grid:lit)
            cb.commit()
            cb.waitUntilCompleted()
            XCTAssertEqual(cb.status,.completed)
            pixels.withUnsafeMutableBytes { lit.getBytes($0.baseAddress!,bytesPerRow:w*8,from:region,mipmapLevel:0) }
            var error = 0.0
            for x in 0..<110 {
                let start = Double(x)+0.5
                let lo = (125-start)/(origin-start), hi = (134-start)/(origin-start)
                let integral = 0.65*(hi-lo)+0.35*(hi*hi-lo*lo)
                let expected = exp(-5.76*0.87*integral)
                for y in 8..<56 {
                    error += abs(Double(pixels[(y*w+x)*4+3])/0.68-expected)
                }
            }
            XCTAssertLessThan(error/(110.0*48),0.024,"Repeated bands at light x = \(origin)")
        }
    }

    func testLightDetailAtDeliveryResolution() throws {
        let r = try renderer()
        let url = PreviewImage.url()
        let output = URL(fileURLWithPath:"/tmp/awi-authoring/light-detail",isDirectory:true)
        try FileManager.default.createDirectory(at:output,withIntermediateDirectories:true)
        for id in ["awi.volumetricBacklight","awi.ignition","awi.edgeCurrent","awi.impactGlass"] {
            let def = try XCTUnwrap(EffectRegistry.definition(id))
            var p = EffectThumbnails.previewProject(effect:def.makeInstance())
            p.width = 1080
            p.height = 1080
            p.layers[0].transform.position = Animated(Vec2(540,540))
            if var type = p.layers[0].text {
                type.fontSize *= 3
                p.layers[0].text = type
                p.layers[0].size = Animated(Vec2(1020,720))
            } else { p.layers[0].transform.scale = Animated(Vec2(150,150)) }
            EffectThumbnails.animateReveal(&p,definition:def)
            for i in [5,10,16] {
                try autoreleasepool {
                    let img = try XCTUnwrap(r.renderImage(project:p,time:0.1+Double(i)/24,
                                                         maxDimension:1080,mediaURL:{ _ in url }))
                    XCTAssertEqual(img.cgImage?.width,1080)
                    let png = try XCTUnwrap(img.pngData())
                    try png.write(to:output.appendingPathComponent("\(id)-\(i).png"))
                }
            }
        }
    }

    func testStudioPlateBypassAndContinuousTravel() throws {
        let r = try renderer()
        let file = PreviewImage.url()
        let out = URL(fileURLWithPath: "/tmp/awi-authoring/studio-plates", isDirectory:true)
        try FileManager.default.createDirectory(at:out,withIntermediateDirectories:true)
        for def in EffectRegistry.studioProcesses {
            XCTAssertTrue(EffectsPresentation.canBrowse(def))
            XCTAssertEqual(EffectRegistry.all.filter { $0.id == def.id }.count,1)
            func plate(_ amount: Double, _ time: Double) throws -> Data {
                var fx = def.makeInstance()
                fx.params["amount"] = .number(Animated(amount))
                let p = EffectThumbnails.previewProject(effect:fx)
                let image = try XCTUnwrap(r.renderImage(project:p,time:time,maxDimension:360,mediaURL:{ _ in file }))
                return try XCTUnwrap(image.pngData())
            }
            let base = try plate(0,0.20)
            let on = try plate(100,0.20)
            XCTAssertNotEqual(base,on,def.id)
            try base.write(to:out.appendingPathComponent(def.id+"-source.png"))
            try on.write(to:out.appendingPathComponent(def.id+"-on.png"))
            if def.params.contains(where: { $0.id == "speed" }) {
                let next = try plate(100,0.35)
                XCTAssertNotEqual(next,on,def.id)
                try next.write(to:out.appendingPathComponent(def.id+"-next.png"))
            }
        }
    }

    func testMotionReviewFrames() throws {
        let renderer = try renderer()
        let url = PreviewImage.url()
        let output = URL(fileURLWithPath: "/tmp/awi-authoring/motion-review", isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        var ids = ["awi.impactGlass", "awi.edgeCurrent", "awi.leafGustReveal", "awi.waterlineReveal",
                   "awi.amref.ec69cd2450d1e", "awi.projectedLight", "awi.ignition", "awi.volumetricBacklight"]
        ids.append(contentsOf: EffectRegistry.nativeAdditions.map(\.id))
        for id in ids {
            let definition = try XCTUnwrap(EffectRegistry.definition(id))
            var project = EffectThumbnails.previewProject(effect: EffectThumbnails.showcase(definition))
            EffectThumbnails.animateReveal(&project, definition: definition)
            project.fps = 60
            var first: Data?
            var changed = false
            for index in 0...24 {
                try autoreleasepool {
                    let time = 0.1 + Double(index) / 24
                    let frame = try XCTUnwrap(renderer.renderImage(project: project, time: time,
                        maxDimension: 320, mediaURL: { _ in url }), id)
                    let png = try XCTUnwrap(frame.pngData())
                    if let first { changed = changed || first != png } else { first = png }
                    let file = id + String(format: "-%02d.png", index)
                    try png.write(to: output.appendingPathComponent(file))
                }
            }
            XCTAssertTrue(changed, "Frozen preview for " + id)
        }
    }

    func testContourStudyRetainsVisibleInkAtLoopReversal() throws {
        let renderer = try renderer()
        let effect = EffectRegistry.contourRetreat
        var project = EffectThumbnails.previewProject(effect: EffectThumbnails.showcase(effect))
        EffectThumbnails.animateReveal(&project, definition: effect)
        let url = PreviewImage.url()
        for width in [120.0, 320.0] {
            func ink(_ t: Double) throws -> Int {
                let result = try XCTUnwrap(renderer.renderPixels(project: project, time: t,
                    renderScale: width / Double(project.width), mediaURL: { _ in url }))
                var count = 0
                for i in stride(from: 0, to: result.rgba.count, by: 4) where result.rgba[i] > 90 { count += 1 }
                return count
            }
            let initial = try ink(0.1)
            let turn = try ink(0.1 + 7.0 / 12)
            XCTAssertGreaterThan(initial, 300)
            XCTAssertGreaterThan(turn, initial / 10, "Lettering disappears at the turnaround")
            XCTAssertLessThan(turn, initial * 9 / 10, "Thumbnail needs a visible change")
        }
    }

    func testThumbnailOverridesStayOutOfTheAppliedEffect() throws {
        let glass = EffectRegistry.glassFissure
        XCTAssertEqual(EffectThumbnails.showcase(glass).number("slip", 0), 24)
        XCTAssertEqual(glass.makeInstance().number("slip", 0), 7)
        let retreat = EffectRegistry.contourRetreat
        var demo = EffectThumbnails.previewProject(effect: retreat.makeInstance())
        EffectThumbnails.animateReveal(&demo, definition: retreat)
        let tile = try XCTUnwrap(demo.layers.first { $0.effects.first?.typeID == retreat.id }?.effects.first)
        XCTAssertEqual(tile.number("progress", 0.1 + 7.0 / 12), 34, accuracy: 0.01)
        XCTAssertLessThan(tile.number("progress", 1.1), 25)
        XCTAssertEqual(retreat.makeInstance().number("progress", 0), 36)
        XCTAssertEqual(tile.number("reach", 0), 8)
        XCTAssertEqual(retreat.makeInstance().number("reach", 0), 16)
    }

    func testBrowserRevealUsesLocalClockAndPreservesAppliedSetting() throws {
        let definition = EffectRegistry.impactGlass
        let original = definition.makeInstance()
        var demo = EffectThumbnails.previewProject(effect: original)
        EffectThumbnails.animateReveal(&demo, definition: definition)
        let fx = try XCTUnwrap(demo.layers.first?.effects.first)
        XCTAssertEqual(fx.number("progress", 0.1), 0, accuracy: 0.01)
        XCTAssertEqual(fx.number("progress", 0.1 + 13.0 / 12), 100, accuracy: 0.01)
        XCTAssertEqual(original.number("progress", 0.1), 42)
    }

    func testLightPreviewMovesWithoutChangingAppliedControls() throws {
        let def = EffectRegistry.projectedLight
        let original = def.makeInstance()
        var demo = EffectThumbnails.previewProject(effect: original)
        EffectThumbnails.animateReveal(&demo, definition: def)
        let fx = try XCTUnwrap(demo.layers.first?.effects.first)
        XCTAssertNotEqual(fx.point("center",0.1), fx.point("center",0.6))
        XCTAssertTrue(original.keyframeTimes.isEmpty)
        XCTAssertEqual(original.point("center",0), Vec2(0.42,0.37))
    }

    func testRisingWakeBinsFitInlineStorageAndScrubExactly() {
        let bins = EffectRegistry.filamentBins(count: 200, seed: 1, time: 3.4)
        XCTAssertEqual(bins.count,216)
        XCTAssertLessThan(bins.count * MemoryLayout<SIMD4<Float>>.stride,4096)
        XCTAssertNotEqual(bins,EffectRegistry.filamentBins(count: 200, seed: 1, time: 3.5))
        XCTAssertEqual(bins,EffectRegistry.filamentBins(count: 200, seed: 1, time: 3.4))
        XCTAssertEqual(bins[0].x,16)
        XCTAssertEqual(bins[15].y,216)
        for i in 1..<16 { XCTAssertEqual(bins[i-1].y,bins[i].x) }
    }

    func testHandDrawnCadenceFreezeAndIndependentFields() throws {
        let r = try renderer()
        var fx = EffectRegistry.contourRedraw.makeInstance()
        func frame(_ time: Double) throws -> [UInt8] {
            try render(r, scene(effect: fx), t: time)
        }
        let first = try frame(0)
        XCTAssertEqual(try frame(1.0 / 60), first)
        XCTAssertNotEqual(try frame(0.1), first)
        XCTAssertEqual(try frame(0), first)
        fx.params["cadence"] = .choice(0)
        XCTAssertNotEqual(try frame(1.0 / 60), first)
        fx.params["speed"] = .number(Animated(0))
        XCTAssertEqual(try frame(0.73), first)
        fx.params["amount"] = .number(Animated(0))
        let fine = try frame(0)
        XCTAssertNotEqual(fine, first)
        fx.params["rough"] = .number(Animated(0))
        XCTAssertNotEqual(try frame(0), fine)
        assertSamePlate(try frame(0), try render(r, scene(effect: nil)), "Zero redraw")
    }

    // A rendered effect adds an intermediate half-float pass. Check the worst
    // channel and the total error so rounding at silhouette edges is bounded.
    private func assertSamePlate(_ a: [UInt8], _ b: [UInt8], _ label: String,
                                 file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(a.count, b.count, label, file: file, line: line)
        let peak = zip(a, b).reduce(0) { max($0, abs(Int($1.0) - Int($1.1))) }
        XCTAssertLessThanOrEqual(peak, 1, label, file: file, line: line)
        XCTAssertLessThan(diff(a, b), 0.001, label, file: file, line: line)
    }

    func testRevealsKeepCleanEndpointsAndRepeatWhenScrubbed() throws {
        let r = try renderer()
        let clean = try render(r, scene(effect: nil))
        var plate = scene(effect: nil)
        plate.layers.removeAll { $0.name == "star" }
        let below = try render(r, plate)
        for def in EffectRegistry.revealProcesses {
            var effect = def.makeInstance()
            func at(_ percent: Double) throws -> [UInt8] {
                effect.params["progress"] = .number(Animated(percent))
                return try render(r, scene(effect: effect))
            }
            assertSamePlate(try at(0), clean, def.name)
            let middle = try at(45)
            XCTAssertGreaterThan(diff(clean, middle), 0.5, def.name)
            XCTAssertGreaterThan(diff(below, middle), 0.5, def.name)
            XCTAssertEqual(try at(100), below, def.name)
            XCTAssertEqual(try at(45), middle, def.name)
        }
    }

    func testProjectedLightReadsHiddenMaskOnLayerAndAdjustment() throws {
        let r = try renderer()
        for adjustment in [false, true] {
            var fx = EffectRegistry.projectedLight.makeInstance()
            var p = scene(effect: fx, onAdjustment: adjustment)
            let index = try XCTUnwrap(p.layers.firstIndex { !$0.effects.isEmpty })
            var mask = p.makeLayer(name: "Slide", content: .solid, size: Vec2(160,160))
            mask.fill = Animated(.white)
            mask.isVisible = false
            p.layers.append(mask)
            fx.text = ["layer": mask.id.uuidString]
            p.layers[index].effects = [fx]
            let open = try render(r, p)
            fx.params["invert"] = .toggle(true)
            p.layers[index].effects = [fx]
            let closed = try render(r, p)
            XCTAssertGreaterThan(diff(open,closed), 0.25)
            fx.params["mix"] = .number(Animated(0.0))
            p.layers[index].effects = [fx]
            let bypass = try render(r, p)
            p.layers[index].effects = []
            assertSamePlate(bypass, try render(r, p), "Projected Light bypass")
        }
    }

    func testFogBankUsesHiddenGuideAndInvertsNearAndFar() throws {
        let r = try renderer()
        var p = scene(effect: nil)
        var guide = p.makeLayer(name: "Depth", content: .solid, size: Vec2(160, 160))
        guide.fill = Animated(.white)
        guide.isVisible = false
        p.layers.append(guide)
        let clean = try render(r, p)
        var effect = EffectRegistry.fogBank.makeInstance()
        effect.text = ["layer": guide.id.uuidString]
        effect.params["progress"] = .number(Animated(50.0))
        p.layers[1].effects = [effect]
        assertSamePlate(try render(r, p), clean, "Far edge")
        effect.params["invert"] = .toggle(true)
        p.layers[1].effects = [effect]
        let cleared = try render(r, p)
        p.layers.remove(at: 1)
        XCTAssertEqual(try render(r, p), cleared)
        XCTAssertGreaterThan(diff(cleared, clean), 0.5)
    }

    func testOpticalProcessesMixFreezeMotionAndRoundTrip() throws {
        let r = try renderer()
        let original = try render(r, scene(effect: nil))
        for def in EffectRegistry.opticalProcesses {
            var fx = def.makeInstance()
            let data = try JSONEncoder().encode(fx)
            XCTAssertEqual(try JSONDecoder().decode(EffectInstance.self, from: data), fx)
            let active = scene(effect: fx, onAdjustment: true)
            let a = try render(r, active, t: 0.11)
            XCTAssertGreaterThan(diff(original, a), 0.5, def.name)
            if fx.params["speed"] != nil {
                let b = try render(r, active, t: 0.11 + 1.0 / 60)
                XCTAssertNotEqual(a, b, def.name)
                fx.params["speed"] = .number(Animated(0))
                let still = scene(effect: fx, onAdjustment: true)
                XCTAssertEqual(try render(r, still, t: 0.11), try render(r, still, t: 0.8), def.name)
            }
            fx.params["mix"] = .number(Animated(0))
            XCTAssertEqual(try render(r, scene(effect: fx, onAdjustment: true)), original, def.name)
        }
    }

    func testSmoothGlitchesMoveBetweenHeldPatternFrames() throws {
        guard let r = Renderer.shared else { throw XCTSkip("SKIP-GPU") }
        for def in [EffectRegistry.waveGlitch18, EffectRegistry.earthquake14,
                    EffectRegistry.sliceGlitch19, EffectRegistry.displaceGlitch19,
                    EffectRegistry.glitchBlocks6, EffectRegistry.glitchLines6] {
            var effect = def.makeInstance()
            if effect.params["base"] != nil { effect.params["base"] = .number(Animated(100)) }
            let p = scene(effect: effect, onAdjustment: true)
            let a = try XCTUnwrap(r.renderPixels(project: p, time: 0.31, mediaURL: { URL(fileURLWithPath: $0) })).rgba
            let b = try XCTUnwrap(r.renderPixels(project: p, time: 0.31 + 1.0 / 60, mediaURL: { URL(fileURLWithPath: $0) })).rgba
            let changed = zip(a, b).filter { abs(Int($0.0) - Int($0.1)) > 1 }.count
            XCTAssertGreaterThan(changed, 8, "\(def.name) must animate between held pattern updates")
        }
    }

    /// Effects that work from the layer's alpha shape (no visible change on an opaque adjustment layer, like in AE).
    static let alphaShaped: Set<String> = ["awi.coverageSplit", "awi.alphaRegister", "awi.matteDistance", "awi.shadowPlane",
                                                "awi.fringeRebuild", "awi.matteRepair", MotionTrail.id, "awi.volumetricBacklight", "awi.edgeCurrent", "awi.amref.e616b758142ef", "awi.amref.e7b0d60717ad7", "awi.amref.e656bf85e2a2e", "ae.dropShadow", "ae.simpleChoker", "ae.roughenEdges", "awi.outlineGlow", "awi.energyAura", "awi.rimLight", "awi.outerGlow", "awi.innerGlow", "awi.neonStroke", "awi.border", "awi8.longShadow", "awi11.featherEdges", "awi11.matteChoker", "awi11.alphaLevels", "awi11.edgeRefine", "awi10.bevelAlpha", "awi10.smoothBevel", "awi10.glass", "awi10.edgeAO", "awi10.innerShadow", "awi10.fresnel", "awi16.tornEdges", "awi17.extrudeFlat"]

    private func renderer() throws -> Renderer {
        guard let r = Renderer.shared else { throw XCTSkip("SKIP-GPU: no Metal device available; effect tests not run") }
        return r
    }

    private func textScene(effect: EffectInstance?) -> Project {
        var p = Project.new(name: "text fx", width: 160, height: 160, fps: 30, duration: 2, background: .black)
        var layer = p.makeLayer(name: "text", content: .text, size: Vec2(120, 40))
        layer.text = TextData(string: "AWI"); layer.text!.fontSize = 28
        layer.effects = effect.map { [$0] } ?? []; p.layers = [layer]
        return p
    }

    private func drawingScene(effect: EffectInstance?) -> Project {
        var p = Project.new(name: "path fx", width: 160, height: 160, fps: 30, duration: 2, background: .black)
        var layer = p.makeLayer(name: "freehand", content: .shape(.path), size: Vec2(120, 80))
        layer.path = Animated(BezierPath(vertices: [PathVertex(point: Vec2(-60, -35)), PathVertex(point: Vec2(0, 35)), PathVertex(point: Vec2(60, -35))], closed: false))
        layer.fill = Animated(RGBA(0, 0, 0, 0)); layer.stroke.enabled = true; layer.stroke.width = Animated(8); layer.stroke.color = Animated(.white)
        layer.effects = effect.map { [$0] } ?? []; p.layers = [layer]; return p
    }

    private func sortBandsScene(effect: EffectInstance?) -> Project {
        var project = Project.new(name: "Sorting fixture", width: 160, height: 160, fps: 30, duration: 2, background: .black)
        let colors = [RGBA(0.94, 0.72, 0.28), RGBA(0.14, 0.46, 0.8),
                      RGBA(0.8, 0.28, 0.5), RGBA(0.04, 0.02, 0.03), RGBA(0.24, 0.8, 0.58), RGBA(0.21, 0.42, 0.72)]
        if let effect {
            var adjustment = project.makeLayer(name: "Sort", content: .adjustment, size: Vec2(160, 160))
            adjustment.effects = [effect]
            project.layers.append(adjustment)
        }
        for index in 0..<32 {
            var stripe = project.makeLayer(name: "Stripe", content: .solid, size: Vec2(5, 160))
            stripe.fill = Animated(colors[index % colors.count])
            stripe.transform.position = Animated(Vec2(2.5 + Double(index * 5), 80))
            project.layers.append(stripe)
        }
        return project
    }

    /// Colorful test scene with hard edges, brights, darks and a green "screen" area.
    private func motionPlate(_ effect: EffectInstance?) -> Project {
        var p = Project.new(name: "Motion", width: 160, height: 160, fps: 30, duration: 2, background: .black)
        var head = p.makeLayer(name: "Head", content: .shape(.ellipse), size: Vec2(10, 10))
        head.transform.position.insertKeyframe(Keyframe(time: 0, value: Vec2(16, 80), interpolation: .linear))
        head.transform.position.insertKeyframe(Keyframe(time: 0.4, value: Vec2(144, 80), interpolation: .linear))
        if let effect { head.effects = [effect] }
        p.layers = [head]
        return p
    }

    private func silhouettePlate(_ effect: EffectInstance?) -> Project {
        var p = scene(effect: nil)
        p.layers[1].fill = Animated(RGBA(0.07, 0.09, 0.14))
        if let effect { p.layers[1].effects = [effect] }
        return p
    }

    // A squared O with a transparent counter and 32px strokes. Half-density
    // ink lets threshold changes open the entire counter, independent of font
    // hinting. The wide strokes also leave a flat interior after matte erosion.
    private func ruleAndCounterPlate(_ effect: EffectInstance) -> Project {
        var art = Project.new(name: "Block O", width: 160, height: 160, fps: 30, duration: 2,
                              background: RGBA(0, 0, 0, 0))
        let ink = RGBA(1, 0.9, 0.6, effect.typeID == "awi.inlineLettering" ? 1 : 0.5)
        func stroke(_ x: Double, _ y: Double, _ w: Double, _ h: Double) {
            var bar = art.makeLayer(name: "Stroke", content: .solid, size: Vec2(w, h))
            bar.fill = Animated(ink)
            bar.transform.position = Animated(Vec2(x, y))
            art.layers.append(bar)
        }
        stroke(80, 32, 128, 32)
        stroke(80, 128, 128, 32)
        stroke(32, 80, 32, 64)
        stroke(128, 80, 32, 64)
        var p = Project.new(name: "Ink coverage", width: 160, height: 160, fps: 30, duration: 2,
                            background: RGBA(0.04, 0.06, 0.12))
        p.precomps = [art]
        var glyph = p.makeLayer(name: "O", content: .precomp(id: art.id), size: Vec2(160, 160))
        glyph.effects = [effect]
        p.layers = [glyph]
        return p
    }

    // Select artwork independently of whether the tested effect is present.
    // A dark silhouette and the standard pale star differ even at zero strength.
    private func specialPlate(_ id: String, effect: EffectInstance?) -> Project? {
        switch id {
        case "awi.inkSeparate", "awi.inkAdaptive", "awi.inkDescreen", "awi.inkBridge":
            return InkBenchFixtures.study(id, effect)
        case "awi.typeEnvelope", "awi.broadNib", "awi.inlineLettering", "awi.counterFill", "awi.stencilBridges":
            // Exercise closed counters and wide strokes, and keep the
            // control trial independent of the browser's showcase values.
            guard let def = EffectRegistry.definition(id),
                  var p = EffectRegistry.typeBenchPreview(def.makeInstance()) else { return nil }
            p.layers[0].effects = effect.map { [$0] } ?? []
            return p
        case "awi.fieldRepair", "awi.chromaSiting", "awi.waveletGate": return SignalBenchFixtures.videoChart(effect)
        case "awi.colorTrap", "awi.whiteUnderbase", "awi.inkCenterline", "awi.flowBrush":
            return PrintBenchFixtures.artwork(id, effect)
        case "awi.chromaRepair": return ColorBenchFixtures.chromaChart(effect)
        case "awi.zebraMonitor": return CompLabFixtures.exposureRamp(effect)
        case "awi.fringeRebuild", "awi.matteRepair": return MatteProcessFixtures.damagedCutout(effect)
        case MotionTrail.id: return motionPlate(effect)
        case "awi.volumetricBacklight", "awi.edgeCurrent": return silhouettePlate(effect)
        case "awi23.drawProgress": return drawingScene(effect: effect)
        case "awi.sortBands": return sortBandsScene(effect: effect)
        default:
            if EffectRegistry.definition(id)?.category == .text { return textScene(effect: effect) }
            return nil
        }
    }

    private func scene(effect: EffectInstance?, onAdjustment: Bool = false) -> Project {
        if let effect, let plate = specialPlate(effect.typeID, effect: effect) { return plate }
        var p = Project.new(name: "fx", width: 160, height: 160, fps: 30, duration: 2, background: RGBA(0.08, 0.06, 0.12))
        var bg = p.makeLayer(name: "green", content: .solid, size: Vec2(160, 60))
        bg.fill = Animated(RGBA(0.1, 0.9, 0.2))
        bg.transform.position = Animated(Vec2(80, 130))
        var star = p.makeLayer(name: "star", content: .shape(.star), size: Vec2(90, 90))
        star.fill = Animated(RGBA(1, 0.95, 0.8))
        star.sides = Animated(5)
        var rect = p.makeLayer(name: "rect", content: .shape(.rectangle), size: Vec2(50, 30))
        rect.fill = Animated(RGBA(0.6, 0.2, 0.9))
        rect.transform.position = Animated(Vec2(40, 40))
        if let effect {
            if onAdjustment {
                var adj = p.makeLayer(name: "adj", content: .adjustment, size: Vec2(160, 160))
                adj.effects = [effect]
                p.layers = [adj, rect, star, bg]
                return p
            }
            star.effects = [effect]
        }
        p.layers = [rect, star, bg]
        return p
    }

    /// Settings that make each effect clearly visible.
    private func visible(_ def: EffectDefinition) -> EffectInstance {
        var e = def.makeInstance()
        func n(_ k: String, _ v: Double) { e.params[k] = .number(Animated(v)) }
        switch def.id {
        // Exercise most of the perimeter in the catalog-wide still. The motion
        // test separately exercises the default quarter arc and speed zero.
        case "awi.edgeCurrent": n("arc", 80)
        // A transition needs a progressed fixture to show its breakup clearly.
        case "awi.amref.eeab7e403ece5": n("progress", 65)
        // Custom palette mode activates Shades; fixed retro palettes do not use it.
        case "awi.amref.ea4ee3a4adc94": e.params["palette"] = .choice(7)
        // A channel router starts neutral; exercise an explicit HSV swap.
        case "awi.amref.ec2cdadc6c8df": e.params["hue"] = .choice(2); e.params["sat"] = .choice(0)
        case "awi.amref.e6b65a73fb112": n("orient_y",35)
        case "awi.amref.e8e0a6f88c6f1": n("wipePercent",55)
        case "awi.amref.ee440d77aa644": n("progress",0.5)
        case "awi.amref.e5ad5e1e9a0fb": n("flickerThreshold",0)
        case "awi.ref.liquidLensWipe", "awi.ref.voronoiPeel": n("progress", 55)
        case "ae.gaussianBlur": n("blurriness", 12)
        case "ae.directionalBlur": n("length", 20); n("direction", 90)
        case "ae.radialBlur": n("amount", 40)
        case "ae.exposure": n("exposure", 1.5)
        case "ae.brightnessContrast": n("brightness", 60)
        case "ae.hueSaturation": n("hue", 120)
        case "ae.tint": break
        case "ae.levels": n("inBlack", 80)
        case "ae.invert": break
        case "ae.fill": break
        case "awi.vignette": n("amount", 100); n("size", 10)
        case "ae.glow": n("threshold", 40); n("radius", 15); n("intensity", 2)
        case "awi.rgbSplit": n("amount", 6)
        case "ae.fractalNoise": n("scale", 20)
        case "awi.chromaKey": e.params["key"] = .color(Animated(RGBA(0.1, 0.9, 0.2)))
        case "awi.shake": n("amplitude", 30)
        case "ae.curves": n("mids", 75)
        case "awi.looks": n("contrast", 60); n("temp", 50)
        case "ae.offset": e.params["shift"] = .point(Animated(Vec2(0.7, 0.6)))
        case "ae.motionTile": n("tileW", 50); n("tileH", 50); n("outW", 160); n("outH", 160)
        case "awi20.flip": n("angle", 40)
        case "ae.waveWarp": e.params["pinning"] = .choice(2)
        case "awi20.fractalWarp": e.params["pinning"] = .choice(2); n("magnitude", 1.5)
        case "awi20.amWaveWarp": n("magnitude", 10); n("damping", -60)
        case "ae.polarCoordinates": n("interp", 100)
        case "ae.linearWipe", "ae.radialWipe", "ae.irisWipe", "ae.blockDissolve", "ae.venetianBlinds", "ae.gradientWipe": n("completion", 50)
        case "ae.cornerPin": e.params["ul"] = .point(Animated(Vec2(0.2, 0.1)))
        case "ae.colorBalance": n("mr", 60); n("sb", 50)
        case "ae.changeToColor": e.params["from"] = .color(Animated(RGBA(0.6, 0.2, 0.9))); n("tolerance", 20)
        case "ae.strobe": n("duration", 0.2)
        case "awi.textSpacing": n("spacing", 25)
        case "awi23.drawProgress": n("end", 45)
        case "awi18.transform": n("x", 25); n("rotation", 20); n("scale", 120)
        // Lines alone are thin on the small test shapes; on paper the whole look shows.
        case "awi.inkSketch": n("paper", 1)
        // Key the purple rect (the test image has no green), so saturation and brightness limits matter.
        case "awi11.colorRangeKey": n("hue", 268); n("width", 30)
        case "awi19.colorSelect":
            // Keep the purple rect: the dark purple background is close in color but not brightness, so the
            // brightness and softness controls decide how much of it stays.
            e.params["color"] = .color(Animated(RGBA(0.6, 0.2, 0.9))); n("tolerance", 55)
        case "awi18.particles":
            // Box emitter (so its width / height matter) and short lives (so fade out shows by t = 0.4).
            e.params["emitter"] = .choice(1); n("life", 0.5); n("lifeRandom", 0)
        case "awi18.grade":
            // A visible base grade, with the HSL secondary active so its range / sat / light controls matter.
            n("exposure", 0.6); n("hslHue", 270); n("hslShift", 60); n("hslSat", 40); n("hslLight", 20); n("hslRange", 60)
        case "awi18.puppet":
            // A held pin at the center and a dragged pin near the top: the top bends sideways.
            e.params["pinR0"] = .point(Animated(Vec2(0, 20))); e.params["pinD0"] = .point(Animated(Vec2(0, 20)))
            e.params["pinR1"] = .point(Animated(Vec2(0, -35))); e.params["pinD1"] = .point(Animated(Vec2(28, -30)))
        default: break
        }
        return e
    }

    private func diff(_ a: [UInt8], _ b: [UInt8]) -> Double {
        var s = 0.0
        for i in 0..<min(a.count, b.count) { s += Double(abs(Int(a[i]) - Int(b[i]))) }
        return s / Double(a.count)
    }

    private func render(_ r: Renderer, _ p: Project, t: Double = 0.4) throws -> [UInt8] {
        try XCTUnwrap(r.renderPixels(project: p, time: t, mediaURL: { URL(fileURLWithPath: $0) })).rgba
    }

    func testNewEffectsAreSearchableAndRegisteredOnce() {
        let additions = EffectsPresentation.additions
        let ids = Set(additions.map(\.id))
        XCTAssertEqual(ids.count, 100)
        XCTAssertEqual(ids.count, EffectRegistry.nativeAdditions.count)
        XCTAssertEqual(EffectRegistry.all.filter { ids.contains($0.id) }.count, ids.count)
        XCTAssertEqual(Set(EffectsPresentation.quickPicks.map(\.id)).count, EffectsPresentation.quickPicks.count)
        XCTAssertTrue(EffectsPresentation.quickPicks.allSatisfy(EffectsPresentation.canBrowse))
        XCTAssertTrue(EffectsPresentation.search(" MAP  linked velocity ", in: additions).contains { $0.id == "awi.velocityBlur" })
        XCTAssertTrue(EffectsPresentation.search("nine slice", in: additions).contains { $0.id == "awi.nineSlice" })
        XCTAssertEqual(EffectSection.of(EffectRegistry.radiancePanel), .glow)
        XCTAssertTrue(EffectsPresentation.search("slice glitch", in: [EffectRegistry.radiancePanel]).isEmpty)
    }

    func testRegistryIsConsistent() {
        var ids = Set<String>()
        for d in EffectRegistry.all {
            XCTAssertTrue(ids.insert(d.id).inserted, "duplicate id \(d.id)")
            XCTAssertFalse(d.params.isEmpty, "\(d.name) has no controls")
            let inst = d.makeInstance()
            XCTAssertEqual(inst.params.count, d.params.count, "\(d.name) instance missing params")
            XCTAssertNotNil(EffectRegistry.definition(d.id))
            for m in d.aeMatchNames { XCTAssertEqual(EffectRegistry.definition(aeMatchName: m)?.id, d.id) }
        }
    }

    private func catalogAnimation(_ d: EffectDefinition, oneTrack: Bool) -> EffectInstance {
        func sweep<T: Interpolatable>(_ start: T, _ end: T) -> Animated<T> {
            var a = Animated(start)
            a.keyframes = [Keyframe(time: 0, value: start), Keyframe(time: 1, value: end)]
            return a
        }
        var e = d.makeInstance()
        // Keep GPU sweeps near the initial settings. Linked, resource and
        // transform effects can have intentionally neutral defaults.
        for p in d.params {
            switch (p.kind, e.params[p.id]) {
            case (.number(let lo,let hi,_,_), .number(let a)?):
                let first = a.staticValue
                let direction = first < hi ? 1.0 : -1.0
                let step = min(12, max(0.001, (hi-lo) * 0.13))
                let target = min(hi,max(lo,first+direction*step))
                guard target != first else { continue }
                e.params[p.id] = .number(sweep(first,target))
            case (.angle,.number(let a)?):
                e.params[p.id] = .number(sweep(a.staticValue,a.staticValue+28))
            case (.color,.color(let a)?):
                let target = RGBA(0.7,0.35,0.26)
                e.params[p.id] = .color(sweep(a.staticValue,a.staticValue == target ? .white : target))
            case (.point,.point(let a)?):
                e.params[p.id] = .point(sweep(a.staticValue,a.staticValue+Vec2(0.03,0.08)))
            default: continue
            }
            if oneTrack { break }
        }
        return e
    }

    func testWholeCatalogDefaultsAndKeyedTracksSurviveSaveAndReverseSeek() throws {
        let encoder = JSONEncoder(), decoder = JSONDecoder()
        var count = 0
        func check<T: Interpolatable>(_ a: Animated<T>, _ name: String) {
            XCTAssertEqual(a.keyframeTimes,[0,1],name)
            let first = a.value(at: 0)
            let middle = a.value(at: 0.5)
            let last = a.value(at: 1)
            XCTAssertNotEqual(first,last,name)
            XCTAssertEqual(middle,T.lerp(first,last,0.5),name)
            XCTAssertEqual(a.value(at: 0.5),middle,name)
            XCTAssertEqual(a.value(at: 0),first,name)
            count += 1
        }
        for d in EffectRegistry.all {
            let defaults = d.makeInstance()
            XCTAssertEqual(try decoder.decode(EffectInstance.self,from: encoder.encode(defaults)),defaults,d.id)
            let keyed = catalogAnimation(d,oneTrack: false)
            let restored = try decoder.decode(EffectInstance.self,from: encoder.encode(keyed))
            XCTAssertEqual(restored,keyed,d.id)
            for (name, param) in restored.params where !param.keyframeTimes.isEmpty {
                switch param {
                case .number(let a): check(a,d.id+"/"+name)
                case .color(let a): check(a,d.id+"/"+name)
                case .point(let a): check(a,d.id+"/"+name)
                default: XCTFail(d.id+"/"+name+" unexpectedly animated a discrete value")
                }
            }
        }
        XCTAssertGreaterThan(count,EffectRegistry.all.count)
        print("Catalog: \(EffectRegistry.all.count) saved defaults, \(count) linear track reverse seeks")
    }

    func testEffectFamiliesRespectThePrimaryJob() {
        XCTAssertEqual(EffectSection.of(EffectRegistry.rmStarPrism17), .threeD)
        XCTAssertEqual(EffectSection.of(EffectRegistry.shakePro18), .shake)
        XCTAssertEqual(EffectSection.of(EffectRegistry.motionTile), .repeaters)
        XCTAssertEqual(EffectSection.of(EffectRegistry.turbulentDisplace), .distort)
        XCTAssertEqual(EffectSection.of(EffectRegistry.waveGlitch18), .glitch)
        XCTAssertTrue(EffectsPresentation.browseable.contains { $0.id == "awi.deepGlow" && $0.name == "Deep Glow" })
    }

    @MainActor
    func testEdgeCurrentAndSyncRollRenderMotionAndHoldAtZeroSpeed() async throws {
        let renderer = try renderer()
        let output = URL(fileURLWithPath: "/tmp/awi-authoring/effect-remakes", isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let media: (String) -> URL = { URL(fileURLWithPath: $0) }

        for definition in [EffectRegistry.edgeCurrent, EffectRegistry.syncRoll] {
            let isRoll = definition.id == EffectRegistry.syncRoll.id
            let effect = definition.makeInstance()
            let project = scene(effect: effect, onAdjustment: isRoll)
            let earlier = try render(renderer, project, t: 0.2)
            let later = try render(renderer, project, t: 0.55)
            XCTAssertGreaterThan(diff(earlier, later), 0.2, definition.name)

            var stopped = effect
            stopped.params["speed"] = .number(Animated(0))
            let still = scene(effect: stopped, onAdjustment: isRoll)
            XCTAssertEqual(diff(try render(renderer, still, t: 0.2), try render(renderer, still, t: 0.55)), 0, definition.name)

            let fileName = isRoll ? "sync-roll" : "edge-current"
            let frame = try XCTUnwrap(renderer.renderImage(project: project, time: 0.55, maxDimension: 160, mediaURL: media))
            try XCTUnwrap(frame.pngData()).write(to: output.appendingPathComponent(fileName + ".png"))
            let video = try await Exporter().export(project: project, settings: ExportSettings(format: .mp4), mediaURL: media) { _ in }
            defer { try? FileManager.default.removeItem(at: video) }
            try Data(contentsOf: video).write(to: output.appendingPathComponent(fileName + ".mp4"), options: .atomic)
        }
    }

    @MainActor
    func testRemadeEffectsRenderAndExportAnimatedControls() async throws {
        let renderer = try renderer()
        let output = URL(fileURLWithPath: "/tmp/awi-authoring/effect-remakes", isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let media: (String) -> URL = { URL(fileURLWithPath: $0) }
        let cases: [(EffectDefinition, String, String, Double, Double)] = [
            (EffectRegistry.lineHold, "line-hold", "source", 25, 85),
            (EffectRegistry.inkOverprint, "ink-overprint", "offsetX", -6, 14),
            (EffectRegistry.sortBands, "sort-bands", "mix", 0, 100),
            (EffectRegistry.panelFlash, "panel-flash", "width", 5, 130)
        ]
        for (definition, fileName, control, first, last) in cases {
            var effect = definition.makeInstance()
            var motion = Animated(first)
            motion.insertKeyframe(Keyframe(time: 0, value: first))
            motion.insertKeyframe(Keyframe(time: 1.2, value: last))
            effect.params[control] = .number(motion)
            let project = scene(effect: effect, onAdjustment: true)
            let earlier = try render(renderer, project, t: 0)
            let later = try render(renderer, project, t: 1.2)
            XCTAssertGreaterThan(diff(earlier, later), 0.06, definition.name)

            let frame = try XCTUnwrap(renderer.renderImage(project: project, time: 0.9, maxDimension: 160, mediaURL: media))
            try XCTUnwrap(frame.pngData()).write(to: output.appendingPathComponent(fileName + ".png"))
            let video = try await Exporter().export(project: project, settings: ExportSettings(format: .mp4), mediaURL: media) { _ in }
            defer { try? FileManager.default.removeItem(at: video) }
            try Data(contentsOf: video).write(to: output.appendingPathComponent(fileName + ".mp4"), options: .atomic)
        }
    }

    func testSortBandsReordersABrightRunAndPreservesBlackGap() throws {
        let renderer = try renderer()
        var project = Project.new(name: "Sort by luminance", width: 64, height: 64, fps: 30, duration: 1, background: .black)
        var adjustment = project.makeLayer(name: "Sort", content: .adjustment, size: Vec2(64, 64))
        var effect = EffectRegistry.sortBands.makeInstance()
        effect.params["length"] = .number(Animated(32))
        adjustment.effects = [effect]
        for (index, level) in [0.9, 0.4, 0.0, 0.8].enumerated() {
            var stripe = project.makeLayer(name: "Stripe", content: .solid, size: Vec2(8, 64))
            stripe.fill = Animated(RGBA(level, level, level))
            stripe.transform.position = Animated(Vec2(Double(4 + index * 8), 32))
            project.layers.append(stripe)
        }
        let original = try render(renderer, project)
        project.layers.insert(adjustment, at: 0)
        let sorted = try render(renderer, project)
        func red(_ x: Int) -> UInt8 { sorted[(32 * 64 + x) * 4] }
        XCTAssertLessThan(red(4), red(12))
        XCTAssertGreaterThan(original[(32 * 64 + 4) * 4], original[(32 * 64 + 12) * 4])
        XCTAssertEqual(red(20), 0)
        XCTAssertEqual(red(28), original[(32 * 64 + 28) * 4])
    }

    func testLightIrisWipeEndpointsAndGhostBlend() throws {
        let r = try renderer()
        var iris = try XCTUnwrap(EffectRegistry.definition("awi.lightIris")).makeInstance()
        iris.params["progress"] = .number(Animated(0))
        let base = try render(r, scene(effect: nil))
        XCTAssertEqual(try render(r, scene(effect: iris, onAdjustment: true)), base, "Zero progress passes the backdrop through")
        let neutralShape = try render(r, scene(effect: iris))
        XCTAssertEqual(neutralShape.count, base.count)
        // An effect on a vector shape uses an intermediate texture instead of
        // the direct path renderer. Its edge can round by one RGBA8 level.
        let largestChange = zip(neutralShape, base).map { abs(Int($0.0) - Int($0.1)) }.max() ?? 0
        XCTAssertLessThanOrEqual(largestChange, 1, "Zero progress preserves the shape within render-path precision")
        iris.params["progress"] = .number(Animated(100))
        var covered = scene(effect: nil)
        covered.layers.remove(at: 1)
        XCTAssertEqual(try render(r, scene(effect: iris)), try render(r, covered))

        var ghost = try XCTUnwrap(EffectRegistry.definition("awi.ghost")).makeInstance()
        let normal = try render(r, scene(effect: ghost, onAdjustment: true))
        ghost.params["blend"] = .choice(1)
        let screen = try render(r, scene(effect: ghost, onAdjustment: true))
        ghost.params["blend"] = .choice(2)
        let difference = try render(r, scene(effect: ghost, onAdjustment: true))
        XCTAssertGreaterThan(diff(normal, screen), 1)
        XCTAssertGreaterThan(diff(screen, difference), 1)
    }

    @MainActor
    func testShapedLightSweepMovesAcrossTheFrameAndExports() async throws {
        let r = try renderer()
        var sweep = try XCTUnwrap(EffectRegistry.definition("awi.shapedLightSweep")).makeInstance()
        var center = Animated(Vec2(0.0, 0.5))
        center.keyframes = [
            Keyframe(time: 0, value: Vec2(0.0, 0.5), interpolation: .bezier),
            Keyframe(time: 1.0, value: Vec2(1.0, 0.5))
        ]
        sweep.params["center"] = .point(center)
        let project = scene(effect: sweep, onAdjustment: true)
        let early = try render(r, project, t: 0.15)
        XCTAssertGreaterThan(diff(early, try render(r, project, t: 0.75)), 1)
        let output = URL(fileURLWithPath: "/tmp/awi-authoring/shaped-light-sweep", isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let media: (String) -> URL = { URL(fileURLWithPath: $0) }
        for (index, time) in [0.15, 0.4, 0.6, 0.85].enumerated() {
            let frame = try XCTUnwrap(r.renderImage(project: project, time: time, maxDimension: 160, mediaURL: media))
            try XCTUnwrap(frame.pngData()).write(to: output.appendingPathComponent("sweep-\(index).png"))
        }
        let encoded = try await Exporter().export(project: project, settings: ExportSettings(format: .mp4), mediaURL: media) { _ in }
        try Data(contentsOf: encoded).write(to: output.appendingPathComponent("sweep.mp4"), options: .atomic)
        try FileManager.default.removeItem(at: encoded)
    }

    func testGhostKeepsTheOriginalAndRendersOutsideTheCutout() throws {
        let r = try renderer()
        var p = Project.new(name: "Ghost alpha", width: 64, height: 64, fps: 30, duration: 1, background: .black)
        var layer = p.makeLayer(name: "Red", content: .solid, size: Vec2(16, 16))
        layer.fill = Animated(RGBA(1, 0, 0))
        p.layers = [layer]
        let original = try render(r, p)

        var ghost = try XCTUnwrap(EffectRegistry.definition("awi.ghost")).makeInstance()
        ghost.params["opacity"] = .number(Animated(0))
        p.layers[0].effects = [ghost]
        XCTAssertEqual(try render(r, p), original)

        ghost.params["opacity"] = .number(Animated(30))
        ghost.params["scale"] = .number(Animated(200))
        p.layers[0].effects = [ghost]
        let result = try render(r, p)
        let center = (32 * 64 + 32) * 4
        let outsideOriginal = (32 * 64 + 43) * 4
        let outsideGhost = (32 * 64 + 55) * 4
        XCTAssertGreaterThan(result[center], result[center + 1])
        XCTAssertGreaterThan(result[outsideOriginal + 1], 50)
        XCTAssertLessThan(result[outsideOriginal], 5)
        XCTAssertEqual(result[outsideGhost + 1], original[outsideGhost + 1])
    }

    @MainActor
    func testGhostImpactPreviewRendersAndExports() async throws {
        let r = try renderer()
        var ghost = try XCTUnwrap(EffectRegistry.definition("awi.ghost")).makeInstance()
        var opacity = Animated(0.0)
        opacity.keyframes = [
            Keyframe(time: 0, value: 0, interpolation: .hold),
            Keyframe(time: 0.4, value: 36, interpolation: .bezier),
            Keyframe(time: 0.67, value: 0)
        ]
        var scale = Animated(100.0)
        scale.keyframes = [
            Keyframe(time: 0, value: 100),
            Keyframe(time: 0.4, value: 109, interpolation: .bezier),
            Keyframe(time: 0.67, value: 139)
        ]
        ghost.params["opacity"] = .number(opacity)
        ghost.params["scale"] = .number(scale)
        let project = scene(effect: ghost, onAdjustment: true)
        let original = scene(effect: nil)
        XCTAssertEqual(try render(r, project, t: 0.1), try render(r, original, t: 0.1))
        XCTAssertGreaterThan(diff(try render(r, project, t: 0.43), try render(r, original, t: 0.43)), 1)
        XCTAssertEqual(try render(r, project, t: 0.8), try render(r, original, t: 0.8))

        let output = URL(fileURLWithPath: "/tmp/awi-authoring/ghost", isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let media: (String) -> URL = { URL(fileURLWithPath: $0) }
        for (index, time) in [0.1, 0.4, 0.48, 0.56, 0.8].enumerated() {
            let frame = try XCTUnwrap(r.renderImage(project: project, time: time, maxDimension: 160, mediaURL: media))
            try XCTUnwrap(frame.pngData()).write(to: output.appendingPathComponent("impact-\(index).png"))
        }
        let exported = try await Exporter().export(project: project, settings: ExportSettings(format: .mp4), mediaURL: media) { _ in }
        try Data(contentsOf: exported).write(to: output.appendingPathComponent("ghost-impact.mp4"), options: .atomic)
        try FileManager.default.removeItem(at: exported)
    }

    /// Unmult keeps premultiplied color, so it only shows over a background that isn't black.
    func testUnmultTurnsBlackIntoTransparency() throws {
        let r = try renderer()
        func pixel(_ gray: Double, amount: Double, gamma: Double = 1) throws -> [UInt8] {
            var p = Project.new(name: "unmult", width: 32, height: 32, fps: 30, duration: 1, background: .white)
            var l = p.makeLayer(name: "light", content: .solid, size: Vec2(32, 32))
            l.fill = Animated(RGBA(gray, gray, gray))
            var e = try XCTUnwrap(EffectRegistry.definition("awi11.unmultiply")).makeInstance()
            e.params["amount"] = .number(Animated(amount)); e.params["gamma"] = .number(Animated(gamma))
            l.effects = [e]; p.layers = [l]
            let out = try render(r, p)
            return Array(out[(16 * 32 + 16) * 4..<(16 * 32 + 16) * 4 + 4])
        }
        XCTAssertGreaterThan(try pixel(0, amount: 100)[0], 245, "black is gone: the white background shows")
        XCTAssertLessThan(try pixel(0, amount: 0)[0], 10, "amount 0 changes nothing")
        XCTAssertGreaterThan(try pixel(1, amount: 100)[3], 250, "full brightness stays solid")
        XCTAssertNotEqual(try pixel(0.25, amount: 100, gamma: 0.4)[0], try pixel(0.25, amount: 100, gamma: 2)[0], "gamma shapes the alpha")
    }

    func testEveryEffectChangesTheImage() throws {
        let r = try renderer()
        let base = try render(r, scene(effect: nil))
        for d in EffectRegistry.all where !EffectRegistry.requiredLayerRefIDs.contains(d.id) && d.id != "awi20.softBody" && d.id != "awi11.unmultiply" {
            let out = try render(r, scene(effect: visible(d), onAdjustment: !d.isTransformEffect && !Self.alphaShaped.contains(d.id)))
            let expected = try specialPlate(d.id, effect: nil).map { try render(r, $0) } ?? base
            XCTAssertGreaterThan(diff(expected, out), 0.5, "\(d.name) did not visibly change the image")
            XCTAssertTrue(out.contains { $0 > 10 }, "\(d.name) rendered black")
        }
    }

    func testEveryEffectWorksOnAdjustmentLayer() throws {
        let r = try renderer()
        let base = try render(r, scene(effect: nil))
        for d in EffectRegistry.all where !d.isTransformEffect && !Self.alphaShaped.contains(d.id) && !EffectRegistry.requiredLayerRefIDs.contains(d.id) && d.id != "awi20.softBody" && d.id != "awi11.unmultiply" {
            let out = try render(r, scene(effect: visible(d), onAdjustment: true))
            let expected = try specialPlate(d.id, effect: nil).map { try render(r, $0) } ?? base
            XCTAssertGreaterThan(diff(expected, out), 0.5, "\(d.name) did nothing on an adjustment layer")
        }
    }

    private func catalogPlate(_ e: EffectInstance) -> Project {
        var p = scene(effect: e)
        if EffectRegistry.layerRefIDs.contains(e.typeID),
           let target = p.layers.firstIndex(where: { $0.effects.contains(where: { $0.id == e.id }) }),
           let slot = p.layers[target].effects.firstIndex(where: { $0.id == e.id }) {
            var guide = p.makeLayer(name: "Guide", content: .shape(.star), size: Vec2(72,88))
            guide.isVisible = false
            guide.transform.position = Animated(Vec2(62,78))
            p.layers[target].effects[slot].text = ["layer":guide.id.uuidString]
            p.layers.append(guide)
        }
        return p
    }

    func testDisabledEffectIsIdentity() throws {
        let r = try renderer()
        let base = try render(r, scene(effect: nil))
        for d in EffectRegistry.all {
            var e = visible(d)
            e.isEnabled = false
            let expected = try specialPlate(d.id, effect: nil).map { try render(r, $0) } ?? base
            XCTAssertLessThan(diff(expected, try render(r, catalogPlate(e))), 0.01, "disabled \(d.name) still changes output")
        }
    }

    /// Every slider must change the result somewhere in its range (catches unwired params).
    func testEveryNumericControlIsWired() throws {
        try verifyNumericControls(shard:0)
    }
    func testNumericControlsPart1()throws { try verifyNumericControls(shard:1) }
    func testNumericControlsPart2()throws { try verifyNumericControls(shard:2) }
    func testNumericControlsPart3()throws { try verifyNumericControls(shard:3) }
    func testNumericControlsPart4()throws { try verifyNumericControls(shard:4) }
    func testNumericControlsPart5()throws { try verifyNumericControls(shard:5) }
    func testNumericControlsPart6()throws { try verifyNumericControls(shard:6) }
    func testNumericControlsPart7()throws { try verifyNumericControls(shard:7) }
    private func verifyNumericControls(shard:Int)throws {
        let r = try renderer()
        // Exercise both the actual defaults and an in-between frame. Render
        // success is the contract here. A specific visible result belongs in
        // the job-specific fixtures below (e.g. an empty LUT has no look).
        for (index,d) in EffectRegistry.all.enumerated() where index % 8 == shard {
            try autoreleasepool {
                for (e,time) in [(d.makeInstance(),0.2),(catalogAnimation(d,oneTrack: true),0.65)] {
                    let p = catalogPlate(e)
                    let scale = min(0.375,64.0 / Double(max(1,max(p.width,p.height))))
                    let shot = try XCTUnwrap(r.renderPixels(project: p, time: time, renderScale: scale,
                        preserveAlpha: true,mediaURL: { URL(fileURLWithPath: $0) }),"\(d.id) at \(time)")
                    XCTAssertEqual(shot.rgba.count,shot.width * shot.height * 4,d.id)
                }
            }
        }
        // Params that only matter in a mode not active in this test (documented, not silent).
        let modal: Set<String> = ["ae.hueSaturation/colorizeSat", "awi18.negativeFlash/threshold", "awi18.grade/lutStrength", "awi18.transform/x", "awi18.transform/y",
                                   // Whole-number phases line up (loops), and the tile output only shows past the layer bounds.
                                   "awi20.amWaveWarp/phase", "ae.motionTile/outW", "ae.motionTile/outH",
                                   // Cycle length only applies with Cycle Evolution on; tolerance only in Similar/Dissimilar;
                                   // edge cleaning only touches the few soft key-edge pixels (covered in BackgroundColorRemakeTests).
                                   "ae.fractalNoise/cycles", "ae.lumaKey/tolerance", "ae.lumaKey/edgeClean",
                                   // Same: cycle length only applies with Cycle Evolution on.
                                   "ae.turbulentDisplace/cycleLen", "ae.turbulentDisplace/pinSoft",
                                   // Curve point positions only matter once the curve is bent (flat by default).
                                   // Added curve points only act once switched on.
                                   "awi18.grade/me1x", "awi18.grade/me1y", "awi18.grade/me2x", "awi18.grade/me2y", "awi18.grade/me3x", "awi18.grade/me3y", "awi18.grade/re1x", "awi18.grade/re1y", "awi18.grade/re2x", "awi18.grade/re2y", "awi18.grade/re3x", "awi18.grade/re3y", "awi18.grade/ge1x", "awi18.grade/ge1y", "awi18.grade/ge2x", "awi18.grade/ge2y", "awi18.grade/ge3x", "awi18.grade/ge3y", "awi18.grade/be1x", "awi18.grade/be1y", "awi18.grade/be2x", "awi18.grade/be2y", "awi18.grade/be3x", "awi18.grade/be3y",
                                   "awi18.grade/m25x", "awi18.grade/m50x", "awi18.grade/m75x", "awi18.grade/r25x", "awi18.grade/r50x", "awi18.grade/r75x", "awi18.grade/g25x", "awi18.grade/g50x", "awi18.grade/g75x", "awi18.grade/b25x", "awi18.grade/b50x", "awi18.grade/b75x",
                                   // Hue softness and spill only act on colors at the edge of the keyed hue range (the test shapes are flat colors).
                                   "awi11.colorRangeKey/softness", "awi11.colorRangeKey/spill",
                                   // Burst and floor controls only act with Burst / Floor switched on.
                                   "awi18.particles/burstTime", "awi18.particles/burstCount", "awi18.particles/floorY", "awi18.particles/bounce"]
        for (index,d) in EffectRegistry.all.enumerated() where index%8==shard && !EffectRegistry.requiredLayerRefIDs.contains(d.id) && d.id != "awi20.softBody" && d.id != "awi11.unmultiply" {
            for pd in d.params {
                guard case .number(let lo, let hi, _, _) = pd.kind, !modal.contains("\(d.id)/\(pd.id)"),
                      // Hue-vs curves and their qualifiers (softness, sat/luma range) only move pixels of their own hue (checked on a color wheel in the R4 grade tests).
                      !(d.id == "awi18.grade" && (pd.id.hasPrefix("hue") || pd.id.hasPrefix("q"))) else { continue }
                var a = visible(d), b = visible(d)
                // Seed selects a random rotation field; a zero random strength
                // intentionally leaves all tiles at their fixed Rotation.
                if d.id == "awi.amref.e8404b5764d4f", pd.id == "seed" {
                    a.params["strength"] = .number(Animated(0.35)); b.params["strength"] = .number(Animated(0.35))
                }
                if d.id == "awi.amref.ec88108d754e8" {
                    // Density is the glitch-block grid; RGB fields are the
                    // single-color dot mode, not the source-color mode.
                    if pd.id == "density" { a.params["preset"] = .choice(5); b.params["preset"] = .choice(5) }
                    if ["range", "decay", "fade"].contains(pd.id) {
                        a.params["cutoff"] = .number(Animated(0.15)); b.params["cutoff"] = .number(Animated(0.15))
                        a.params["range"] = .number(Animated(1)); b.params["range"] = .number(Animated(1))
                    }
                    if pd.id == "generators" {
                        a.params["distortion"] = .number(Animated(4)); b.params["distortion"] = .number(Animated(4))
                        a.params["compress"] = .number(Animated(3)); b.params["compress"] = .number(Animated(3))
                    }
                    if ["colorR", "colorG", "colorB"].contains(pd.id) { a.params["colorMode"] = .choice(1); b.params["colorMode"] = .choice(1) }
                }
                if d.id == "awi.amref.e3418485b643b", pd.id == "flicker" {
                    // A large, dense dust field exercises flicker rather than
                    // depending on one tiny mark in the 128px test scene.
                    a.params["density"] = .number(Animated(800)); b.params["density"] = .number(Animated(800))
                    a.params["dotSize"] = .number(Animated(10)); b.params["dotSize"] = .number(Animated(10))
                }
                if d.id == "awi.amref.e7b0d60717ad7", pd.id == "quality" {
                    // Accuracy affects accumulated soft shadow coverage. A
                    // fully solid maximum-alpha shadow can converge earlier.
                    a.params["solidity"] = .number(Animated(0.35)); b.params["solidity"] = .number(Animated(0.35))
                }
                if d.id == "awi18.waveGlitch", pd.id == "steps" {
                    a.params["holdFrames"] = .toggle(true); b.params["holdFrames"] = .toggle(true)
                }
                a.params[pd.id] = .number(Animated(lo + (hi - lo) * 0.02))
                b.params[pd.id] = .number(Animated(lo + (hi - lo) * 0.6))
                if d.id == "awi.textSpacing" && pd.id == "spacing" {
                    // Use visible spacing within this finite text fixture; extreme spacing is covered by stress tests.
                    a.params[pd.id] = .number(Animated(-5)); b.params[pd.id] = .number(Animated(18))
                }
                if d.id == "awi.halftone" {
                    if pd.id == "size" { a.params["version"] = .choice(1); b.params["version"] = .choice(1) }
                    if pd.id == "phase" { a.params["phase"] = .number(Animated(-0.2)); b.params["phase"] = .number(Animated(0.35)) }
                }
                if d.id == "awi.inkOverprint" && ["offsetX", "offsetY"].contains(pd.id) {
                    // Compare offsets that keep both plates on the subject in this small fixture.
                    a.params[pd.id] = .number(Animated(-6))
                    b.params[pd.id] = .number(Animated(12))
                }
                // Sample a one-shot during attack or recovery, before it settles.
                if d.id == "awi.recoilRig" && pd.id == "attack" {
                    a.params["hit"] = .number(Animated(0.46))
                    b.params["hit"] = .number(Animated(0.46))
                }
                if d.id == "awi.recoilRig" && pd.id == "hit" {
                    a.params["hit"] = .number(Animated(0.4))
                    b.params["hit"] = .number(Animated(1.0))
                }
                if d.id == "awi.deepGlow" && pd.id == "softness" {
                    a.params["threshold"] = .number(Animated(50)); b.params["threshold"] = .number(Animated(50))
                }
                if d.id == "awi6.bend" && ["head", "tail"].contains(pd.id) {
                    // End tuning limits curvature when Start leaves a short, wide segment.
                    // Tail has no bend at all in Freeze, so explicitly exercise Same Side.
                    a.params["angle"] = .number(Animated(150)); b.params["angle"] = .number(Animated(150))
                    let start = pd.id == "head" ? 85.0 : 15.0
                    a.params["start"] = .number(Animated(start)); b.params["start"] = .number(Animated(start))
                    a.params["before"] = .choice(1); b.params["before"] = .choice(1)
                }
                // Reference controls must be sampled inside their active domain:
                // periodic endpoints can be identical, and frequency controls
                // intentionally do nothing while their amplitude is zero.
                func both(_ key: String, _ value: Double) {
                    a.params[key] = .number(Animated(value)); b.params[key] = .number(Animated(value))
                }
                func compare(_ low: Double, _ high: Double) {
                    a.params[pd.id] = .number(Animated(low)); b.params[pd.id] = .number(Animated(high))
                }
                switch (d.id,pd.id) {
                case ("awi10.volumetricBeam","dustScale"): both("dust",1)
                case ("awi14.elasticBounce","attack"): both("hit",0.46)
                case ("awi14.elasticBounce","hit"): compare(0.4,1.0)
                case ("awi14.elasticBounce","release"): compare(0.13,1.3)
                case ("awi14.meshJitter","travel"): both("rate",8.5)
                case ("awi14.earthquake","travel"): both("frequency",8.5)
                case ("awi11.advancedChromaKey","recovery"): both("spill",0)
                case ("awi11.advancedChromaKey","spill"): both("recovery",0)
                case ("awi11.edgeRefine","decontaminate"): both("smooth",16); both("contrast",0)
                case ("awi11.edgeRefine","detail"): both("smooth",12)
                default: break
                }
                if d.id == "awi.shadowPlane", pd.id == "ground" {
                    // Below 60% an opaque stand hides its own floor shadow.
                    // Move contact through the base and out to the bottom edge.
                    both("lean", 0)
                    both("length", 55)
                    compare(64, 100)
                }
                if d.id == "awi.inlineLettering", pd.id == "gap" {
                    // A single rule has no gap. Enable its partner on both samples.
                    both("second", 3)
                }
                if d.id == "awi.nineSlice", ["top", "bottom"].contains(pd.id) {
                    // The default height is unchanged, so the vertical caps are bypassed.
                    both("height", 72)
                }
                if d.id == "awi.bitplaneSlip", pd.id == "distance" {
                    // Keep both source positions inside the 160px plate.
                    compare(-15, 23)
                }
                if d.id == "awi.amref.efc580f636abc", pd.id == "EVO2" { both("SPREAD",3) }
                if ["awi.amref.e150bc7e80a57","awi.amref.e255ba2d47539"].contains(d.id), pd.id == "phase" {
                    compare(0.13,0.67)
                }
                if d.id == "awi.amref.ecef0c8a880bd" {
                    // Travel=1 is the identity point of the two-second cycle.
                    if pd.id == "time" { compare(0.7,1.35) }
                    else if ["fbmScale","dispClamp"].contains(pd.id) { both("time",0.7) }
                }
                if ["Cross 3D","Hexagonal Prism","Raster Extrude","Star Polyhedron"].contains(d.name),
                   ["position_x","position_y"].contains(pd.id) {
                    // Source position units are hundredths of world space;
                    // +/-10000 sends both samples out of the camera frustum.
                    let center: Double = pd.id == "position_y" ? 55 : 0
                    compare(center-35,center+35)
                }
                if d.name == "Hexagon Tile Rotate", pd.id == "seed" { both("twirl",135) }
                if d.id == "awi.amref.e821e62f4d00a" {
                    if ["dissolveSpeed","dissolveCurve"].contains(pd.id) { both("dissolveAmt",0.42) }
                    for axis in ["x","y","z","tilt"] {
                        if pd.id.hasPrefix(axis), pd.id.contains("Freq") || pd.id.hasSuffix("Phase") {
                            both(axis+"RandAmp",axis == "tilt" ? 4 : 0.3)
                            both(axis+"WaveAmp",axis == "tilt" ? 6 : 0.3)
                        }
                    }
                    if pd.id == "xPhase" {
                        // Isolate a sine wave and compare opposite peaks at
                        // t=0.4, f=0.5. Broad range fractions nearly coincide.
                        both("amplitude",12); both("xRandAmp",0)
                        both("xWaveAmp",0.8); both("xWaveFreq",0.5)
                        compare(0.1,1.1)
                    }
                    if ["rgbRandomness","rgbFrequency"].contains(pd.id) {
                        both("rgbRandomness",0.8); both("zRandAmp",0.3); both("tiltRandAmp",4)
                        if pd.id == "rgbRandomness" { compare(0.02,0.6) }
                    }
                }
                if d.id == "awi.amref.e5ad5e1e9a0fb",
                   ["tearHeightMin","tearScanFreq","tearScanAmp","bandMix"].contains(pd.id) {
                    both("tearHeightMin",0.6); both("tearHeightRand",0.3)
                    both("tearScanAmp",0.35)
                    if ["tearScanFreq","tearScanAmp","bandMix"].contains(pd.id) {
                        // Band blending and scanlines share the colored-band branch;
                        // force that branch instead of relying on its seed.
                        both("bandProbThr",0); both("blockAffectThr",1)
                        a.params["enableColorBands"] = .toggle(true)
                        b.params["enableColorBands"] = .toggle(true)
                    }
                    if pd.id == "tearHeightMin" { compare(0.02,0.6) }
                    if pd.id == "tearScanAmp" { compare(0.02,0.6) }
                }
                if d.id == "awi.amref.ee440d77aa644", pd.id == "bgSpeed" { both("time",13.7) }
                if d.id == "awi.amref.e616b758142ef" {
                    // Isolate the edited texture/displacement so another
                    // opaque Grunge stage cannot cover its result.
                    let prefix=String(pd.id.prefix(2))
                    if prefix.first == "t", let index=Int(prefix.suffix(1)) {
                        for other in 1...8 { a.params["t\(other)active"] = .toggle(other == index); b.params["t\(other)active"] = .toggle(other == index) }
                        a.params[prefix+"region"] = .choice(0); b.params[prefix+"region"] = .choice(0)
                        if pd.id != prefix+"alpha" { both(prefix+"alpha",100) }
                        if pd.id != prefix+"grain" { both(prefix+"grain",15) }
                        if pd.id.hasSuffix("scale") { compare(0.6,1.6) }
                    } else if prefix == "d1" || prefix == "d2" {
                        a.params[prefix+"offset"] = .point(Animated(Vec2(250,160))); b.params[prefix+"offset"] = .point(Animated(Vec2(250,160)))
                        a.params[prefix+"region"] = .choice(2); b.params[prefix+"region"] = .choice(2)
                        if !pd.id.hasSuffix("grain") { both(prefix+"grain",15) }
                        if pd.id.hasSuffix("scale") { compare(0.6,1.6) }
                    }
                }
                if d.id == MotionTrail.id {
                    a.params["middleEnabled"] = .toggle(true)
                    b.params["middleEnabled"] = .toggle(true)
                    if ["offsetX","offsetY","length","headWidth","tailWidth"].contains(pd.id) {
                        a.params[pd.id] = .number(Animated(4))
                        b.params[pd.id] = .number(Animated(36))
                    }
                }
                if d.id == "awi.volumetricBacklight" {
                    if pd.id != "intensity" { a.params["intensity"] = .number(Animated(220)); b.params["intensity"] = a.params["intensity"] }
                    if pd.id == "bleed" { a.params["bleed"] = .number(Animated(0)); b.params["bleed"] = .number(Animated(32)) }
                }
                // Adjustment layer = effect sees the whole varied scene, not just one flat shape.
                let adj = !d.isTransformEffect && !Self.alphaShaped.contains(d.id)
                // The CRT explicitly filters scanlines out below 350 pixels.
                func controlPlate(_ effect: EffectInstance) -> Project {
                    switch (d.id, pd.id) {
                    case ("awi11.advancedChromaKey",_):
                        // A dim backing and the middle of the matte ramp
                        // exercise shadow adaptation and inverse compositing.
                        var p = scene(effect: nil)
                        var swatch = p.makeLayer(name: "Screen",content: .solid,size: Vec2(144,144))
                        swatch.fill = Animated(pd.id == "shadows" ? RGBA(0.025,0.225,0.05) : RGBA(0.486,0.751,0.520))
                        swatch.effects = [effect]
                        p.layers = [swatch]
                        return p
                    case ("awi11.edgeRefine","detail"),("awi11.edgeRefine","decontaminate"):
                        // Fine, opaque marks beside tinted semi-transparent
                        // ink expose both coverage loss and color contamination.
                        var art = Project.new(name: "Fringe",width: 160,height: 160,fps: 30,duration: 2,background: RGBA(0,0,0,0))
                        let fine = pd.id == "detail"
                        for i in 0..<8 {
                            var ink = art.makeLayer(name: "Ink",content: .solid,size: Vec2(fine ? 2 : 10,136))
                            ink.fill = Animated(fine || i % 2 == 0 ? RGBA(1,0,0) : RGBA(0,0,1,0.2))
                            ink.transform.position = Animated(Vec2(45+Double(i)*10,80))
                            art.layers.append(ink)
                        }
                        var p = scene(effect: nil)
                        p.precomps = [art]
                        var wrapper = p.makeLayer(name: "Paper",content: .precomp(id: art.id),size: Vec2(160,160))
                        wrapper.effects = [effect]
                        p.layers = [wrapper]
                        return p
                    case ("awi.shadowPlane", "ground"):
                        // A downcast shadow needs visible floor beyond the foot.
                        // Keep the entire projection on a uniform light receiver.
                        var floor = Project.new(name: "Contact", width: 160, height: 160, fps: 30, duration: 2, background: .white)
                        var stand = floor.makeLayer(name: "Stand", content: .solid, size: Vec2(64, 80))
                        stand.transform.position = Animated(Vec2(72, 56))
                        stand.effects = [effect]
                        floor.layers = [stand]
                        return floor
                    case ("awi.inlineLettering", "gap"), ("awi.coverageSplit", "solid"),
                         ("awi.counterFill", "threshold"), ("awi.stencilBridges", "threshold"):
                        return ruleAndCounterPlate(effect)
                    default: break
                    }
                    var p = scene(effect: effect, onAdjustment: adj)
                    if d.id == "awi.deskCRT", pd.id == "scan" {
                        p.width = 640
                        p.height = 640
                        p.background = .white
                        p.layers[0].size = Animated(Vec2(640, 640))
                        p.layers[0].transform.position = Animated(Vec2(320, 320))
                    }
                    return p
                }
                let ra = try render(r, controlPlate(a)), rb = try render(r, controlPlate(b))
                var response=diff(ra,rb)
                // Reference shaders expose mode-specific controls (lighting,
                // noise families, blend modes). Exercise those modes rather
                // than treating a neutral/inactive default as a dead control.
                if response <= 0.05, d.id.hasPrefix("awi.amref.") {
                    var modes: [(String,ParamValue)] = []
                    for controller in d.params where controller.id != pd.id {
                        switch controller.kind {
                        case .choice(let labels):
                            modes += labels.indices.map { (controller.id,.choice($0)) }
                        case .toggle:
                            modes.append((controller.id,.toggle(true)))
                            modes.append((controller.id,.toggle(false)))
                        default: break
                        }
                    }
                    for (key,value) in modes {
                        var aa=a,bb=b;aa.params[key]=value;bb.params[key]=value
                        let x=try render(r,scene(effect:aa,onAdjustment:adj))
                        let y=try render(r,scene(effect:bb,onAdjustment:adj))
                        response=max(response,diff(x,y))
                        if response>0.05 { break }
                    }
                }
                XCTAssertGreaterThan(response, 0.05, "\(d.name) › \(pd.name) does nothing in the tested modes")
            }
        }
    }

    func testGaussianBlurIsSymmetricAndConservesBrightness() throws {
        let r = try renderer()
        var p = Project.new(name: "b", width: 101, height: 101, fps: 30, background: .black)
        var dot = p.makeLayer(name: "d", content: .solid, size: Vec2(21, 21))
        dot.fill = Animated(.white)
        var e = EffectRegistry.gaussianBlur.makeInstance()
        e.params["blurriness"] = .number(Animated(10))
        dot.effects = [e]
        p.layers = [dot]
        let px = try render(r, p, t: 0)
        func at(_ x: Int, _ y: Int) -> Int { Int(px[(y * 101 + x) * 4]) }
        XCTAssertEqual(at(40, 50), at(60, 50), accuracy: 2)
        XCTAssertEqual(at(50, 40), at(50, 60), accuracy: 2)
        XCTAssertLessThan(at(50, 50), 255)
        XCTAssertGreaterThan(at(35, 50), 5, "blur did not spread past the layer bounds")
    }

    func testShakeMovesOverTime() throws {
        let r = try renderer()
        var e = EffectRegistry.shake.makeInstance()
        e.params["amplitude"] = .number(Animated(25))
        let p = scene(effect: e)
        XCTAssertGreaterThan(diff(try render(r, p, t: 0.1), try render(r, p, t: 0.6)), 0.5)
    }

    func testChromaKeyRemovesGreen() throws {
        let r = try renderer()
        var p = Project.new(name: "k", width: 64, height: 64, fps: 30, background: .black)
        var g = p.makeLayer(name: "g", content: .solid, size: Vec2(64, 64))
        g.fill = Animated(RGBA(0.05, 0.85, 0.1))
        g.effects = [EffectRegistry.chromaKey.makeInstance()]
        p.layers = [g]
        let px = try render(r, p, t: 0)
        XCTAssertLessThan(Int(px[(32 * 64 + 32) * 4 + 1]), 20, "green screen not keyed out")
    }

    func testOldProjectWithoutEffectsStillDecodes() throws {
        var p = Project.new(name: "old", width: 10, height: 10, fps: 30)
        p.layers.append(p.makeLayer(name: "l", content: .solid, size: Vec2(10, 10)))
        var json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(p)) as! [String: Any]
        var layers = json["layers"] as! [[String: Any]]
        layers[0].removeValue(forKey: "effects")
        layers[0].removeValue(forKey: "blendMode")
        json["layers"] = layers
        let data = try JSONSerialization.data(withJSONObject: json)
        let back = try JSONDecoder().decode(Project.self, from: data)
        XCTAssertEqual(back.layers[0].effects.count, 0)
        XCTAssertEqual(back.layers[0].blendMode, .normal)
    }

    /// Layer-referencing effects: a displacement map from another layer moves pixels; Set Matte cuts by it.
    func testLayerReferenceEffects() throws {
        let r = try renderer()
        var p = scene(effect: nil)
        var map = p.makeLayer(name: "map", content: .solid, size: Vec2(160, 160))
        map.fill = Animated(RGBA(1, 1, 1))
        map.isVisible = true
        p.layers.append(map)
        let base = try render(r, p)
        var d = EffectRegistry.displacementMap18.makeInstance()
        d.params["h"] = .number(Animated(40))
        d.text = ["layer": map.id.uuidString]
        var withMap = p
        if let i = withMap.layers.firstIndex(where: { $0.name == "star" }) { withMap.layers[i].effects = [d] }
        XCTAssertGreaterThan(diff(base, try render(r, withMap)), 0.3, "displacement map from another layer moves pixels")
        var m = EffectRegistry.setMatte18.makeInstance()
        m.params["invert"] = .toggle(true)
        m.text = ["layer": map.id.uuidString]
        var matted = p
        if let i = matted.layers.firstIndex(where: { $0.name == "star" }) { matted.layers[i].effects = [m] }
        XCTAssertGreaterThan(diff(base, try render(r, matted)), 0.3, "inverted set matte from a full white layer hides the star")
    }
}


extension EffectTests {
    // An original, media-free two-shot edit. Both print plates stay editable
    // after importing the package. No test artwork is baked into the app.
    private func eclipsePrint(night: Bool) -> Project {
        let paper = RGBA(hex: night ? 0x111727 : 0xFFEACE)
        let ink = RGBA(hex: night ? 0xFFF2D7 : 0x201625)
        let accent = RGBA(hex: night ? 0x7788E9 : 0xEB3C21)
        let headline = night ? "LUNAR" : "SOLAR"
        var p = Project.new(name:headline,width:1080,height:1350,fps:60,duration:2,background:paper)
        func title(_ words:String, y:Double, size:Double, face:String, spacing:Double) -> Layer {
            var l = p.makeLayer(name:words,content:.text,size:Vec2(1060,size*1.55))
            var t = TextData(string:words,fontSize:size)
            t.fontName = face
            t.fill = Animated(ink)
            t.tracking = Animated(spacing)
            l.text = t
            l.transform.position = Animated(Vec2(540,y))
            return l
        }
        func disc(_ name:String, _ diameter:Double, _ color:RGBA) -> Layer {
            var l = p.makeLayer(name:name,content:.shape(.ellipse),size:Vec2(diameter,diameter))
            l.transform.position = Animated(Vec2(540,716))
            l.fill = Animated(color)
            return l
        }
        var type = title(headline,y:238,size:287,face:"HelveticaNeue-CondensedBlack",spacing:-4)
        if !night {
            type.transform.position.keyframes = [
                Keyframe(time:0.52,value:Vec2(540,332),interpolation:.bezier,easeOut:EaseHandle(x:0.16,y:0.88)),
                Keyframe(time:1.29,value:Vec2(540,238))]
        }
        let folio = title(night ? "01     /     OCCULTATION" : "02     /     FIRST LIGHT",y:75,size:28,face:"Menlo-Bold",spacing:5)
        let footer = title("E C L I P S E",y:1244,size:42,face:"HelveticaNeue-Medium",spacing:12)
        var orbit = disc("Inclination",980,RGBA(0,0,0,0))
        orbit.transform.scale = Animated(Vec2(100,22))
        orbit.transform.rotation = Animated(night ? -22 : 22)
        orbit.stroke.enabled = true
        orbit.stroke.width = Animated(5)
        orbit.stroke.color = Animated(ink)
        var contact = disc("Contact",26,ink)
        contact.transform.position = Animated(Vec2(994,night ? 532 : 900))
        var eclipse = disc("Occluder",668,paper)
        eclipse.transform.position.keyframes = night ? [
            Keyframe(time:0,value:Vec2(325,653),interpolation:.bezier),
            Keyframe(time:1.1,value:Vec2(552,719))] : [
            Keyframe(time:0.48,value:Vec2(577,716),interpolation:.bezier,easeOut:EaseHandle(x:0.23,y:0.62)),
            Keyframe(time:1.76,value:Vec2(1430,402))]
        let sun = disc("Limb",686,accent)
        var stock = p.makeLayer(name:"Paper",content:.solid,size:Vec2(1080,1350))
        stock.fill = Animated(paper)
        p.layers = [folio,type,footer,contact,orbit,eclipse,sun,stock]
        return p
    }

    func testEclipseCutRoundTripAcrossTwoEditablePlates() throws {
        let r = try renderer()
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at:folder) }
        let store = ProjectStore(root:folder)
        let out = URL(fileURLWithPath:"/tmp/awi-authoring/eclipse",isDirectory:true)
        try fm.createDirectory(at:out,withIntermediateDirectories:true)
        var p = Project.new(name:"Eclipse",width:1080,height:1350,fps:60,duration:2)
        let a = eclipsePrint(night:true), b = eclipsePrint(night:false)
        p.precomps = [a,b]
        var glass = EffectRegistry.impactGlass.makeInstance()
        var progress = Animated(0.0)
        progress.keyframes = [
            Keyframe(time:0.30,value:0,interpolation:.bezier,easeOut:EaseHandle(x:0.16,y:0.48)),
            Keyframe(time:0.47,value:22,interpolation:.bezier,easeOut:EaseHandle(x:0.28,y:0.05)),
            Keyframe(time:1.37,value:100,easeIn:EaseHandle(x:0.57,y:1))]
        glass.params["progress"] = .number(progress)
        glass.params["slip"] = .number(Animated(126.0))
        glass.params["gravity"] = .number(Animated(476.0))
        glass.params["tumble"] = .number(Animated(202.0))
        glass.params["edge"] = .number(Animated(92.0))
        var top = p.makeLayer(name:"Lunar print",content:.precomp(id:a.id),size:Vec2(1080,1350))
        top.effects = [glass]
        let lower = p.makeLayer(name:"Solar print",content:.precomp(id:b.id),size:Vec2(1080,1350))
        p.layers = [top,lower]
        let source = try ProjectPackage.export(p,store:store)
        defer { try? fm.removeItem(at:source) }
        let data = try Data(contentsOf:source)
        try data.write(to:out.appendingPathComponent("Eclipse.awi"),options:.atomic)
        let saved = try ProjectPackage.importPackage(data,store:store)
        let reopened = try store.load(saved.id)
        XCTAssertEqual(reopened.precomps.count,2)
        XCTAssertEqual(reopened.layers.first?.effects.first?.params["progress"],glass.params["progress"])
        func image(_ project: Project, at t:Double) throws -> Data {
            let rendered = try XCTUnwrap(r.renderImage(project:project,time:t,maxDimension:540,mediaURL:{ URL(fileURLWithPath:$0) }))
            return try XCTUnwrap(rendered.pngData())
        }
        let before = try image(p,at:0.81)
        XCTAssertTrue(try image(reopened,at:0.81) == before, "Reopening moved the impact")
        var isolated = reopened
        isolated.layers.removeFirst()
        XCTAssertTrue(try image(reopened,at:1.75) == image(isolated,at:1.75),"Residual pane after the transition")
        var revised = reopened
        revised.precomps[1].layers[1].text?.string = "DAWN"
        XCTAssertTrue(try image(revised,at:1.75) != image(reopened,at:1.75), "Nested type didn't update")
        for index in 0..<48 {
            try autoreleasepool {
                let png = try image(reopened,at:Double(index)/24)
                try png.write(to:out.appendingPathComponent(String(format:"plate-%02d.png",index)))
            }
        }
    }

    func testTextFrameOpacityAndResponsiveWidth() throws {
        let gpu = try renderer()
        var p = Project.new(name: "Labels", width: 640, height: 240, fps: 60, duration: 2, background: RGBA(0,0,0,0))
        var l = p.makeLayer(name: "Route", content: .text, size: Vec2(100, 90))
        l.transform.position = Animated(Vec2(320, 120))
        var td = TextData(string: "I", fontSize: 64)
        td.fill = Animated(.white)
        var frame = TextFrameStyle()
        frame.opacity = Animated(100.0)
        frame.color = Animated(RGBA(hex: 0x105024))
        td.style = TextStyleStack(frame: frame)
        l.text = td
        l.transform.opacity = Animated(50.0)
        p.layers = [l]
        func coverage() throws -> Int {
            let pixels = try XCTUnwrap(gpu.renderPixels(project: p, time: 0, preserveAlpha: true,
                                                        mediaURL: { URL(fileURLWithPath: $0) })).rgba
            let alpha = stride(from: 3, to: pixels.count, by: 4).map { pixels[$0] }
            XCTAssertLessThanOrEqual(alpha.max() ?? 0, 130, "Glyph and plate must fade as one")
            return alpha.filter { $0 > 120 }.count
        }
        let short = try coverage()
        XCTAssertGreaterThan(short, 1200)
        p.layers[0].text?.string = "MIDNIGHT"
        XCTAssertGreaterThan(try coverage(), short * 2)
    }

    func testNightRailCoverVariantsAndTransparentWordmark() throws {
        _ = try renderer()
        let out = URL(fileURLWithPath: "/tmp/awi-authoring/rail-covers", isDirectory: true)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: temp) }
        let store = ProjectStore(root: temp)
        let source = NightRailStudy.make()
        try store.save(source)
        let live = try store.load(source.id)
        func write(_ project: Project, _ crop: FrameCrop, _ format: FrameFormat, _ scale: Double,
                   _ width: Int, _ height: Int) throws -> CGImage {
            let url = try Exporter.renderFrame(project: project, time: 2.35, scale: scale,
                                               format: format, crop: crop, alignment: 0.25,
                                               mediaURL: { URL(fileURLWithPath: $0) })
            defer { try? FileManager.default.removeItem(at: url) }
            let data = try Data(contentsOf: url)
            let image = try XCTUnwrap(UIImage(data: data)?.cgImage)
            XCTAssertEqual(image.width, width)
            XCTAssertEqual(image.height, height)
            let ext = format == .jpg ? ".jpg" : ".png"
            try data.write(to: out.appendingPathComponent(project.name + ext))
            return image
        }
        for crop in [FrameCrop.landscape, .square, .vertical] {
            try autoreleasepool {
                let w = crop == .landscape ? 1280 : 720
                let h = crop == .vertical ? 1280 : 720
                let name = crop == .landscape ? "Express" : crop == .square ? "Station" : "Departure"
                let variant = try NightRailStudy.poster(live, name: name, width: w, height: h)
                try store.save(variant)
                var reopened = try store.load(variant.id)
                if crop == .square {
                    reopened.layers[0].text?.string = "LAST RAIL"
                    try store.save(reopened)
                    reopened = try store.load(reopened.id)
                    XCTAssertEqual(reopened.layers[0].text?.string, "LAST RAIL")
                }
                let archive = try ProjectPackage.export(reopened, store: store)
                defer { try? FileManager.default.removeItem(at: archive) }
                try Data(contentsOf: archive).write(to: out.appendingPathComponent(name + ".awi"))
                _ = try write(reopened, crop, crop == .landscape ? .jpg : .png, 1, w, h)
            }
        }
        let untouched = try store.load(source.id)
        let title = try XCTUnwrap(untouched.layers.first { $0.name == "NIGHT RAIL" })
        XCTAssertEqual(title.text?.string, "NIGHT RAIL")
        var plate = live
        plate.name = "Wordmark"
        plate.layers = [title]
        plate.width = 540
        plate.height = 128
        plate.layers[0].transform.position = Animated(Vec2(270,64))
        plate.layers[0].transform.scale = Animated(Vec2(50,50))
        let alpha = try write(plate, .original, .pngAlpha, 2, 1080, 256)
        var pixels = [UInt8](repeating: 0, count: 4 * alpha.width * alpha.height)
        try pixels.withUnsafeMutableBytes { (buf: UnsafeMutableRawBufferPointer) in
            let ctx = try XCTUnwrap(CGContext(data: buf.baseAddress, width: alpha.width, height: alpha.height,
                bitsPerComponent: 8, bytesPerRow: 4 * alpha.width, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            ctx.draw(alpha, in: CGRect(x: 0, y: 0, width: 1080, height: 256))
        }
        let mask = stride(from: 3, to: pixels.count, by: 4).map { pixels[$0] }
        XCTAssertEqual(mask.first, 0)
        XCTAssertTrue(mask.contains(255))
        XCTAssertTrue(mask.contains { $0 > 0 && $0 < 255 })
    }

    func testOrbitWordmarkRetainsEditableCounterAndTaper() throws {
        let gpu = try renderer()
        let out = URL(fileURLWithPath: "/tmp/awi-authoring/orbit", isDirectory: true)
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: temp) }
        let store = ProjectStore(root: temp)
        let original = OrbitStudy.make()
        let archive = try ProjectPackage.export(original, store: store)
        defer { try? FileManager.default.removeItem(at: archive) }
        let data = try Data(contentsOf: archive)
        let saved = try ProjectPackage.importPackage(data, store: store)
        var edit = try store.load(saved.id)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        try data.write(to: out.appendingPathComponent("Orbit.awi"))
        func pixels(_ p: Project, _ t: Double) throws -> [UInt8] {
            // Match the transparent PNG export. The saved project keeps its dark backing.
            var transparent = p
            transparent.background.a = 0
            return try XCTUnwrap(gpu.renderPixels(project: transparent, time: t, preserveAlpha: true,
                                                   mediaURL: { URL(fileURLWithPath: $0) })).rgba
        }
        let still = try pixels(edit, 2)
        XCTAssertEqual(still[(270*960 + 282)*4+3],0, "Counter must remain open")
        XCTAssertGreaterThan(still[(270*960 + 337)*4+3],230, "The O needs a solid rim")
        XCTAssertTrue(try pixels(edit, 2.75) == still, "The logo must settle")
        XCTAssertTrue(try pixels(original, 0.38) == pixels(edit, 0.38))
        for format in [FrameFormat.png, .pngAlpha] {
            let url = try Exporter.renderFrame(project: edit, time: 2, scale: 1, format: format, crop: .original,
                                               alignment: 0.5, mediaURL: { URL(fileURLWithPath: $0) })
            defer { try? FileManager.default.removeItem(at: url) }
            try Data(contentsOf: url).write(to: out.appendingPathComponent(format == .png ? "solid.png" : "transparent.png"))
        }
        for i in 0...24 {
            try autoreleasepool {
                let frame = try XCTUnwrap(gpu.renderImage(project: edit, time: Double(i)/12, maxDimension: 640,
                                                          mediaURL: { URL(fileURLWithPath:$0) }))
                try XCTUnwrap(frame.pngData()).write(to: out.appendingPathComponent(String(format:"orbit-%02d.png", i)))
            }
        }
        let mark = try XCTUnwrap(edit.layers.firstIndex { $0.name == "Aperture" })
        let word = try XCTUnwrap(edit.layers.firstIndex { $0.name == "Word ending" })
        let before = try pixels(edit, 0.93)
        var contents = try XCTUnwrap(edit.layers[mark].shapeContents)
        var shape = try XCTUnwrap(contents[1].component)
        XCTAssertEqual(shape.path.keyframes.map { $0.value.vertices.count }, [8,8])
        let last = shape.path.keyframes[1].value
        shape.path.keyframes[1].value = last.reordered(start: 1, backwards: false)
        contents[1].component = shape
        edit.layers[mark].shapeContents = contents
        XCTAssertTrue(try pixels(edit, 0.93) != before)
        edit.layers[word].text?.string = "PEN"
        edit.duration = 3.5
        edit.layers[word].outPoint = 3.5
        edit.layers[mark].outPoint = 3.5
        try store.save(edit)
        let revised = try store.load(edit.id)
        XCTAssertEqual(revised.duration, 3.5)
        XCTAssertTrue(try pixels(revised, 3.2) != still)
        XCTAssertTrue(try pixels(revised, 3.2) == pixels(revised, 2.0))
    }

    func testNightRailInterfaceSurvivesReopenAndRetiming() throws {
        let gpu = try renderer()
        let out = URL(fileURLWithPath: "/tmp/awi-authoring/night-rail", isDirectory: true)
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: temp) }
        let store = ProjectStore(root: temp)
        let original = NightRailStudy.make()
        let archive = try ProjectPackage.export(original, store: store)
        defer { try? FileManager.default.removeItem(at: archive) }
        let data = try Data(contentsOf: archive)
        let saved = try ProjectPackage.importPackage(data, store: store)
        let restored = try store.load(saved.id)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        try data.write(to: out.appendingPathComponent("Night Rail.awi"), options: .atomic)
        func shot(_ p: Project, _ time: Double) throws -> Data {
            let frame = try XCTUnwrap(gpu.renderImage(project: p, time: time, maxDimension: 540,
                                                      mediaURL: { URL(fileURLWithPath: $0) }))
            return try XCTUnwrap(frame.pngData())
        }
        let result = try shot(restored, 2.35)
        XCTAssertTrue(try shot(original, 2.35) == result, "Result layout changed on reopen")
        XCTAssertTrue(try shot(original, 0.8) == shot(restored, 0.8), "Input or cursor changed on reopen")
        var modified = restored
        let word = try XCTUnwrap(modified.layers.firstIndex { $0.name == "Destination" })
        modified.layers[word].text?.string = "OSAKA"
        XCTAssertTrue(try shot(modified, 2.35) != result, "Destination text stayed frozen")
        let panel = try XCTUnwrap(modified.layers.firstIndex { $0.name == "Ticket" })
        modified = restored
        modified.layers[panel].size = Animated(Vec2(824, 716))
        XCTAssertTrue(try shot(modified, 2.35) != shot(restored, 2.35), "Panel resize was lost")
        let late = NightRailStudy.make(action: 1.65)
        XCTAssertTrue(try shot(late, 1.5) != shot(restored, 1.5), "Result ignored the action time")
        for frame in 0..<60 {
            try autoreleasepool {
                let png = try shot(restored, Double(frame) / 24)
                try png.write(to: out.appendingPathComponent(String(format: "rail-%02d.png", frame)))
            }
        }
    }
}
