import Foundation
import XCTest
@testable import AWIeffect

/// No external connection. Serve four bytes, wait for cancellation, then
/// return only the remaining bytes if the next request resumes correctly.
private final class OverlayPackProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let range = request.value(forHTTPHeaderField: "Range")
        let tag = request.value(forHTTPHeaderField: "If-Range")
        let resume = range == "bytes=4-" && tag == "\"pack-v1\""
        guard let url = request.url, url.host == "overlay.test", resume || (range == "bytes=0-" && tag == nil) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        if resume && url.path.hasPrefix("/replacement") {
            let headers = ["Content-Type": "application/zip", "ETag": "\"pack-v2\"", "Content-Length": "8"]
            let response = HTTPURLResponse(url: url, statusCode: 200,
                                           httpVersion: "HTTP/1.1", headerFields: headers)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            // A full replacement may disconnect before its first byte.
            if url.path == "/replacement" {
                client?.urlProtocol(self, didLoad: Data(repeating: 9, count: 8))
            }
            client?.urlProtocolDidFinishLoading(self)
            return
        }
        var headers = ["Content-Type": "application/zip", "ETag": "\"pack-v1\"",
                       "Content-Length": resume ? "4" : "8"]
        headers["Content-Range"] = resume ? "bytes 4-7/8" : "bytes 0-7/8"
        let response = HTTPURLResponse(url: url, statusCode: 206,
                                       httpVersion: "HTTP/1.1", headerFields: headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(resume ? [5, 6, 7, 8] : [1, 2, 3, 4]))
        if resume { client?.urlProtocolDidFinishLoading(self) }
    }
}

final class OverlayPackTests: XCTestCase {
    private let remote = URL(string: "https://overlay.test/pack")!
    private let modified = "Mon, 14 Dec 2026 15:29:34 GMT"

    private func fixture() throws -> OverlayPackCache {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return OverlayPackCache(file: root.appendingPathComponent("pack.zip"), archiveBytes: 8, installedBytes: 24)
    }

    private func response(_ code: Int, length: Int, range: String? = nil, version: String? = nil) -> HTTPURLResponse {
        var fields = ["Content-Type": "application/octet-stream", "Content-Length": String(length),
                      "Last-Modified": version ?? modified]
        fields["Content-Range"] = range
        return HTTPURLResponse(url: remote, statusCode: code, httpVersion: "HTTP/1.1", headerFields: fields)!
    }

    func testPauseAndReopenMakesASingleConditionalRangeRequest() async throws {
        let cache = try fixture()
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [OverlayPackProtocol.self]
        config.timeoutIntervalForRequest = 3
        let progress = Progress(totalUnitCount: 8)
        let url = remote
        let first = Task { try await cache.download(from: url, progress: progress, configuration: config) }
        for _ in 0..<200 {
            if progress.completedUnitCount == 4 { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        progress.cancel()
        do { try await first.value; XCTFail("The interrupted request unexpectedly succeeded.") }
        catch { XCTAssertTrue(progress.isCancelled) }
        let reopened = OverlayPackCache(file: cache.file, archiveBytes: 8, installedBytes: 24)
        XCTAssertEqual(reopened.savedBytes, 4)
        let resume = Progress(totalUnitCount: 8)
        try await reopened.download(from: url, progress: resume, configuration: config)
        XCTAssertEqual(resume.completedUnitCount, 8)
        XCTAssertEqual(try Data(contentsOf: cache.file), Data([1, 2, 3, 4, 5, 6, 7, 8]))
        // A complete download can proceed to extraction even when the network is unavailable.
        try await reopened.download(from: URL(string: "https://offline.test")!,
                                    progress: Progress(totalUnitCount: 8), configuration: config)
        try reopened.discard()
        XCTAssertNil(cache.validator)
        XCTAssertEqual(cache.savedBytes, 0)
    }

    func testBadRangesVersionsAndDriveErrorsCannotOverwriteCheckpoint() throws {
        let cache = try fixture()
        let (file, start) = try cache.begin(response(200, length: 8), offset: 0)
        XCTAssertEqual(start, 0)
        try file.write(contentsOf: Data([1, 2, 3]))
        try file.close()
        let request = try cache.request(url: remote, offset: cache.savedBytes)
        XCTAssertEqual(request.value(forHTTPHeaderField: "Range"), "bytes=3-")
        XCTAssertEqual(request.value(forHTTPHeaderField: "If-Range"), modified)
        for reply in [response(206, length: 5, range: "bytes 2-6/8"),
                      response(206, length: 5, range: "bytes 3-7/9"),
                      response(206, length: 5, range: "bytes 3-7/8", version: "new"),
                      response(206, length: 6, range: "bytes 3-7/8"),
                      response(200, length: 3), response(403, length: 8)] {
            XCTAssertThrowsError(try cache.begin(reply, offset: 3))
            XCTAssertEqual(try Data(contentsOf: cache.file), Data([1, 2, 3]))
        }
        // If the representation changed, the server may return 200 and a full replacement.
        let (replacement, reset) = try cache.begin(response(200, length: 8, version: "new"), offset: 3)
        XCTAssertEqual(reset, 0)
        try replacement.write(contentsOf: Data(repeating: 9, count: 8))
        try replacement.close()
        XCTAssertEqual(try Data(contentsOf: cache.file), Data(repeating: 9, count: 8))
        XCTAssertEqual(cache.validator, "new")
    }

    func testReplacementWithNoBodyKeepsPreviousBytesAndValidatorForRetry() async throws {
        let cache = try fixture()
        let old = Data([1, 2, 3, 4])
        try old.write(to: cache.file)
        try "\"pack-v1\"".write(to: cache.file.appendingPathExtension("validator"), atomically: true, encoding: .utf8)
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [OverlayPackProtocol.self]
        config.timeoutIntervalForRequest = 3
        do {
            try await cache.download(from: URL(string: "https://overlay.test/replacement-empty")!,
                                     progress: Progress(totalUnitCount: 8), configuration: config)
            XCTFail("An empty replacement body cannot complete a download.")
        } catch {
            XCTAssertEqual(try Data(contentsOf: cache.file), old)
            XCTAssertEqual(cache.validator, "\"pack-v1\"")
            XCTAssertEqual(cache.savedBytes, 4)
        }
        try await cache.download(from: URL(string: "https://overlay.test/replacement")!,
                                 progress: Progress(totalUnitCount: 8), configuration: config)
        XCTAssertEqual(try Data(contentsOf: cache.file), Data(repeating: 9, count: 8))
        XCTAssertEqual(cache.validator, "\"pack-v2\"")
    }

    func testRetryReclaimsUnusableBytesBeforeStorageCheck() throws {
        let cache = try fixture()
        let marker = cache.file.appendingPathExtension("validator")
        let sibling = cache.file.deletingLastPathComponent().appendingPathComponent("original.mp4")
        try Data([42]).write(to: sibling)
        let capacity = cache.requiredBytes(saved: 0)
        for sidecar in [nil, Data(), Data([255]), Data("bad\nversion".utf8)] as [Data?] {
            try Data(repeating: 1, count: 5).write(to: cache.file)
            try sidecar?.write(to: marker)
            XCTAssertEqual(cache.savedBytes, 0)
            XCTAssertThrowsError(try cache.checkCapacity(saved: 0, available: capacity - 5))
            let saved = try cache.reclaimUnusableCheckpoint()
            XCTAssertEqual(saved, 0)
            XCTAssertFalse(FileManager.default.fileExists(atPath: cache.file.path))
            XCTAssertFalse(FileManager.default.fileExists(atPath: marker.path))
            XCTAssertNoThrow(try cache.checkCapacity(saved: saved, available: capacity))
        }
        try modified.write(to: marker, atomically: true, encoding: .utf8)
        XCTAssertEqual(try cache.reclaimUnusableCheckpoint(), 0)
        XCTAssertNil(cache.validator)
        try Data(repeating: 0, count: 9).write(to: cache.file)
        XCTAssertEqual(try cache.reclaimUnusableCheckpoint(), 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: cache.file.path))
        XCTAssertEqual(try Data(contentsOf: sibling), Data([42]))
    }

    func testRetryProtectsValidPartialCompleteAndUnreadableCheckpoints() throws {
        let cache = try fixture()
        let marker = cache.file.appendingPathExtension("validator")
        let partial = Data([1, 2, 3, 4])
        try partial.write(to: cache.file)
        try modified.write(to: marker, atomically: true, encoding: .utf8)
        XCTAssertEqual(try cache.reclaimUnusableCheckpoint(), 4)
        XCTAssertEqual(try Data(contentsOf: cache.file), partial)
        XCTAssertEqual(cache.validator, modified)
        try FileManager.default.removeItem(at: marker)
        try FileManager.default.createDirectory(at: marker, withIntermediateDirectories: false)
        let unrelated = marker.appendingPathComponent("keep")
        try Data([9]).write(to: unrelated)
        XCTAssertThrowsError(try cache.reclaimUnusableCheckpoint())
        XCTAssertEqual(try Data(contentsOf: cache.file), partial)
        XCTAssertEqual(try Data(contentsOf: unrelated), Data([9]))
        try FileManager.default.removeItem(at: marker)
        let whole = Data(repeating: 7, count: 8)
        try whole.write(to: cache.file)
        XCTAssertEqual(try cache.reclaimUnusableCheckpoint(), 8)
        XCTAssertEqual(try Data(contentsOf: cache.file), whole)
    }

    func testSpaceChecksCountOnlyRemainingDownloadAndRecheckExtraction() throws {
        let cache = OverlayPackCache.current
        let fresh = cache.requiredBytes(saved: 0)
        let staged = cache.requiredBytes(saved: cache.archiveBytes)
        XCTAssertEqual(fresh - staged, cache.archiveBytes)
        XCTAssertGreaterThan(staged, cache.installedBytes)
        XCTAssertThrowsError(try cache.checkCapacity(saved: 0, available: fresh - 1))
        XCTAssertNoThrow(try cache.checkCapacity(saved: 1, available: fresh - 1))
        XCTAssertThrowsError(try cache.checkCapacity(saved: cache.archiveBytes, available: staged - 1))
        XCTAssertNoThrow(try cache.checkCapacity(saved: cache.archiveBytes, available: staged))
    }

    func testAbandonedExtractionCleanupLeavesSavedArchiveAndOtherFilesAlone() throws {
        let cache = try fixture()
        let sibling = cache.file.deletingLastPathComponent().appendingPathComponent("original.mp4")
        try Data([42]).write(to: sibling)
        try Data(repeating: 9, count: 8).write(to: cache.file)
        try FileManager.default.createDirectory(at: cache.staging, withIntermediateDirectories: true)
        try Data([1, 2, 3]).write(to: cache.staging.appendingPathComponent("unfinished.mp4"))
        try cache.cleanStaging()
        XCTAssertFalse(FileManager.default.fileExists(atPath: cache.staging.path))
        XCTAssertEqual(cache.savedBytes, 8)
        try cache.discard()
        XCTAssertEqual(try Data(contentsOf: sibling), Data([42]))
    }

    func testExtractionCancellationPreservesLibraryAndCanRetryFromSameArchive() throws {
        let cache = try fixture()
        let root = cache.file.deletingLastPathComponent().appendingPathComponent("Library")
        let original = Data([8, 3, 2])
        try UserLibrary.save(data: original, ext: "png", name: "User artwork", to: nil, in: root)
        let builder = try ZipArchive.Writer(url: cache.file)
        for (category, count) in ["backgrounds": 50, "other overlays": 75, "particles": 29, "shockwaves": 27] {
            for index in 0..<count {
                try builder.add("Molob 300k FREE overlay pack/\(category)/\(index).mp4", data: Data([1, 2]))
            }
        }
        try builder.finish()
        let progress = Progress(totalUnitCount: 181)
        let observer = progress.observe(\.completedUnitCount, options: [.new]) { p, _ in
            if p.completedUnitCount == 1 { p.cancel() }
        }
        defer { observer.invalidate() }
        XCTAssertThrowsError(try UserLibrary.installPack(from: cache.file, in: root, progress: progress)) {
            XCTAssertTrue($0 is CancellationError)
        }
        let paused = try UserLibrary.snapshot(in: root)
        XCTAssertNil(paused.installedPack)
        XCTAssertTrue(paused.folders.isEmpty)
        XCTAssertEqual(paused.items.map(\.name), ["User artwork"])
        let existing = try XCTUnwrap(paused.items.first)
        XCTAssertEqual(try Data(contentsOf: existing.url), original)
        try UserLibrary.installPack(from: cache.file, in: root, progress: Progress(totalUnitCount: 181))
        XCTAssertEqual(try UserLibrary.snapshot(in: root).items.count, 182)
        try cache.discard()
        XCTAssertThrowsError(try UserLibrary.installPack(from: cache.file, in: root, progress: Progress(totalUnitCount: 181))) {
            guard case UserLibrary.Failure.alreadyInstalled = $0 else { return XCTFail("Expected duplicate preflight") }
        }
        XCTAssertEqual(try Data(contentsOf: existing.url), original)
    }
}
