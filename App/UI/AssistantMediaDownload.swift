import Foundation
import UniformTypeIdentifiers

enum AssistantMediaDownload {
    // Use a clean download session, never the user's browser cookies, account, or relay key.
    static func isHTTPSMediaSource(_ url: URL) -> Bool {
        guard let c = URLComponents(url: url, resolvingAgainstBaseURL: false),
              c.scheme?.lowercased() == "https", c.user == nil, c.password == nil,
              c.port == nil || c.port == 443,
              let host = c.host?.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ".")),
              host.contains("."), host.unicodeScalars.contains(where: { CharacterSet.letters.contains($0) }),
              host.unicodeScalars.allSatisfy({ CharacterSet.alphanumerics.contains($0) || $0 == "." || $0 == "-" }),
              ![".local", ".localhost", ".internal", ".home.arpa", ".test", ".invalid", ".onion"].contains(where: { host.hasSuffix($0) }) else {
            return false
        }
        return true
    }

    private final class Redirects: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(request.url.map(AssistantMediaDownload.isHTTPSMediaSource) == true ? request : nil)
        }
    }

    static func fetch(_ url: URL, title: String?) async throws -> (URL, String) {
        let session = URLSession(configuration: .ephemeral, delegate: Redirects(), delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let request = URLRequest(url: url, timeoutInterval: 60)
        let (downloaded, response) = try await session.download(for: request)
        defer { try? FileManager.default.removeItem(at: downloaded) }
        try Task.checkCancellation()
        guard let response = response as? HTTPURLResponse, (200..<300).contains(response.statusCode),
              let final = response.url, isHTTPSMediaSource(final) else {
            throw AssistantFailure.message("The server did not return a downloadable media file.")
        }
        let suggested = response.suggestedFilename ?? final.lastPathComponent
        let ext = (suggested as NSString).pathExtension.lowercased()
        func supported(_ type: UTType?) -> Bool {
            guard let type else { return false }
            return type.conforms(to: .image) || type.conforms(to: .audio) || type.conforms(to: .movie)
        }
        let mime = response.mimeType.flatMap { UTType(mimeType: $0) }
        if let mime, mime.conforms(to: .html) || mime.conforms(to: .plainText) {
            throw AssistantFailure.message("That link opens a web page. Use the direct download link for the image, video or sound.")
        }
        let fileExtension = supported(UTType(filenameExtension: ext)) ? ext : (supported(mime) ? mime?.preferredFilenameExtension : nil)
        guard let fileExtension, supported(UTType(filenameExtension: fileExtension)) else {
            throw AssistantFailure.message("The download is not a supported image, video or audio file.")
        }
        let local = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathExtension(fileExtension)
        try FileManager.default.moveItem(at: downloaded, to: local)
        let fallback = (suggested as NSString).deletingPathExtension
        let label = title?.trimmingCharacters(in: .whitespacesAndNewlines)
        return (local, String((label.flatMap { $0.isEmpty ? nil : $0 } ?? (fallback.isEmpty ? "Web media" : fallback)).prefix(120)))
    }
}