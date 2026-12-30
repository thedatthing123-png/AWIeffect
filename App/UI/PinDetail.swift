import SwiftUI
import SafariServices
import WebKit

extension PinDestination {
    static let login = URL(string: "https://www.pinterest.com/login/")!

    /// Only a Pin detail URL identifies an asset. Board, search and account
    /// pages contain many images and must never pick a candidate automatically.
    static func pinID(_ url: URL?) -> String? {
        guard site(url), let url, let host = url.host?.lowercased(),
              host == "pinterest.com" || host.hasSuffix(".pinterest.com") else { return nil }
        let parts = url.path.split(separator: "/")
        guard parts.count == 2, parts[0] == "pin" else { return nil }
        let id = String(parts[1]).components(separatedBy: "--").last ?? ""
        guard !id.isEmpty, id.utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }
        return id
    }

    static func googleLogin(_ url: URL?) -> Bool {
        guard let url, url.scheme?.lowercased() == "https", url.user == nil, url.password == nil,
              url.port == nil || url.port == 443, url.host?.lowercased() == "accounts.google.com" else { return false }
        return !url.path.hasPrefix("/gsi/button") && !url.path.hasPrefix("/gsi/iframe")
    }

    static func asset(_ url: URL?) -> Bool {
        guard site(url), let url, let host = url.host?.lowercased(),
              host == "pinimg.com" || host.hasSuffix(".pinimg.com") else { return false }
        return ["jpg", "jpeg", "png", "gif", "webp", "avif", "heic", "mp4", "mov", "m4v"].contains(url.pathExtension.lowercased())
    }

    enum DetailError: LocalizedError {
        case unavailable, changed, video, response
        var errorDescription: String? {
            switch self {
            case .unavailable: return "No shareable image found. Try the Pin’s Download option or paste the image."
            case .changed: return "The Pin changed. Open the one you want and tap Add again."
            case .video: return "This Pin has a player only. Use an offered video download or paste a video file."
            case .response: return "Pinterest didn’t return a media file. Try Download on the Pin."
            }
        }
    }

    /// Read the open Pin only at the user's request. Share metadata is usable
    /// only when it identifies this Pin. Never scan the recommendation grid.
    static let detailScript = #"""
    const read = s => document.querySelector(s)?.content || "";
    const canonical = document.querySelector('link[rel="canonical"]')?.href || "";
    const detail = document.querySelector('[data-test-id="pin-closeup-image"], [data-test-id="closeup-image"], [data-test-id="pin-closeup"]');
    const image = detail?.matches("img") ? detail : detail?.querySelector('img[src*="pinimg.com"]');
    const media = detail?.querySelector('a[download][href]');
    return {
        page: location.href, canonical, shared: read('meta[property="og:url"]'),
        cover: read('meta[property="og:image"]') || read('meta[name="twitter:image"]'),
        primary: image?.currentSrc || image?.src || "",
        file: media?.href || "",
        video: (read('meta[property="og:type"]').startsWith("video") ||
               read('meta[property="og:video"]') || read('meta[property="og:video:url"]') ||
               detail?.querySelector("video") || document.querySelector('[data-test-id="pin-closeup-video"]')) ? "yes" : ""
    };
    """#

    static func selectedMedia(_ fields: [String: String], pin: String) throws -> URL {
        guard pinID(URL(string: fields["page"] ?? "")) == pin else { throw DetailError.changed }
        let ids = ["canonical", "shared"].compactMap { pinID(URL(string: fields[$0] ?? "")) }
        guard ids.allSatisfy({ $0 == pin }) else { throw DetailError.changed }
        func source(_ key: String) -> URL? {
            guard let text = fields[key], let url = URL(string: text), asset(url) else { return nil }
            return url
        }
        let movie = ["mp4", "mov", "m4v"]
        if let file = source("file"), fields["video"] != "yes" || movie.contains(file.pathExtension.lowercased()) {
            return file
        }
        guard fields["video"] != "yes" else { throw DetailError.video }
        let cover = ids.isEmpty ? nil : source("cover")
        let primary = source("primary")
        let choices = [cover, primary].compactMap { $0 }.filter { !movie.contains($0.pathExtension.lowercased()) }
        guard let selected = choices.first(where: { $0.pathExtension.lowercased() == "gif" }) ?? choices.first else {
            throw DetailError.unavailable
        }
        return selected
    }
}

/// Only the selected CDN file travels through this session. Do not pass the
/// Pinterest sign-in session, cookies, page URL or credentials to the transfer.
final class PinFileTransfer: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(PinDestination.asset(request.url) ? request : nil)
    }

    static func fetch(_ asset: URL) async throws -> URL {
        guard PinDestination.asset(asset) else { throw PinDestination.DetailError.response }
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.timeoutIntervalForResource = 120
        let client = URLSession(configuration: config, delegate: PinFileTransfer(), delegateQueue: nil)
        defer { client.invalidateAndCancel() }
        let (temp, response) = try await client.download(from: asset)
        defer { try? FileManager.default.removeItem(at: temp) }
        try Task.checkCancellation()
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
              PinDestination.asset(http.url), let type = PinDestination.downloadType(http, name: nil) else {
            throw PinDestination.DetailError.response
        }
        let local = PinDestination.tempURL(type)
        try FileManager.default.moveItem(at: temp, to: local)
        return local
    }
}

/// Pinterest owns the Google callback. Safari keeps that session separate from
/// WebKit. The share action conveys a selected public Pin URL, never cookies.
struct PinAccountBrowser: UIViewControllerRepresentable {
    let add: (URL) -> Void
    let close: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeUIViewController(context: Context) -> SFSafariViewController {
        let browser = SFSafariViewController(url: PinDestination.login)
        browser.delegate = context.coordinator
        return browser
    }
    func updateUIViewController(_ view: SFSafariViewController, context: Context) {}

    @MainActor final class Coordinator: NSObject, SFSafariViewControllerDelegate {
        let owner: PinAccountBrowser
        init(_ owner: PinAccountBrowser) { self.owner = owner }
        func safariViewControllerDidFinish(_ controller: SFSafariViewController) { owner.close() }
        func safariViewController(_ controller: SFSafariViewController, activityItemsFor URL: URL, title: String?) -> [UIActivity] {
            guard PinDestination.pinID(URL) != nil else { return [] }
            return [PinTimelineActivity(url: URL, add: owner.add)]
        }
    }
}

final class PinTimelineActivity: UIActivity {
    let url: URL
    let add: (URL) -> Void
    init(url: URL, add: @escaping (URL) -> Void) {
        self.url = url
        self.add = add
        super.init()
    }
    override var activityType: UIActivity.ActivityType? { .init(rawValue: "com.awieffect.app.pin.add") }
    override var activityTitle: String? { "Add to timeline" }
    override var activityImage: UIImage? { UIImage(systemName: "plus.rectangle.on.rectangle") }
    override func canPerform(withActivityItems activityItems: [Any]) -> Bool { PinDestination.pinID(url) != nil }
    override func perform() {
        activityDidFinish(true)
        add(url)
    }
}
