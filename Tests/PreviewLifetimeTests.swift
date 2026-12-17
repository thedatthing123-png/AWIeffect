import XCTest
import MetalKit
@testable import AWIeffect

@MainActor final class PreviewLifetimeTests: XCTestCase {
    private let project = Project.new(name: "Preview lifetime", width: 160, height: 160, fps: 60, duration: 4)

    func testLiveFramesSurvivePlaybackAndRapidScrubbing() {
        let preview = MetalPreview.Coordinator()
        preview.updateProject(project, redrawToken: 0, contentRevision: 1)
        let size = CGSize(width: 320, height: 320)
        preview.updateDrawableSize(size)
        let queued = preview.liveLifetime
        for tick in 0..<240 {
            let playing = tick < 120
            let frame = playing ? tick : (tick * 37) % 240
            preview.updateProject(project, redrawToken: 0, contentRevision: 1)
            preview.updateDrawableSize(size)
            _ = preview.updateDisplay(time: Double(frame) / 60, zoom: 1, pan: .zero,
                                      qualityCap: 1, playing: playing, caching: playing)
            XCTAssertTrue(queued === preview.liveLifetime)
        }
        var presented = false
        XCTAssertTrue(queued.encodeIfCurrent {})
        queued.presentIfCurrent { presented = true }
        XCTAssertTrue(presented)
    }

    func testSliderEditsPinchesAndOrbitDragsKeepFramesMoving() {
        let preview = MetalPreview.Coordinator()
        preview.updateProject(project, redrawToken: 0, contentRevision: 1)
        let beforeDrag = preview.liveLifetime
        let revision = preview.renderRevision
        for tick in 1...60 {
            preview.updateProject(project, redrawToken: tick, contentRevision: UInt64(tick + 1))
            preview.configureRenderPreview(area: 0..<60, clearID: UInt64(tick), run: nil)
            _ = preview.updateDisplay(time: 0, zoom: 1 + CGFloat(tick) / 60,
                                      pan: CGSize(width: CGFloat(tick), height: 5),
                                      qualityCap: 1, playing: false, caching: false)
            XCTAssertTrue(beforeDrag === preview.liveLifetime)
        }
        XCTAssertGreaterThan(preview.renderRevision, revision)
        var orbit = OrbitCamera(yaw: 10, pitch: 5, distance: 1.6, pan: .zero)
        preview.updateProject(OrbitView.scene(project, orbit: orbit, time: 0), redrawToken: 60, isOrbitView: true)
        XCTAssertFalse(beforeDrag.isCurrent)
        let orbitFrame = preview.liveLifetime
        for tick in 0..<60 {
            orbit.yaw += 1
            preview.updateProject(OrbitView.scene(project, orbit: orbit, time: Double(tick) / 60),
                                  redrawToken: 60, isOrbitView: true)
            XCTAssertTrue(orbitFrame === preview.liveLifetime)
        }
    }

    func testSceneCameraAndOrbitSwitchesRetireOnlyTheOldView() {
        let preview = MetalPreview.Coordinator()
        preview.updateProject(project, redrawToken: 0, contentRevision: 1)
        let original = preview.liveLifetime
        preview.updateProject(project, redrawToken: 0, contentRevision: 2, isFreeView: true)
        XCTAssertFalse(original.isCurrent)
        let free = preview.liveLifetime
        preview.updateProject(project, redrawToken: 0, isFreeView: true, isOrbitView: true)
        XCTAssertFalse(free.isCurrent)
        let orbitFrame = preview.liveLifetime
        preview.updateProject(project, redrawToken: 0, isFreeView: true)
        XCTAssertFalse(orbitFrame.isCurrent)
        let returned = preview.liveLifetime
        let next = Project.new(name: "New scene", width: 160, height: 160, fps: 60, duration: 4)
        preview.updateProject(next, redrawToken: 0, isFreeView: true)
        XCTAssertFalse(returned.isCurrent)
        XCTAssertTrue(preview.liveLifetime.isCurrent)
    }

    func testViewportChangesSuspensionAndTeardownRetireQueuedFrames() {
        var last: PreviewLifetime?
        do {
            let preview = MetalPreview.Coordinator()
            preview.updateProject(project, redrawToken: 0, contentRevision: 1)
            preview.updateDrawableSize(CGSize(width: 320, height: 320))
            let oldSize = preview.liveLifetime
            preview.updateDrawableSize(CGSize(width: 640, height: 320))
            XCTAssertFalse(oldSize.isCurrent)
            let resized = preview.liveLifetime
            _ = preview.updateDisplay(time: 0, zoom: 1, pan: .zero, qualityCap: 1, playing: false, caching: true)
            preview.setSuspended(true)
            preview.setSuspended(false)
            XCTAssertFalse(resized.isCurrent)
            XCTAssertTrue(preview.updateDisplay(time: 0, zoom: 1, pan: .zero, qualityCap: 1,
                                                playing: false, caching: true))
            last = preview.liveLifetime
            XCTAssertTrue(preview.liveLifetime.isCurrent)
        }
        XCTAssertEqual(last?.isCurrent, false)
    }

    func testObsoleteQueueEntrySkipsEncodingAndAnInterruptedCompositionCannotPresent() {
        let queued = PreviewLifetime()
        queued.invalidate()
        XCTAssertFalse(queued.encodeIfCurrent { XCTFail("Retired jobs should skip composition") })
        let encoding = PreviewLifetime()
        XCTAssertFalse(encoding.encodeIfCurrent { encoding.invalidate() })
        encoding.presentIfCurrent { XCTFail("Viewport changed during composition") }
        let encoded = PreviewLifetime()
        XCTAssertTrue(encoded.encodeIfCurrent {})
        encoded.invalidate()
        encoded.presentIfCurrent { XCTFail("Viewport changed during the display pass") }
    }

    func testDiscardedFramesDrainEmptyAndEncodedBuffersAndReleaseExactlyOneSlot() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("Metal unavailable") }
        let queue = try XCTUnwrap(device.makeCommandQueue())
        for encode in [false, true] {
            let slot = DispatchSemaphore(value: 0)
            let finished = DispatchSemaphore(value: 0)
            let resourceReleased = DispatchSemaphore(value: 0)
            let buffer = try XCTUnwrap(queue.makeCommandBuffer())
            let scratch = try XCTUnwrap(device.makeBuffer(length: 16, options: .storageModeShared))
            if encode {
                let source = try XCTUnwrap(device.makeBuffer(length: 16, options: .storageModeShared))
                source.contents().storeBytes(of: UInt8(23), as: UInt8.self)
                let blit = try XCTUnwrap(buffer.makeBlitCommandEncoder())
                blit.copy(from: source, sourceOffset: 0, to: scratch, destinationOffset: 0, size: 16)
                blit.endEncoding()
            }
            buffer.addCompletedHandler { _ in resourceReleased.signal() }
            PreviewLifetime.drain(buffer, slot: slot) { finished.signal() }
            XCTAssertEqual(finished.wait(timeout: .now() + 5), .success)
            XCTAssertEqual(resourceReleased.wait(timeout: .now() + 1), .success)
            XCTAssertEqual(slot.wait(timeout: .now()), .success)
            XCTAssertEqual(slot.wait(timeout: .now()), .timedOut)
            XCTAssertEqual(buffer.status, .completed)
            if encode { XCTAssertEqual(scratch.contents().load(as: UInt8.self), 23) }
        }
    }
}
