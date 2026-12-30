import XCTest
@testable import AWIeffect

final class ResponsivePreviewTests:XCTestCase {
    func testRapidEditingLimitsDraftWorkAndReleaseRestoresResolution() {
        let quality = MetalPreview.Coordinator.interactionQuality
        XCTAssertEqual(quality(1, true, false, 1080), 0.5)
        XCTAssertEqual(quality(1, true, false, 1920) * 1920, 540)
        XCTAssertEqual(quality(1, true, true, 1920), 1)
        XCTAssertEqual(quality(1, false, false, 1920), 1)
        XCTAssertEqual(quality(0.25, true, false, 1080), 0.25)
    }

    func testPlaybackNeverSeedsSettledCacheEvenWhenASettleTimerFires() {
        XCTAssertFalse(MetalPreview.Coordinator.isSettledFrame(playing: true, quality: 1))
        XCTAssertFalse(MetalPreview.Coordinator.isSettledFrame(playing: false, quality: 0.75))
        XCTAssertTrue(MetalPreview.Coordinator.isSettledFrame(playing: false, quality: 1))
    }

    func testOnlyCompleteFrameRunsCanPlayAtCachedResolution() {
        let all = [0: true, 1: true, 2: true]
        let gap = [0: true, 2: true, 3: true]
        XCTAssertTrue(MetalPreview.Coordinator.canPlayFromCache(duration: 0.05, fps: 60, keys: all.keys))
        XCTAssertFalse(MetalPreview.Coordinator.canPlayFromCache(duration: 0.05, fps: 60, keys: gap.keys))
        XCTAssertFalse(MetalPreview.Coordinator.canPlayFromCache(duration: 0.051, fps: 60, keys: all.keys))
        XCTAssertFalse(MetalPreview.Coordinator.canPlayFromCache(duration: .infinity, fps: 60, keys: all.keys))
    }

    func testEditorRevisionInvalidatesOnlyChangedContentAndExplicitRedraws() {
        let coordinator=MetalPreview.Coordinator()
        var project=Project.new(name:"Responsiveness",width:160,height:160,fps:60,duration:2)
        var layer=project.makeLayer(name:"Shape",content:.shape(.rectangle),size:Vec2(80,80))
        layer.effects=Array(repeating:EffectRegistry.deepGlow.makeInstance(),count:8)
        project.layers=[layer]
        coordinator.updateProject(project,redrawToken:0,contentRevision:1)
        let revision=coordinator.renderRevision
        for _ in 0..<240 { coordinator.updateProject(project,redrawToken:0,contentRevision:1) }
        XCTAssertEqual(coordinator.renderRevision,revision,"Playback ticks must not invalidate content caches")
        project.layers[0].transform.position=Animated(Vec2(30,40))
        coordinator.updateProject(project,redrawToken:0,contentRevision:2)
        XCTAssertEqual(coordinator.renderRevision,revision+1)
        coordinator.updateProject(project,redrawToken:1,contentRevision:2)
        XCTAssertEqual(coordinator.renderRevision,revision+2)
        coordinator.updateProject(project,redrawToken:1)
        XCTAssertEqual(coordinator.renderRevision,revision+3,"Derived views must return to safe equality checks")
    }
    func testRevisionFastPathCostOnLargeAnimatedComposition() {
        var project=Project.new(name:"Heavy project",width:1080,height:1920,fps:60,duration:10)
        for index in 0..<32 {
            var layer=project.makeLayer(name:"Layer \(index)",content:.shape(.rectangle),size:Vec2(200,200))
            layer.effects=[EffectRegistry.deepGlow.makeInstance(),EffectRegistry.gaussianBlur.makeInstance()]
            for key in 0..<50 { layer.transform.rotation.insertKeyframe(Keyframe(time:Double(key)/5,value:Double(key)*12)) }
            project.layers.append(layer)
        }
        let coordinator=MetalPreview.Coordinator();coordinator.updateProject(project,redrawToken:0,contentRevision:1)
        measure { for _ in 0..<1000 { coordinator.updateProject(project,redrawToken:0,contentRevision:1) } }
    }
    @MainActor
    func testCachedFramesBelongOnlyToTheirActiveViewAndEditor() async {
        let a = PreviewCacheMonitor(), b = PreviewCacheMonitor()
        let old = UUID(), fresh = UUID()
        let cached = PreviewCacheMonitor.Snapshot(project: UUID(), frames: IndexSet(0..<8), fps: 60)
        let next = PreviewCacheMonitor.Snapshot(project: UUID(), frames: IndexSet(3..<6), fps: 24)
        a.attach(old)
        await Task.yield()
        a.publish(cached, from: old)
        XCTAssertEqual(a.snapshot, cached)
        XCTAssertTrue(b.snapshot.frames.isEmpty)
        a.attach(fresh)
        a.detach(old)
        a.publish(next, from: fresh)
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            DispatchQueue.main.async { done.resume() }
        }
        a.publish(cached, from: old)
        XCTAssertEqual(a.snapshot, next)
        a.detach(fresh)
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            DispatchQueue.main.async { done.resume() }
        }
        XCTAssertTrue(a.snapshot.frames.isEmpty)
    }

    @MainActor
    func testPreviewSkipsUnchangedDrawsAndInvalidatesWhenSwitchingCameraView() {
        let coordinator = MetalPreview.Coordinator()
        var project = Project.new(name: "Preview", width: 160, height: 160, fps: 60, duration: 2)
        project.layers = [project.makeLayer(name: "Camera", content: .camera, size: Vec2(1, 1))]
        coordinator.updateProject(project, redrawToken: 0, contentRevision: 1)
        func update(_ time: Double, playing: Bool = false) -> Bool {
            coordinator.updateDisplay(time: time, zoom: 1, pan: .zero, qualityCap: 1, playing: playing, caching: true)
        }
        XCTAssertTrue(update(0))
        XCTAssertFalse(update(0.001), "Unrelated UI updates at the same project frame should not redraw")
        XCTAssertTrue(update(1.0 / 60))
        XCTAssertTrue(update(1.0 / 60, playing: true))
        project.layers[0].isVisible = false
        coordinator.updateProject(project, redrawToken: 0, contentRevision: 1, isFreeView: true)
        XCTAssertTrue(update(1.0 / 60, playing: true))
        coordinator.setSuspended(true)
        XCTAssertFalse(update(1.0 / 60, playing: true))
        coordinator.setSuspended(false)
        XCTAssertTrue(update(1.0 / 60, playing: true))
    }

    func testBackgroundPrerenderAvoidsCameraAndNestedCompositions() {
        var project = Project.new(name: "Lookahead", width: 160, height: 160, fps: 60, duration: 2)
        project.layers = [project.makeLayer(name: "Card", content: .solid, size: Vec2(50, 50))]
        XCTAssertTrue(MetalPreview.Coordinator.canPrerender(project))
        var camera = project.makeLayer(name: "Camera", content: .camera, size: Vec2(1, 1))
        camera.isVisible = false
        project.layers.append(camera)
        XCTAssertFalse(MetalPreview.Coordinator.canPrerender(project))
        project.layers[1].content = .precomp(id: UUID())
        XCTAssertFalse(MetalPreview.Coordinator.canPrerender(project))
    }

    func testSupersededPreviewRequestsStayCancelled() {
        let old=TextPresetPreviewRequest(),current=TextPresetPreviewRequest()
        old.cancel();old.cancel()
        XCTAssertTrue(old.isCancelled);XCTAssertFalse(current.isCancelled)
    }
}

extension ResponsivePreviewTests {
    func testPlaybackMeasuresDisplayedChangesAndRejectsLateSamples() throws {
        let meter = PlaybackMeasurement()
        let old = meter.start(fps:30)
        let current = meter.start(fps:60)
        meter.record(old,frame:99,time:35,fromCache:false)
        meter.record(current,frame:0,time:0,fromCache:true)
        for i in 0...60 {
            let time = 1 + Double(i)/60
            meter.record(current,frame:i,time:time,fromCache:i<10)
            meter.record(current,frame:i,time:time+0.005,fromCache:false)
        }
        let summary = try XCTUnwrap(meter.snapshot())
        XCTAssertEqual(try XCTUnwrap(summary.rate),60,accuracy:0.001)
        XCTAssertEqual(summary.p95,17)
        XCTAssertEqual(summary.cached,10)
        meter.record(current,frame:61,time:2.25,fromCache:false)
        meter.record(current,frame:62,time:1.99,fromCache:false)
        let slow = try XCTUnwrap(meter.snapshot())
        XCTAssertEqual(slow.count,62)
        XCTAssertEqual(slow.worstGap,0.25,accuracy:0.001)
        XCTAssertEqual(slow.p95,17)
        meter.clear()
        meter.record(current,frame:70,time:3,fromCache:false)
        XCTAssertNil(meter.snapshot())
    }
}

extension ResponsivePreviewTests {
    func testProfilingIgnoresStaleCompletionsAndTracksSlowFrames() throws {
        let movie = MovieMeasurement()
        let old = movie.start(), token = movie.start()
        movie.record(old, frame: 500, preparation: 8, gpuTime: 9, waiting: 7)
        for i in 0..<20 {
            movie.record(token, frame: i, preparation: i == 8 ? 0.7 : 0.005,
                         gpuTime: i == 9 ? 0.2 : 0, waiting: i == 10 ? 0.9 : 0)
        }
        let report = try XCTUnwrap(movie.snapshot())
        XCTAssertEqual(report.cpu.count, 20)
        XCTAssertEqual(report.cpu.p95, 5)
        XCTAssertEqual(report.cpu.slowestFrame, 8)
        XCTAssertEqual(report.gpu.count, 1)
        XCTAssertEqual(report.gpu.slowestFrame, 9)
        XCTAssertEqual(report.queue.slowestFrame, 10)
        movie.clear()
        movie.record(token, frame: 10, preparation: 1, gpuTime: 1, waiting: 1)
        XCTAssertNil(movie.snapshot())
        let player = PlaybackMeasurement()
        let previous = player.start(fps: 60), current = player.start(fps: 24)
        player.recordWork(previous, frame: 20, preparation: 5, gpuTime: 6, waiting: 7)
        player.recordWork(current, frame: 0, preparation: 0.1, gpuTime: .nan, waiting: .infinity)
        XCTAssertEqual(player.snapshot()?.work.cpu.count, 1)
        XCTAssertNil(player.snapshot()?.work.gpu.p95)
        XCTAssertNil(player.snapshot()?.work.queue.p95)
    }
}
