import Foundation
import Combine

@MainActor
final class OverlayPackInstall: ObservableObject {
    static let shared = OverlayPackInstall()

    @Published private(set) var status: String?
    @Published private(set) var finished = false
    @Published private(set) var error: String?

    private static let archiveBytes = 2_434_113_483
    private static let installedBytes = 2_833_277_560

    private var task: Task<Void, Never>?
    private var extraction: Progress?

    func start() {
        guard task == nil,
              let url = URL(string: "https://drive.usercontent.google.com/download?id=15WpOZlqrjcWNV9n_XCKNc62yzX4t9WSZ&export=download&confirm=t") else { return }
        finished = false
        error = nil
        status = "Downloading 2.43 GB from Google Drive"
        task = Task {
            defer { task = nil; extraction = nil; status = nil }
            do {
                let storage = try? UserLibrary.folder.deletingLastPathComponent().resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
                if let available = storage?.volumeAvailableCapacityForImportantUsage,
                   available < Int64(Self.archiveBytes) + Int64(Self.installedBytes) {
                    error = "This pack needs about 5.3 GB free to install. The temporary ZIP is removed after installation."
                    return
                }
                let (file, response) = try await URLSession.shared.download(from: url)
                defer { try? FileManager.default.removeItem(at: file) }
                try Task.checkCancellation()
                guard let http = response as? HTTPURLResponse, http.statusCode == 200,
                      let length = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize,
                      length == Self.archiveBytes else { throw UserLibrary.Failure.unexpectedPack }
                status = "Organizing 181 overlays"
                let progress = Progress(totalUnitCount: 181)
                extraction = progress
                try await Task.detached(priority: .utility) {
                    try UserLibrary.installPack(from: file, progress: progress)
                }.value
                finished = true
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
    }

    func cancel() {
        extraction?.cancel()
        task?.cancel()
    }
}
