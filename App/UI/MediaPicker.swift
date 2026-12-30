import SwiftUI
import Photos
import AVFoundation
import UniformTypeIdentifiers

/// Browses albums and favorites after the editor grants Photos access.
/// Choosing from Files does not require Photos authorization.
@MainActor
final class PhotoLibraryModel: ObservableObject {
    enum Source: Hashable { case recents, favorites, videos, photos, album(String) }

    @Published var status: PHAuthorizationStatus = PHPhotoLibrary.authorizationStatus(for: .readWrite)
    @Published var assets: [PHAsset] = []
    @Published var albums: [PHAssetCollection] = []
    @Published var source: Source = .recents
    let images = PHCachingImageManager()

    func start() {
        status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        reload()
    }

    func requestAccess() {
        PHPhotoLibrary.requestAuthorization(for: .readWrite) { s in
            Task { @MainActor in self.status = s; self.reload() }
        }
    }

    var allowed: Bool { status == .authorized || status == .limited }

    func reload() {
        guard allowed else { albums = []; assets = []; return }
        var list: [PHAssetCollection] = []
        PHAssetCollection.fetchAssetCollections(with: .album, subtype: .any, options: nil).enumerateObjects { c, _, _ in
            if PHAsset.fetchAssets(in: c, options: nil).count > 0 { list.append(c) }
        }
        albums = list
        if case .album(let id) = source, !list.contains(where: { $0.localIdentifier == id }) {
            source = .recents
        }
        load(source)
    }

    func load(_ s: Source) {
        source = s
        guard allowed else { return }
        let opts = PHFetchOptions()
        opts.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        let result: PHFetchResult<PHAsset>
        switch s {
        case .recents:
            opts.predicate = NSPredicate(format: "mediaType == %d || mediaType == %d", PHAssetMediaType.image.rawValue, PHAssetMediaType.video.rawValue)
            result = PHAsset.fetchAssets(with: opts)
        case .favorites:
            opts.predicate = NSPredicate(format: "favorite == YES")
            result = PHAsset.fetchAssets(with: opts)
        case .videos: result = PHAsset.fetchAssets(with: .video, options: opts)
        case .photos: result = PHAsset.fetchAssets(with: .image, options: opts)
        case .album(let id):
            guard let c = PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [id], options: nil).firstObject else { assets = []; return }
            result = PHAsset.fetchAssets(in: c, options: opts)
        }
        var out: [PHAsset] = []
        out.reserveCapacity(result.count)
        result.enumerateObjects { a, _, _ in
            if a.mediaType == .image || a.mediaType == .video { out.append(a) }
        }
        assets = out
    }
}

struct MediaPickerView: View {
    @Environment(\.scenePhase) private var scenePhase
    @ObservedObject var state: EditorState
    @Binding var isPresented: Bool
    @StateObject private var lib = PhotoLibraryModel()
    var libraryOnly = false
    var libraryFolder: UUID? = nil
    var insertion: (composition: UUID, time: Double)? = nil

    private enum Input {
        case photo(PHAsset)
        case file(URL)
    }

    @State private var selected: [PHAsset] = []
    @State private var queue = MediaImportQueue<Input>()
    @State private var requestID: PHImageRequestID?
    @State private var exportSession: AVAssetExportSession?
    @State private var copying: Task<Void, Never>?
    @State private var savingToLibrary = false
    @State private var showFiles = false
    @State private var notice: String?
    @State private var firstFailure: String?
    @State private var composition: UUID?

    var body: some View {
        VStack(spacing: 0) {
            header
            if lib.allowed {
                tabs.disabled(queue.busy)
                grid
            } else {
                ScrollView {
                    VStack(spacing: 12) {
                        Image(systemName: "photo.on.rectangle.angled").font(.largeTitle).foregroundStyle(Theme.textDim)
                        if lib.status == .notDetermined {
                            Text("Allow Photos access to browse your albums and favorites, or choose items from Files.")
                                .font(.subheadline).foregroundStyle(Theme.textDim)
                            Button("Allow Photos Access", action: lib.requestAccess).buttonStyle(PrimaryButtonStyle())
                        } else {
                            Text("Choose media from Files or allow access to Photos in Settings.")
                                .font(.subheadline).foregroundStyle(Theme.textDim)
                            Button("Open Settings", action: openSettings).buttonStyle(PrimaryButtonStyle())
                        }
                    }
                    .multilineTextAlignment(.center).padding()
                }.disabled(queue.busy)
            }
            if let notice {
                Text(notice).font(.footnote).foregroundStyle(Theme.warning)
                    .lineLimit(3).padding(.horizontal, 12)
            } else if !libraryOnly, !queue.busy, selected.count > 1 {
                Text("Last selected goes on top.").font(.caption).foregroundStyle(Theme.textDim)
            }
            footer
        }
        .foregroundStyle(Theme.text)
        .onAppear {
            if !libraryOnly {
                state.pause()
                if composition == nil { composition = insertion?.composition ?? state.project.id }
            }
            lib.start()
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                lib.start()
                if !lib.allowed { selected.removeAll() }
            }
        }
        .onChange(of: isPresented) { _, showing in if !showing { cancelImport() } }
        .onDisappear { cancelImport() }
        .accessibilityAction(.escape) { close() }
        .fileImporter(isPresented: $showFiles, allowedContentTypes: [.image, .movie], allowsMultipleSelection: true) { result in
            switch result {
            case .success(let urls): beginImport(urls.map(Input.file))
            case .failure(let error):
                if (error as? CocoaError)?.code != .userCancelled { notice = error.localizedDescription }
            }
        }
    }

    private var header: some View {
        HStack(spacing: 6) {
            VStack(alignment: .leading, spacing: 2) {
                Text(libraryOnly ? "Import to My Library" : "Add Media")
                    .font(.headline).accessibilityAddTraits(.isHeader)
                if let insertion {
                    HStack(spacing: 5) {
                        Text(state.project.name).lineLimit(1).truncationMode(.middle)
                        Text(formatTimecode(insertion.time, fps: state.project.fps)).monospacedDigit().fixedSize()
                    }
                    .font(.caption).foregroundStyle(Theme.textDim)
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("media-insertion")
                }
            }
            Spacer(minLength: 0)
            if lib.status == .limited {
                Button("Access", action: openSettings)
                    .font(.subheadline).foregroundStyle(Theme.accentGlow)
                    .frame(minWidth: 44, minHeight: 44)
                    .accessibilityLabel("Manage limited Photos access")
                    .disabled(queue.busy)
            }
            Button(action: close) {
                Image(systemName: "xmark").frame(width: 44, height: 44).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Close Media Picker")
            .accessibilityHint(queue.busy ? "Stops remaining imports. Completed items are kept." : "")
        }
        .padding(.horizontal, 12).padding(.bottom, 4)
    }

    private var footer: some View {
        HStack(spacing: 12) {
            if queue.busy {
                ProgressView().tint(Theme.playhead).accessibilityHidden(true)
                Text(queue.stopped ? "Finishing save…" : "Importing \(queue.position) of \(queue.total)")
                    .font(.subheadline.weight(.semibold)).monospacedDigit()
                Spacer(minLength: 0)
                Button("Stop") { cancelImport() }
                    .font(.subheadline.bold()).foregroundStyle(Theme.accentGlow)
                    .frame(minWidth: 56, minHeight: 44)
                    .disabled(queue.stopped)
                    .accessibilityHint("Keeps completed imports and stops the rest.")
            } else if selected.isEmpty || !lib.allowed {
                Button { showFiles = true } label: {
                    Label("Choose from Files", systemImage: "folder")
                }.buttonStyle(PrimaryButtonStyle())
            } else {
                Button("Clear") { selected.removeAll(); notice = nil }
                    .font(.subheadline.bold()).foregroundStyle(Theme.accentGlow)
                    .frame(minWidth: 52, minHeight: 44)
                    .accessibilityLabel("Clear selection")
                Button("\(libraryOnly ? "Import" : "Add") (\(selected.count))") {
                    beginImport(selected.map(Input.photo))
                }
                .buttonStyle(PrimaryButtonStyle())
                .accessibilityHint(libraryOnly ? "" : "The last selected item goes on top.")
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 6).background(Theme.panel)
    }

    private func openSettings() {
        if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
    }

    private func close() {
        cancelImport()
        isPresented = false
    }

    private var tabs: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                chip("Recents", .recents, "clock")
                chip("Favorites", .favorites, "heart.fill")
                chip("Videos", .videos, "video.fill")
                chip("Photos", .photos, "photo")
                ForEach(lib.albums, id: \.localIdentifier) { a in
                    chip(a.localizedTitle ?? "Album", .album(a.localIdentifier), "folder.fill")
                }
            }
            .padding(.horizontal, 12)
        }
        .frame(height: 44)
    }

    private func chip(_ title: String, _ s: PhotoLibraryModel.Source, _ icon: String) -> some View {
        Button { lib.load(s) } label: {
            Label(title, systemImage: icon).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                .padding(.horizontal, 11).padding(.vertical, 7)
                .background(Capsule().fill(lib.source == s ? Theme.accent : Theme.raised))
                .foregroundStyle(lib.source == s ? .white : Theme.text)
                .frame(minHeight: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(lib.source == s ? .isSelected : [])
    }

    private var grid: some View {
        let positions = Dictionary(uniqueKeysWithValues: selected.enumerated().map { ($0.element.localIdentifier, $0.offset) })
        return ScrollView {
            if lib.assets.isEmpty {
                VStack(spacing: 4) {
                    Text(lib.source == .favorites ? "No favorites yet. Mark photos or videos as favorites in Photos to see them here."
                         : "No photos or videos here.")
                        .font(.subheadline).foregroundStyle(Theme.textDim)
                    if lib.source != .recents {
                        Button("Show Recents") { lib.load(.recents) }
                            .frame(minHeight: 44).foregroundStyle(Theme.accentGlow)
                    }
                }.multilineTextAlignment(.center).padding(18)
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 3), count: 4), spacing: 3) {
                ForEach(lib.assets, id: \.localIdentifier) { asset in
                    let index = positions[asset.localIdentifier]
                    Button {
                        notice = nil
                        if let i = selected.firstIndex(where: { $0.localIdentifier == asset.localIdentifier }) {
                            selected.remove(at: i)
                        } else { selected.append(asset) }
                    } label: {
                        AssetThumb(asset: asset, manager: lib.images)
                            .overlay(alignment: .topLeading) {
                                if let index {
                                    Text("\(index + 1)").font(.caption.bold()).padding(7)
                                        .background(Circle().fill(Theme.accent)).foregroundStyle(.white)
                                }
                            }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(mediaLabel(asset))
                    .accessibilityValue(index.map { "Selection \($0 + 1) of \(selected.count)" } ?? "")
                    .accessibilityAddTraits(index == nil ? [] : .isSelected)
                }
            }
            .padding(.horizontal, 3)
        }.disabled(queue.busy)
    }

    private func mediaLabel(_ asset: PHAsset) -> String {
        var parts = [asset.mediaType == .video ? "Video, \(Int(asset.duration.rounded())) seconds" : "Photo"]
        if let date = asset.creationDate { parts.append(date.formatted(date: .abbreviated, time: .shortened)) }
        if asset.isFavorite { parts.append("Favorite") }
        return parts.joined(separator: ", ")
    }

    private func beginImport(_ items: [Input]) {
        guard !queue.busy, !items.isEmpty, isPresented else { return }
        notice = nil
        firstFailure = nil
        queue.begin(items)
        nextImport()
    }

    private func nextImport() {
        guard let request = queue.current else {
            if queue.failed > 0 {
                let detail = firstFailure ?? "Check available storage and iCloud downloads, then try again."
                notice = "\(queue.failed) failed. \(detail)"
            } else if !queue.stopped { isPresented = false }
            return
        }
        guard accepts(request.id) else { return }
        switch request.item {
        case .photo(let asset): pick(asset, id: request.id)
        case .file(let url): importFile(url, id: request.id)
        }
    }

    private func accepts(_ id: UUID) -> Bool {
        guard queue.current?.id == id, isPresented else { return false }
        guard libraryOnly || state.project.id == composition else {
            cancelImport()
            notice = "The composition changed. Reopen Media in the destination composition."
            return false
        }
        return true
    }

    private func finish(_ id: UUID, success: Bool, error: Error? = nil) {
        guard let request = queue.current, request.id == id else { return }
        if success, case .photo(let asset) = request.item {
            selected.removeAll { $0.localIdentifier == asset.localIdentifier }
        } else if !success, firstFailure == nil, let error {
            let prefix: String
            if case .file(let url) = request.item { prefix = url.lastPathComponent + " — " }
            else { prefix = "" }
            firstFailure = prefix + error.localizedDescription
        }
        savingToLibrary = false
        copying = nil
        requestID = nil
        exportSession = nil
        queue.finish(id, success: success)
        nextImport()
    }

    private func cancelImport() {
        guard queue.busy else { return }
        queue.stop(finishingWrite: savingToLibrary)
        if let requestID { PHImageManager.default().cancelImageRequest(requestID) }
        requestID = nil
        exportSession?.cancelExport()
        exportSession = nil
        if !savingToLibrary { copying?.cancel(); copying = nil }
        notice = "Import stopped. Completed items are kept."
    }

    private func importFile(_ url: URL, id: UUID, title: String? = nil, temporary: Bool = false) {
        let folder = libraryFolder
        savingToLibrary = libraryOnly
        copying = Task { @MainActor in
            defer { if temporary { try? FileManager.default.removeItem(at: url) } }
            guard accepts(id), !Task.isCancelled else { return }
            do {
                if libraryOnly {
                    try await Task.detached(priority: .utility) {
                        guard UserLibrary.isVideo(url) || UTType(filenameExtension: url.pathExtension)?.conforms(to: .image) == true else {
                            throw UserLibrary.Failure.unreadableMedia
                        }
                        try UserLibrary.save(file: url, name: title, to: folder)
                    }.value
                } else {
                    try await state.addPickedFile(url, title: title, startingAt: insertion?.time)
                }
                finish(id, success: true)
            } catch { finish(id, success: false, error: error) }
        }
    }

    private func pick(_ asset: PHAsset, id: UUID) {
        let resources = PHAssetResource.assetResources(for: asset)
        let title = resources.first.map {
            URL(fileURLWithPath: $0.originalFilename).deletingPathExtension().lastPathComponent
        }
        if asset.mediaType == .video {
            let options = PHVideoRequestOptions()
            options.isNetworkAccessAllowed = true
            options.deliveryMode = .highQualityFormat
            requestID = PHImageManager.default().requestAVAsset(forVideo: asset, options: options) { av, _, _ in
                Task { @MainActor in
                    guard accepts(id) else { return }
                    requestID = nil
                    guard let av else { finish(id, success: false); return }
                    if let url = (av as? AVURLAsset)?.url {
                        importFile(url, id: id, title: title)
                    } else {
                        exportMovie(av, id: id, title: title)
                    }
                }
            }
        } else {
            let options = PHImageRequestOptions()
            let originalGIF = resources.contains { resource in
                resource.type == .photo && (resource.uniformTypeIdentifier == UTType.gif.identifier ||
                    (resource.originalFilename as NSString).pathExtension.lowercased() == "gif")
            }
            // Ask Photos for the original GIF rather than a flattened adjustment preview.
            if originalGIF { options.version = .original }
            options.isNetworkAccessAllowed = true
            options.deliveryMode = .highQualityFormat
            requestID = PHImageManager.default().requestImageDataAndOrientation(for: asset, options: options) { data, uti, _, _ in
                Task { @MainActor in
                    guard accepts(id) else { return }
                    requestID = nil
                    guard let data else { finish(id, success: false); return }
                    let gif = GIFMediaType.looksLikeGIF(data)
                    if originalGIF && !gif {
                        finish(id, success: false, error: CocoaError(.fileReadCorruptFile))
                        return
                    }
                    let ext = gif ? "gif" : (uti.flatMap { UTType($0)?.preferredFilenameExtension } ?? "jpg")
                    let result: (Data, String)
                    if ["heic", "heif"].contains(ext), let jpg = UIImage(data: data)?.jpegData(compressionQuality: 0.95) {
                        result = (jpg, "jpg")
                    } else { result = (data, ext) }
                    if libraryOnly {
                        savingToLibrary = true
                        let destination = libraryFolder
                        do {
                            try await Task.detached(priority: .utility) {
                                try UserLibrary.save(data: result.0, ext: result.1,
                                                     name: title ?? "Imported Image", to: destination)
                            }.value
                            finish(id, success: true)
                        } catch { finish(id, success: false, error: error) }
                    } else {
                        finish(id, success: state.addImage(data: result.0, ext: result.1,
                                                          startingAt: insertion?.time ?? (gif ? state.currentTime : 0)))
                    }
                }
            }
        }
    }

    private func exportMovie(_ asset: AVAsset, id: UUID, title: String?) {
        guard let session = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetHighestQuality) else {
            finish(id, success: false)
            return
        }
        let out = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mov")
        exportSession = session
        session.outputURL = out
        session.outputFileType = .mov
        session.exportAsynchronously {
            Task { @MainActor in
                guard session.status == .completed, accepts(id) else {
                    try? FileManager.default.removeItem(at: out)
                    finish(id, success: false)
                    return
                }
                exportSession = nil
                importFile(out, id: id, title: title, temporary: true)
            }
        }
    }
}

struct AssetThumb: View {
    let asset: PHAsset
    let manager: PHCachingImageManager
    @State private var image: UIImage?
    @State private var request: PHImageRequestID?

    var body: some View {
        Theme.raised
            .aspectRatio(1, contentMode: .fit)
            .overlay { if let image { Image(uiImage: image).resizable().scaledToFill() } }
            .clipped()
            .overlay(alignment: .bottomTrailing) {
                if asset.mediaType == .video {
                    Text(String(format: "%d:%02d", Int(asset.duration) / 60, Int(asset.duration) % 60))
                        .font(.system(size: 10, weight: .bold)).foregroundStyle(.white).padding(4)
                        .shadow(radius: 2)
                }
            }
            .overlay(alignment: .topTrailing) {
                if asset.isFavorite { Image(systemName: "heart.fill").font(.system(size: 9)).foregroundStyle(.white).padding(4).shadow(radius: 2) }
            }
            .contentShape(Rectangle())
            .onAppear {
                guard request == nil else { return }
                let o = PHImageRequestOptions()
                o.deliveryMode = .opportunistic
                o.isNetworkAccessAllowed = true
                request = manager.requestImage(for: asset, targetSize: CGSize(width: 240, height: 240),
                                               contentMode: .aspectFill, options: o) { img, _ in
                    Task { @MainActor in
                        if let img, request != nil { image = img }
                    }
                }
            }
            .onDisappear {
                if let request { manager.cancelImageRequest(request) }
                request = nil
                image = nil
            }
    }
}
