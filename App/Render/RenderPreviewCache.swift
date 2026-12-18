import Foundation
import Metal

/// Match the renderer's pixel rounding at each menu setting. The limit is
/// computed before Play and checked again against free space at write time.
struct PreviewCapacity: Equatable {
    let width: Int
    let height: Int
    let baseScale: Double
    var budget = PreviewFrameFile.limit

    func frameLimit(_ quality: PreviewQuality) -> Int {
        let scale = baseScale * quality.rawValue
        guard width > 0, height > 0, scale > 0, budget > 0,
              let roundedWidth = Int(exactly: (Double(width) * scale).rounded()),
              let roundedHeight = Int(exactly: (Double(height) * scale).rounded()) else { return 0 }
        let w = max(1, roundedWidth), h = max(1, roundedHeight)
        guard w <= budget / 8 / h else { return 0 }
        return budget / (w * h * 8)
    }

    func bestFit(frames: Int) -> PreviewQuality? {
        PreviewQuality.allCases.first { frameLimit($0) >= frames }
    }
}

/// Identity shared by the transport and the renderer for one press of Play.
/// The worker checks the cancellation flag without touching editor state.
final class RenderPreviewRun {
    var startFrame: Int?
    private let stop = DispatchWorkItem {}
    var cancelled: Bool { stop.isCancelled }
    func cancel() { stop.cancel() }
    var ready: @MainActor () -> Void = {}
    var failed: @MainActor (RenderPreviewFailure) -> Void = { _ in }
}

/// Main-thread control plane. There is at most one preparation job and one
/// read pending. No frame, buffer or file handle is retained by the project.
final class RenderPreviewCache {
    struct Key: Equatable {
        var revision: Int
        var clearID: UInt64
        var frames: Range<Int>
        var viewport: CGSize
        var pan: CGSize
        var zoom: CGFloat
        var scale: Double
        var width: Int
        var height: Int
    }

    let key: Key
    private let file: PreviewFrameFile
    private let renderer: Renderer
    private var pool: TexturePool?
    private var run: RenderPreviewRun?
    private var validated = false
    private var didStart = false
    private var preparing: Int?
    private var reading: (index: Int, ticket: DispatchWorkItem)?
    var pendingReadIndex: Int? { reading?.index }
    private var cursor: Int
    private var textures: [Int: MTLTexture] = [:]
    private var windowSize: Int
    // Two full 2048 x 2048 frames must fit so even zoomed previews can read ahead.
    private static let ramBudget = 64 * 1024 * 1024
    var residentFrames: IndexSet { IndexSet(textures.keys) }
    private(set) var frames = IndexSet()
    var changed: () -> Void = {}
    var redraw: () -> Void = {}
    var budgetChanged: (Int) -> Void = { _ in }

    /// Called on PreviewFrameFile.io alongside free-space probes.
    func capacityBudget() throws -> Int { try file.capacityBudget() }

    init(key: Key, renderer: Renderer, available: @escaping (URL) throws -> Int = PreviewFrameFile.freeBytes) {
        self.key = key
        self.renderer = renderer
        self.cursor = key.frames.lowerBound
        let stride = key.width * key.height * 8
        file = PreviewFrameFile(range: key.frames, stride: stride, available: available)
        windowSize = min(12, max(1, Self.ramBudget / stride))
    }

    var partial: IndexSet {
        if let preparing, run?.cancelled == false { return IndexSet(integer: preparing) }
        return []
    }

    private func isCurrent(_ request: RenderPreviewRun) -> Bool {
        run === request && !request.cancelled
    }

    private func cancelRead() {
        reading?.ticket.cancel()
        reading = nil
    }

    func discard() {
        textures.removeAll()
        frames.removeAll()
        stop(.viewport)
        file.discard()
    }

    func stop(_ reason: RenderPreviewFailure? = nil) {
        let active = run
        run = nil
        pool = nil
        preparing = nil
        cancelRead()
        // While paused only the playhead is needed. Don't pin the previous
        // playback window in memory throughout an edit or a long scrub.
        textures = textures.filter { $0.key == cursor }
        didStart = false
        validated = false
        if let active, !active.cancelled {
            active.cancel()
            if let reason { DispatchQueue.main.async { active.failed(reason) } }
        }
        changed()
    }

    func memoryWarning() {
        stop(.memory)
        textures.removeAll()
        // The disk copy remains valid. Reload on demand after a new Play.
    }

    func prepare(_ request: RenderPreviewRun, project: Project, mediaURL: @escaping (String) -> URL) {
        guard !request.cancelled, run !== request else { return }
        if run != nil { stop() }
        run = request
        cursor = request.startFrame ?? key.frames.lowerBound
        cancelRead()
        trim(to: desired)
        let ready = frames
        if key.frames.count == ready.count {
            validated = true
            warmWindow()
            return
        }
        PreviewFrameFile.io.async { [weak self, file] in
            guard !request.cancelled else { return }
            let failure: RenderPreviewFailure?
            do {
                try file.resume(keeping: ready)
                failure = nil
            } catch {
                failure = (error as? RenderPreviewFailure) ?? .capacity
            }
            let budget = try? file.capacityBudget()
            DispatchQueue.main.async {
                guard let self, self.isCurrent(request) else { return }
                if let budget { self.budgetChanged(budget) }
                if let failure { self.stop(failure); return }
                self.validated = true
                self.renderNext(request, project: project, mediaURL: mediaURL)
            }
        }
    }

    private func renderNext(_ request: RenderPreviewRun, project: Project, mediaURL: @escaping (String) -> URL) {
        guard isCurrent(request) else { return }
        // The ready prefix survives Stop, and a missing disk frame is repaired in order.
        let index = frames.rangeView.first.flatMap { $0.lowerBound == key.frames.lowerBound ? $0.upperBound : nil }
            ?? key.frames.lowerBound
        guard index < key.frames.upperBound else {
            pool = nil
            warmWindow()
            return
        }
        preparing = index
        changed()
        guard isCurrent(request) else { return }
        let scratch = pool ?? renderer.makePool(spareLimit: 12 * 1024 * 1024)
        pool = scratch
        Renderer.submitPreview { [weak self, renderer, key, file] in
            guard !request.cancelled else { return }
            guard let texture = renderer.makeCompTexture(width: key.width, height: key.height, shared: true),
                  let buffer = renderer.queue.makeCommandBuffer() else {
                DispatchQueue.main.async { self?.fail(request, .render) }
                return
            }
            renderer.encode(project: project, time: Double(index) / project.fps, renderScale: key.scale,
                            into: texture, commandBuffer: buffer, pool: scratch, mediaURL: mediaURL, previewSamples: 12)
            buffer.commit()
            buffer.waitUntilCompleted()
            let allocated = !scratch.allocationFailed
            // Do not hold an entire frame of intermediate textures while
            // writing to disk or waiting for the next main-thread callback.
            scratch.recycle()
            guard !request.cancelled else { return }
            guard buffer.status == .completed, allocated,
                  renderer.fx.failure(for: buffer) == nil, texture.pixelFormat == .rgba16Float else {
                DispatchQueue.main.async { self?.fail(request, .render) }
                return
            }
            PreviewFrameFile.io.async { [weak self] in
                guard !request.cancelled else { return }
                do {
                    try file.storeRows(frame: index, bytesPerRow: key.width * 8, cancelled: { request.cancelled }) { rows, data in
                        let region = MTLRegionMake2D(0, rows.lowerBound, key.width, rows.count)
                        texture.getBytes(data, bytesPerRow: key.width * 8, from: region, mipmapLevel: 0)
                    }
                } catch is CancellationError {
                    return
                } catch {
                    let budget = try? file.capacityBudget()
                    DispatchQueue.main.async {
                        guard let self, self.isCurrent(request) else { return }
                        if let budget { self.budgetChanged(budget) }
                        self.stop(.capacity)
                    }
                    return
                }
                DispatchQueue.main.async {
                    guard let self, self.isCurrent(request) else { return }
                    self.preparing = nil
                    self.frames.insert(index)
                    self.retainIfNeeded(texture, index)
                    self.changed()
                    self.renderNext(request, project: project, mediaURL: mediaURL)
                }
            }
        }
    }

    private func fail(_ request: RenderPreviewRun, _ reason: RenderPreviewFailure) {
        if isCurrent(request) { stop(reason) }
    }

    /// Wrap at the work-area boundary so the start is prefetched again before a loop.
    static func window(from frame: Int, range: Range<Int>, limit: Int) -> [Int] {
        guard range.contains(frame), limit > 0 else { return [] }
        return (0..<min(limit, range.count)).map { range.lowerBound + ((frame - range.lowerBound + $0) % range.count) }
    }

    private var desired: [Int] {
        Self.window(from: cursor, range: key.frames, limit: run?.cancelled == false ? windowSize : 1)
    }

    private func trim(to window: [Int]) {
        if textures.keys.contains(where: { !window.contains($0) }) {
            textures = textures.filter { window.contains($0.key) }
        }
    }

    private func retainIfNeeded(_ texture: MTLTexture, _ index: Int) {
        let bytes = max(file.stride, texture.allocatedSize)
        windowSize = min(windowSize, max(1, Self.ramBudget / bytes))
        let window = desired
        trim(to: window)
        guard window.contains(index) else { return }
        textures[index] = texture
    }

    /// A disk miss requests the exact frame. The live compositor must never
    /// race a disk read or silently recompute an effect during cached playback.
    func texture(at index: Int) -> MTLTexture? {
        guard frames.contains(index) else { return nil }
        cursor = index
        warmWindow()
        return textures[index]
    }

    private func warmWindow() {
        let window = desired
        // Evict before allocating the next texture. A seek supersedes any
        // paused read, including one queued behind a large frame write.
        trim(to: window)
        if let reading {
            // A playhead jump can leave an unrelated read queued. Keep it
            // only if it still belongs to the new window and the requested
            // frame is resident. Otherwise fetch the playhead first.
            if reading.index == cursor || (textures[cursor] != nil && window.contains(reading.index)) { return }
            cancelRead()
        }
        guard let index = window.first(where: { frames.contains($0) && textures[$0] == nil }) else {
            if let run, isCurrent(run), validated, !didStart, frames.count == key.frames.count,
               cursor == (run.startFrame ?? key.frames.lowerBound), textures[cursor] != nil {
                didStart = true
                DispatchQueue.main.async { [weak self] in
                    if self?.isCurrent(run) == true { run.ready() }
                }
            }
            return
        }
        let ticket = DispatchWorkItem {}
        reading = (index, ticket)
        PreviewFrameFile.io.async { [weak self, file, renderer, key] in
            guard !ticket.isCancelled else { return }
            guard let texture = renderer.makeCompTexture(width: key.width, height: key.height, shared: true) else {
                DispatchQueue.main.async {
                    guard let self, self.reading?.ticket === ticket else { return }
                    // An allocation failure says nothing about the file. Keep
                    // the completed range for the next attempt.
                    self.memoryWarning()
                }
                return
            }
            do {
                try file.loadRows(frame: index, bytesPerRow: key.width * 8, cancelled: { ticket.isCancelled }) { rows, data in
                    let region = MTLRegionMake2D(0, rows.lowerBound, key.width, rows.count)
                    texture.replace(region: region, mipmapLevel: 0, withBytes: data, bytesPerRow: key.width * 8)
                }
            } catch is CancellationError {
                return
            } catch {
                DispatchQueue.main.async {
                    guard let self, self.reading?.ticket === ticket else { return }
                    self.frames.remove(index)
                    self.stop(.read)
                    self.redraw()
                }
                return
            }
            guard !ticket.isCancelled else { return }
            DispatchQueue.main.async {
                guard let self, self.reading?.ticket === ticket else { return }
                self.reading = nil
                self.retainIfNeeded(texture, index)
                if self.cursor == index { self.redraw() }
                self.warmWindow()
            }
        }
    }

    deinit { reading?.ticket.cancel() }
}
