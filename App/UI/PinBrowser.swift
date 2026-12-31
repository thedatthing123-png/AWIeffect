import SwiftUI
import UniformTypeIdentifiers
import WebKit

/// Pinterest owns account and permission decisions. The app requests the
/// selected Pin's media only when the editor chooses Add to timeline.
enum PinDestination {
    static let home = URL(string: "https://www.pinterest.com/")!

    static func site(_ url: URL?) -> Bool {
        guard let url, url.scheme?.lowercased() == "https", url.user == nil, url.password == nil,
              url.port == nil || url.port == 443, let host = url.host?.lowercased() else { return false }
        return host == "pinterest.com" || host.hasSuffix(".pinterest.com")
            || host == "pin.it" || host == "pinimg.com" || host.hasSuffix(".pinimg.com")
    }

    static func search(_ text: String) -> URL {
        let query = text.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !query.isEmpty else { return home }
        var c = URLComponents(url:home,resolvingAgainstBaseURL:false)!
        c.path = "/search/pins/"
        c.queryItems = [URLQueryItem(name:"q",value:query)]
        c.percentEncodedQuery = c.percentEncodedQuery?.replacingOccurrences(of:"+",with:"%2B")
        return c.url ?? home
    }

    static func supports(_ type: UTType) -> Bool {
        type.conforms(to:.image) || type.conforms(to:.movie)
    }

    /// WebKit may vend a drag as a page URL plus a still preview and a movie
    /// or GIF. Prefer the actual animation, even across separate providers.
    static func preferredMedia(in groups: [[UTType]]) -> (Int, UTType)? {
        var best: (Int, UTType)?
        var rank = Int.max
        for (index, types) in groups.enumerated() {
            for type in types where supports(type) {
                let next = type.conforms(to: .gif) ? 0 : type.conforms(to: .movie) ? 1 : 2
                if next < rank { best = (index, type); rank = next }
            }
        }
        return best
    }

    /// A download can arrive as generic binary data, or with a server-supplied
    /// name. Treat this only as a temporary suffix. Intake verifies the bytes.
    static func downloadType(_ response: URLResponse, name: String?) -> UTType? {
        let mime = response.mimeType?.lowercased()
        if let mime, let type = UTType(mimeType: mime), supports(type) { return type }
        guard mime == nil || mime == "application/octet-stream" || mime == "binary/octet-stream" else { return nil }
        let suggested = name ?? response.suggestedFilename
        for ext in [(suggested as NSString?)?.pathExtension, response.url?.pathExtension].compactMap({ $0 }) {
            if let type = UTType(filenameExtension: ext), supports(type) { return type }
        }
        return mime == nil ? nil : .data
    }

    static func tempURL(_ type: UTType) -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("awi-pin-\(UUID().uuidString)")
            .appendingPathExtension(type.preferredFilenameExtension ?? "data")
    }
}

@MainActor
final class PinSession: NSObject, ObservableObject, WKNavigationDelegate, WKDownloadDelegate {
    @Published var message = ""
    @Published var ready: URL?
    @Published var waiting = false
    @Published var working = false
    @Published var loading = false
    @Published var back = false
    @Published var forward = false
    @Published var host = "www.pinterest.com"
    @Published var accountOpen = false
    @Published var confirmGoogle = false
    @Published private(set) var onLoginPage = false
    @Published private(set) var saved: [String: UserLibrary.Item] = [:]
    private(set) var safariStart = PinDestination.login
    private let fetch: (URL) async throws -> URL
    private let library: URL
    var currentSaved: UserLibrary.Item? { openPin.flatMap { saved[$0] } }
    @Published private(set) var openPin: String?
    private var pageObservation: NSKeyValueObservation?
    private var selection: Task<Void, Never>?
    let page: WKWebView
    private var download: WKDownload?
    private var partial: URL?
    private var pending: Progress?
    private var active = true
    private var ticket = UUID()

    init(library: URL = UserLibrary.folder, fetch: @escaping (URL) async throws -> URL = PinFileTransfer.fetch) {
        self.library = library
        self.fetch = fetch
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        config.defaultWebpagePreferences.preferredContentMode = .mobile
        page = WKWebView(frame:.zero, configuration:config)
        super.init()
        page.navigationDelegate = self
        page.allowsBackForwardNavigationGestures = true
        // Pinterest uses pushState for normal Pin taps, so didFinish alone
        // misses transitions between search results and the Pin detail view.
        pageObservation = page.observe(\.url, options: [.new]) { [weak self] _, _ in
            Task { @MainActor [weak self] in
                guard let self, self.active else { return }
                self.refreshAddress()
            }
        }
    }

    private func refreshAddress() {
        let next = PinDestination.pinID(page.url)
        if next != openPin && !waiting && !working { message = "" }
        openPin = next
        onLoginPage = page.url?.path.hasPrefix("/login") == true
        back = page.canGoBack
        forward = page.canGoForward
    }

    func signInHere() {
        guard active, !working, !waiting, ready == nil else { return }
        go(PinDestination.login)
    }

    func showAccount(start: URL = PinDestination.login) {
        guard active, !working, !waiting, ready == nil, !accountOpen else { return }
        safariStart = PinDestination.site(start) ? start : PinDestination.login
        accountOpen = true
        message = "Safari has a separate session. To stay signed in here, use your Pinterest email and password."
    }

    func addCurrentPin(_ shared: URL? = nil, saveOnly: Bool = false,
                       then insert: @escaping @MainActor (URL) -> Void) {
        guard active, !working, !waiting, ready == nil,
              let id = PinDestination.pinID(shared ?? page.url) else { return }
        if let item = saved[id], FileManager.default.fileExists(atPath: item.url.path) {
            if !saveOnly { insert(item.url) }
            return
        }
        saved[id] = nil
        let request = UUID()
        ticket = request
        waiting = true
        message = ""
        selection = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                if self.ticket == request {
                    self.waiting = false
                    self.selection = nil
                }
            }
            do {
                let asset = try await self.resolve(id, reload: shared != nil)
                try Task.checkCancellation()
                let local = try await self.fetch(asset)
                defer { try? FileManager.default.removeItem(at: local) }
                try Task.checkCancellation()
                guard self.active, self.ticket == request, PinDestination.pinID(self.page.url) == id
                else { throw PinDestination.DetailError.changed }
                let item = try await EditorState.savePinOverlay(file: local, pin: id, library: self.library)
                self.saved[id] = item
                try Task.checkCancellation()
                guard self.active, self.ticket == request, PinDestination.pinID(self.page.url) == id
                else { throw PinDestination.DetailError.changed }
                self.message = "Saved to My Library · Overlays"
                if !saveOnly { insert(item.url) }
            } catch {
                guard self.active, self.ticket == request, !Task.isCancelled else { return }
                self.message = error.localizedDescription
            }
        }
    }

    private func resolve(_ id: String, reload: Bool) async throws -> URL {
        // The Safari share action passes only the public Pin ID. On a stale
        // single-page navigation, retry once against that Pin's canonical URL.
        for pass in (reload ? 1 : 0)...1 {
            try Task.checkCancellation()
            if pass == 1 {
                let link = PinDestination.home.appendingPathComponent("pin").appendingPathComponent(id, isDirectory: true)
                go(link)
            }
            for _ in 0..<150 {
                if !page.isLoading && PinDestination.pinID(page.url) == id { break }
                try await Task.sleep(for: .milliseconds(100))
            }
            try Task.checkCancellation()
            guard !page.isLoading, PinDestination.pinID(page.url) == id else {
                throw PinDestination.DetailError.unavailable
            }
            let result = try await page.callAsyncJavaScript(PinDestination.detailScript, arguments: [:],
                                                            in: nil, contentWorld: .defaultClient)
            try Task.checkCancellation()
            guard PinDestination.pinID(page.url) == id, let fields = result as? [String: String] else {
                throw PinDestination.DetailError.changed
            }
            do { return try PinDestination.selectedMedia(fields, pin: id) }
            catch PinDestination.DetailError.video { throw PinDestination.DetailError.video }
            catch { if pass == 1 { throw error } }
        }
        throw PinDestination.DetailError.unavailable
    }

    func go(_ url: URL) {
        guard PinDestination.site(url) else { return }
        message = ""
        page.load(URLRequest(url:url))
    }
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
        let signInPopup = action.targetFrame == nil && action.request.url?.absoluteString == "about:blank"
            && (page.url?.path.hasPrefix("/login") == true || action.sourceFrame.request.url?.host == "accounts.google.com")
        if PinDestination.googleLogin(action.request.url) || signInPopup {
            decisionHandler(.cancel)
            // Do not silently move the user to a separate browser and leave
            // the regular picker signed out after they return.
            if action.targetFrame?.isMainFrame != false || action.navigationType == .linkActivated {
                confirmGoogle = true
            }
            return
        }
        if action.targetFrame?.isMainFrame == false { decisionHandler(.allow); return }
        guard let url = action.request.url, PinDestination.site(url) || url.scheme == "blob" else {
            message = "Use Safari for an external site. Sign in here with a Pinterest email and password."
            decisionHandler(.cancel)
            return
        }
        if action.shouldPerformDownload { decisionHandler(.download); return }
        if action.targetFrame == nil {
            decisionHandler(.cancel)
            if PinDestination.site(url) { go(url) }
            return
        }
        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse,
                 decisionHandler: @escaping @MainActor (WKNavigationResponsePolicy) -> Void) {
        let r = response.response
        if response.isForMainFrame, PinDestination.site(r.url),
           PinDestination.downloadType(r, name:nil) != nil {
            decisionHandler(.download)
        } else if response.canShowMIMEType { decisionHandler(.allow) }
        else { decisionHandler(.cancel); message = "Choose an image or a video file." }
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) { loading = true }
    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        host = webView.url?.host ?? "Pinterest"
    }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        loading = false
        refreshAddress()
    }
    private func failed(_ error: Error) {
        loading = false
        if (error as NSError).code != NSURLErrorCancelled && !waiting { message = error.localizedDescription }
    }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { failed(error) }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { failed(error) }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        loading = false
        message = "Page stopped. Tap reload to try again."
    }
    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) { accept(download) }
    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) { accept(download) }
    private func accept(_ item: WKDownload) {
        loading = false
        guard active, !working, !waiting, ready == nil else { item.cancel { _ in }; return }
        waiting = true
        download = item
        message = ""
        item.delegate = self
    }
    func download(_ download: WKDownload, decideDestinationUsing response: URLResponse,
                  suggestedFilename: String, completionHandler: @escaping (URL?) -> Void) {
        guard self.download === download else { completionHandler(nil); return }
        guard active, let type = PinDestination.downloadType(response, name:suggestedFilename) else {
            completionHandler(nil)
            stop()
            message = "That download isn’t an image or movie."
            return
        }
        let url = PinDestination.tempURL(type)
        partial = url
        completionHandler(url)
    }
    func downloadDidFinish(_ download: WKDownload) {
        guard self.download === download else { return }
        ready = partial
        partial = nil
        self.download = nil
        waiting = false
    }
    func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
        guard self.download === download else { return }
        stop()
        message = error.localizedDescription
    }
    func stop() {
        ticket = UUID()
        selection?.cancel()
        selection = nil
        let abandoned = download
        let discard = partial
        partial = nil
        download = nil
        pending?.cancel()
        pending = nil
        waiting = false
        if let abandoned {
            abandoned.cancel { _ in if let discard { try? FileManager.default.removeItem(at:discard) } }
        } else if let discard { try? FileManager.default.removeItem(at:discard) }
    }

    func take(_ items: [NSItemProvider], then insert: @escaping @MainActor (URL) -> Void) {
        guard !waiting, !working, active, ready == nil else { return }
        let groups = items.map { $0.registeredTypeIdentifiers.compactMap { UTType($0) } }
        guard let (index, type) = PinDestination.preferredMedia(in: groups) else {
            message = "That’s a page link. Copy the actual image or GIF, or use Download if the Pin offers a video."
            return
        }
        let item = items[index]
        message = ""
        waiting = true
        let id = UUID()
        ticket = id
        let copy = PinDestination.tempURL(type)
        let finish: @Sendable (Result<Void, Error>) -> Void = { [weak self] result in
            Task { @MainActor [weak self] in
                guard let self, self.active, self.ticket == id else {
                    try? FileManager.default.removeItem(at:copy)
                    return
                }
                self.waiting = false
                self.pending = nil
                switch result {
                case .success: self.ready = copy; insert(copy)
                case .failure(let e):
                    try? FileManager.default.removeItem(at:copy)
                    self.message = e.localizedDescription
                }
            }
        }
        // Drag providers can vend a file only, while pasteboards can offer
        // GIF bytes only. Ask for the same type on retry, never a still preview.
        pending = item.loadFileRepresentation(forTypeIdentifier:type.identifier) { [weak self] url, error in
            if let url {
                finish(Result { try FileManager.default.copyItem(at: url, to: copy) })
            } else if type.conforms(to: .gif) {
                Task { @MainActor [weak self] in
                    guard let self, self.active, self.ticket == id else { return }
                    self.pending = item.loadDataRepresentation(forTypeIdentifier:type.identifier) { data, error in
                        finish(Result {
                            guard let data, GIFMediaType.looksLikeGIF(data) else {
                                throw error ?? CocoaError(.fileReadCorruptFile)
                            }
                            try data.write(to: copy, options: .atomic)
                        })
                    }
                }
            } else {
                finish(.failure(error ?? CocoaError(.fileReadUnknown)))
            }
        }
    }
    func discardFile() {
        if let ready { try? FileManager.default.removeItem(at:ready) }
        ready = nil
    }
    func close() {
        active = false
        pageObservation = nil
        page.stopLoading()
        page.navigationDelegate = nil
        stop()
        if !working { discardFile() }
    }
}

private struct PinPage: UIViewRepresentable {
    let session: PinSession
    func makeUIView(context: Context) -> WKWebView {
        // UI automation checks the browser controls without contacting a live account.
        if !ProcessInfo.processInfo.arguments.contains("-uiTesting") { session.go(PinDestination.home) }
        return session.page
    }
    func updateUIView(_ view: WKWebView, context: Context) {}
}

struct PinInsertion: Identifiable {
    let id = UUID()
    let composition: UUID
    let project: UUID
    let time: Double
}

struct PinBrowser: View {
    let state: EditorState
    let destination: PinInsertion
    private var composition: UUID { destination.composition }
    private var project: UUID { destination.project }
    private var time: Double { destination.time }
    @Environment(\.dismiss) private var dismiss
    @StateObject private var session = PinSession()
    @State private var query = ""
    @State private var targeted = false
    @State private var sharedPin: URL?
    @State private var task: Task<Void,Never>?
    @FocusState private var editing: Bool

    var body: some View {
        VStack(spacing:0) {
            HStack(spacing:12) {
                Button { dismiss() } label: {
                    Text("Close").frame(minWidth:44,minHeight:44).contentShape(Rectangle())
                }
                    .disabled(session.working).accessibilityIdentifier("close-pin-browser")
                Spacer()
                Button { editing = false; session.signInHere() } label: {
                    Label("Pinterest sign-in", systemImage: "person.crop.circle").font(.subheadline.weight(.semibold))
                        .frame(minHeight: 44).contentShape(Rectangle())
                }
                .accessibilityIdentifier("pin-login-here")
                .disabled(session.working || session.waiting || session.ready != nil)
                Spacer()
                Button { editing = false; session.showAccount(start: currentPage) } label: { Image(systemName:"safari").frame(width:44,height:44) }
                    .disabled(session.working || session.waiting || session.ready != nil)
                    .accessibilityLabel("Open in Safari")
            }.padding(.horizontal)
            HStack(spacing:6) {
                Image(systemName:"magnifyingglass")
                TextField("Search Pinterest or open a Pin link",text:$query)
                    .accessibilityIdentifier("pin-search")
                    .focused($editing).textInputAutocapitalization(.never)
                    .submitLabel(.search).onSubmit(search)
                Button { search() } label: { Image(systemName:"arrow.right.circle.fill").font(.title2).frame(width:44,height:44) }
                    .accessibilityLabel("Search")
            }.padding(.leading,12).background(.quaternary,in:Capsule()).padding(.horizontal).padding(.bottom,8)
                .disabled(session.working || session.waiting || session.ready != nil)
            PinPage(session:session)
                .allowsHitTesting(!session.working && !session.waiting && session.ready == nil)
                .overlay(alignment:.top) { if session.loading { ProgressView().padding(8).background(.regularMaterial,in:Circle()) } }
            HStack(spacing:0) {
                Button { session.page.goBack() } label: { Image(systemName:"chevron.left").frame(width:44,height:44) }
                    .disabled(!session.back).accessibilityLabel("Back")
                Button { session.page.goForward() } label: { Image(systemName:"chevron.right").frame(width:44,height:44) }
                    .disabled(!session.forward).accessibilityLabel("Forward")
                Button { session.page.reload() } label: { Image(systemName:"arrow.clockwise").frame(width:44,height:44) }
                    .accessibilityLabel("Reload")
                Spacer()
                if session.onLoginPage {
                    Label(session.host, systemImage: "lock.fill").font(.caption).lineLimit(1)
                } else {
                    Text(formatTimecode(time,fps:state.project.fps)).font(.caption.monospacedDigit())
                }
            }.padding(.horizontal,8)
                .disabled(session.working || session.waiting || session.ready != nil)
            if !session.message.isEmpty {
                Text(session.message).font(.footnote).foregroundStyle(.secondary)
                    .frame(maxWidth:.infinity,alignment:.leading).padding(.horizontal).padding(.bottom,6)
            }
            tray.padding(.horizontal).padding(.bottom,8)
        }
        .tint(Theme.accentGlow)
        .background(Theme.background)
        .preferredColorScheme(.dark)
        .interactiveDismissDisabled(session.working)
        .confirmationDialog("Google signs in only in Safari", isPresented: $session.confirmGoogle,
                            titleVisibility: .visible) {
            Button("Use Pinterest email here") { session.signInHere() }
            Button("Open Pinterest in Safari") { session.showAccount() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("For Save and Add to timeline in this panel, use your Pinterest password. Safari keeps its Google session separate.")
        }
        .sheet(isPresented: $session.accountOpen, onDismiss: {
            if let pin = sharedPin {
                sharedPin = nil
                session.addCurrentPin(pin, then: insert)
            }
        }) {
            PinAccountBrowser(start: session.safariStart) { pin in
                sharedPin = pin
                session.accountOpen = false
            } close: {
                session.accountOpen = false
            }
            .ignoresSafeArea()
        }
        .onDisappear { task?.cancel(); session.close() }
    }

    @ViewBuilder private var tray: some View {
        if session.working {
            ProgressView("Adding to timeline…").frame(minHeight:54)
        } else if session.waiting {
            HStack { ProgressView("Getting file…"); Button("Cancel") { session.stop() } }.frame(minHeight:54)
        } else if let file = session.ready {
            HStack {
                Button { session.discardFile() } label: {
                    Text("Discard").frame(minHeight:44).contentShape(Rectangle())
                }
                Spacer()
                Button { insert(file) } label: {
                    Text("Add to timeline").frame(minHeight:44).contentShape(Rectangle())
                }.buttonStyle(.borderedProminent)
            }.frame(minHeight:54)
        } else {
            HStack(spacing: 10) {
                if session.openPin != nil {
                    Button {
                        editing = false
                        session.addCurrentPin(saveOnly: true, then: insert)
                    } label: {
                        Text(session.currentSaved == nil ? "Save" : "Saved")
                            .font(.subheadline.weight(.semibold))
                            .frame(minWidth: 48, minHeight: 44)
                    }
                    .buttonStyle(.bordered)
                    .disabled(session.currentSaved != nil || session.loading)
                    .accessibilityIdentifier("pin-save-library")
                    Button {
                        editing = false
                        session.addCurrentPin(then: insert)
                    } label: {
                        Label("Add to timeline", systemImage: "plus")
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("pin-add-current")
                    .disabled(session.loading)
                } else if session.onLoginPage {
                    Text("Use Pinterest email and password to stay signed in here. Google stays in Safari.")
                        .font(.footnote).frame(maxWidth: .infinity, alignment: .leading)
                    Button("Safari") { session.showAccount() }.frame(minHeight: 44)
                } else {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(targeted ? "Release to add" : "Open a Pin to add it").font(.subheadline.weight(.semibold))
                        Text("Save to Overlays or add directly at the playhead.")
                            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer()
                    PasteButton(supportedContentTypes:[.gif,.movie,.image]) { items in
                        session.take(items,then:insert)
                    }.labelStyle(.iconOnly).accessibilityLabel("Paste media")
                }
            }
            .padding(8)
            .background(Theme.accent.opacity(targeted ? 0.28 : 0.1),in:RoundedRectangle(cornerRadius:16))
            .overlay { RoundedRectangle(cornerRadius:16).stroke(Theme.accent.opacity(targeted ? 1 : 0.25)).allowsHitTesting(false) }
            .onDrop(of:[UTType.gif, UTType.movie, UTType.image, UTType.url], isTargeted:$targeted) { items in
                session.take(items,then:insert)
                return true
            }
        }
    }
    private var currentPage: URL {
        if let url = session.page.url, PinDestination.site(url) { return url }
        return PinDestination.search(query)
    }
    private func search() {
        editing = false
        session.go(PinDestination.searchOrPin(query))
    }
    private func insert(_ file: URL) {
        let item = session.saved.values.first { $0.url == file }
        guard !session.working, file == session.ready || item != nil else { return }
        session.working = true
        task = Task { @MainActor in
            defer { session.discardFile(); session.working = false }
            do {
                _ = try await state.insertBrowserMedia(file:file,at:time,projectID:composition,rootID:project,libraryTitle:item?.name)
                if item != nil {
                    session.message = "Added to timeline and saved to Overlays"
                    try? await Task.sleep(for: .milliseconds(400))
                }
                dismiss()
            } catch {
                session.message = error.localizedDescription
            }
        }
    }
}
