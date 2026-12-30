import SwiftUI
import AVFoundation
import ImageIO
import UniformTypeIdentifiers

struct MyLibrarySection: View {
    @ObservedObject var state: EditorState
    @ObservedObject private var pack = OverlayPackInstall.shared
    @State private var library = UserLibrary.Snapshot()
    @State private var listingRevision = 0
    @State private var listingReady = false
    @State private var openInstalledPack = false
    @State private var location: UUID?
    @State private var showPhotos = false
    @State private var showFiles = false
    @State private var confirmDiscard = false
    @State private var importing = false
    @State private var adding = false
    @State private var tray: [UserLibrary.Item] = []
    @State private var conversion: Task<Void, Never>?
    @State private var convertingName: String?
    @State private var error: String?
    @State private var draft = ""
    @State private var naming: NameAction?
    @State private var moving: UserLibrary.Item?
    @StateObject private var audition = SoundAudition()
    @Environment(\.scenePhase) private var scenePhase
    @State private var sounds = false
    @State private var search = ""
    @State private var inMix = false
    @State private var placement: Task<Void, Never>?

    private enum NameAction {
        case newFolder, folder(UUID), item(UserLibrary.Item)

        var title: String {
            switch self {
            case .newFolder: return "New Folder"
            case .folder: return "Rename Folder"
            case .item(let item): return item.sound ? "Rename Sound" : "Rename Overlay"
            }
        }
    }

    private var currentFolder: UserLibrary.Folder? { library.folders.first { $0.id == location } }
    private var folders: [UserLibrary.Folder] { library.folders.filter { ($0.sounds == true) == sounds } }
    @State private var findingOverlay = false
    @FocusState private var searchFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            TSSegmented(options: [(false, "Overlays"), (true, "Sounds")], selection: sounds) { value in
                guard value != sounds else { return }
                audition.stop()
                findingOverlay = false; search = ""; location = nil; sounds = value
            }
            .disabled(importing || adding)
            toolbar
            if findingOverlay && !sounds {
                HStack(spacing: 8) {
                    TextField("Find by name, folder or format", text: $search)
                        .textFieldStyle(.roundedBorder).focused($searchFocused)
                        .autocorrectionDisabled().submitLabel(.search)
                    Button("Done") { findingOverlay = false; search = "" }
                        .frame(minWidth: 44, minHeight: 44)
                }
                .onAppear { searchFocused = true }
            }
            if !sounds && !tray.isEmpty {
                HStack(spacing: 12) {
                    Text("\(tray.count) queued").font(.caption).monospacedDigit()
                    Spacer()
                    Button("Stack") { place(tray, asOverlay: false, sequence: false, fromTray: true) }
                    Button("Sequence") { place(tray, asOverlay: false, sequence: true, fromTray: true) }
                    Button { tray.removeAll() } label: {
                        Image(systemName: "xmark.circle").frame(width: 44, height: 44)
                    }.accessibilityLabel("Clear queued media")
                }.font(.subheadline.weight(.medium)).disabled(adding)
            }
            if let convertingName {
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text("Preparing \(convertingName) for playback…").font(.caption).lineLimit(1)
                    Spacer(minLength: 0)
                    Button("Cancel") { conversion?.cancel() }.frame(minHeight: 44)
                }
            }
            if sounds { soundControls }
            else if let status = pack.status {
                VStack(alignment: .leading, spacing: 2) {
                    Text(status).font(.caption).foregroundStyle(Theme.textDim)
                    ProgressView(value: pack.fraction).accessibilityLabel(status)
                    HStack {
                        Button("Pause") { pack.stop(discard: false) }.frame(minHeight: 44)
                        Spacer()
                        Button("Cancel and Discard", role: .destructive) { confirmDiscard = true }
                            .frame(minHeight: 44)
                    }
                    .font(.subheadline)
                    .disabled(pack.stopping)
                }
            } else if listingReady, library.installedPack == nil, location == nil, !findingOverlay {
                HStack(spacing: 4) {
                    Button { pack.start() } label: {
                        HStack {
                            Image(systemName: pack.savedBytes > 0 ? "play.circle" : "arrow.down.circle")
                            VStack(alignment: .leading, spacing: 3) {
                                Text(pack.savedBytes > 0 ? "Resume Molob Overlay Pack" : "Install Molob Overlay Pack")
                                    .font(.subheadline.weight(.semibold))
                                Text(pack.hasArchive ? "Download complete · Organize 181 files" :
                                       pack.savedBytes > 0 ? "\(pack.savedSize) of 2.43 GB saved" :
                                       "181 files · 2.43 GB download · 5.4 GB free")
                                    .font(.caption).foregroundStyle(Theme.textDim)
                            }
                            Spacer()
                        }
                        .padding(10)
                        .frame(minHeight: 44)
                    }
                    if pack.savedBytes > 0 {
                        Button(role: .destructive) { confirmDiscard = true } label: {
                            Image(systemName: "trash").frame(width: 44, height: 44)
                        }
                        .accessibilityLabel("Discard saved pack download")
                    }
                }
                .glass(radius: 10)
                .buttonStyle(.plain)
            }
            let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
            ForEach(folders.filter { $0.parent == location && query.isEmpty }.sorted {
                $0.name.localizedStandardCompare($1.name) == .orderedAscending
            }) { folder in
                folderRow(folder)
            }
            let items = library.matches(query, folder: location, sounds: sounds)
            if !listingReady {
                ProgressView("Reading library…").frame(maxWidth: .infinity, minHeight: 44)
            } else if items.isEmpty, !folders.contains(where: { $0.parent == location }) || !query.isEmpty {
                Text(sounds ? (search.isEmpty ? "Use + to import audio files or a folder of sounds." : "No sounds match this search.")
                     : (query.isEmpty ? "Import photos or videos into \(currentFolder?.name ?? "your library")." : "No overlays match this search."))
                    .font(.caption).foregroundStyle(Theme.textDim).padding(.vertical, 8)
            }
            if sounds {
                LazyVStack(spacing: 6) {
                    ForEach(items) { item in soundRow(item) }
                }
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 106), spacing: 8)], spacing: 10) {
                    ForEach(items) { item in tile(item) }
                }
            }
        }
        .foregroundStyle(Theme.text)
        .onReceive(NotificationCenter.default.publisher(for: AssistantNativeTools.libraryChanged)) { _ in reload() }
        .task(id: listingRevision) {
            // Directory scans can touch hundreds of files and contend with a
            // concurrent publish. Do not block the editor or install stale lists.
            do {
                let snapshot = try await Self.readLibrary()
                guard !Task.isCancelled else { return }
                library = snapshot
                listingReady = true
                pack.refresh(installed: snapshot.installedPack != nil)
                if openInstalledPack, !sounds, !findingOverlay, location == nil,
                   !showFiles, !showPhotos, !importing, !adding {
                    location = snapshot.installedPack
                }
                openInstalledPack = false
            } catch {
                guard !Task.isCancelled else { return }
                listingReady = true
                self.error = error.localizedDescription
            }
        }
        .alert("Discard pack download?", isPresented: $confirmDiscard) {
            Button("Discard Download", role: .destructive) {
                if pack.status != nil { pack.stop(discard: true) }
                else { pack.discard() }
            }
            Button("Keep", role: .cancel) {}
        } message: {
            Text("The temporary ZIP will be removed. Your library and projects stay intact.")
        }
        .onDisappear { audition.stop(); placement?.cancel(); conversion?.cancel() }
        .onChange(of: location) { _, _ in audition.stop(); search = "" }
        .onChange(of: search) { _, _ in if audition.active != nil { audition.stop() } }
        .onChange(of: state.currentTime) { _, t in if let start = audition.playhead, start != t { audition.stop() } }
        .onChange(of: state.isPlaying) { _, playing in if playing { audition.stop() } }
        .onChange(of: scenePhase) { _, phase in if phase != .active { audition.stop() } }
        .onChange(of: audition.error) { _, message in if let message { error = message } }
        .onChange(of: pack.finished) { _, complete in
            if complete {
                openInstalledPack = true
                reload()
            }
        }
        .onChange(of: pack.error) { _, message in error = message }
        .awiSheet(isPresented: $showPhotos) {
            MediaPickerView(state: state, isPresented: $showPhotos, libraryOnly: true, libraryFolder: location)
                .onDisappear(perform: reload)
        }
        .fileImporter(isPresented: $showFiles, allowedContentTypes: sounds ? [.audio, .folder] : [.image, .movie, .folder], allowsMultipleSelection: true) {
            switch $0 {
            case .success(let urls): importFiles(urls)
            case .failure(let failure): error = failure.localizedDescription
            }
        }
        .alert(naming?.title ?? "Name", isPresented: Binding(get: { naming != nil }, set: { if !$0 { naming = nil } }), presenting: naming) { action in
            TextField("Name", text: $draft)
            Button("Save") { saveName(action) }
            Button("Cancel", role: .cancel) {}
        }
        .sheet(item: $moving) { item in
            NavigationStack {
                List {
                    Button("Unfiled") { move(item, to: nil) }
                    ForEach(folders.sorted { folderPath($0) < folderPath($1) }) { folder in
                        Button(folderPath(folder)) { move(item, to: folder.id) }
                    }
                }
                .navigationTitle(item.sound ? "Move Sound" : "Move Overlay")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { moving = nil } } }
            }
        }
        .alert("My Library", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } }), presenting: error) { _ in
            Button("OK", role: .cancel) {}
        } message: { Text($0) }
    }

    private var toolbar: some View {
        HStack(spacing: 2) {
            if let currentFolder {
                Button { location = currentFolder.parent } label: {
                    Image(systemName: "chevron.left").frame(width: 44, height: 44).contentShape(Rectangle())
                }
                .accessibilityLabel("Parent Folder")
                Text(currentFolder.name).font(.subheadline.weight(.semibold)).lineLimit(1)
            } else {
                Text(sounds ? "All Sounds" : "All Overlays").font(.subheadline.weight(.semibold))
            }
            Spacer(minLength: 2)
            if !sounds {
                Button {
                    findingOverlay.toggle()
                    if !findingOverlay { search = "" }
                } label: {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(findingOverlay ? Theme.accentGlow : Theme.text)
                        .frame(width: 44, height: 44).contentShape(Rectangle())
                }
                .accessibilityLabel(findingOverlay ? "Close Overlay Search" : "Search Overlays")
            }
            Button {
                draft = ""
                naming = .newFolder
            } label: {
                Image(systemName: "folder.badge.plus").frame(width: 44, height: 44).contentShape(Rectangle())
            }
            .accessibilityLabel("New Folder")
            Menu {
                Button(sounds ? "Audio Files or Folders" : "Files", systemImage: "folder") { audition.stop(); showFiles = true }
                if !sounds { Button("Photos", systemImage: "photo.on.rectangle") { showPhotos = true } }
            } label: {
                if importing || adding { ProgressView().frame(width: 44, height: 44) }
                else { Image(systemName: "plus").frame(width: 44, height: 44).contentShape(Rectangle()) }
            }
            .accessibilityLabel("Import to My Library")
            .disabled(importing || adding)
        }
        .buttonStyle(.plain)
    }

    private var soundControls: some View {
        VStack(alignment: .leading, spacing: 6) {
            TextField("Search sounds", text: $search)
                .textFieldStyle(.roundedBorder).autocorrectionDisabled()
            HStack {
                TSSegmented(options: [(false, "Solo"), (true, "In Mix")], selection: inMix) { value in
                    audition.stop(); inMix = value
                }
                Text(formatTimecode(state.currentTime, fps: state.project.fps)).font(.caption.monospacedDigit())
            }
            Text("Preview the cue alone or with the soundtrack at the playhead. Tap + to place it on a new audio layer.")
                .font(.caption).foregroundStyle(Theme.textDim)
            if let layer = state.selectedLayer, layer.isAudioOnly {
                Button {
                    audition.stop()
                    state.panel = .clip
                } label: {
                    Label("Edit \(layer.name)", systemImage: "waveform").font(.subheadline)
                        .lineLimit(1).frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                }.buttonStyle(.plain)
            }
        }
    }

    private func soundRow(_ item: UserLibrary.Item) -> some View {
        let playing = audition.active == item.id
        return HStack(spacing: 0) {
            Button { audition.toggle(item, state: state, inMix: inMix) } label: {
                HStack(spacing: 8) {
                    Image(systemName: playing ? "stop.fill" : "play.fill")
                        .foregroundStyle(playing ? Theme.accentGlow : Theme.text).frame(width: 36)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.name).lineLimit(2).font(.subheadline.weight(.medium))
                        Text(playing ? (audition.loading ? "Preparing…" : "Stop preview") : item.url.pathExtension.uppercased())
                            .font(.caption2).foregroundStyle(Theme.textDim)
                    }
                    Spacer(minLength: 2)
                }.frame(minHeight: 48).contentShape(Rectangle())
            }
            .accessibilityLabel((playing ? "Stop " : "Preview ") + item.name)
            Button { place(item) } label: {
                Image(systemName: "plus").frame(width: 44, height: 44).contentShape(Rectangle())
            }.accessibilityLabel("Place \(item.name) at playhead")
            Menu {
                if let layer = state.selectedLayer, layer.isAudioOnly,
                   let target = MediaReplacement(state, layerID: layer.id) {
                    Button("Replace \(layer.name)", systemImage: "arrow.triangle.2.circlepath") { place(item, replacing: target) }
                }
                Button("Rename", systemImage: "pencil") { audition.stop(); draft = item.name; naming = .item(item) }
                Button("Move to Folder", systemImage: "folder") { audition.stop(); moving = item }
                Button(role: .destructive) {
                    audition.stop()
                    perform { try UserLibrary.remove(item); tray.removeAll { $0.id == item.id } }
                } label: { Label("Remove from Library", systemImage: "trash") }
            } label: {
                Image(systemName: "ellipsis").frame(width: 44, height: 44).contentShape(Rectangle())
            }.accessibilityLabel("Manage \(item.name)")
        }
        .buttonStyle(.plain).disabled(adding).glass(radius: 8)
        .contextMenu {
            Button("Rename", systemImage: "pencil") { audition.stop(); draft = item.name; naming = .item(item) }
            Button("Move to Folder", systemImage: "folder") { audition.stop(); moving = item }
        }
    }

    private func place(_ item: UserLibrary.Item, replacing target: MediaReplacement? = nil) {
        guard !adding else { return }
        audition.stop()
        adding = true
        placement = Task {
            defer { adding = false; placement = nil }
            do { try await state.placeSound(item, replacing: target) }
            catch { if !Task.isCancelled { self.error = error.localizedDescription } }
        }
    }

    private func folderRow(_ folder: UserLibrary.Folder) -> some View {
        HStack(spacing: 0) {
            Button { location = folder.id } label: {
                Label(folder.name, systemImage: "folder")
                    .font(.subheadline).lineLimit(1)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .padding(.leading, 10).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Menu {
                Button("Rename", systemImage: "pencil") { draft = folder.name; naming = .folder(folder.id) }
            } label: {
                Image(systemName: "ellipsis").frame(width: 44, height: 44).contentShape(Rectangle())
            }
            .accessibilityLabel("Manage \(folder.name)")
        }
        .glass(radius: 8)
    }

    private func tile(_ item: UserLibrary.Item) -> some View {
        Button {
            if tray.isEmpty { add(item, asOverlay: false) } else { toggleQueued(item) }
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                LibraryThumbnail(url: item.url)
                    .overlay(alignment: .topTrailing) {
                        if let i = tray.firstIndex(where: { $0.id == item.id }) {
                            Text(String(i + 1)).font(.caption.bold()).foregroundStyle(.white)
                                .frame(width: 26, height: 26).background(Theme.accent, in: Circle()).padding(4)
                        }
                    }
                Text(item.name).font(.caption.weight(.medium)).lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .buttonStyle(.plain)
        .disabled(adding)
        .accessibilityLabel("Add \(item.name)")
        .contextMenu {
            Button("Add", systemImage: "square.on.square") { add(item, asOverlay: false) }
            Button(tray.contains(where: { $0.id == item.id }) ? "Remove from queue" : "Select multiple",
                   systemImage: "square.stack") { toggleQueued(item) }
            Button("Add with green screen key", systemImage: "eyedropper") {
                place([item], asOverlay: false, keyGreen: true)
            }
            Button("Add as Full-Frame Screen Overlay", systemImage: "sun.haze") { add(item, asOverlay: true) }
            Button("Rename", systemImage: "pencil") { draft = item.name; naming = .item(item) }
            Button("Move to Folder", systemImage: "folder") { moving = item }
            Button(role: .destructive) {
                perform { try UserLibrary.remove(item); tray.removeAll { $0.id == item.id } }
            } label: {
                Label("Remove from Library", systemImage: "trash")
            }
        }
    }

    private func folderPath(_ folder: UserLibrary.Folder) -> String {
        var components = [folder.name]
        var next = folder.parent
        var visited: Set<UUID> = [folder.id]
        while let id = next, visited.insert(id).inserted, let parent = library.folders.first(where: { $0.id == id }) {
            components.insert(parent.name, at: 0)
            next = parent.parent
        }
        return components.joined(separator: " / ")
    }

    private func saveName(_ action: NameAction) {
        let name = draft
        perform {
            switch action {
            case .newFolder: location = try UserLibrary.createFolder(name, parent: location, sounds: sounds).id
            case .folder(let id): try UserLibrary.renameFolder(id, to: name)
            case .item(let item): try UserLibrary.rename(item, to: name)
            }
        }
    }

    private func move(_ item: UserLibrary.Item, to folder: UUID?) {
        moving = nil
        perform { try UserLibrary.organize(item, name: item.name, folder: folder) }
    }

    private func toggleQueued(_ item: UserLibrary.Item) {
        if let i = tray.firstIndex(where: { $0.id == item.id }) { tray.remove(at: i) }
        else { tray.append(item) }
    }

    private func add(_ item: UserLibrary.Item, asOverlay: Bool) {
        place([item], asOverlay: asOverlay)
    }

    private func place(_ items: [UserLibrary.Item], asOverlay: Bool, sequence: Bool = false,
                       fromTray: Bool = false, keyGreen: Bool = false) {
        guard !adding, let first = items.first else { return }
        let target = LibraryPlacement(state)
        adding = true
        if items.count > 1 || UserLibrary.needsOverlayConversion(first.url) {
            convertingName = items.count == 1 ? first.name : "\(items.count) clips"
        }
        conversion = Task {
            defer { adding = false; convertingName = nil; conversion = nil }
            do {
                try await state.placeLibraryMedia(items, target: target, asOverlay: asOverlay,
                                                  sequence: sequence, keyGreen: keyGreen)
                if fromTray { tray.removeAll() }
            } catch is CancellationError { }
            catch { self.error = error.localizedDescription }
        }
    }

    private func importFiles(_ urls: [URL]) {
        guard !importing, !urls.isEmpty else { return }
        let destination = location, importingSounds = sounds
        importing = true
        Task {
            let failed = await Task.detached(priority: .utility) {
                UserLibrary.importSelection(urls, to: destination, sounds: importingSounds)
            }.value
            importing = false
            reload()
            if failed > 0 { error = "\(failed) files or folders couldn’t be imported." }
        }
    }

    nonisolated private static func readLibrary() async throws -> UserLibrary.Snapshot {
        try Task.checkCancellation()
        return try UserLibrary.snapshot()
    }

    private func reload() { listingRevision &+= 1 }

    private func perform(_ action: () throws -> Void) {
        do { try action(); reload() }
        catch { self.error = error.localizedDescription }
    }
}

private struct LibraryThumbnail: View {
    let url: URL
    @State private var preview: UIImage?
    private var video: Bool { UserLibrary.isVideo(url) }

    var body: some View {
        RoundedRectangle(cornerRadius: 8).fill(Theme.raised)
            .overlay {
                if let preview {
                    Image(uiImage: preview).resizable().scaledToFill()
                } else {
                    Image(systemName: video ? "film" : "photo").foregroundStyle(Theme.textDim)
                }
            }
            .frame(height: 76)
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .overlay(alignment: .bottomLeading) {
                if video && preview != nil {
                    Image(systemName: "play.fill").font(.system(size: 10))
                        .padding(5).foregroundStyle(.white).background(.black.opacity(0.65), in: Capsule()).padding(4)
                }
            }
            .task(id: url) {
                preview = nil
                let image = await LibraryPosters.shared.poster(url)
                if !Task.isCancelled { preview = image.map { UIImage(cgImage: $0) } }
            }
    }
}

/// Keep no more than two movie generators live during a fast scroll. Cancelled
/// SwiftUI tile tasks waiting for a slot pass it on without opening a decoder.
actor LibraryPosters {
    static let shared = LibraryPosters()
    private var cache = FrameBudgetCache<URL, CGImage>(bytes: 6 << 20, entries: 64)
    private var running = 0
    private var waiting: [CheckedContinuation<Void, Never>] = []

    func poster(_ url: URL) async -> CGImage? {
        if Task.isCancelled { return nil }
        if let image = cache.lookup(url) { return image }
        if running < 2 {
            running += 1
        } else {
            await withCheckedContinuation { waiting.append($0) }
        }
        defer {
            if waiting.isEmpty { running -= 1 }
            else { waiting.removeFirst().resume() }
        }
        if Task.isCancelled { return nil }
        if let image = cache.lookup(url) { return image }
        guard let image = await Self.decode(url), !Task.isCancelled else { return nil }
        cache.store(image, key: url, cost: image.bytesPerRow * image.height)
        return image
    }

    private static func decode(_ url: URL) async -> CGImage? {
        if UserLibrary.needsOverlayConversion(url) { return LegacyOverlay.poster(url) }
        if UserLibrary.isVideo(url) {
            let asset = AVURLAsset(url: url)
            guard let track = try? await asset.loadTracks(withMediaType: .video).first,
                  let range = try? await track.load(.timeRange), !Task.isCancelled else { return nil }
            let generator = AVAssetImageGenerator(asset: asset)
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: 220, height: 140)
            let offset = min(0.35, range.duration.seconds * 0.2)
            let time = offset.isFinite && offset > 0
                ? CMTimeAdd(range.start, CMTime(seconds: offset, preferredTimescale: 600)) : range.start
            return await withTaskCancellationHandler {
                if Task.isCancelled { return nil }
                if let frame = try? await generator.image(at: time) { return frame.image }
                guard !Task.isCancelled, time != range.start else { return nil }
                return try? await generator.image(at: range.start).image
            } onCancel: { generator.cancelAllCGImageGeneration() }
        }
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 220
              ] as CFDictionary) else { return nil }
        return image
    }
}

extension EditorState {
    func addLibraryMedia(_ item: UserLibrary.Item, asOverlay: Bool) async throws {
        try await placeLibraryMedia([item], target: LibraryPlacement(self), asOverlay: asOverlay)
    }

    /// Prepare independent project copies off the UI thread. Publish all in one undo step.
    func placeLibraryMedia(_ items: [UserLibrary.Item], target: LibraryPlacement,
                           asOverlay: Bool, sequence: Bool = false, keyGreen: Bool = false) async throws {
        guard !items.isEmpty else { return }
        var staged: [StagedOverlay] = []
        var committed = false
        defer {
            if !committed { for file in staged { try? FileManager.default.removeItem(at: file.url) } }
        }
        for item in items {
            try Task.checkCancellation()
            guard target.matches(self) else { throw LibraryPlacement.Changed() }
            let prepared = try await stageOverlay(item, folder: store.mediaFolder(for: target.root))
            staged.append(prepared)
        }
        try Task.checkCancellation()
        guard target.matches(self) else { throw LibraryPlacement.Changed() }
        var last: UUID?
        mutate(items.count == 1 ? "Add \(items[0].name)" : (sequence ? "Sequence clips" : "Stack clips")) { project in
            var cursor = target.time
            for file in staged {
                let layer = file.layer(in: &project, at: cursor, screen: asOverlay, green: keyGreen, sequence: sequence)
                if sequence { cursor = layer.outPoint }
                project.duration = max(project.duration, layer.outPoint)
                project.layers.insert(layer, at: 0)
                last = layer.id
            }
        }
        guard let last else { throw CancellationError() }
        committed = true
        selectedLayerID = last
        let opensClip = staged.last?.duration != nil || selectedLayer?.isGIFImage == true
        panel = keyGreen ? .effects : (opensClip ? .clip : .transform)
        if staged.contains(where: { $0.duration != nil }) { AudioPreview.shared.invalidate() }
    }

    private func stageOverlay(_ item: UserLibrary.Item, folder destinationFolder: URL) async throws -> StagedOverlay {
        let source = item.url
        let legacy = UserLibrary.needsOverlayConversion(source)
        let name = UUID().uuidString + "." + (legacy ? "mp4" : source.pathExtension)
        let destination = destinationFolder.appendingPathComponent(name)
        let preparation = Task.detached(priority: .userInitiated) { () -> (LayerContent, Vec2, Double?) in
            var converted = false
            var complete = false
            defer {
                if converted && !complete { try? FileManager.default.removeItem(at: destination) }
            }
            if legacy {
                try FileManager.default.createDirectory(at: destinationFolder, withIntermediateDirectories: true)
                try await LegacyOverlay.convert(source, to: destination)
                converted = true
            }
            try Task.checkCancellation()
            let result: (LayerContent, Vec2, Double?)
            if UserLibrary.isVideo(source) {
                let asset = AVURLAsset(url: legacy ? destination : source)
                guard let track = try await asset.loadTracks(withMediaType: .video).first else {
                    throw UserLibrary.Failure.unreadableMedia
                }
                let (native, transform) = try await track.load(.naturalSize, .preferredTransform)
                let size = native.applying(transform)
                let seconds = try await asset.load(.duration).seconds
                let audioTracks = try await asset.loadTracks(withMediaType: .audio)
                let hasAudio = !audioTracks.isEmpty
                guard size.width.isFinite, size.height.isFinite, abs(size.width) >= 1, abs(size.height) >= 1,
                      seconds.isFinite, seconds > 0 else { throw UserLibrary.Failure.unreadableMedia }
                result = (.video(fileName: name, pixelWidth: Int(abs(size.width)), pixelHeight: Int(abs(size.height)),
                                 hasAudio: hasAudio), Vec2(Double(abs(size.width)), Double(abs(size.height))), seconds)
            } else {
                guard let image = CGImageSourceCreateWithURL(source as CFURL, nil),
                      let properties = CGImageSourceCopyPropertiesAtIndex(image, 0, nil) as? [CFString: Any],
                      let width = properties[kCGImagePropertyPixelWidth] as? Int,
                      let height = properties[kCGImagePropertyPixelHeight] as? Int,
                      width > 0, height > 0 else { throw UserLibrary.Failure.unreadableMedia }
                result = (.image(fileName: name, pixelWidth: width, pixelHeight: height),
                          Vec2(Double(width), Double(height)), nil)
            }
            try FileManager.default.createDirectory(at: destinationFolder, withIntermediateDirectories: true)
            if !converted {
                do { try FileManager.default.copyItem(at: source, to: destination) }
                catch { try? FileManager.default.removeItem(at: destination); throw error }
            }
            complete = true
            return result
        }
        let media = try await withTaskCancellationHandler {
            try await preparation.value
        } onCancel: { preparation.cancel() }
        return StagedOverlay(url: destination, name: item.name, content: media.0, size: media.1, duration: media.2)
    }
}

struct LibraryPlacement {
    let root: UUID
    let project: UUID
    let path: [UUID?]
    let time: Double
    struct Changed: LocalizedError {
        var errorDescription: String? { "The destination changed. Your originals are still in the library. Return to the shot and try again." }
    }
    @MainActor init(_ state: EditorState) {
        root = state.compStack.first?.project.id ?? state.project.id
        project = state.project.id
        path = state.compStack.map(\.groupID)
        time = state.project.insertionTime(state.currentTime)
    }
    @MainActor func matches(_ state: EditorState) -> Bool {
        state.project.id == project && (state.compStack.first?.project.id ?? state.project.id) == root &&
            path == state.compStack.map(\.groupID)
    }
}

struct StagedOverlay {
    let url: URL
    let name: String
    let content: LayerContent
    let size: Vec2
    let duration: Double?

    func layer(in project: inout Project, at time: Double, screen: Bool, green: Bool, sequence: Bool) -> Layer {
        var l = project.makeLayer(name: name, content: content, size: size)
        let sx = Double(project.width) / max(1, size.x)
        let sy = Double(project.height) / max(1, size.y)
        let scale = screen ? max(sx, sy) : (duration != nil ? min(sx, sy) : min(sx, sy, 1))
        l.transform.scale = Animated(Vec2(scale * 100, scale * 100))
        l.fill = Animated(.white)
        if green {
            var effect = EffectRegistry.advancedChromaKey11.makeInstance()
            effect.params["key"] = .color(Animated(RGBA(0, 1, 0)))
            l.effects.append(effect)
        } else if screen {
            l.blendMode = .screen
            l.tag = .amber
        }
        l.inPoint = time
        let stillEnd = sequence ? time + 2 : max(project.duration, time + project.frameDuration)
        l.outPoint = duration.map { time + $0 } ?? stillEnd
        return l
    }
}
