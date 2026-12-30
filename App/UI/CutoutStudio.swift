import SwiftUI
import AVFoundation
import Metal
import CoreImage
import CoreVideo

/// One decoder per open studio. Scrubbing can supersede a request while
/// Vision is running, but cannot start another full decode in parallel.
private actor CutoutFrameReader {
    private let context = CIContext(options: [.cacheIntermediates: false])

    func read(url: URL, video: Bool, frame f: Int, rate: Double, saved: URL,
              existing: Layer?, renderer: Renderer?) -> (CGImage?, MatteFrame?) {
        guard !Task.isCancelled else { return (nil, nil) }
        let folder = saved.deletingLastPathComponent()
        let media: (String) -> URL = { folder.appendingPathComponent($0) }
        return autoreleasepool {
            let cg: CGImage?
            if video { cg = VideoSources.shared.cgImage(url: url, time: (Double(f) + 0.5) / rate, maxSize: 1024) }
            else { cg = CIImage(contentsOf: url).flatMap { ci in
                let size = ci.extent.size
                guard size.width > 0, size.height > 0, size.width.isFinite, size.height.isFinite else { return nil }
                let k = min(1, 2048 / max(size.width, size.height), sqrt(2_400_000 / (size.width*size.height)))
                let scaled = ci.transformed(by: CGAffineTransform(scaleX: k, y: k))
                return context.createCGImage(scaled, from: scaled.extent)
            } }
            guard !Task.isCancelled else { return (nil, nil) }
            var stored = CutoutBake.load(saved)
            if !Task.isCancelled, stored == nil, let existing, existing.cutout != nil, let renderer,
               let tex = CutoutEngine.shared.matte(for: existing, sourceTime: Double(f) / rate, mediaURL: media, device: renderer.device) {
                var bytes = [UInt8](repeating: 0, count: tex.width * tex.height)
                tex.getBytes(&bytes, bytesPerRow: tex.width, from: MTLRegionMake2D(0, 0, tex.width, tex.height), mipmapLevel: 0)
                stored = MatteFrame(width: tex.width, height: tex.height, bytes: bytes)
            }
            return (cg, stored)
        }
    }
}

/// Frame-by-frame background removal: choose Keep or Cut and paint directly on the current frame.
/// Auto: draw a box and it follows the subject through the clip. A bad frame gets fixed alone; no other frame changes.
@MainActor
final class CutoutStudioModel: ObservableObject, Identifiable {
    enum Tool { case none, brush, box, guide }
    enum Show: String, CaseIterable { case cut = "Cutout", overlay = "Overlay", original = "Original" }

    let state: EditorState
    let layer: Layer
    let url: URL
    let isVideo: Bool
    let lastFrame: Int
    let rate: Double
    @Published var settings: CutoutSettings
    @Published var frame: Int {
        didSet { if oldValue != frame, tool == .guide { reloadGuide() } }
    }
    @Published var picture: UIImage?
    private var pictureCG: CGImage?
    @Published var matteImage: UIImage?
    @Published var dimImage: UIImage?
    @Published var tool = Tool.none {
        didSet {
            if oldValue != tool, oldValue == .guide || tool == .guide { reloadGuide() }
        }
    }
    @Published private(set) var guide: CutoutGuide?
    @Published private(set) var guidePreview: MatteFrame?
    @Published private(set) var retargeting = false
    private var partPredictor: MobileSubjectPredictor?
    private var partChoices: MobileSubjectPredictor.Choices?
    @Published private(set) var selectedPartChoice = 0
    var partChoiceCount: Int { partChoices?.order.count ?? 0 }
    private var guideBeforeRetarget: CutoutGuide?
    private var excludingBeforeRetarget = false
    @Published var excluding = false
    @Published var show = Show.cut
    @Published var brushSize = 40.0
    @Published var snapEdges = true
    @Published var keepBrush = true
    @Published var autoProgress: Double?
    @Published private(set) var trackingPart = false
    @Published var trackSeconds = 0.5
    @Published var bakedFrames: Set<Int> = []
    private var matte: MatteFrame?
    private var autoTask: Task<Void, Never>?
    private var autoGeneration = 0
    private let reader = CutoutFrameReader()
    private var loadTask: Task<Void, Never>?
    private var loadedFrame: Int?
    @Published private(set) var frameLoading = false
    private var closed = false
    private var previewRevision = 0
    private var previewTime: TimeInterval = 0
    private let projectID: UUID
    private var committedSettings: CutoutSettings?

    var manualFrames: Set<Int> { Set(settings.manualFrames) }
    var bakeID: String { settings.bakeID ?? "" }

    init(state: EditorState, layer: Layer, url: URL) {
        self.state = state; self.layer = layer; self.url = url; projectID = state.project.id; committedSettings = layer.cutout
        var video = false
        if case .video = layer.content { video = true }
        isVideo = video
        var s = layer.cutout ?? CutoutSettings(mode: .drawn)
        if layer.cutout == nil { s.manualOnly = true }
        if s.bakeID == nil { s.bakeID = UUID().uuidString }
        var fps = s.bakeRate ?? 30
        var duration = 0.0
        if video, s.bakeRate == nil {
            let asset = AVURLAsset(url: url)
            if let t = asset.tracks(withMediaType: .video).first, t.nominalFrameRate > 0 { fps = min(60, Double(t.nominalFrameRate)) }
        }
        if video { duration = AVURLAsset(url: url).duration.seconds }
        let clock = MatteTiming(fps: fps, duration: duration)
        s.bakeRate = clock.fps
        settings = s; rate = clock.fps
        lastFrame = video ? clock.last : 0
        frame = video ? clock.frame(at: layer.sourceTime(at: state.currentTime)) : 0
        scanBaked()
        load()
    }

    private func path(_ f: Int) -> URL {
        let id = settings.bakeOverrides?[String(f)] ?? bakeID
        return state.mediaURL(CutoutBake.fileName(id.isEmpty ? "none" : id, frame: f))
    }
    private var active: Bool { !closed && state.project.id == projectID && state.selectedLayerID == layer.id && state.project.layers.first(where: { $0.id == layer.id })?.content == layer.content }

    func followPlayhead() {
        guard isVideo, let clip = state.selectedLayer, clip.id == layer.id else { return }
        let target = min(lastFrame, MatteTiming.index(clip.sourceTime(at: state.currentTime), fps: rate))
        // The normal video renderer already decodes playback. Do not launch a second detached image/matte decode
        // for every playhead tick merely to keep the refinement panel open.
        if state.isPlaying || tool == .none {
            if target != frame && frameLoading {
                loadTask?.cancel()
                frameLoading = false
            }
            frame = target
            return
        }
        if target != frame { go(to: target) }
        else if loadedFrame != frame && !frameLoading { load() }
        if autoProgress != nil, tool != .guide { state.cutoutPreview = (layer.id, settings) }
    }
    func sync(_ value: CutoutSettings?) {
        // Undo or another edit during an automatic pass takes precedence over
        // its unpublished preview, including callbacks already on the main queue.
        if autoProgress != nil {
            guard committedSettings != value else { return }
            autoTask?.cancel(); autoTask = nil; autoGeneration += 1; autoProgress = nil
            state.cutoutPreview = nil
        }
        let previous = committedSettings
        committedSettings = value
        let missing = value == nil
        var value = value ?? CutoutSettings(mode: .drawn)
        if missing { value.manualOnly = true }
        if value.bakeID == nil { value.bakeID = UUID().uuidString }
        value.bakeRate = value.bakeRate ?? rate
        let matteChanged = (previous == nil) != (committedSettings == nil) || previous?.bakeID != committedSettings?.bakeID || previous?.bakeOverrides != committedSettings?.bakeOverrides || previous?.bakeRevision != committedSettings?.bakeRevision || previous?.manualOnly != committedSettings?.manualOnly || previous?.mode != committedSettings?.mode
            || previous?.pick != committedSettings?.pick || previous?.strokesStore != committedSettings?.strokesStore
            || previous?.edgeMode != committedSettings?.edgeMode
        settings = value
        if tool == .guide {
            if value.mode == .realistic { tool = .none }
            else if matteChanged { reloadGuide() }
        }
        if matteChanged { scanBaked(); load() }
    }
    /// The original live automatic matte path: one action, no box or brush required.
    func automatic() {
        guard active, autoProgress == nil else { return }
        state.pause(); tool = .none
        settings.manualOnly = false
        publish("Automatic Background Removal")
    }
    func restoreOriginal() {
        guard active, autoProgress == nil else { return }
        tool = .none; state.cutoutPreview = nil; state.cutoutPeekOriginal = nil
        state.setCutout(nil)
    }

    private func publish(_ label: String) {
        guard active else { return }
        let id = layer.id, value = settings
        state.mutate(label) { p in if let i = p.layers.firstIndex(where: { $0.id == id }) { p.layers[i].cutout = value } }
        state.cutoutPreview = nil
    }
    func edge(_ label: String, _ change: (inout CutoutSettings) -> Void) {
        guard autoProgress == nil else { return }
        if tool == .guide { clearGuidePreview() }
        change(&settings)
        if tool == .guide, settings.mode == .realistic { tool = .none }
        guard active, state.project.layers.first(where: { $0.id == layer.id })?.cutout != nil else { return }
        let value = settings
        state.coalescedEdit(label) { $0.cutout = value }
    }

    private func scanBaked() {
        let prefix = "matte-\(bakeID)-"
        let folder = path(0).deletingLastPathComponent()
        let names = Set((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [])
        bakedFrames = Set(names.compactMap { n in
            guard n.hasPrefix(prefix), n.hasSuffix(".awimatte") else { return nil }
            return Int(n.dropFirst(prefix.count).dropLast(9))
        })
        for (frame, id) in settings.bakeOverrides ?? [:] {
            guard let f = Int(frame) else { continue }
            if !id.isEmpty, names.contains(CutoutBake.fileName(id, frame: f)) { bakedFrames.insert(f) }
            else { bakedFrames.remove(f) }
        }
    }

    func go(to f: Int) {
        let target = min(max(0, f), lastFrame)
        guard target != frame else { return }
        frame = target
        load()
    }

    private func load() {
        guard !closed else { return }
        loadTask?.cancel()
        frameLoading = true; loadedFrame = nil; matte = nil; pictureCG = nil
        let f = frame, url = url, video = isVideo, rate = rate
        let saved = path(f), existing = state.project.layers.first(where: { $0.id == layer.id }), renderer = Renderer.shared
        loadTask = Task(priority: .userInitiated) { [weak self, reader] in
            let (cg, stored) = await reader.read(url: url, video: video, frame: f, rate: rate,
                                                 saved: saved, existing: existing, renderer: renderer)
            guard !Task.isCancelled, let self, !self.closed, self.frame == f else { return }
            self.loadedFrame = f
            self.pictureCG = cg
            self.picture = cg.map { UIImage(cgImage: $0) }
            if let cg { self.matte = stored ?? MatteFrame.filled(cg.width, cg.height, 255) }
            self.refreshMatte()
            self.frameLoading = false
        }
    }

    private func refreshMatte() {
        guard let matte else { matteImage = nil; dimImage = nil; return }
        matteImage = matte.image()
        var outside = matte
        for i in outside.bytes.indices { outside.bytes[i] = 255 - outside.bytes[i] }
        dimImage = outside.image(color: (230, 40, 70))
    }

    /// During a drag, rasterize only the brush. On lift, the same correction
    /// engine used for live mattes may extend it within the local stroke band.
    private func paintedFrame(_ points: [CGPoint], radius: CGFloat, snap: Bool) -> MatteFrame? {
        guard active, !frameLoading, loadedFrame == frame, autoProgress == nil,
              let cg = pictureCG, var m = matte, !points.isEmpty, radius.isFinite, radius > 0 else { return nil }
        if !bakedFrames.contains(frame), !settings.usesLiveMask(at: frame) {
            // Each untouched manual frame starts independently. A Keep starts
            // empty, a Cut starts full, also when the displayed mask is inverted.
            let startsOpaque = !keepBrush
            m = .filled(m.width, m.height, startsOpaque != settings.invert ? 255 : 0)
        }
        let stroke = CutoutStroke(points: points.map { Vec2(Double($0.x), Double($0.y)) },
                                  radius: Double(radius), subtract: !keepBrush, smart: snap, localReach: true)
        let source = snap ? CutoutBake.pixels(of: cg, width: m.width, height: m.height) : nil
        guard let edited = m.corrected(stroke, source: source, inverted: settings.invert, protectSubject: snapEdges) else {
            if snap {
                state.recoveryNotice = "Smart Cut would remove the whole subject. Use a smaller brush or turn off Smart Edges to erase it."
            }
            return nil
        }
        return edited
    }

    func previewStroke(_ points: [CGPoint], radius: CGFloat) {
        let now = Date.timeIntervalSinceReferenceDate
        guard now - previewTime > 0.05 else { return }
        guard let m = paintedFrame(points, radius: radius, snap: false) else {
            if state.cutoutPreview?.layer == layer.id, autoProgress == nil { state.cutoutPreview = nil }
            return
        }
        previewTime = now
        showDraft(m)
    }

    private func showDraft(_ m: MatteFrame) {
        var s = settings
        s.draft = CutoutDraft(frame: frame, matte: m)
        previewRevision += 1
        s.bakeRevision = (s.bakeRevision ?? 0) + previewRevision
        state.cutoutPreview = (layer.id, s)
    }

    func endStroke(_ points: [CGPoint], radius: CGFloat) {
        defer {
            if state.cutoutPreview?.layer == layer.id { state.cutoutPreview = nil }
        }
        guard let m = paintedFrame(points, radius: radius, snap: snapEdges) else { return }
        store(m, label: keepBrush ? "Keep Brush" : "Cut Brush", prompts: settings.guides?[String(frame)])
    }

    private func store(_ m: MatteFrame, label: String = "Edit Cutout", prompts: CutoutGuide? = nil) {
        guard active else { return }
        let namespace = UUID().uuidString
        do { try CutoutBake.save(m, to: state.mediaURL(CutoutBake.fileName(namespace, frame: frame))) }
        catch { state.recoveryNotice = "Could not save cutout: " + error.localizedDescription; return }
        matte = m
        if settings.bakeOverrides == nil { settings.bakeOverrides = [:] }
        settings.bakeOverrides?[String(frame)] = namespace
        if prompts != nil, settings.guides == nil { settings.guides = [:] }
        settings.guides?[String(frame)] = prompts
        settings.setReview(nil, at: frame)
        bakedFrames.insert(frame)
        if !settings.manualFrames.contains(frame) { settings.manualFrames.append(frame) }
        settings.bakeRevision = (settings.bakeRevision ?? 0) + 1
        committedSettings = settings
        refreshMatte(); publish(label)
        if tool == .guide { reloadGuide() }
    }

    func undoLast() {
        guard active else { return }; state.undo(); sync(state.selectedLayer?.cutout)
    }

    var reviewAvailable: Bool {
        active && autoProgress == nil && !retargeting &&
            (tool != .guide || (guidePreview == nil && guide == settings.guides?[String(frame)]))
    }

    func visitReview(forward: Bool) {
        guard reviewAvailable, let review = settings.review, let clip = state.selectedLayer else { return }
        state.pause()
        let end = min(clip.outPoint, state.project.autoLength ? 3600 : state.project.duration)
        guard let t = review.destination(from: state.currentTime, forward: forward, fps: state.project.fps,
                                         start: clip.inPoint, end: end, rate: rate, last: lastFrame,
                                         sourceTime: { clip.sourceTime(at: $0) }) else {
            state.recoveryNotice = "No other flagged source frames are visible at this trim, speed and project frame rate."
            return
        }
        state.seek(t)
        followPlayhead()
    }

    /// Accept the exact file that was reviewed. Never re-encode its pixels
    /// or lock a live result that has no saved matte.
    func acceptReview() {
        guard reviewAvailable, !state.isPlaying, settings.review?.frames[frame] != nil else { return }
        let saved = bakedFrames.contains(frame)
        if saved {
            guard CutoutBake.load(path(frame)) != nil else {
                state.recoveryNotice = "This saved matte could not be read. Repair the frame before locking it."
                return
            }
            if !settings.manualFrames.contains(frame) { settings.manualFrames.append(frame) }
        }
        settings.setReview(nil, at: frame)
        publish(saved ? "Keep Reviewed Matte" : "Dismiss Cutout Flag")
    }

    /// A missed frame can be repaired from either side of an occlusion.
    func copyAdjacent(_ offset: Int) {
        guard active, autoProgress == nil, !frameLoading, offset == -1 || offset == 1,
              bakedFrames.contains(frame + offset) else { return }
        guard let m = CutoutBake.load(path(frame + offset)) else {
            state.recoveryNotice = "The adjacent matte could not be read. This frame is unchanged."
            return
        }
        store(m, label: offset < 0 ? "Copy Previous Matte" : "Copy Next Matte")
    }

    /// Back to automatic for this frame.
    func resetFrame() {
        guard active, autoProgress == nil else { return }
        if settings.bakeOverrides == nil { settings.bakeOverrides = [:] }
        settings.bakeOverrides?[String(frame)] = ""
        settings.guides?[String(frame)] = nil
        settings.setReview(nil, at: frame)
        if tool == .guide { reloadGuide() }
        bakedFrames.remove(frame); settings.manualFrames.removeAll { $0 == frame }
        settings.bakeRevision = (settings.bakeRevision ?? 0) + 1
        publish("Reset Cutout Frame"); load()
    }

    func clearGuidePreview() {
        if guidePreview != nil, state.cutoutPreview?.layer == layer.id { state.cutoutPreview = nil }
        partChoices = nil
        selectedPartChoice = 0
        guidePreview = nil
    }

    private func reloadGuide() {
        trackingPart = false
        if autoTask != nil, autoProgress != nil {
            autoTask?.cancel(); autoTask = nil; autoGeneration += 1; autoProgress = nil
        }
        clearGuidePreview()
        endRetarget()
        partPredictor = nil
        guide = tool == .guide ? settings.guides?[String(frame)] : nil
        excluding = false
    }

    /// A failed mask can hide the exact pixels the editor needs to tap.
    /// Show the source during retargeting without changing the saved matte.
    func beginRetarget() {
        guard active, tool == .guide, autoProgress == nil, !retargeting else { return }
        state.pause()
        clearGuidePreview()
        guideBeforeRetarget = guide
        excludingBeforeRetarget = excluding
        retargeting = true
        state.cutoutPeekOriginal = layer.id
    }

    func endRetarget(cancel: Bool = false) {
        guard retargeting else { return }
        if cancel { guide = guideBeforeRetarget; excluding = excludingBeforeRetarget }
        guideBeforeRetarget = nil
        retargeting = false
        if state.cutoutPeekOriginal == layer.id { state.cutoutPeekOriginal = nil }
    }

    func setPartSelection(_ enabled: Bool) {
        guard tool == .guide, autoProgress == nil, guide != nil else { return }
        clearGuidePreview()
        guide?.partSelection = enabled ? true : nil
        if !enabled { partPredictor = nil }
    }

    func setGuideTarget(_ target: CutoutGuide.Target) {
        guard tool == .guide, autoProgress == nil, let guide, (guide.target ?? .margin) != target else { return }
        clearGuidePreview()
        self.guide?.target = target == .margin ? nil : target
    }

    func drawGuide(_ box: CGRect) {
        guard tool == .guide, autoProgress == nil, box.width > 0.02, box.height > 0.02,
              CGRect(x: 0, y: 0, width: 1, height: 1).contains(box) else { return }
        clearGuidePreview()
        if retargeting, let existing = guide {
            guide = existing.reframed(to: box)
        } else {
            guide = CutoutGuide(box: box, target: guide?.target, partSelection: guide?.partSelection)
        }
        excluding = false
    }

    func markGuide(_ p: CGPoint) {
        guard tool == .guide, autoProgress == nil, let guide else { return }
        guard guide.box.contains(p) else { state.recoveryNotice = "Tap inside the box or drag a new one."; return }
        guard guide.marks.count < 8 else { state.recoveryNotice = "Undo a tap before adding another."; return }
        clearGuidePreview()
        self.guide?.marks.append(.init(x: Double(p.x), y: Double(p.y), exclude: excluding))
    }

    func undoGuideMark() {
        guard tool == .guide, autoProgress == nil, let guide else { return }
        clearGuidePreview()
        if guide.marks.isEmpty { self.guide = nil }
        else { self.guide?.marks.removeLast() }
    }

    func previewGuide() {
        guard tool == .guide, settings.mode != .realistic, let guide, !guide.marks.isEmpty,
              !frameLoading, loadedFrame == frame, !state.isPlaying else { return }
        endRetarget()
        if guide.partSelection == true { previewPart(guide) }
        else { runAuto(box: guide.box, prompts: guide) }
    }

    var canTrackSavedPart: Bool {
        isVideo && tool == .guide && !retargeting && guidePreview == nil &&
        guide?.partSelection == true && guide == settings.guides?[String(frame)] &&
        manualFrames.contains(frame) && bakedFrames.contains(frame)
    }

    /// The range is in source seconds, just like the frame strip. No partial
    /// result becomes visible while the model is running.
    func trackPart(forward: Bool, canCommit: (@MainActor @Sendable () -> Bool)? = nil) {
        guard active, canTrackSavedPart, let guide, let matte, loadedFrame == frame,
              !frameLoading, !state.isPlaying, autoTask == nil, rate > 0, rate <= 60 else { return }
        let count = max(1, Int((rate * min(2, max(0.1, trackSeconds))).rounded()))
        let target = forward ? frame + min(lastFrame-frame, count) : max(0, frame-count)
        guard target != frame else { return }
        let folder = state.store.mediaFolder(for: state.rootProject.id)
        let job = PartTracker(source: url, destination: folder, seed: guide, anchor: matte,
                              rate: rate, start: frame, end: target, edges: settings.edgeMode,
                              locked: manualFrames)
        autoGeneration += 1
        let generation = autoGeneration
        partPredictor = nil
        trackingPart = true
        autoProgress = 0
        autoTask = Task.detached(priority: .userInitiated) { [weak self] in
            let result = try? job.run { fraction in
                Task { @MainActor in
                    guard let self, self.autoGeneration == generation, self.trackingPart else { return }
                    self.autoProgress = fraction
                }
            }
            await MainActor.run {
                guard let self, self.active, self.autoGeneration == generation else { return }
                self.autoTask = nil
                self.trackingPart = false
                self.autoProgress = nil
                guard canCommit?() != false else { return }
                guard let result, !result.storageFailed else {
                    self.state.recoveryNotice = result?.storageFailed == true
                        ? "Couldn’t save tracking. Check free space. No frames changed."
                        : "Tracking couldn’t start from this box. No frames changed."
                    return
                }
                guard !result.written.isEmpty || !result.skipped.isEmpty else {
                    self.state.recoveryNotice = "The next frame has a hand edit. Start a new track there."
                    return
                }
                if self.settings.bakeOverrides == nil { self.settings.bakeOverrides = [:] }
                for f in result.written {
                    self.settings.bakeOverrides?[String(f)] = result.id
                    self.settings.setReview(nil, at: f)
                }
                for f in result.skipped { self.settings.setReview(.skipped, at: f) }
                self.bakedFrames.formUnion(result.written)
                self.settings.bakeRevision = (self.settings.bakeRevision ?? 0) + 1
                result.adopt()
                self.publish("Track Part")
                let count = result.written.count
                let summary = count == 1 ? "Tracked one frame." : "Tracked \(count) frames."
                self.state.recoveryNotice = result.skipped.isEmpty ? summary : summary + " Review flagged frames before continuing."
            }
        }
    }

    func comparePart(_ index: Int) {
        guard tool == .guide, guidePreview != nil, let guide, guide.partSelection == true,
              let choices = partChoices, choices.guide == guide, choices.order.indices.contains(index),
              selectedPartChoice != index, !frameLoading, loadedFrame == frame, !state.isPlaying else { return }
        previewPart(guide, cached: choices, index: index)
    }

    private func previewPart(_ guide: CutoutGuide, cached: MobileSubjectPredictor.Choices? = nil, index: Int = 0) {
        guard active, autoTask == nil, let cg = pictureCG else { return }
        guard guide.marks.contains(where: { !$0.exclude }) else {
            state.recoveryNotice = "Add a + tap inside the part you want to keep."
            return
        }
        let engine = partPredictor ?? MobileSubjectPredictor()
        partPredictor = engine
        autoGeneration += 1
        let generation = autoGeneration, edges = settings.edgeMode
        autoProgress = 0
        autoTask = Task.detached(priority: .userInitiated) { [weak self] in
            do {
                let choices: MobileSubjectPredictor.Choices
                if let cached {
                    choices = cached
                } else {
                    let (logits, scores) = try engine.decode(cg, guide: guide)
                    choices = try MobileSubjectPredictor.Choices(logits: logits, scores: scores, guide: guide,
                                                                 width: cg.width, height: cg.height).distinct()
                }
                var matte = try choices.matte(at: index)
                if edges != .original {
                    matte.bytes = IllustrationEdgeModel.refine(matte.bytes, image: cg, width: matte.width,
                                                                height: matte.height, preserveSoft: edges == .soft)
                }
                guard guide.applyBounds(to: &matte) else { throw MobileSubjectPredictor.Failure.conflict }
                try Task.checkCancellation()
                let draft = matte
                await MainActor.run {
                    guard let self, self.active, self.autoGeneration == generation else { return }
                    self.autoProgress = nil
                    self.autoTask = nil
                    guard self.guide == guide, self.tool == .guide, !self.state.isPlaying else { return }
                    self.partChoices = choices.order.count > 1 ? choices : nil
                    self.selectedPartChoice = index
                    self.guidePreview = draft
                    self.showDraft(draft)
                }
            } catch {
                guard !Task.isCancelled else { return }
                let message: String
                switch error {
                case MobileSubjectPredictor.Failure.conflict:
                    message = "The taps disagree with all three masks. Tighten the box or move a tap farther inside."
                case MobileSubjectPredictor.Failure.busy:
                    message = "The previous selection is finishing. Try Preview again in a moment."
                default:
                    message = "Part selection couldn’t run. Try Subject or use the brush. This frame is unchanged."
                }
                await MainActor.run {
                    guard let self, self.active, self.autoGeneration == generation else { return }
                    self.autoProgress = nil
                    self.autoTask = nil
                    self.state.recoveryNotice = message
                }
            }
        }
    }

    func applyGuide() {
        guard tool == .guide, autoProgress == nil, let guide, let guidePreview,
              loadedFrame == frame, !state.isPlaying else { return }
        store(guidePreview, label: "Guided Cutout Frame", prompts: guide)
    }

    var canCopyArtwork: Bool {
        guard active, !state.isPlaying, !frameLoading, autoProgress == nil, !retargeting,
              state.cutoutPeekOriginal == nil, let source = state.selectedLayer,
              source.isActive(at: state.currentTime) else { return false }
        if isVideo, MatteTiming.index(source.sourceTime(at: state.currentTime), fps: rate) != frame { return false }
        if tool == .guide, guidePreview != nil { return loadedFrame == frame }
        // A transient brush drag or unapplied tap edit is not the saved matte.
        return state.cutoutPreview == nil && source.cutout != nil && bakedFrames.contains(frame) &&
            (tool != .guide || guide == settings.guides?[String(frame)])
    }

    /// Inspection is frame-bound. Playback can leave a stale decoded image in
    /// memory, so acquire a fresh source and mask if the cached frame differs.
    func inspection() async -> CutoutProof? {
        guard canCopyArtwork else { return nil }
        let f = frame, preview = guidePreview, stamp = settings, revision = state.geometryRevision
        let source: CGImage?, mask: MatteFrame?
        if loadedFrame == f, let pictureCG, let preview {
            source = pictureCG
            mask = preview
        } else {
            (source, mask) = await reader.read(url: url, video: isVideo, frame: f, rate: rate, saved: path(f),
                                               existing: nil, renderer: nil)
        }
        guard let source, let mask, !Task.isCancelled else { return nil }
        let task = Task.detached(priority: .userInitiated) {
            CutoutProof(image: source, matte: mask, inverted: stamp.invert, frame: f)
        }
        let result = await withTaskCancellationHandler(operation: { await task.value }, onCancel: { task.cancel() })
        guard !Task.isCancelled, canCopyArtwork, frame == f, guidePreview == preview,
              state.geometryRevision == revision, settings == stamp else { return nil }
        return result
    }

    /// Capture a transparent still, including the current guided preview if present.
    /// The independent session cannot reopen an older redraw draft or write back to the source.
    func artworkCopy() async -> DrawLauncher.Session? {
        guard canCopyArtwork, let source = state.selectedLayer, let renderer = Renderer.shared,
              let index = state.selectedIndex else { return nil }
        let time = state.currentTime, revision = state.geometryRevision, f = frame
        let preview = guidePreview, saved = path(f), config = settings
        let folder = saved.deletingLastPathComponent()
        let project = state.project
        let native = EditorState.artworkDimensions(source)
        let (w,h) = native ?? (project.width,project.height)
        guard w > 0, h > 0, max(w, h) <= 8192, w * h <= DrawSourceInfo.pixelBudget else {
            state.recoveryNotice = "Use a canvas up to 12 MP and 8192 pixels per side for an Art Studio copy."
            return nil
        }
        let pixels = await Task.detached(priority: .userInitiated) { () -> [UInt8]? in
            guard let mask = preview ?? CutoutBake.load(saved) else { return nil }
            var solo = EditorState.artworkSourceProject(project, layer: source), cutout = config
            cutout.draft = CutoutDraft(frame: f, matte: mask)
            solo.layers[native == nil ? index : 0].cutout = cutout
            guard let image = renderer.renderInspectorImage(project: solo, time: time, renderScale: 1,
                         mediaURL: { folder.appendingPathComponent($0) })?.cgImage else { return nil }
            let bytes = CutoutBake.pixels(of: image, width: w, height: h)
            guard stride(from: 3, to: bytes.count, by: 4).contains(where: { bytes[$0] > 0 }) else { return nil }
            return bytes
        }.value
        guard !Task.isCancelled, canCopyArtwork, frame == f, state.currentTime == time,
              state.geometryRevision == revision, guidePreview == preview, settings == config else { return nil }
        guard let pixels, let engine = DrawEngine(width: w, height: h), let art = engine.activeLayer else {
            state.recoveryNotice = "Couldn’t copy visible cutout pixels. Check the saved mask and source frame."
            return nil
        }
        if native != nil {
            engine.placementSource = source.id
            engine.sourceInfo = EditorState.artworkSourceInfo(source, project: project, frameTime: time)
        }
        art.name = source.name + " · Cutout"
        engine.setBytes(pixels, of: art)
        return DrawLauncher.Session(engine: engine, layerID: nil)
    }

    func runAuto(box: CGRect, prompts: CutoutGuide? = nil) {
        guard active, autoTask == nil else { return }
        autoGeneration += 1
        let generation = autoGeneration, namespace = UUID().uuidString
        let edges = settings.edgeMode
        if prompts == nil { tool = .brush }
        trackingPart = false
        autoProgress = 0
        if !isVideo || prompts != nil {
            guard let cg = pictureCG else { autoProgress = nil; return }
            let mode = settings.mode
            autoTask = Task.detached(priority: .userInitiated) { [weak self] in
                guard let pb = CutoutEngine.mask(cg, mode: mode, box: box, marks: prompts?.marks ?? []) else {
                    await MainActor.run {
                        guard let self, self.active, self.autoGeneration == generation else { return }
                        self.state.recoveryNotice = prompts == nil
                            ? "No subject found in this box. Try a wider box or use the Keep brush."
                            : "Couldn’t separate these taps. Undo a tap, move it inside the subject or use the Cut brush."
                        self.autoProgress = nil; self.autoTask = nil
                    }; return
                }
                let w = CVPixelBufferGetWidth(pb), h = CVPixelBufferGetHeight(pb)
                var bytes = [UInt8](repeating: 0, count: w * h)
                CIContext().render(CIImage(cvPixelBuffer: pb), toBitmap: &bytes, rowBytes: w, bounds: CGRect(x: 0, y: 0, width: w, height: h), format: .L8, colorSpace: CGColorSpaceCreateDeviceGray())
                if edges != .original { bytes = IllustrationEdgeModel.refine(bytes, image: cg, width: w, height: h, preserveSoft: edges == .soft) }
                var matte = MatteFrame(width: w, height: h, bytes: bytes)
                let found: Bool
                if let prompts {
                    found = prompts.applyBounds(to: &matte)
                } else {
                    CutoutBake.isolate(&matte, box: box.insetBy(dx: -box.width * 0.2, dy: -box.height * 0.2), singleInstance: mode != .realistic)
                    found = matte.containsSubject(in: box)
                }
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    guard let self, self.active, self.autoGeneration == generation else { return }
                    self.autoProgress = nil; self.autoTask = nil
                    guard found else {
                        self.state.recoveryNotice = "No subject found in this box. Try a wider box or use the Keep brush."
                        return
                    }
                    if prompts != nil {
                        self.guidePreview = matte
                        self.showDraft(matte)
                    } else { self.store(matte, label: "Auto Cutout") }
                }
            }
            return
        }
        let mode: CutoutMode = settings.mode
        // Keep the original project destination even if the user leaves the editor.
        let media = state.store.mediaFolder(for: state.rootProject.id)
        var job = CutoutBake.AutoJob(url: url, bakeID: namespace, folder: { media.appendingPathComponent($0) }, box: box,
                                    startFrame: frame, lastFrame: lastFrame, rate: rate, mode: mode, locked: manualFrames)
        job.edgeMode = edges
        job.existing = bakedFrames
        job.didWrite = { [weak self] f, uncertain in
            Task { @MainActor in
                guard let self, self.active, self.autoGeneration == generation, self.autoProgress != nil else { return }
                if self.settings.bakeOverrides == nil { self.settings.bakeOverrides = [:] }
                self.settings.bakeOverrides?[String(f)] = namespace
                if uncertain || self.settings.review?.frames[f] != nil {
                    self.settings.setReview(uncertain ? .tentative : nil, at: f)
                }
                self.settings.bakeRevision = (self.settings.bakeRevision ?? 0) + 1
                self.bakedFrames.insert(f)
                if f == self.frame { self.state.cutoutPreview = (self.layer.id, self.settings) }
            }
        }
        autoTask = Task.detached(priority: .userInitiated) { [weak self] in
            let result = CutoutBake.runAuto(job) { p in
                Task { @MainActor in
                    guard let self, self.active, self.autoGeneration == generation, self.autoProgress != nil else { return }
                    self.autoProgress = p
                }
            }
            await MainActor.run {
                guard let self, self.active, self.autoGeneration == generation else { return }
                guard let result else {
                    self.autoProgress = nil; self.autoTask = nil
                    self.state.cutoutPreview = nil
                    self.state.recoveryNotice = "Auto Box couldn’t find a subject on the starting frame. No frames changed. Draw a tighter box or choose another frame."
                    return
                }
                self.autoProgress = nil; self.autoTask = nil
                let written = result.written
                guard !written.isEmpty else {
                    self.state.cutoutPreview = nil
                    if let review = result.review, self.settings.review != review, self.committedSettings != nil {
                        self.settings.review = review
                        self.publish("Review Skipped Cutout Frames")
                    }
                    self.state.recoveryNotice = self.settings.review != nil
                        ? "No new mattes were saved. Use the review arrows to inspect skipped frames."
                        : "No new mattes were saved. Check your manual frames and available storage."
                    return
                }
                self.settings.review = result.review
                if self.settings.bakeOverrides == nil { self.settings.bakeOverrides = [:] }
                for f in written { self.settings.bakeOverrides?[String(f)] = namespace }
                self.bakedFrames.formUnion(written)
                self.settings.bakeRevision = (self.settings.bakeRevision ?? 0) + 1
                self.publish("Auto Cutout Clip")
                if let flags = result.review?.frames {
                    let count = flags.count == 1 ? "one frame" : "\(flags.count) frames"
                    self.state.recoveryNotice = "Auto Box flagged \(count). Use the review arrows to check skipped or uncertain frames."
                }
                self.load()
            }
        }
    }

    func cancelAuto() {
        trackingPart = false
        guard autoTask != nil else { return }
        autoTask?.cancel(); autoTask = nil; autoGeneration += 1; autoProgress = nil
        if settings.bakeOverrides != committedSettings?.bakeOverrides { publish("Stop Automatic Cutout") }
        state.cutoutPreview = nil; load()
    }

    /// Leaving the tool never applies draft settings, nor commits a late-running automatic operation.
    func finish() {
        closed = true; loadTask?.cancel(); autoTask?.cancel()
        partPredictor = nil
        endRetarget()
        if state.cutoutPreview?.layer == layer.id { state.cutoutPreview = nil }
        if state.cutoutPeekOriginal == layer.id { state.cutoutPeekOriginal = nil }
    }

}

/// Amber flags stay visible over both missing and tentative automatic frames.
struct FrameMarks: View {
    let last: Int
    let baked: Set<Int>
    let manual: Set<Int>
    let review: CutoutReview?
    let current: Int
    var body: some View {
        Canvas { ctx, size in
            ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Theme.raised))
            let w = size.width / CGFloat(max(1, last + 1))
            for f in baked {
                ctx.fill(Path(CGRect(x: CGFloat(f) * w, y: 0, width: max(1, w), height: size.height)),
                         with: .color(manual.contains(f) ? Theme.ok : Theme.accent))
            }
            if let review {
                for f in review.frames.keys where f >= 0 && f <= last {
                    ctx.fill(Path(CGRect(x: CGFloat(f) * w, y: 0, width: max(2, w), height: size.height)),
                             with: .color(Theme.warning))
                }
            }
            ctx.fill(Path(CGRect(x: CGFloat(current) * w, y: 0, width: max(2, w), height: size.height)), with: .color(.white))
        }
        .clipShape(Capsule())
    }
}
