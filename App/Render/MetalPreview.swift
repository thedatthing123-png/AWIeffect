import SwiftUI
import MetalKit

/// Aspect-fit rect of a comp inside a container (points).
func fitRect(compWidth: Int, compHeight: Int, in size: CGSize) -> CGRect {
    guard compWidth > 0, compHeight > 0, size.width > 0, size.height > 0 else { return .zero }
    let s = min(size.width / CGFloat(compWidth), size.height / CGFloat(compHeight))
    let w = CGFloat(compWidth) * s, h = CGFloat(compHeight) * s
    return CGRect(x: (size.width - w) / 2, y: (size.height - h) / 2, width: w, height: h)
}

/// Which frames are ready in the RAM preview (AE's green bar on the timeline ruler).
@MainActor
final class PreviewCacheMonitor: ObservableObject {
    struct Snapshot: Equatable {
        var project: UUID?
        var frames = IndexSet()
        var fps: Double = 30
        var partial = IndexSet()
        var workArea: Range<Int>?
        var clearID: UInt64 = 0
        var capacity: PreviewCapacity?
    }

    @Published private(set) var snapshot = Snapshot()
    private var owner: UUID?
    private var hasPublished = false

    // A coordinator can outlive its view until a pending GPU frame finishes.
    // Never let that completion repaint another editor or replacement view.
    func attach(_ id: UUID) {
        owner = id
        hasPublished = false
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.hasPublished else { return }
            self.publish(Snapshot(), from: id)
        }
    }

    func attachForMovie(_ id: UUID) { owner = id; hasPublished = true }

    func publish(_ next: Snapshot, from id: UUID) {
        guard owner == id else { return }
        hasPublished = true
        if snapshot != next { snapshot = next }
    }

    func detach(_ id: UUID) {
        guard owner == id else { return }
        owner = nil
        DispatchQueue.main.async { [weak self] in
            guard let self, self.owner == nil, self.snapshot != Snapshot() else { return }
            self.snapshot = Snapshot()
        }
    }
}

/// Shared by frames of the same scene and viewport, including different playhead times.
/// Only the coordinator replaces this object. Workers read their captured lifetime.
final class PreviewLifetime: @unchecked Sendable {
    private let lock = NSLock()
    private var active = true

    var isCurrent: Bool {
        lock.lock()
        defer { lock.unlock() }
        return active
    }

    func invalidate() {
        lock.lock()
        active = false
        lock.unlock()
    }

    /// Never hold the lock during a potentially long composition.
    func encodeIfCurrent(_ encode: () -> Void) -> Bool {
        guard isCurrent else { return false }
        encode()
        return isCurrent
    }

    /// Serialize just the decision to enqueue presentation with viewport changes.
    func presentIfCurrent(_ present: () -> Void) {
        lock.lock()
        defer { lock.unlock() }
        if active { present() }
    }

    /// Even an abandoned frame may already own GPU work and completion callbacks.
    /// Keep the two rotating scratch slots in submission order, including empty buffers.
    static func drain(_ buffer: MTLCommandBuffer, slot: DispatchSemaphore, completion: @escaping () -> Void) {
        buffer.addCompletedHandler { _ in
            slot.signal()
            completion()
        }
        buffer.commit()
    }
}

/// Live Metal preview of the composition. Renders at a proxy resolution matched to the on-screen size.
struct MetalPreview: UIViewRepresentable {
    let project: Project
    let time: Double
    let redrawToken: Int
    /// Editor-owned revision avoids deep comparison of every layer on each playback tick.
    var contentRevision: UInt64? = nil
    var isFreeView = false
    var isOrbitView = false
    let mediaURL: (String) -> URL
    var viewZoom: CGFloat = 1
    var viewPan: CGSize = .zero
    var qualityCap: Double = 1
    /// While playing the preview may drop resolution to keep up; paused frames always settle at full quality.
    var isPlaying = false
    /// Frames rendered at full quality are remembered (RAM preview) until the project changes.
    var cacheEnabled = true
    var suspended = false
    var startupProjectID: UUID? = nil
    var cacheMonitor: PreviewCacheMonitor? = nil
    var renderArea: Range<Int>? = nil
    var clearID: UInt64 = 0
    var previewRun: RenderPreviewRun? = nil

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> MTKView {
        context.coordinator.startupProjectID = startupProjectID
        context.coordinator.cacheMonitor = cacheMonitor
        cacheMonitor?.attach(context.coordinator.cacheOwner)
        if let startupProjectID { CrashReporter.editorStage("Metal preview view creation", projectID: startupProjectID) }
        let v = MTKView(frame: .zero, device: Renderer.shared?.device)
        v.colorPixelFormat = .bgra8Unorm
        v.framebufferOnly = true
        v.enableSetNeedsDisplay = true
        v.isPaused = true
        // 2x backing store: indistinguishable on a phone preview, ~45% fewer pixels than 3x.
        v.contentScaleFactor = min(UIScreen.main.scale, 2)
        v.clearColor = MTLClearColor(red: 0.055, green: 0.043, blue: 0.078, alpha: 1)
        v.backgroundColor = .clear
        v.isOpaque = false
        v.delegate = context.coordinator
        return v
    }

    func updateUIView(_ v: MTKView, context: Context) {
        let coordinator = context.coordinator
        coordinator.updateProject(project, redrawToken: redrawToken, contentRevision: contentRevision,
                                  isFreeView: isFreeView, isOrbitView: isOrbitView)
        coordinator.mediaURL = mediaURL
        coordinator.setSuspended(suspended)
        coordinator.configureRenderPreview(area: renderArea, clearID: clearID, run: previewRun)
        let pan = CGSize(width: viewPan.width * v.contentScaleFactor, height: viewPan.height * v.contentScaleFactor)
        if coordinator.updateDisplay(time: time, zoom: viewZoom, pan: pan, qualityCap: qualityCap,
                                     playing: isPlaying, caching: cacheEnabled) {
            v.setNeedsDisplay()
        }
    }

    static func dismantleUIView(_ view: MTKView, coordinator: Coordinator) {
        view.delegate = nil
        coordinator.cacheMonitor?.detach(coordinator.cacheOwner)
        coordinator.setSuspended(true)
    }

    final class Coordinator: NSObject, MTKViewDelegate {
        var startupProjectID: UUID?
        weak var cacheMonitor: PreviewCacheMonitor?
        let cacheOwner = UUID()
        private(set) var project: Project?
        private(set) var renderRevision = 0
        private var lastRedrawToken: Int?
        private var lastContentRevision: UInt64?
        private var lastFreeView = false
        private var lastOrbitView = false
        private var displayedRevision: Int?
        private var allowsLookahead = false
        private var memoryObserver: NSObjectProtocol?
        private var suppressFullUntil: TimeInterval = 0
        private var prerenderInFlight = false
        private var renderArea: Range<Int>?
        private var clearID: UInt64 = 0
        private var previewRun: RenderPreviewRun?
        private var rendition: RenderPreviewCache?
        private var capacity: PreviewCapacity?
        private var capacityTicket: UInt64 = 0
        private var proxyFrame: Int?

        private func estimateCapacity(project: Project, baseScale: Double) {
            guard capacity == nil else { return }
            let estimate = PreviewCapacity(width: project.width, height: project.height, baseScale: baseScale)
            capacity = estimate
            let revision = renderRevision
            let clear = clearID
            capacityTicket &+= 1
            let ticket = capacityTicket
            PreviewFrameFile.io.async { [weak self, weak rendition] in
                let budget: Int?
                if let rendition {
                    budget = try? rendition.capacityBudget()
                } else {
                    let free = try? PreviewFrameFile.freeBytes(FileManager.default.temporaryDirectory)
                    budget = free.map { min(PreviewFrameFile.limit, max(0, $0 - PreviewFrameFile.reserve)) }
                }
                DispatchQueue.main.async {
                    guard let self, self.capacityTicket == ticket, self.capacity == estimate,
                          self.renderRevision == revision, self.clearID == clear, let budget else { return }
                    self.capacity?.budget = budget
                    self.publishCache()
                }
            }
        }

        func configureRenderPreview(area: Range<Int>?, clearID: UInt64, run: RenderPreviewRun?) {
            guard renderArea != area || self.clearID != clearID || previewRun !== run else { return }
            if renderArea != area || self.clearID != clearID {
                capacity = nil
                proxyFrame = nil
                releasePreviewResources()
            } else if previewRun !== run {
                rendition?.stop()
                // A live scrub can leave two large scratch pools behind. The
                // disk rendition owns its own pool and needs none of them.
                if run != nil { releasePreviewResources(keepDisk: true) }
            }
            renderArea = area
            self.clearID = clearID
            previewRun = run
            displayedRevision = nil
            publishCache()
        }

        private func discardRendition() {
            rendition?.discard()
            rendition = nil
        }

        func updateProject(_ next: Project, redrawToken: Int, contentRevision: UInt64? = nil,
                           isFreeView: Bool = false, isOrbitView: Bool = false) {
            let changed:Bool
            if let contentRevision {
                changed = project?.id != next.id || lastContentRevision != contentRevision || lastRedrawToken != redrawToken
            } else {
                // Derived camera/cutout/mesh views without a revision keep the safe comparison.
                changed = project != next || lastRedrawToken != redrawToken || lastContentRevision != nil
            }
            // Invalidate the cache on every edit, but keep presenting while a gesture
            // continuously changes the scene or the pan/zoom between GPU completions.
            let switchedView = lastOrbitView != isOrbitView || (!isOrbitView && lastFreeView != isFreeView)
            if switchedView || project?.id != next.id { invalidateLiveFrames() }
            if changed || switchedView {
                renderRevision += 1
                capacity = nil
                proxyFrame = nil
                discardRendition()
                cache.removeAll(); cacheOrder.removeAll(); cacheBytes = 0
                cacheToken = ""
                resetLiveCache()
                cancelDeferredRendering()
                allowsLookahead = Self.canPrerender(next)
                publishCache()
            }
            project = next
            lastRedrawToken = redrawToken
            lastContentRevision = contentRevision
            lastFreeView = isFreeView
            lastOrbitView = isOrbitView
        }
        static func canPrerender(_ project: Project) -> Bool {
            guard (1...12).contains(project.layers.count) else { return false }
            return !project.layers.contains { layer in
                if layer.isGroup || layer.is3D || layer.text?.text3D != nil || layer.activeRelight != nil || layer.trackMatte != .none || layer.clipToBelow {
                    return true
                }
                switch layer.content {
                case .camera, .model, .light, .precomp, .video: return true
                default: return false
                }
            }
        }

        func updateDisplay(time: Double, zoom: CGFloat, pan: CGSize, qualityCap: Double,
                           playing: Bool, caching: Bool) -> Bool {
            let fps = max(project?.fps ?? 30, 1)
            let changed = displayedRevision != renderRevision || (self.time * fps).rounded() != (time * fps).rounded()
                || viewZoom != zoom || viewPan != pan || self.qualityCap != qualityCap
                || isPlaying != playing || cacheEnabled != caching
            guard changed else { return false }
            cancelDeferredRendering()
            if viewZoom != zoom || self.qualityCap != qualityCap ||
                (rendition != nil && (viewPan != pan || (cacheEnabled && !caching))) {
                capacity = nil
                // A pending completion can arrive before the next draw (or
                // while the drawable is unavailable). Invalidate on the edit.
                if rendition != nil { discardRendition() }
            }
            if proxyFrame != nil { proxyFrame = nil; publishCache() }
            let now = ProcessInfo.processInfo.systemUptime
            moving = !playing && !isPlaying && now - lastInteraction < 0.12
            lastInteraction = playing ? -Double.infinity : now
            displayedRevision = renderRevision
            self.time = time
            viewZoom = zoom
            viewPan = pan
            self.qualityCap = qualityCap
            if playing && !suspended {
                if measureID == nil && (!isPlaying || !measurementChecked) {
                    measurementChecked = true
                    if UserDefaults.standard.bool(forKey:PlaybackMeasurement.key) {
                        measureID = PlaybackMeasurement.shared.start(fps:fps)
                    }
                }
            } else {
                measureID = nil
                measurementChecked = false
            }
            isPlaying = playing
            cacheEnabled = caching
            return !suspended
        }

        var time: Double = 0
        var mediaURL: ((String) -> URL)?
        var viewZoom: CGFloat = 1
        var viewPan: CGSize = .zero
        var qualityCap: Double = 1
        var isPlaying = false
        var cacheEnabled = true
        private var suspended = false
        private var requestGeneration: UInt64 = 0
        private(set) var liveLifetime = PreviewLifetime()
        private var lastDrawableSize: CGSize?

        private func invalidateLiveFrames() {
            liveLifetime.invalidate()
            liveLifetime = PreviewLifetime()
        }

        /// The preview retains two scratch sets, matching its maximum number of frames in flight.
        private var pools: [TexturePool] = []
        private func preparePools(_ renderer: Renderer) {
            if pools.isEmpty {
                pools = (0..<2).map { _ in renderer.makePool(spareLimit: 24 * 1024 * 1024) }
            }
        }
        private var composites: [MTLTexture?] = [nil, nil]
        private var frame = 0
        private let inFlight = DispatchSemaphore(value: 2)
        /// Adaptive preview resolution (AE-style): drops while frames are heavy, sharpens when there's headroom
        /// and re-renders at full quality once playback / scrubbing stops.
        private var quality: Double = 1
        private var pendingRedraw = false
        private var settleWork: DispatchWorkItem?
        private var forceFull = false
        /// Consecutive heavy / light frames: quality only changes after a run of them (no sharp/soft flicker).
        private var heavyRun = 0
        /// Quality locked for the current playback (nil while paused).
        private var playQuality: Double?
        private var wasPlaying = false
        private var lastInteraction = -Double.infinity
        private var moving = false
        // Retain a bounded run at playback resolution. Never put draft frames
        // into the paused/export cache or reuse them at a different scale.
        private var liveFrames: [Int: MTLTexture] = [:]
        private var liveBytes = 0
        private var liveScale = 0.0
        private let liveLimit = 32 * 1024 * 1024
        private func resetLiveCache() {
            liveFrames.removeAll()
            liveBytes = 0
            liveScale = 0
        }

        static func interactionQuality(_ requested: Double, moving: Bool, settling: Bool, longest: Int) -> Double {
            guard moving && !settling else { return requested }
            return min(requested, min(0.5, 540.0 / Double(max(1, longest))))
        }
        private var measureID: UInt64?
        private var measurementChecked = false
        private var lightRun = 0

        // RAM preview cache: full-quality frames keyed by frame index, dropped whenever the project changes.
        private var cache: [Int: MTLTexture] = [:]
        private var cacheOrder: [Int] = []
        private var cacheToken = ""
        private var cacheBytes = 0
        private var cacheBudget: Int { (allowsLookahead ? 48 : 16) * 1024 * 1024 }

        override init() {
            super.init()
            memoryObserver = NotificationCenter.default.addObserver(forName: UIApplication.didReceiveMemoryWarningNotification,
                                                                      object: nil, queue: .main) { [weak self] _ in
                guard let self else { return }
                self.rendition?.memoryWarning()
                self.invalidateLiveFrames()
                self.releasePreviewResources(keepDisk: true)
                self.suppressFullUntil = ProcessInfo.processInfo.systemUptime + 10
                self.quality = min(self.quality, 0.5)
            }
        }

        deinit {
            liveLifetime.invalidate()
            if let memoryObserver { NotificationCenter.default.removeObserver(memoryObserver) }
        }

        func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
            updateDrawableSize(size)
            view.setNeedsDisplay()
        }

        func updateDrawableSize(_ size: CGSize) {
            guard lastDrawableSize != size else { return }
            if lastDrawableSize != nil { invalidateLiveFrames() }
            lastDrawableSize = size
            capacity = nil
            if let rendition, rendition.key.viewport != size { discardRendition() }
            cancelDeferredRendering()
        }

        func setSuspended(_ value: Bool) {
            guard value != suspended else { return }
            suspended = value
            displayedRevision = nil
            if value {
                measureID = nil
                measurementChecked = false
                invalidateLiveFrames()
                releasePreviewResources()
            }
        }

        private func cancelDeferredRendering() {
            requestGeneration &+= 1
            prerenderWork?.cancel()
            prerenderWork = nil
            settleWork?.cancel()
            settleWork = nil
            forceFull = false
        }

        private func releasePreviewResources(keepDisk: Bool = false) {
            if !keepDisk { discardRendition() }
            cancelDeferredRendering()
            cache.removeAll()
            cacheOrder.removeAll()
            cacheBytes = 0
            cacheToken = ""
            // Submitted command buffers retain their resources until completion.
            resetLiveCache()
            pools.removeAll()
            prerenderPool = nil
            composites = [nil, nil]
            publishCache()
        }

        private func token(_ p: Project, _ w: Int, _ h: Int) -> String {
            "\(renderRevision)|\(p.id)|\(p.modifiedAt.timeIntervalSinceReferenceDate)|\(p.layers.count)|\(w)x\(h)"
        }

        // Full resolution alone is insufficient. Playback uses a reduced
        // shutter sample count and smaller intermediate textures.
        static func isSettledFrame(playing: Bool, quality: Double) -> Bool {
            !playing && quality >= 0.999
        }

        // Use a sharp cached run only if every frame, including a loop back to zero,
        // is ready. A single missing frame would cause a sharp/soft jump.
        static func canPlayFromCache<T>(duration: Double, fps: Double, keys: Dictionary<Int, T>.Keys) -> Bool {
            guard let required = Int(exactly: (duration * fps).rounded(.up)), required > 0,
                  required <= keys.count else { return false }
            return (0..<required).allSatisfy { keys.contains($0) }
        }

        private func remember(_ tex: MTLTexture, frame idx: Int) {
            guard tex.allocatedSize <= cacheBudget else { return }
            if let previous = cache[idx] { cacheBytes -= previous.allocatedSize }
            else { cacheOrder.append(idx) }
            cacheBytes += tex.allocatedSize
            cache[idx] = tex
            while cacheBytes > cacheBudget, let old = cacheOrder.first {
                cacheOrder.removeFirst()
                if let t = cache.removeValue(forKey: old) { cacheBytes -= t.allocatedSize }
            }
            publishCache()
        }

        private var cachePublishScheduled=false
        private func publishCache() {
            guard !cachePublishScheduled else { return }
            cachePublishScheduled=true
            DispatchQueue.main.asyncAfter(deadline:.now()+0.1) { [weak self] in
                guard let self else { return }
                self.cachePublishScheduled=false
                guard let monitor = self.cacheMonitor else { return }
                let ready = self.renderArea == nil ? IndexSet(self.cache.keys) : self.rendition?.frames ?? IndexSet()
                var partial = self.rendition?.partial ?? IndexSet()
                if let proxy = self.proxyFrame, self.renderArea?.contains(proxy) == true, !ready.contains(proxy) {
                    partial.insert(proxy)
                }
                let snapshot = PreviewCacheMonitor.Snapshot(project: self.project?.id, frames: ready,
                    fps: self.project?.fps ?? 30, partial: partial,
                    workArea: self.renderArea, clearID: self.clearID, capacity: self.capacity)
                monitor.publish(snapshot, from: self.cacheOwner)
            }
        }

        // MARK: Background render (AE-style): while paused, render the frames after the playhead at full quality.
        private var prerenderWork: DispatchWorkItem?
        private var prerenderPool: TexturePool?

        private func schedulePrerender(from start: Int, size: (Int, Int), scale: Double) {
            guard renderArea == nil, allowsLookahead, cacheEnabled, !isPlaying, !suspended,
                  ProcessInfo.processInfo.systemUptime >= suppressFullUntil, let project else { return }
            let fps = max(project.fps, 1)
            guard let count = Int(exactly: (project.duration * fps).rounded(.up)),
                  let ahead = Int(exactly: (fps * (ProcessInfo.processInfo.isLowPowerModeEnabled ? 0.5 : 3)).rounded(.down)),
                  count > 0, start >= 0, start < count - 1 else { return }
            let last = start + min(count - 1 - start, ahead)
            enqueuePrerender(from: start + 1, through: last, size: size, scale: scale,
                             generation: requestGeneration, delay: 0.4)
        }

        private func enqueuePrerender(from start: Int, through last: Int, size: (Int, Int), scale: Double,
                                      generation: UInt64, delay: Double) {
            prerenderWork?.cancel()
            let work = DispatchWorkItem { [weak self] in
                self?.prerender(from: start, through: last, size: size, scale: scale, generation: generation)
            }
            prerenderWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
        }

        private func prerender(from start: Int, through last: Int, size: (Int, Int), scale: Double, generation: UInt64) {
            guard requestGeneration == generation, allowsLookahead, cacheEnabled, !isPlaying, !suspended,
                  ProcessInfo.processInfo.thermalState.rawValue < ProcessInfo.ThermalState.serious.rawValue,
                  cacheBytes < cacheBudget * 9 / 10, let renderer = Renderer.shared,
                  let project, let mediaURL else { return }
            guard !prerenderInFlight else {
                enqueuePrerender(from: start, through: last, size: size, scale: scale, generation: generation, delay: 0.05)
                return
            }
            var index = start
            while index <= last, cache[index] != nil { index += 1 }
            // Exceeding the budget evicts the playhead and can re-render minutes of
            // unusable lookahead. A half-float RGBA texel costs at least eight bytes.
            guard size.0 > 0, size.1 > 0,
                  (cacheBudget - cacheBytes) / size.1 / 8 >= size.0,
                  index <= last, inFlight.wait(timeout: .now()) == .success else { return }
            let slot = inFlight
            guard let texture = renderer.makeCompTexture(width: size.0, height: size.1),
                  texture.allocatedSize <= cacheBudget - cacheBytes,
                  let buffer = renderer.queue.makeCommandBuffer() else { slot.signal(); return }
            let pool = prerenderPool ?? renderer.makePool(spareLimit: 12 * 1024 * 1024)
            prerenderPool = pool
            prerenderInFlight = true
            let frameIndex = index
            let lifetime = liveLifetime
            buffer.addCompletedHandler { [weak self] buffer in
                // A command buffer can succeed even if a source pass had to
                // fall back or an intermediate texture failed to allocate.
                let completed = buffer.status == .completed && !pool.allocationFailed &&
                    renderer.fx.failure(for: buffer) == nil
                slot.signal()
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.prerenderInFlight = false
                    if self.pendingRedraw {
                        self.pendingRedraw = false
                        self.previewView?.setNeedsDisplay()
                    }
                    guard completed, lifetime.isCurrent, self.requestGeneration == generation else { return }
                    self.remember(texture, frame: frameIndex)
                    self.enqueuePrerender(from: frameIndex + 1, through: last, size: size, scale: scale,
                                          generation: generation, delay: 0.012)
                }
            }
            Renderer.submitPreview {
                pool.recycle()
                _ = lifetime.encodeIfCurrent {
                    let mark = pool.beginEncodingScope()
                    defer { pool.endEncodingScope(mark) }
                    renderer.encode(project: project, time: Double(frameIndex) / max(project.fps, 1), renderScale: scale,
                                    into: texture, commandBuffer: buffer, pool: pool, mediaURL: mediaURL, previewSamples: 12)
                }
                buffer.commit()
            }
        }

        private weak var previewView: MTKView?

        func draw(in view: MTKView) {
            guard !suspended, let r = Renderer.shared, let project, let mediaURL else { return }
            previewView = view
            let ds = view.drawableSize
            updateDrawableSize(ds)
            guard project.width > 0, project.height > 0, ds.width > 0, ds.height > 0 else { return }
            guard ds.width.isFinite, ds.height.isFinite, viewZoom.isFinite, viewZoom > 0,
                  viewPan.width.isFinite, viewPan.height.isFinite, time.isFinite,
                  (time * project.fps).isFinite else { return }
            let openingID = startupProjectID
            if let openingID { CrashReporter.editorStage("Preview draw started", projectID: openingID) }
            let base = fitRect(compWidth: project.width, compHeight: project.height, in: ds)
            let fit = CGRect(x: base.midX - base.width * viewZoom / 2 + viewPan.width, y: base.midY - base.height * viewZoom / 2 + viewPan.height,
                             width: base.width * viewZoom, height: base.height * viewZoom)
            let fullScale = min(1, Double(fit.width) / Double(project.width),
                                2048 / Double(max(project.width, project.height))) * qualityCap
            let fw = max(1, Int((Double(project.width) * fullScale).rounded()))
            let fh = max(1, Int((Double(project.height) * fullScale).rounded()))
            guard let frameIdx = Int(exactly: (time * max(project.fps, 1)).rounded()) else { return }
            // Always render exactly on a frame (like export). Mixing in-between times with cached whole frames made
            // keyframed layers and the camera jitter against the footage.
            let frameTime = Double(frameIdx) / max(project.fps, 1)

            // Project edited / view resized: forget cached frames.
            let tk = token(project, fw, fh)
            if tk != cacheToken {
                resetLiveCache()
                cache.removeAll(); cacheOrder.removeAll(); cacheBytes = 0; cacheToken = tk
                cancelDeferredRendering()
                publishCache()
            }
            let generation = requestGeneration
            let session = previewRun

            var prepared: MTLTexture?
            if let renderArea {
                let key = RenderPreviewCache.Key(revision: renderRevision, clearID: clearID, frames: renderArea,
                    viewport: ds, pan: viewPan, zoom: viewZoom, scale: fullScale, width: fw, height: fh)
                if rendition?.key != key || !cacheEnabled {
                    discardRendition()
                    publishCache()
                }
                estimateCapacity(project: project, baseScale: fullScale / qualityCap)
                if let run = previewRun, !run.cancelled {
                    guard cacheEnabled, !renderArea.isEmpty else {
                        run.cancel()
                        DispatchQueue.main.async { run.failed(.unavailable) }
                        return
                    }
                    if rendition == nil {
                        let cache = RenderPreviewCache(key: key, renderer: r)
                        cache.changed = { [weak self] in self?.publishCache() }
                        cache.redraw = { [weak view] in view?.setNeedsDisplay() }
                        cache.budgetChanged = { [weak self, weak cache] budget in
                            guard let self, let cache, self.rendition === cache else { return }
                            // The active writer sees low-space failures that a
                            // one-time estimate at menu opening cannot predict.
                            self.capacityTicket &+= 1
                            self.capacity?.budget = budget
                            self.publishCache()
                        }
                        rendition = cache
                    }
                    rendition?.prepare(run, project: project, mediaURL: mediaURL)
                    // Warm the beginning, independent of where the user last scrubbed.
                    guard isPlaying else { return }
                }
                if let rendition, rendition.frames.contains(frameIdx) {
                    guard let texture = rendition.texture(at: frameIdx) else { return }
                    prepared = texture
                } else if isPlaying, previewRun != nil {
                    return
                }
            }

            // Never block the main thread waiting on the GPU: skip this frame and redraw when one finishes.
            if inFlight.wait(timeout: .now()) == .timedOut {
                pendingRedraw = true
                return
            }
            let sem = inFlight
            // Acquiring a drawable can wait for the display. Check capacity first.
            guard let drawable = view.currentDrawable, let cb = r.queue.makeCommandBuffer() else { sem.signal(); return }
            let clearColor = view.clearColor
            if let openingID { CrashReporter.editorStage("Drawable acquired", projectID: openingID) }
            // While playing at reduced quality (heavy effects), don't mix in sharp cached frames: alternating sharp / soft
            // frames looked like a twitch. Every frame of the playback stays the same sharpness.
            let playing = isPlaying
            if !playing { playQuality = nil; wasPlaying = false }
            let useCache = cacheEnabled && (!playing || (!wasPlaying &&
                Self.canPlayFromCache(duration: project.duration, fps: project.fps, keys: cache.keys)))
            var shown: MTLTexture? = prepared ?? (useCache ? cache[frameIdx] : nil)
            var renderedFull = false
            var rendered = false
            var cacheCandidate: MTLTexture?
            var liveCandidate: MTLTexture?
            var compositePass: (() -> String?)?
            if shown == nil {
                let steps: [Double] = [1, 0.75, 0.5, 0.35, 0.25]
                // Alight Motion-style playback: one steady, lighter quality for the whole play (a bit soft, never
                // flickering, never mixing in sharp frames). It's chosen when play starts and only drops if frames
                // still can't keep up. Paused frames always render full quality.
                if playing && !wasPlaying { heavyRun = 0; playQuality = min(0.5, quality) }
                if !playing { playQuality = nil }
                wasPlaying = playing
                if playing, let pq = playQuality, quality < pq - 1e-6 { playQuality = quality }
                let requested = !playing && forceFull && ProcessInfo.processInfo.systemUptime >= suppressFullUntil ? 1 : (playQuality ?? (steps.first { $0 <= quality + 1e-6 } ?? 0.25))
                // Gestures get an immediate lighter frame. On release the unchanged
                // full-quality settle path restores detail; export is unaffected.
                let warm = ProcessInfo.processInfo.thermalState.rawValue >= ProcessInfo.ThermalState.serious.rawValue
                let interactive = Self.interactionQuality(requested, moving: moving && !playing,
                    settling: forceFull, longest: max(fw, fh))
                let q = warm && playing ? min(0.35, requested) : (!cacheEnabled ? min(0.5, interactive) : interactive)
                let scale = fullScale * q
                let w = max(1, Int((Double(project.width) * scale).rounded()))
                let h = max(1, Int((Double(project.height) * scale).rounded()))
                renderedFull = Self.isSettledFrame(playing: playing, quality: q)
                let live = playing && cacheEnabled && renderArea == nil && !warm
                    && ProcessInfo.processInfo.systemUptime >= suppressFullUntil
                if live && liveScale != scale {
                    resetLiveCache()
                    liveScale = scale
                }
                if live, let hit = liveFrames[frameIdx] {
                    shown = hit
                } else {
                    let storeLive = live && liveBytes + w * h * 8 <= liveLimit
                    preparePools(r)
                    guard pools.count == composites.count else { sem.signal(); return }
                    let slot = frame % pools.count
                    let target: MTLTexture
                    if (renderedFull && cacheEnabled) || storeLive {
                        guard let t = r.makeCompTexture(width: w, height: h) else { sem.signal(); return }
                        target = t
                    } else {
                        if composites[slot]?.width != w || composites[slot]?.height != h {
                            composites[slot] = r.makeCompTexture(width: w, height: h)
                        }
                        guard let c = composites[slot] else { sem.signal(); return }
                        target = c
                    }
                    let pool = pools[slot]
                    frame += 1
                    let previewSamples = playing ? 4 : (renderedFull ? 12 : 6)
                    if let openingID { CrashReporter.editorStage("Queued first preview composition", projectID: openingID) }
                    compositePass = {
                        pool.recycle()
                        let mark = pool.beginEncodingScope()
                        defer { pool.endEncodingScope(mark) }
                        r.encode(project: project, time: frameTime, renderScale: scale, into: target, commandBuffer: cb,
                                 pool: pool, mediaURL: mediaURL, previewSamples: previewSamples)
                        if pool.allocationFailed { return "Could not allocate preview textures" }
                        return r.fx.failure(for: cb)
                    }
                    if renderedFull && cacheEnabled && renderArea == nil { cacheCandidate = target }
                    if storeLive { liveCandidate = target }
                    shown = target
                    rendered = true
                }
            }
            forceFull = false
            // (playing set above)
            let full = renderedFull
            if full && !playing && cacheEnabled { schedulePrerender(from: frameIdx, size: (fw, fh), scale: fullScale) }
            if playing { prerenderWork?.cancel() }
            guard let texture = shown else { sem.signal(); return }
            #if !targetEnvironment(simulator)
            let playbackToken = playing ? measureID : nil
            let queuedAt = playbackToken == nil ? 0 : ProcessInfo.processInfo.systemUptime
            #endif
            let lifetime = liveLifetime
            if let openingID { CrashReporter.editorStage("Queued first preview presentation", projectID: openingID) }
            // The worker owns encoding and submission order. The UI only hands it a bounded snapshot.
            Renderer.submitPreview { [weak self, weak view, compositePass, rendered, cacheCandidate, liveCandidate, liveResolution = liveScale] in
                func discardFrame() {
                    PreviewLifetime.drain(cb, slot: sem) { [weak self, weak view] in
                        DispatchQueue.main.async {
                            guard let self, self.pendingRedraw, !self.suspended else { return }
                            self.pendingRedraw = false
                            view?.setNeedsDisplay()
                        }
                    }
                }
                let cpuStarted = ProcessInfo.processInfo.systemUptime
                var failure: String?
                guard lifetime.encodeIfCurrent({ failure = compositePass?() }) else {
                    discardFrame()
                    return
                }
                let encodingFailure = failure
                let cpuTime = ProcessInfo.processInfo.systemUptime - cpuStarted
                let pass = MTLRenderPassDescriptor()
                pass.colorAttachments[0].texture = drawable.texture
                pass.colorAttachments[0].loadAction = .clear
                pass.colorAttachments[0].storeAction = .store
                pass.colorAttachments[0].clearColor = clearColor
                guard let encoder = cb.makeRenderCommandEncoder(descriptor: pass) else {
                    discardFrame()
                    return
                }
                encoder.setViewport(MTLViewport(originX: Double(fit.minX), originY: Double(fit.minY),
                                                width: Double(fit.width), height: Double(fit.height), znear: 0, zfar: 1))
                encoder.setRenderPipelineState(r.displayPSO)
                encoder.setFragmentTexture(texture, index: 0)
                encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
                encoder.endEncoding()
                cb.addCompletedHandler { [weak self, weak view, rendered, cacheCandidate, liveCandidate] buffer in
                    sem.signal()
                    let completed = buffer.status == .completed && encodingFailure == nil
                    let gpu = buffer.gpuEndTime - buffer.gpuStartTime
                    #if !targetEnvironment(simulator)
                    if completed, rendered, let playbackToken {
                        PlaybackMeasurement.shared.recordWork(playbackToken, frame: frameIdx,
                            preparation: cpuTime, gpuTime: gpu, waiting: cpuStarted - queuedAt)
                    }
                    #endif
                    let frameCost=max(gpu,cpuTime)
                    DispatchQueue.main.async {
                        guard let self, !self.suspended else { return }
                        if self.pendingRedraw { self.pendingRedraw = false; view?.setNeedsDisplay() }
                        guard lifetime.isCurrent else { return }
                        if let openingID, self.startupProjectID == openingID {
                            if completed {
                                CrashReporter.editorFirstFrame(projectID: openingID)
                                self.startupProjectID = nil
                            } else {
                                let error = encodingFailure.map { String($0.prefix(240)) } ?? buffer.error.map { String(String(describing: $0).prefix(240)) }
                                CrashReporter.editorStage("Preview GPU error: \(error ?? "unknown")", projectID: openingID)
                            }
                        }
                        if completed, let liveCandidate, self.cacheEnabled, self.cacheToken == tk,
                           self.liveScale == liveResolution, self.liveFrames[frameIdx] == nil,
                           self.liveBytes + liveCandidate.allocatedSize <= self.liveLimit {
                            self.liveFrames[frameIdx] = liveCandidate
                            self.liveBytes += liveCandidate.allocatedSize
                        }
                        if completed, let cacheCandidate, self.cacheEnabled && self.cacheToken == tk && self.requestGeneration == generation {
                            self.remember(cacheCandidate, frame: frameIdx)
                        }
                        if completed, rendered, self.renderArea != nil, self.requestGeneration == generation {
                            self.proxyFrame = full ? nil : frameIdx
                            self.publishCache()
                        }
                        // A late live-frame failure must not evict a replacement
                        // rendition. Keep recovery active across normal ticks.
                        if !completed, self.cacheToken == tk, self.previewRun === session {
                            self.releasePreviewResources()
                            self.quality = min(self.quality, 0.5)
                            self.suppressFullUntil = ProcessInfo.processInfo.systemUptime + 3
                        }
                        if rendered && completed && playing && frameCost.isFinite {
                            AILink.shared.recordFrameCost(frameCost)
                        }
                        if rendered && completed && playing && self.isPlaying && self.cacheToken == tk {
                            self.lightRun = 0
                            var run = self.heavyRun
                            self.quality = PlaybackBudget.adjusted(self.playQuality ?? 0.5, cost: frameCost,
                                fps: project.fps, hot: ProcessInfo.processInfo.thermalState.rawValue >= ProcessInfo.ThermalState.serious.rawValue,
                                heavy: &run)
                            self.heavyRun = run
                        } else if rendered && completed && !playing && !self.isPlaying {
                            let floor = 0.5
                            if frameCost > 0.018 { self.heavyRun += 1; self.lightRun = 0 } else if frameCost < 0.008 { self.lightRun += 1; self.heavyRun = 0 } else { self.heavyRun = 0; self.lightRun = 0 }
                            if self.heavyRun >= 3 || frameCost > 0.05 { self.quality = max(floor, self.quality * (frameCost > 0.04 ? 0.7 : 0.85)); self.heavyRun = 0 }
                            else if self.lightRun >= 12 && !playing && self.cacheEnabled { self.quality = min(1, self.quality * 1.15); self.lightRun = 0 }
                        }
                        // Settle: when nothing changes for a moment, show this frame at full quality.
                        if rendered && !full && !playing && self.cacheEnabled && self.requestGeneration == generation
                            && ProcessInfo.processInfo.systemUptime >= self.suppressFullUntil {
                            self.settleWork?.cancel()
                            let w = DispatchWorkItem { [weak self, weak view] in
                                guard let self, self.requestGeneration == generation else { return }
                                self.forceFull = true
                                view?.setNeedsDisplay()
                            }
                            self.settleWork = w
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: w)
                        }
                    }
                }
                lifetime.presentIfCurrent {
                    #if !targetEnvironment(simulator)
                    if let token = playbackToken {
                        AWIObservePresentation(drawable) { time in
                            PlaybackMeasurement.shared.record(token, frame: frameIdx, time: time, fromCache: !rendered)
                        }
                    }
                    #endif
                    cb.present(drawable)
                }
                cb.commit()
            }
        }
    }
}
