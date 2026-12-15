import XCTest
@testable import AWIeffect

final class ResponsivePreviewTests:XCTestCase {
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
