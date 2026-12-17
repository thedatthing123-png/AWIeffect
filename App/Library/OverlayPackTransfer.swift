import Foundation

/// The only persistent download is this versioned file in Caches. The actual
/// file length is the checkpoint, including after an interrupted write.
struct OverlayPackCache: Sendable {
    static let current = OverlayPackCache(
        file: URL.cachesDirectory.appendingPathComponent("awi-molob-2434113483.zip"),
        archiveBytes: 2_434_113_483, installedBytes: 2_833_277_560)
    let file: URL
    let archiveBytes: Int64
    let installedBytes: Int64
    private var marker: URL { file.appendingPathExtension("validator") }
    var staging: URL { file.appendingPathExtension("extracting") }

    var validator: String? {
        guard let value = try? String(contentsOf: marker, encoding: .utf8), !value.isEmpty,
              !value.contains("\n"), !value.contains("\r") else { return nil }
        return value
    }

    var savedBytes: Int64 {
        guard let size = (try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? NSNumber)?.int64Value,
              size > 0, size <= archiveBytes, size == archiveBytes || validator != nil else { return 0 }
        return size
    }

    func discard() throws {
        for url in [file, marker] where FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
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
    func begin(_ response: HTTPURLResponse, offset: Int64) throws -> (FileHandle, Int64) {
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
            let (file, start) = try cache.begin(http, offset: offset)
            destination = file
            progress.completedUnitCount = start
            completionHandler(.allow)
        } catch {
            failure = error
            completionHandler(.cancel)
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard failure == nil, !progress.isCancelled else { return }
        do {
            guard let destination, Int64(data.count) <= cache.archiveBytes - progress.completedUnitCount else {
                throw OverlayPackCache.Failure.invalidResponse
            }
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
            if cache.savedBytes == 0 { try? cache.discard() }
            completion.resume(throwing: error)
        }
    }
}

extension OverlayPackCache {
    func download(from url: URL, progress: Progress, configuration: URLSessionConfiguration = .ephemeral) async throws {
        try Task.checkCancellation()
        if progress.isCancelled { throw CancellationError() }
        let offset = savedBytes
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
