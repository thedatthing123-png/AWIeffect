import Foundation

/// The only persistent download is this versioned file in Caches. The actual
/// file length is the checkpoint, including after an interrupted write.
struct OverlayPackCache: Sendable {
    static let sourceURL: URL? = URL(string: "https://drive.usercontent.google.com/download?id=15WpOZlqrjcWNV9n_XCKNc62yzX4t9WSZ&export=download&confirm=t")
    static let current = OverlayPackCache(
        file: URL.cachesDirectory.appendingPathComponent("awi-molob-2434113483.zip"),
        archiveBytes: 2_434_113_483, installedBytes: 2_833_277_560)
    let file: URL
    let archiveBytes: Int64
    let installedBytes: Int64
    private var marker: URL { file.appendingPathExtension("validator") }
    var staging: URL { file.appendingPathExtension("extracting") }

    private func byteCount(of url: URL) throws -> Int64? {
        do {
            let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
            guard attributes[.type] as? FileAttributeType == .typeRegular,
                  let size = attributes[.size] as? NSNumber else { throw CocoaError(.fileReadUnknown) }
            return size.int64Value
        } catch let error as CocoaError where error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile {
            return nil
        }
    }

    private func readValidator() throws -> String? {
        guard let length = try byteCount(of: marker), length > 0, length <= 8192,
              let value = String(data: try Data(contentsOf: marker), encoding: .utf8), !value.isEmpty,
              !value.contains("\n"), !value.contains("\r") else { return nil }
        return value
    }

    private func checkpointSize() throws -> Int64 {
        guard let size = try byteCount(of: file), size > 0, size <= archiveBytes else { return 0 }
        if size == archiveBytes { return size }
        return try readValidator() == nil ? 0 : size
    }

    var validator: String? { try? readValidator() }
    var savedBytes: Int64 { (try? checkpointSize()) ?? 0 }

    /// A killed process may leave a partial ZIP without a usable validator.
    /// Release that space before checking capacity. Never treat an I/O error
    /// as proof that a resumable download can be removed.
    @discardableResult
    func reclaimUnusableCheckpoint() throws -> Int64 {
        let saved = try checkpointSize()
        if saved == 0 { try discard() }
        return saved
    }

    func prepareForInstall() throws {
        try cleanStaging()
        let saved = try reclaimUnusableCheckpoint()
        try checkCapacity(saved: saved)
    }

    func discard() throws {
        for url in [file, marker] {
            if try byteCount(of: url) != nil { try FileManager.default.removeItem(at: url) }
        }
    }

    // Only the singleton installer creates this private Caches directory. A
    // system termination during unzip bypasses the extractor's normal defer.
    func cleanStaging() throws {
        if FileManager.default.fileExists(atPath: staging.path) {
            try FileManager.default.removeItem(at: staging)
        }
    }

    func requiredBytes(saved: Int64) -> Int64 {
        // Leave room for the atomic library index, filesystem blocks and other app writes.
        archiveBytes - min(archiveBytes, max(0, saved)) + installedBytes + 64 * 1024 * 1024
    }

    func checkCapacity(saved: Int64) throws {
        let parent = file.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        let values = try? parent.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey,
                                                          .volumeAvailableCapacityKey])
        let free = values?.volumeAvailableCapacityForImportantUsage ?? values?.volumeAvailableCapacity.map { Int64($0) }
        try checkCapacity(saved: saved, available: free)
    }

    func checkCapacity(saved: Int64, available: Int64?) throws {
        if let free = available, free < requiredBytes(saved: saved) {
            throw Failure.capacity(requiredBytes(saved: saved))
        }
    }

    enum Failure: LocalizedError {
        case capacity(Int64), invalidResponse
        var errorDescription: String? {
            switch self {
            case .capacity(let needed):
                let amount = ByteCountFormatter.string(fromByteCount: needed, countStyle: .file)
                return "Installation needs \(amount) of free space. Free up space and try again."
            case .invalidResponse:
                return "Google Drive didn’t return the expected overlay pack. Try again or discard the saved download."
            }
        }
    }

    func request(url: URL, offset: Int64) throws -> URLRequest {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        request.setValue("bytes=\(offset)-", forHTTPHeaderField: "Range")
        if offset > 0 {
            guard let validator else { throw Failure.invalidResponse }
            request.setValue(validator, forHTTPHeaderField: "If-Range")
        }
        return request
    }

    /// Validate the entire response before changing a checkpoint. A server can
    /// legitimately return a full representation if If-Range no longer matches.
    fileprivate func validate(_ response: HTTPURLResponse, offset: Int64) throws -> (start: Int64, version: String?) {
        func header(_ key: String) -> String? { response.value(forHTTPHeaderField: key) }
        let tag = header("ETag")
        let version = tag?.hasPrefix("\"") == true ? tag : header("Last-Modified")
        guard (header("Content-Encoding") ?? "identity").lowercased() == "identity",
              response.mimeType?.lowercased() != "text/html" else { throw Failure.invalidResponse }
        let start: Int64
        switch response.statusCode {
        case 206:
            guard offset == savedBytes, offset == 0 || (version != nil && version == validator),
                  header("Content-Range") == "bytes \(offset)-\(archiveBytes - 1)/\(archiveBytes)"
            else { throw Failure.invalidResponse }
            start = offset
        case 200:
            guard header("Content-Range") == nil else { throw Failure.invalidResponse }
            start = 0
        default:
            throw Failure.invalidResponse
        }
        guard let length = header("Content-Length").flatMap(Int64.init),
              length == archiveBytes - start else { throw Failure.invalidResponse }
        return (start, version)
    }

    func begin(_ response: HTTPURLResponse, offset: Int64) throws -> (FileHandle, Int64) {
        let (start, version) = try validate(response, offset: offset)
        if start == 0 {
            try discard()
            if let version { try version.write(to: marker, atomically: true, encoding: .utf8) }
            guard FileManager.default.createFile(atPath: file.path, contents: nil) else {
                throw CocoaError(.fileWriteUnknown)
            }
        }
        let handle = try FileHandle(forWritingTo: file)
        guard try handle.seekToEnd() == UInt64(start) else {
            try? handle.close()
            throw Failure.invalidResponse
        }
        return (handle, start)
    }
}

/// URLSession delivers these callbacks on a serial delegate queue. Stream to the
/// checkpoint there instead of retaining the full response or making a second ZIP.
private final class OverlayPackStream: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    let cache: OverlayPackCache
    let progress: Progress
    let offset: Int64
    private let completion: CheckedContinuation<Void, Error>
    private var destination: FileHandle?
    private var pending: HTTPURLResponse?
    private var failure: Error?

    init(cache: OverlayPackCache, progress: Progress, offset: Int64, completion: CheckedContinuation<Void, Error>) {
        self.cache = cache
        self.progress = progress
        self.offset = offset
        self.completion = completion
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        do {
            guard !progress.isCancelled else { throw CancellationError() }
            guard let http = response as? HTTPURLResponse else { throw OverlayPackCache.Failure.invalidResponse }
            // A 200 replacement can disconnect after its headers. Keep the
            // previous checkpoint until there is an actual body to write.
            let verified = try cache.validate(http, offset: offset)
            pending = http
            progress.completedUnitCount = verified.start
            completionHandler(.allow)
        } catch {
            failure = error
            completionHandler(.cancel)
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard failure == nil, !progress.isCancelled, !data.isEmpty else { return }
        do {
            guard Int64(data.count) <= cache.archiveBytes - progress.completedUnitCount else {
                throw OverlayPackCache.Failure.invalidResponse
            }
            if let pending {
                destination = try cache.begin(pending, offset: offset).0
                self.pending = nil
            }
            guard let destination else { throw OverlayPackCache.Failure.invalidResponse }
            try destination.write(contentsOf: data)
            progress.completedUnitCount += Int64(data.count)
        } catch {
            failure = error
            dataTask.cancel()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        progress.cancellationHandler = nil
        session.finishTasksAndInvalidate()
        do {
            try destination?.close()
            if let failure { throw failure }
            if let error { throw error }
            guard progress.completedUnitCount == cache.archiveBytes, cache.savedBytes == cache.archiveBytes else {
                throw OverlayPackCache.Failure.invalidResponse
            }
            completion.resume()
        } catch {
            // A response without a validator cannot be safely spliced later.
            _ = try? cache.reclaimUnusableCheckpoint()
            completion.resume(throwing: error)
        }
    }
}

extension OverlayPackCache {
    func download(from url: URL, progress: Progress, configuration: URLSessionConfiguration = .ephemeral) async throws {
        try Task.checkCancellation()
        if progress.isCancelled { throw CancellationError() }
        let offset = try checkpointSize()
        progress.totalUnitCount = archiveBytes
        progress.completedUnitCount = offset
        if offset == archiveBytes { return }
        let request = try request(url: url, offset: offset)
        configuration.urlCache = nil
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let stream = OverlayPackStream(cache: self, progress: progress, offset: offset, completion: continuation)
                let session = URLSession(configuration: configuration, delegate: stream, delegateQueue: nil)
                let task = session.dataTask(with: request)
                progress.cancellationHandler = { [weak task] in task?.cancel() }
                if progress.isCancelled { task.cancel() } else { task.resume() }
            }
        } onCancel: { progress.cancel() }
    }
}
