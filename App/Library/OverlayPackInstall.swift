import Foundation
import Combine

@MainActor
final class OverlayPackInstall: ObservableObject {
    static let shared = OverlayPackInstall()

    @Published private(set) var status: String?
    @Published private(set) var finished = false
    @Published private(set) var error: String?

    @Published private(set) var savedBytes = OverlayPackCache.current.savedBytes
    @Published private(set) var fraction = 0.0
    @Published private(set) var stopping = false
    private let cache = OverlayPackCache.current
    var hasArchive: Bool { savedBytes == cache.archiveBytes }
    var savedSize: String { ByteCountFormatter.string(fromByteCount: savedBytes, countStyle: .file) }

    private var task: Task<Void, Never>?
    private var current: Progress?
    private var discardOnStop = false

    private func updateProgress() {
        guard let current, !stopping else { return }
        fraction = current.fractionCompleted
        if current.totalUnitCount == cache.archiveBytes {
            let amount = ByteCountFormatter.string(fromByteCount: current.completedUnitCount, countStyle: .file)
            status = "Downloading \(amount) of 2.43 GB"
        } else {
            status = "Organizing \(current.completedUnitCount) of 181 overlays"
        }
    }

    func start() {
        guard task == nil,
              let url = URL(string: "https://drive.usercontent.google.com/download?id=15WpOZlqrjcWNV9n_XCKNc62yzX4t9WSZ&export=download&confirm=t") else { return }
        finished = false
        error = nil
        discardOnStop = false
        stopping = false
        fraction = 0
        status = "Checking storage"
        task = Task {
            let monitor = Task {
                while !Task.isCancelled {
                    updateProgress()
                    try? await Task.sleep(for: .milliseconds(250))
                }
            }
            defer {
                monitor.cancel()
                task = nil
                current = nil
                stopping = false
                status = nil
                if discardOnStop || finished { discard() }
                savedBytes = cache.savedBytes
            }
            do {
                try Task.checkCancellation()
                let cache = self.cache
                let download = Progress(totalUnitCount: cache.archiveBytes)
                current = download
                try await Task.detached(priority: .utility) {
                    try cache.cleanStaging()
                    try cache.checkCapacity(saved: cache.savedBytes)
                }.value
                try Task.checkCancellation()
                try await cache.download(from: url, progress: download)
                try Task.checkCancellation()
                let progress = Progress(totalUnitCount: 181)
                current = progress
                updateProgress()
                try await Task.detached(priority: .utility) {
                    try cache.checkCapacity(saved: cache.archiveBytes)
                    try UserLibrary.installPack(from: cache.file, progress: progress)
                }.value
                // Publication is atomic. If cancellation raced a successful
                // index write, the UI must still show the committed collection.
                finished = true
            } catch {
                if !Task.isCancelled {
                    if case UserLibrary.Failure.unexpectedPack = error { discardOnStop = true }
                    if case UserLibrary.Failure.alreadyInstalled = error { finished = true }
                    self.error = error.localizedDescription
                }
            }
        }
    }

    func stop(discard: Bool) {
        guard task != nil, !stopping else { return }
        stopping = true
        status = discard ? "Cancelling installation" : "Pausing installation"
        discardOnStop = discard
        current?.cancel()
        task?.cancel()
    }

    func discard() {
        guard task == nil else { return }
        do { try cache.discard(); try cache.cleanStaging() }
        catch { self.error = error.localizedDescription }
        savedBytes = cache.savedBytes
    }

    func refresh(installed: Bool) {
        guard task == nil else { return }
        if installed, cache.savedBytes > 0 { discard() }
        else { savedBytes = cache.savedBytes }
    }
}
