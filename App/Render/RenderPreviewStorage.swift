import Foundation

/// Preview-only frame numbers. Match the exporter's rounded sample count.
/// The end marker in the UI selects the last included frame.
struct PreviewWorkArea: Equatable {
    var first: Int?
    var last: Int?

    func frames(duration: Double, fps: Double) -> Range<Int> {
        guard duration > 0, fps >= 1, let count = Int(exactly: (duration * fps).rounded()),
              count < Int.max else { return 0..<0 }
        let end = max(0, count - 1)
        let start = min(end, max(0, first ?? 0))
        return start..<(min(end, max(start, last ?? end)) + 1)
    }

    mutating func setBoundary(first isFirst: Bool, frame: Int) {
        if isFirst {
            first = frame
            if let last, last < frame { self.last = nil }
        } else {
            last = frame
            if let first, first > frame { self.first = nil }
        }
    }
}

enum RenderPreviewFailure: Error, Equatable {
    case capacity, render, read, audio, memory, viewport, unavailable

    var message: String {
        switch self {
        case .capacity: return "Preview storage full. Shorten the work area or lower Preview Quality."
        case .render: return "Frame failed. Lower Preview Quality and press Play to retry."
        case .read: return "Preview lost. Press Play to prepare it again."
        case .audio: return "Couldn’t prepare preview audio. Check linked audio and press Play."
        case .memory: return "Low memory. Lower Preview Quality or press Play to resume."
        case .viewport: return "Preview changed. Press Play to prepare again."
        case .unavailable: return "Return to the composition and finish editing to render a preview."
        }
    }
}

/// One fixed-stride, lossless RGBA16Float file per rendition. Only the serial
/// I/O queue touches the handle. Unlink while open so even a crash leaves no
/// project data, orphan directories or abandoned frame files on disk.
final class PreviewFrameFile {
    static let limit = 1024 * 1024 * 1024
    static let reserve = 256 * 1024 * 1024
    // A 2048-square RGBA16Float texture already costs 32 MiB. Transfer
    // whole rows without ever allocating a second frame-sized Data on top.
    static let transferLimit = 1024 * 1024
    static let io = DispatchQueue(label: "awi.render-preview.io", qos: .userInitiated)
    private var file: FileHandle?
    private let directory: URL
    private let available: (URL) throws -> Int
    private let range: Range<Int>
    let stride: Int
    // Physical slots are private until every row has landed. A replacement
    // never writes over a readable slot, even if it is cancelled mid-frame.
    private var slots: [Int: Int] = [:]
    private var vacant = IndexSet()

    init(range: Range<Int>, stride: Int, directory: URL = FileManager.default.temporaryDirectory,
         available: @escaping (URL) throws -> Int = PreviewFrameFile.freeBytes) {
        self.range = range
        self.stride = stride
        self.directory = directory
        self.available = available
    }

    static func freeBytes(_ directory: URL) throws -> Int {
        let attributes = try FileManager.default.attributesOfFileSystem(forPath: directory.path)
        return (attributes[.systemFreeSize] as? NSNumber)?.intValue ?? 0
    }

    func checkCapacity(remaining: Int) throws {
        guard stride > 0, !range.isEmpty, range.count <= Self.limit / stride,
              remaining >= 0, remaining <= range.count,
              try available(directory) >= Self.reserve + max(0, remaining - vacant.count) * stride else {
            throw RenderPreviewFailure.capacity
        }
    }

    /// A disk write can finish just before Stop while its main-thread publish
    /// is still queued. A failed read can also remove a previously ready frame.
    /// Reuse those slots before estimating how much *new* space Play needs.
    func resume(keeping ready: IndexSet) throws {
        guard ready.count <= slots.count, ready.allSatisfy({ slots[$0] != nil }) else {
            throw RenderPreviewFailure.read
        }
        if ready.count != slots.count {
            for frame in slots.keys.filter({ !ready.contains($0) }) {
                if let slot = slots.removeValue(forKey: frame) { vacant.insert(slot) }
            }
        }
        try checkCapacity(remaining: range.count - ready.count)
    }

    /// Budget for the whole rendition, including slots already on disk. Read
    /// on the same queue as writes so a frame cannot be counted twice.
    func capacityBudget() throws -> Int {
        let used = (slots.count + vacant.count) * stride
        let free = max(0, try available(directory))
        return min(Self.limit, min(Self.limit, max(0, free - Self.reserve)) + used)
    }

    private func writer(slot: Int) throws -> FileHandle {
        try checkCapacity(remaining: 1)
        guard slot < Self.limit / stride else { throw RenderPreviewFailure.capacity }
        if file == nil {
            let url = directory.appendingPathComponent("awi-preview-\(UUID().uuidString)")
            guard FileManager.default.createFile(atPath: url.path, contents: nil) else {
                throw RenderPreviewFailure.capacity
            }
            do {
                let handle = try FileHandle(forUpdating: url)
                try FileManager.default.removeItem(at: url)
                file = handle
            } catch {
                try? FileManager.default.removeItem(at: url)
                throw error
            }
        }
        guard let file else { throw RenderPreviewFailure.capacity }
        try file.seek(toOffset: UInt64(slot * stride))
        return file
    }

    private func transferRows(bytesPerRow: Int, cancelled: () -> Bool,
                              _ transfer: (Range<Int>) throws -> Void) throws {
        guard stride > 0, bytesPerRow > 0, bytesPerRow <= Self.transferLimit,
              stride.isMultiple(of: bytesPerRow) else { throw RenderPreviewFailure.render }
        let height = stride / bytesPerRow
        let rows = Self.transferLimit / bytesPerRow
        var y = 0
        while y < height {
            guard !cancelled() else { throw CancellationError() }
            let end = min(height, y + rows)
            try autoreleasepool { try transfer(y..<end) }
            y = end
        }
    }

    func storeRows(frame: Int, bytesPerRow: Int, cancelled: () -> Bool,
                   fill: (Range<Int>, UnsafeMutableRawPointer) -> Void) throws {
        guard !cancelled() else { throw CancellationError() }
        guard range.contains(frame) else { throw RenderPreviewFailure.render }
        let spare = vacant.first
        let slot = spare ?? slots.count
        let file = try writer(slot: slot)
        var chunk = Data(count: min(stride, Self.transferLimit))
        do {
            try transferRows(bytesPerRow: bytesPerRow, cancelled: cancelled) { rows in
                chunk.withUnsafeMutableBytes { (span: UnsafeMutableRawBufferPointer) in
                    fill(rows, span.baseAddress!)
                }
                guard !cancelled() else { throw CancellationError() }
                try file.write(contentsOf: chunk.prefix(rows.count * bytesPerRow))
            }
            guard !cancelled() else { throw CancellationError() }
            if let spare { vacant.remove(spare) }
            if let old = slots.updateValue(slot, forKey: frame) { vacant.insert(old) }
        } catch {
            // Only an append extends the file. A spare is already invisible.
            if spare == nil { try? file.truncate(atOffset: UInt64(slot * stride)) }
            throw error
        }
    }

    func loadRows(frame: Int, bytesPerRow: Int, cancelled: () -> Bool,
                  consume: (Range<Int>, UnsafeRawPointer) -> Void) throws {
        guard let slot = slots[frame], let file else { throw RenderPreviewFailure.read }
        try file.seek(toOffset: UInt64(slot * stride))
        try transferRows(bytesPerRow: bytesPerRow, cancelled: cancelled) { rows in
            let size = rows.count * bytesPerRow
            guard let data = try file.read(upToCount: size), data.count == size else {
                throw RenderPreviewFailure.read
            }
            data.withUnsafeBytes { (span: UnsafeRawBufferPointer) in
                consume(rows, span.baseAddress!)
            }
        }
    }

    /// Explicit invalidation queues the close ahead of a new rendition's free
    /// space check, even when an obsolete worker still owns this object.
    func discard() {
        Self.io.async { [self] in
            try? file?.close()
            file = nil
            slots.removeAll()
            vacant.removeAll()
        }
    }

    deinit {
        if let file { Self.io.async { try? file.close() } }
    }
}
