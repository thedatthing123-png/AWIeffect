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
        let w = max(1, Int((Double(width) * scale).rounded()))
        let h = max(1, Int((Double(height) * scale).rounded()))
        return budget / (w * h * 8)
    }

    func bestFit(frames: Int) -> PreviewQuality? {
        PreviewQuality.allCases.first { frameLimit($0) >= frames }
    }
}

/// Identity shared by the transport and the renderer for one press of Play.
/// The worker checks the cancellation flag without touching editor state.
final class RenderPreviewRun {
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
    private var readID: UUID?
    private var cursor: Int
    private var textures: [Int: MTLTexture] = [:]
    private var windowSize: Int
    // Two full 2048 x 2048 frames must fit so even zoomed previews can read ahead.
    private static let ramBudget = 64 * 1024 * 1024
    private var reducedWindow = false
    private(set) var frames = IndexSet()
    var changed: () -> Void = {}
    var redraw: () -> Void = {}

    init(key: Key, renderer: Renderer) {
        self.key = key
        self.renderer = renderer
        self.cursor = key.frames.lowerBound
        let stride = key.width * key.height * 8
        file = PreviewFrameFile(range: key.frames, stride: stride)
        windowSize = min(12, max(1, Self.ramBudget / stride))
    }

    var partial: IndexSet {
        if let preparing, run?.cancelled == false { return IndexSet(integer: preparing) }
        return []
    }

    private func isCurrent(_ request: RenderPreviewRun) -> Bool {
        run === request && !request.cancelled
    }

    func stop(_ reason: RenderPreviewFailure? = nil) {
        let active = run
        run = nil
        pool = nil
        preparing = nil
        readID = nil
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
        reducedWindow = true
        // The disk copy remains valid. Reload on demand after a new Play.
    }

    func prepare(_ request: RenderPreviewRun, project: Project, mediaURL: @escaping (String) -> URL) {
        guard !request.cancelled, run !== request else { return }
        if run != nil { stop() }
        run = request
        reducedWindow = false
        cursor = key.frames.lowerBound
        readID = nil
        let remaining = key.frames.count - frames.count
        if remaining == 0 {
            validated = true
            warmWindow()
            return
        }
        PreviewFrameFile.io.async { [weak self, file] in
            guard !request.cancelled else { return }
            let enough = (try? file.checkCapacity(remaining: remaining)) != nil
            DispatchQueue.main.async {
                guard let self, self.isCurrent(request) else { return }
                guard enough else { self.stop(.capacity); return }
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
            scratch.recycle()
            renderer.encode(project: project, time: Double(index) / project.fps, renderScale: key.scale,
                            into: texture, commandBuffer: buffer, pool: scratch, mediaURL: mediaURL, previewSamples: 12)
            buffer.commit()
            buffer.waitUntilCompleted()
            guard !request.cancelled else { return }
            guard buffer.status == .completed, !scratch.allocationFailed,
                  renderer.fx.failure(for: buffer) == nil, texture.pixelFormat == .rgba16Float else {
                DispatchQueue.main.async { self?.fail(request, .render) }
                return
            }
            PreviewFrameFile.io.async { [weak self] in
                guard !request.cancelled else { return }
                var bytes = Data(count: file.stride)
                bytes.withUnsafeMutableBytes { (data: UnsafeMutableRawBufferPointer) in
                    texture.getBytes(data.baseAddress!, bytesPerRow: key.width * 8,
                                     from: MTLRegionMake2D(0, 0, key.width, key.height), mipmapLevel: 0)
                }
                do { try file.store(bytes, frame: index) }
                catch {
                    DispatchQueue.main.async { self?.fail(request, .capacity) }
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

    private var desired: [Int] { Self.window(from: cursor, range: key.frames, limit: reducedWindow ? 1 : windowSize) }

    private func retainIfNeeded(_ texture: MTLTexture, _ index: Int) {
        let bytes = max(file.stride, texture.allocatedSize)
        windowSize = min(windowSize, max(1, Self.ramBudget / bytes))
        let window = desired
        guard window.contains(index) else { return }
        textures = textures.filter { window.contains($0.key) }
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
        guard readID == nil else { return }
        let window = desired
        guard let index = window.first(where: { frames.contains($0) && textures[$0] == nil }) else {
            if let run, isCurrent(run), validated, !didStart, frames.count == key.frames.count,
               cursor == key.frames.lowerBound, textures[cursor] != nil {
                didStart = true
                DispatchQueue.main.async { [weak self] in
                    if self?.isCurrent(run) == true { run.ready() }
                }
            }
            return
        }
        let id = UUID()
        readID = id
        PreviewFrameFile.io.async { [weak self, file, renderer, key] in
            let result: MTLTexture?
            if let data = try? file.load(index),
               let texture = renderer.makeCompTexture(width: key.width, height: key.height, shared: true) {
                data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
                    texture.replace(region: MTLRegionMake2D(0, 0, key.width, key.height), mipmapLevel: 0,
                                    withBytes: bytes.baseAddress!, bytesPerRow: key.width * 8)
                }
                result = texture
            } else { result = nil }
            DispatchQueue.main.async {
                guard let self, self.readID == id else { return }
                self.readID = nil
                guard let result else {
                    self.frames.remove(index)
                    self.stop(.read)
                    self.redraw()
                    return
                }
                self.retainIfNeeded(result, index)
                if self.cursor == index { self.redraw() }
                self.warmWindow()
            }
        }
    }
}
