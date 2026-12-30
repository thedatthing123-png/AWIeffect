import SwiftUI
import Photos
import AVFoundation
import AVKit
import UniformTypeIdentifiers

/// After export: the finished video plays first (like Alight Motion's showcase), then save, share or go back to editing.
struct ExportPreview: View {
    let url: URL
    let onSave: () -> Void
    let onClose: () -> Void
    let message: String?
    var saving = false
    @State private var player: AVPlayer?
    @State private var looper: AVPlayerLooper?

    var body: some View {
        VStack(spacing: 14) {
            HStack {
                Button { onClose() } label: { Label("Keep Editing", systemImage: "chevron.left").font(.system(size: 15, weight: .semibold)) }
                Spacer()
            }
            .foregroundStyle(Theme.text).padding(.horizontal, 16).padding(.top, 8)
            if PhotoLibrarySaver.resourceType(for: url) == .photo, let data = try? Data(contentsOf: url), let img = UIImage(data: data) {
                Image(uiImage: img).resizable().scaledToFit().frame(maxHeight: .infinity)
            } else {
                VideoPlayer(player: player).frame(maxHeight: .infinity)
            }
            if let message { Text(message).font(.footnote).foregroundStyle(Theme.textDim) }
            HStack(spacing: 10) {
                if PhotoLibrarySaver.resourceType(for: url) != nil {
                    Button { onSave() } label: { Label("Save to Photos", systemImage: "photo.on.rectangle").frame(maxWidth: .infinity) }
                        .buttonStyle(PrimaryButtonStyle()).disabled(saving)
                }
                ShareLink(item: url) { Label("Share", systemImage: "square.and.arrow.up").frame(maxWidth: .infinity) }
                    .frame(maxWidth: .infinity).padding(.vertical, 12).glass(radius: 12).foregroundStyle(Theme.text)
            }
            .padding(.horizontal, 16).padding(.bottom, 12)
        }
        .background(Theme.background.ignoresSafeArea())
        .onAppear {
            let isAudio = UTType(filenameExtension: url.pathExtension.lowercased())?.conforms(to: .audio) == true
            guard PhotoLibrarySaver.resourceType(for: url) == .video || isAudio else { return }
            let item = AVPlayerItem(url: url)
            let q = AVQueuePlayer()
            looper = AVPlayerLooper(player: q, templateItem: item)
            player = q
            q.play()
        }
        .onDisappear { player?.pause() }
    }
}

struct ExportSheet: View {
    @ObservedObject var state: EditorState
    @State private var settings = ExportSettings()
    @State private var progress: Double = 0
    @State private var exporting = false
    @State private var cancelling = false
    @State private var saving = false
    @State private var exporter: Exporter?
    @State private var resultURL: URL?
    @State private var message: String?
    @State private var rangeMode = "All"
    @State private var preset: String?
    @State private var stillBusy = false
    @State private var crop: FrameCrop = .original
    @State private var cropAlignment = 0.5
    @State private var framePreview: UIImage?
    @State private var frameFormat: FrameFormat = .pngAlpha
    @State private var outputName = ""
    @State private var lastRecipe: ExportRecipe?
    @State private var showPreview = false
    @Environment(\.dismiss) private var dismissSheet

    private static let videoFormats: [ExportFormat] = [.mp4, .transparent, .prores422, .prores4444, .gif, .pngSequence]
    private static let audioFormats: [ExportFormat] = [.audioM4A, .audioWAV]

    var body: some View {
        NavigationStack {
          VStack(spacing: 0) {
            outputSummary
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    let root = state.rootProject
                    versionSection
                    section("Presets") {
                        chips(ExportPreset.all, selected: ExportPreset.all.first { $0.name == preset }, title: { $0.name }) { p in
                            settings = p.apply(to: settings, project: root); preset = p.name
                        }
                        if let p = ExportPreset.all.first(where: { $0.name == preset }), p.aspectMismatch(root) {
                            Text("This project isn't \(p.vertical ? "9:16 vertical" : "landscape"). The preset keeps your frame; the platform may add bars or crop.")
                                .font(.caption).foregroundStyle(Theme.warning)
                        }
                    }
                    section("Format") {
                        chips(Self.videoFormats, selected: settings.format, title: { $0.rawValue }) { settings.format = $0; preset = nil }
                        chips(Self.audioFormats, selected: settings.format, title: { $0.rawValue }) { settings.format = $0; preset = nil }
                        if settings.format == .mp4 {
                            Picker("Codec", selection: $settings.codec) {
                                ForEach(VideoCodec.allCases) { Text($0.rawValue).tag($0) }
                            }.pickerStyle(.segmented).frame(minHeight: 44)
                        }
                        Label(settings.format.codecName(settings.codec), systemImage: "cpu")
                            .font(.caption).foregroundStyle(Theme.textDim)
                        deliveryInfo
                        if settings.format.keepsAlpha {
                            Text("Empty background stays transparent. Add a background layer for an opaque frame.").font(.caption).foregroundStyle(Theme.textDim)
                        }
                        if settings.format == .gif {
                            Text("GIF is limited to \(Int(Exporter.gifMaxDimension)) px on the long side and \(Int(Exporter.gifMaxFPS)) fps, with no sound.")
                                .font(.caption).foregroundStyle(Theme.warning)
                        }
                    }
                    if !settings.format.isAudioOnly {
                        section("Resolution") {
                            let shortSide = Double(min(root.width, root.height))
                            chips([480.0, 720, 1080, 1440, 2160], selected: (shortSide * settings.scale).rounded(),
                                  title: { [480: "480p", 720: "720p", 1080: "1080p", 1440: "2K", 2160: "4K"][$0] ?? "" }) { v in
                                settings.scale = v / shortSide; preset = nil
                            }
                            HStack(spacing: 8) {
                                Text("Custom").font(.system(size: 13)).foregroundStyle(Theme.text).frame(width: 64, alignment: .leading)
                                ValueScrubber(value: (shortSide * settings.scale).rounded(), range: 64...4320, step: 2, unit: " px", onChange: { v in
                                    settings.scale = min(4, max(0.05, v / shortSide)); preset = nil
                                })
                            }.frame(minHeight: 44)
                        }
                        section("Frame Rate") {
                            chips([0.0, 24, 25, 30, 50, 60], selected: settings.fps ?? 0, title: { $0 == 0 ? "Project" : "\(Int($0))" }) { v in
                                settings.fps = v == 0 ? nil : v; preset = nil
                            }
                        }
                    }
                    section("Range") {
                        chips(rangeChoices, selected: rangeMode, title: { $0 }) { pickRange($0) }
                        if rangeMode == "Custom" {
                            let dur = root.duration
                            HStack {
                                Text("In").font(.system(size: 13)).foregroundStyle(Theme.text).frame(width: 64, alignment: .leading)
                                ValueScrubber(value: settings.start, range: 0...max(0.01, dur), step: root.frameDuration, unit: "s", onChange: { v in
                                    settings.start = max(0, min(v, (settings.end ?? dur) - root.frameDuration))
                                })
                            }.frame(minHeight: 44)
                            HStack {
                                Text("Out").font(.system(size: 13)).foregroundStyle(Theme.text).frame(width: 64, alignment: .leading)
                                ValueScrubber(value: settings.end ?? dur, range: 0...max(0.01, dur), step: root.frameDuration, unit: "s", onChange: { v in
                                    settings.end = min(dur, max(settings.start + root.frameDuration, v))
                                })
                            }.frame(minHeight: 44)
                            HStack(spacing: 8) {
                                Button("In at Playhead") { settings.start = max(0, min(state.rootTime(state.currentTime), (settings.end ?? dur) - root.frameDuration)) }
                                    .frame(maxWidth: .infinity, minHeight: 44).glass(radius: 12)
                                Button("Out at Playhead") { settings.end = min(dur, max(settings.start + root.frameDuration, state.rootTime(state.currentTime))) }
                                    .frame(maxWidth: .infinity, minHeight: 44).glass(radius: 12)
                            }
                            .foregroundStyle(Theme.text)
                        }
                        Text(String(format: "%.2fs → %.2fs", settings.start, settings.end ?? root.duration))
                            .font(.caption.monospaced()).foregroundStyle(Theme.textDim)
                    }
                    if settings.format.usesBitrate {
                        // The one quality control: drag or tap to type the Mbps (for 1080p30; scaled to your size and rate).
                        section("Quality · \(qualityName)") {
                            ValueScrubber(value: settings.bitrateMbps, range: 4...120, step: 1, unit: " Mbps", onChange: { settings.bitrateMbps = $0; preset = nil })
                                .frame(minHeight: 44)
                        }
                    }

                    section("Current Frame") {
                        chips(FrameFormat.allCases, selected: frameFormat, title: { $0.rawValue }) { format in
                            frameFormat = format
                            if framePreview != nil { prepareStill(preview: true) }
                        }
                        .disabled(stillBusy || exporting)
                        chips(FrameCrop.allCases, selected: crop, title: { $0.rawValue }) { chosen in
                            crop = chosen
                            cropAlignment = 0.5
                            if framePreview == nil { prepareStill(preview: true) }
                        }
                        .disabled(stillBusy || exporting)
                        if let size = Exporter.stillSize(root, scale: settings.scale) {
                            let area = crop.rect(width: size.width, height: size.height, alignment: cropAlignment)
                            Text("\(Int(area.width)) × \(Int(area.height)) px")
                                .font(.caption.monospacedDigit()).foregroundStyle(Theme.textDim)
                        } else {
                            Text(Exporter.stillSizeError).font(.caption).foregroundStyle(Theme.warning)
                        }
                        if let source = framePreview?.cgImage {
                            StillCropPreview(source: source, crop: crop, transparent: frameFormat == .pngAlpha, alignment: $cropAlignment)
                        } else if !stillBusy {
                            Button("Preview Frame") { prepareStill(preview: true) }
                                .frame(minHeight: 44)
                        }
                        if stillBusy { ProgressView("Rendering frame") }
                        Button("Save Current Frame as \(frameFormat == .jpg ? "JPG" : "PNG")") { prepareStill(preview: false) }
                            .frame(maxWidth: .infinity, minHeight: 44).glass(radius: 12)
                            .foregroundStyle(Theme.text)
                            .disabled(stillBusy || exporting || Exporter.stillSize(root, scale: settings.scale) == nil)
                    }
                    if let resultURL {
                        HStack(spacing: 10) {
                            if PhotoLibrarySaver.resourceType(for: resultURL) != nil {
                                Button { saveToPhotos(resultURL) } label: { Label(saving ? "Saving…" : "Save to Photos", systemImage: "photo.on.rectangle") }
                                    .disabled(saving)
                                    .frame(maxWidth: .infinity, minHeight: 44).glass(radius: 12)
                            }
                            ShareLink(item: resultURL) { Label("Share / Save to Files", systemImage: "square.and.arrow.up") }
                                .frame(maxWidth: .infinity, minHeight: 44).glass(radius: 12)
                        }
                        .foregroundStyle(Theme.text)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
            }
            .disabled(exporting || stillBusy)
            exportControls.disabled(stillBusy)
          }
            .background(Theme.shell)
            .fullScreenCover(isPresented: $showPreview) {
                if let resultURL {
                    ExportPreview(url: resultURL, onSave: { saveToPhotos(resultURL) },
                                  onClose: { showPreview = false; DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { dismissSheet() } },
                                  message: message, saving: saving)
                }
            }
            .navigationTitle("Export & Share")
            .toolbarBackground(Theme.background, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .navigationBarTitleDisplayMode(.inline)
        }
        .interactiveDismissDisabled(exporting || stillBusy)
        .onAppear { lastRecipe = ExportRecipe.load(state.rootProject.id) }
    }

    private var versionSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            TextField("Export name · \(state.rootProject.name)", text: $outputName)
                .padding(.horizontal, 12).frame(minHeight: 44)
                .background(RoundedRectangle(cornerRadius: 10).fill(Theme.surface))
            if let saved = lastRecipe, let restored = saved.adjusted(for: state.rootProject) {
                Button {
                    settings = restored
                    outputName = saved.name
                    preset = nil
                    rangeMode = settings.start == 0 && settings.end == nil ? "All" : "Custom"
                } label: {
                    Label(saved.pending ? "Restore interrupted export settings" : "Reuse last export settings",
                          systemImage: "clock.arrow.circlepath")
                        .font(.subheadline).frame(minHeight: 44)
                }
            }
        }
    }

    private var deliveryInfo: some View {
        let root = state.rootProject
        let scratch = Exporter.estimatedAudioScratch(root, format: settings.format)
        let fps = settings.format == .gif ? Exporter.gifOutput(root, settings: settings).fps : (settings.fps ?? root.fps)
        let count = settings.frameCount(duration: root.duration, fps: fps)
        return VStack(alignment: .leading, spacing: 4) {
            if !settings.format.isAudioOnly {
                let profile = settings.format == .pngSequence || settings.format == .gif ? "Image sequence" : "SDR · Rec. 709"
                Text("\(count) frames · \(profile)")
                if settings.format == .pngSequence,
                   count > Int(UInt16.max) || Exporter.estimatedBytes(root, settings: settings) > Double(UInt32.max) {
                    Text("This range may exceed ZIP limits. Choose a shorter range or smaller frames.").foregroundStyle(Theme.warning)
                }
            }
            if scratch > 0 {
                Text(String(format: "Allow about %.1f MB extra for audio processing. Nested audio may require more.", scratch / 1e6))
            }
        }
        .font(.caption).foregroundStyle(Theme.textDim)
    }

    private var outputSummary: some View {
        let project = state.rootProject
        let (width, height) = outputDims(project)
        let fps = settings.format == .gif ? Exporter.gifOutput(project, settings: settings).fps : (settings.fps ?? project.fps)
        return HStack(spacing: 6) {
            stat("Output", settings.format.isAudioOnly ? "Sound only" : "\(width)×\(height)")
            if !settings.format.isAudioOnly { stat("Frame rate", String(format: "%.5g fps", fps)) }
            stat("Est. size", estimatedSize)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(Theme.surface)
    }

    private var exportControls: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let message {
                Text(message).font(.footnote).foregroundStyle(Theme.textDim)
            }
            if exporting {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 6) {
                        if progress == 0 || cancelling { ProgressView().tint(Theme.playhead) }
                        else { ProgressView(value: progress).tint(Theme.playhead) }
                        Text(exportStatus).font(.caption).foregroundStyle(Theme.textDim)
                    }
                    Button("Cancel", role: .destructive) {
                        cancelling = true
                        exporter?.cancel()
                    }
                        .frame(minHeight: 44)
                        .disabled(cancelling)
                }
            } else {
                Button("Export \(settings.format.rawValue)") { start() }.buttonStyle(PrimaryButtonStyle())
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 7)
        .background(Theme.panel)
        .overlay(alignment: .top) { Divider().overlay(Theme.stroke) }
    }

    private var exportStatus: String {
        if cancelling { return "Cancelling export…" }
        if progress == 0 { return "Preparing media and rendering the first frame…" }
        if [.mp4, .transparent, .prores422, .prores4444].contains(settings.format), progress >= 0.9 {
            return "Finalizing video and audio…"
        }
        return "Rendering \(Int(progress * 100))%"
    }

    private var qualityName: String {
        switch settings.bitrateMbps {
        case ..<12: return "Low"
        case ..<30: return "Good"
        case ..<60: return "High"
        default: return "Max"
        }
    }

    private var selectionRange: Range<Double>? {
        guard let layer = state.selectedLayer else { return nil }
        return ExportSettings.clippedRange(state.rootTime(layer.inPoint), state.rootTime(layer.outPoint),
                                           duration: state.rootProject.duration)
    }

    private var rangeChoices: [String] {
        var modes = ["All", "From Playhead"]
        if workArea != nil { modes.append("Work Area") }
        if selectionRange != nil { modes.append("Selected Layer") }
        modes.append("Custom")
        return modes
    }

    private var workArea: Range<Double>? {
        guard state.previewArea.first != nil || state.previewArea.last != nil else { return nil }
        let frames = state.previewFrames
        let fps = state.project.fps
        return ExportSettings.clippedRange(state.rootTime(Double(frames.lowerBound) / fps),
                                           state.rootTime(Double(frames.upperBound) / fps),
                                           duration: state.rootProject.duration)
    }

    private func pickRange(_ m: String) {
        let root = state.rootProject
        switch m {
        case "From Playhead":
            settings.start = max(0, min(state.rootTime(state.currentTime), root.duration - root.frameDuration))
            settings.end = nil
        case "Selected Layer", "Work Area":
            guard let range = (m == "Work Area" ? workArea : selectionRange) else { return }
            settings.start = range.lowerBound
            settings.end = range.upperBound
        case "Custom": settings.end = settings.end ?? root.duration
        default: settings.start = 0; settings.end = nil
        }
        rangeMode = m
    }

    private func outputDims(_ root: Project) -> (Int, Int) {
        if settings.format == .pngSequence, let size = Exporter.stillSize(root, scale: settings.scale) {
            return (size.width, size.height)
        }
        if settings.format == .gif { let g = Exporter.gifOutput(root, settings: settings); return (g.width, g.height) }
        return Exporter.outputSize(root, scale: settings.scale)
    }

    private var estimatedSize: String {
        let mb = Exporter.estimatedBytes(state.rootProject, settings: settings) / 1_000_000
        return mb < 1 ? "<1 MB" : mb >= 1000 ? String(format: "~%.1f GB", mb / 1000) : "~\(Int(mb.rounded())) MB"
    }

    private func chips<T: Hashable>(_ items: [T], selected: T?, title: @escaping (T) -> String, pick: @escaping (T) -> Void) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(items, id: \.self) { it in
                    Button { pick(it) } label: {
                        Text(title(it)).font(.system(size: 13, weight: .semibold))
                            .padding(.horizontal, 14).frame(minHeight: 44)
                            .background(Capsule().fill(it == selected ? Theme.accent : Theme.raised))
                            .foregroundStyle(it == selected ? Color.white : Theme.text)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private func stat(_ t: String, _ v: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(t).font(.caption2).foregroundStyle(Theme.textDim)
            Text(v).font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.text)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func section<C: View>(_ title: String, @ViewBuilder _ c: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.textDim)
            c()
        }
    }

    private func start() {
        state.pause()
        let ex = Exporter()
        exporter = ex
        exporting = true
        cancelling = false
        progress = 0
        message = nil
        resultURL = nil
        let project = namedSnapshot()
        let pid = project.id
        let store = state.store
        let s = settings
        let recipe = ExportRecipe(settings: s, name: outputName, pending: true)
        recipe.save(pid)
        let wasIdleDisabled = UIApplication.shared.isIdleTimerDisabled
        UIApplication.shared.isIdleTimerDisabled = true
        Task.detached {
            do {
                var lastUpdate = -Double.infinity
                let url = try await ex.export(project: project, settings: s, mediaURL: { store.mediaURL($0, projectID: pid) }) { p in
                    // The renderer delivers progress serially. Avoid flooding SwiftUI
                    // with updates during fast renders and ignore late tasks after a retry.
                    let now = ProcessInfo.processInfo.systemUptime
                    guard p >= 1 || now - lastUpdate >= 0.1 else { return }
                    lastUpdate = now
                    Task { @MainActor in
                        guard exporter === ex, p > progress else { return }
                        progress = p
                    }
                }
                await MainActor.run {
                    let finished = ExportRecipe(settings: s, name: recipe.name, pending: false)
                    finished.save(pid)
                    lastRecipe = finished
                    resultURL = url
                    message = "Export finished."
                    showPreview = PhotoLibrarySaver.resourceType(for: url) != nil || s.format.isAudioOnly
                    exporting = false
                    exporter = nil
                    UIApplication.shared.isIdleTimerDisabled = wasIdleDisabled
                    UINotificationFeedbackGenerator().notificationOccurred(.success)
                }
            } catch {
                await MainActor.run {
                    let stopped = ExportRecipe(settings: s, name: recipe.name, pending: !cancelling)
                    stopped.save(pid)
                    lastRecipe = stopped
                    message = error.localizedDescription
                    exporting = false
                    exporter = nil
                    UIApplication.shared.isIdleTimerDisabled = wasIdleDisabled
                }
            }
        }
    }

    private func namedSnapshot() -> Project {
        var copy = state.rootProject
        let name = outputName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !name.isEmpty { copy.name = Exporter.fileStem(name) }
        return copy
    }

    private func saveToPhotos(_ url: URL) {
        guard !saving else { return }
        saving = true
        message = "Saving to Photos…"
        Task { @MainActor in
            defer { saving = false }
            do {
                try await PhotoLibrarySaver.save(url)
                message = "Saved to Photos."
            } catch { message = error.localizedDescription }
        }
    }

    private func prepareStill(preview: Bool) {
        guard !stillBusy, !exporting else { return }
        var root = namedSnapshot()
        let media = state.store.mediaFolder(for: root.id)
        let t = state.rootTime(state.currentTime)
        let format = frameFormat, framing = crop, offset = cropAlignment, scale = settings.scale
        root.background.a = format == .pngAlpha ? 0 : 1
        let snapshot = root
        stillBusy = true
        if preview { framePreview = nil }
        else { resultURL = nil }
        message = nil
        Task { @MainActor in
            defer { stillBusy = false }
            do {
                if preview {
                    framePreview = await Task.detached(priority: .userInitiated) {
                        autoreleasepool {
                            Renderer.shared?.renderInspectorImage(project: snapshot, time: t, maxDimension: 720,
                                                         mediaURL: { media.appendingPathComponent($0) })
                        }
                    }.value
                    if framePreview == nil { message = "Couldn't preview this frame." }
                } else {
                    resultURL = try await Task.detached(priority: .userInitiated) {
                        try autoreleasepool {
                            try Exporter.renderFrame(project: snapshot, time: t, scale: scale, format: format,
                                crop: framing, alignment: offset, mediaURL: { media.appendingPathComponent($0) })
                        }
                    }.value
                    message = "Frame ready."
                }
            } catch { message = error.localizedDescription }
        }
    }
}

private struct StillCropPreview: View {
    let source: CGImage
    let crop: FrameCrop
    let transparent: Bool
    @Binding var alignment: Double
    @State private var guides = false

    var body: some View {
        let rect = crop.rect(width: source.width, height: source.height, alignment: alignment)
        let horizontal = rect.width < CGFloat(source.width)
        VStack(spacing: 6) {
            if let image = source.cropping(to: rect) {
                Image(decorative: image, scale: 1)
                    .resizable().scaledToFit()
                    .background { if transparent { CheckerBoard() } else { Theme.background } }
                    .overlay {
                        if guides {
                            Canvas { ctx, size in
                                var grid = Path()
                                for f: CGFloat in [1.0 / 3, 2.0 / 3] {
                                    grid.move(to: CGPoint(x: f * size.width, y: 0))
                                    grid.addLine(to: CGPoint(x: f * size.width, y: size.height))
                                    grid.move(to: CGPoint(x: 0, y: f * size.height))
                                    grid.addLine(to: CGPoint(x: size.width, y: f * size.height))
                                }
                                ctx.stroke(grid, with: .color(.black.opacity(0.45)), lineWidth: 1.5)
                                ctx.stroke(grid, with: .color(.white.opacity(0.85)), lineWidth: 0.65)
                            }.allowsHitTesting(false)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: 186)
            }
            if horizontal || rect.height < CGFloat(source.height) {
                HStack {
                    Image(systemName: horizontal ? "arrow.left.and.right" : "arrow.up.and.down")
                    Slider(value: $alignment, in: 0...1).accessibilityLabel("Crop position")
                    Button("Center") { alignment = 0.5 }.frame(minHeight: 44)
                }
            }
            HStack {
                Text("Crop applies to this still only.").font(.caption).foregroundStyle(Theme.textDim)
                Spacer()
                Button { guides.toggle() } label: {
                    Label("Thirds", systemImage: "grid").font(.footnote).frame(minHeight: 44)
                }.foregroundStyle(guides ? Theme.accent : Theme.textDim)
                    .accessibilityValue(guides ? "On" : "Off")
            }
        }
    }
}
