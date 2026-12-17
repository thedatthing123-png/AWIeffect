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
              try available(directory) >= Self.reserve + remaining * stride else {
            throw RenderPreviewFailure.capacity
        }
    }

    private func writer(at frame: Int) throws -> FileHandle {
        guard range.contains(frame) else { throw RenderPreviewFailure.render }
        try checkCapacity(remaining: 1)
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
        try file.seek(toOffset: UInt64((frame - range.lowerBound) * stride))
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
        let file = try writer(at: frame)
        var chunk = Data(count: min(stride, Self.transferLimit))
        do {
            try transferRows(bytesPerRow: bytesPerRow, cancelled: cancelled) { rows in
                chunk.withUnsafeMutableBytes { (span: UnsafeMutableRawBufferPointer) in
                    fill(rows, span.baseAddress!)
                }
                try file.write(contentsOf: chunk.prefix(rows.count * bytesPerRow))
            }
        } catch {
            // A stopped append must not consume space counted as still needed
            // on resume. An older frame may be a repair inside the file, in
            // which case truncating it would also destroy later valid frames.
            let start = UInt64((frame - range.lowerBound) * stride)
            if let end = try? file.seekToEnd(), end > start, end < start + UInt64(stride) {
                try? file.truncate(atOffset: start)
            }
            throw error
        }
    }

    func loadRows(frame: Int, bytesPerRow: Int, cancelled: () -> Bool,
                  consume: (Range<Int>, UnsafeRawPointer) -> Void) throws {
        guard range.contains(frame), let file else { throw RenderPreviewFailure.read }
        try file.seek(toOffset: UInt64((frame - range.lowerBound) * stride))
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
        }
    }

    deinit {
        if let file { Self.io.async { try? file.close() } }
    }
}
