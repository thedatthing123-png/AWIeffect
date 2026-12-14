import SwiftUI
import AVFoundation
import ImageIO
import UniformTypeIdentifiers

struct MyLibrarySection: View {
    @ObservedObject var state: EditorState
    @ObservedObject private var pack = OverlayPackInstall.shared
    @State private var library = UserLibrary.Snapshot()
    @State private var location: UUID?
    @State private var showPhotos = false
    @State private var showFiles = false
    @State private var importing = false
    @State private var adding = false
    @State private var error: String?
    @State private var draft = ""
    @State private var naming: NameAction?
    @State private var moving: UserLibrary.Item?

    private enum NameAction {
        case newFolder, folder(UUID), item(UserLibrary.Item)

        var title: String {
            switch self {
            case .newFolder: return "New Folder"
            case .folder: return "Rename Folder"
            case .item: return "Rename Overlay"
            }
        }
    }

    private var currentFolder: UserLibrary.Folder? { library.folders.first { $0.id == location } }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            toolbar
            if let status = pack.status {
                HStack {
                    ProgressView()
                    Text(status).font(.caption).foregroundStyle(Theme.textDim)
                    Spacer()
                    Button("Cancel") { pack.cancel() }.frame(minHeight: 44)
                }
            } else if library.installedPack == nil, location == nil {
                Button { pack.start() } label: {
                    HStack {
                        Image(systemName: "arrow.down.circle")
                        VStack(alignment: .leading, spacing: 3) {
                            Text("Install Molob Overlay Pack").font(.subheadline.weight(.semibold))
                            Text("181 files · 2.43 GB download").font(.caption).foregroundStyle(Theme.textDim)
                        }
                        Spacer()
                    }
                    .padding(10)
                    .frame(minHeight: 44)
                    .glass(radius: 10)
                }
                .buttonStyle(.plain)
            }
            ForEach(library.folders.filter { $0.parent == location }.sorted {
                $0.name.localizedStandardCompare($1.name) == .orderedAscending
            }) { folder in
                folderRow(folder)
            }
            let items = library.items.filter { location == nil || $0.folder == location }
            if items.isEmpty, !library.folders.contains(where: { $0.parent == location }) {
                Text("Import photos or videos into \(currentFolder?.name ?? "your library").")
                    .font(.caption).foregroundStyle(Theme.textDim).padding(.vertical, 8)
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 106), spacing: 8)], spacing: 10) {
                ForEach(items) { item in
                    tile(item)
                }
            }
        }
        .foregroundStyle(Theme.text)
        .onAppear(perform: reload)
        .onChange(of: pack.finished) { _, complete in
            if complete {
                reload()
                location = library.installedPack
            }
        }
        .onChange(of: pack.error) { _, message in error = message }
        .awiSheet(isPresented: $showPhotos) {
            MediaPickerView(state: state, isPresented: $showPhotos, libraryOnly: true, libraryFolder: location)
                .onDisappear(perform: reload)
        }
        .fileImporter(isPresented: $showFiles, allowedContentTypes: [.image, .movie, .folder], allowsMultipleSelection: true) {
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
                    ForEach(library.folders.sorted { folderPath($0) < folderPath($1) }) { folder in
                        Button(folderPath(folder)) { move(item, to: folder.id) }
                    }
                }
                .navigationTitle("Move Overlay")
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
                Text("All Overlays").font(.subheadline.weight(.semibold))
            }
            Spacer(minLength: 2)
            Button {
                draft = ""
                naming = .newFolder
            } label: {
                Image(systemName: "folder.badge.plus").frame(width: 44, height: 44).contentShape(Rectangle())
            }
            .accessibilityLabel("New Folder")
            Menu {
                Button("Files", systemImage: "folder") { showFiles = true }
                Button("Photos", systemImage: "photo.on.rectangle") { showPhotos = true }
            } label: {
                if importing || adding { ProgressView().frame(width: 44, height: 44) }
                else { Image(systemName: "plus").frame(width: 44, height: 44).contentShape(Rectangle()) }
            }
            .accessibilityLabel("Import to My Library")
            .disabled(importing || adding)
        }
        .buttonStyle(.plain)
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
        Button { add(item, asOverlay: false) } label: {
            VStack(alignment: .leading, spacing: 4) {
                LibraryThumbnail(url: item.url)
                Text(item.name).font(.caption.weight(.medium)).lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .buttonStyle(.plain)
        .disabled(adding)
        .accessibilityLabel("Add \(item.name)")
        .contextMenu {
            Button("Add", systemImage: "square.on.square") { add(item, asOverlay: false) }
            Button("Add as Full-Frame Screen Overlay", systemImage: "sun.haze") { add(item, asOverlay: true) }
            Button("Rename", systemImage: "pencil") { draft = item.name; naming = .item(item) }
            Button("Move to Folder", systemImage: "folder") { moving = item }
            Button(role: .destructive) {
                perform { try UserLibrary.remove(item) }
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
            case .newFolder: location = try UserLibrary.createFolder(name, parent: location).id
            case .folder(let id): try UserLibrary.renameFolder(id, to: name)
            case .item(let item): try UserLibrary.organize(item, name: name, folder: item.folder)
            }
        }
    }

    private func move(_ item: UserLibrary.Item, to folder: UUID?) {
        moving = nil
        perform { try UserLibrary.organize(item, name: item.name, folder: folder) }
    }

    private func add(_ item: UserLibrary.Item, asOverlay: Bool) {
        guard !adding else { return }
        adding = true
        Task {
            defer { adding = false }
            do { try await state.addLibraryMedia(item, asOverlay: asOverlay) }
            catch { self.error = error.localizedDescription }
        }
    }

    private func importFiles(_ urls: [URL]) {
        guard !importing, !urls.isEmpty else { return }
        let destination = location
        importing = true
        Task {
            let failed = await Task.detached(priority: .utility) {
                UserLibrary.importSelection(urls, to: destination)
            }.value
            importing = false
            reload()
            if failed > 0 { error = "\(failed) files or folders couldn’t be imported." }
        }
    }

    private func reload() {
        do { library = try UserLibrary.snapshot() }
        catch { self.error = error.localizedDescription }
    }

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
                let source = url
                let result = await Task.detached(priority: .utility) { Self.thumbnail(source) }.value
                if !Task.isCancelled { preview = result }
            }
    }

    nonisolated private static func thumbnail(_ url: URL) -> UIImage? {
        if UserLibrary.isVideo(url) {
            let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: 220, height: 140)
            return (try? generator.copyCGImage(at: .zero, actualTime: nil)).map { UIImage(cgImage: $0) }
        }
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 220
              ] as CFDictionary) else { return nil }
        return UIImage(cgImage: image)
    }
}

extension EditorState {
    /// File-backed copies let overlays survive library moves and removals.
    func addLibraryMedia(_ item: UserLibrary.Item, asOverlay: Bool) async throws {
        let source = item.url
        let destinationFolder = store.mediaFolder(for: rootProject.id)
        let projectID = project.id
        let time = currentTime
        let name = UUID().uuidString + "." + source.pathExtension
        let destination = destinationFolder.appendingPathComponent(name)
        let media = try await Task.detached(priority: .userInitiated) { () -> (LayerContent, Vec2, Double?) in
            let result: (LayerContent, Vec2, Double?)
            if UserLibrary.isVideo(source) {
                let asset = AVURLAsset(url: source)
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
            do { try FileManager.default.copyItem(at: source, to: destination) }
            catch { try? FileManager.default.removeItem(at: destination); throw error }
            return result
        }.value
        guard project.id == projectID, !Task.isCancelled else {
            try? FileManager.default.removeItem(at: destination)
            return
        }
        mutate("Add \(item.name)") { project in
            let (content, size, duration) = media
            var layer = project.makeLayer(name: item.name, content: content, size: size)
            let sx = Double(project.width) / size.x
            let sy = Double(project.height) / size.y
            let scale = asOverlay ? max(sx, sy) : (duration != nil ? min(sx, sy) : min(sx, sy, 1))
            layer.transform.scale = Animated(Vec2(scale * 100, scale * 100))
            layer.fill = Animated(.white)
            if asOverlay { layer.blendMode = .screen; layer.tag = .amber }
            if let duration {
                layer.inPoint = time
                layer.outPoint = time + duration
                project.duration = max(project.duration, layer.outPoint)
            }
            project.layers.insert(layer, at: 0)
            selectedLayerID = layer.id
        }
        panel = media.2 == nil ? .transform : .clip
        if media.2 != nil { AudioPreview.shared.invalidate() }
    }
}
