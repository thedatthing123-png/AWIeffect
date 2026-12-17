import SwiftUI
import PhotosUI
import AVKit

struct VideoEnhanceStudio: View {
    @Environment(\.dismiss) private var dismiss
    @State private var selection: PhotosPickerItem?
    @State private var files = false
    @State private var clip: VideoEnhancer.Clip?
    @State private var settings = EnhanceSettings()
    @State private var inspection = EnhanceInspection()
    @State private var seconds = 0.0
    @State private var split = 0.5
    @State private var pair: UIImage?
    @State private var result: URL?
    @State private var player: AVPlayer?
    @State private var motionSample: URL?
    @State private var share: SharedFile?
    @State private var job: Task<Void, Never>?
    @State private var stage = ""
    @State private var progress = 0.0
    @State private var error: String?
    @State private var token = UUID()

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    if let clip {
                        if let player {
                            if motionSample != nil {
                                Text("Original     |     Enhanced     ·     Silent motion preview")
                                    .font(.caption).foregroundStyle(Theme.textDim)
                            }
                            VideoPlayer(player: player).frame(height: 290).clipShape(RoundedRectangle(cornerRadius: 16))
                        } else if let pair {
                            EnhanceComparison(pair: pair, split: $split)
                        } else {
                            Label("Choose a frame and preview the result.", systemImage: "rectangle.split.2x1")
                                .frame(maxWidth: .infinity, minHeight: 125).glass()
                        }
                        controls(clip).disabled(job != nil)
                    } else {
                        VStack(spacing: 14) {
                            Image(systemName: "camera.filters").font(.system(size: 44)).foregroundStyle(Theme.accentGlow)
                            Text("Restore a finished edit").font(.title2.bold())
                            Text("Keep the original size or upscale a smaller video. Check the result against the source before saving a new copy.")
                                .font(.subheadline).foregroundStyle(Theme.textDim).multilineTextAlignment(.center)
                        }.padding(.horizontal, 20).padding(.vertical, 45)
                    }
                    if let error { Text(error).font(.callout).foregroundStyle(Theme.warning) }
                    HStack {
                        PhotosPicker(selection: $selection, matching: .videos, preferredItemEncoding: .current) {
                            Label("Photos", systemImage: "photo.on.rectangle")
                        }
                        Spacer()
                        Button { files = true } label: { Label("Files", systemImage: "folder") }
                    }.padding().glass().disabled(job != nil)
                }.padding()
            }
            .background(Theme.shell.ignoresSafeArea())
            .navigationTitle("Video Enhance").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                }
            }
            .safeAreaInset(edge: .bottom) { footer }
        }
        .onChange(of: selection) { _, item in
            guard let item else { return }
            load {
                guard let file = try await item.loadTransferable(type: PickedMovie.self) else { throw VideoEnhancer.Failure.source }
                return file.url
            }
            selection = nil
        }
        .fileImporter(isPresented: $files, allowedContentTypes: [.movie]) { chosen in
            guard case .success(let source) = chosen else { return }
            load {
                let access = source.startAccessingSecurityScopedResource()
                defer { if access { source.stopAccessingSecurityScopedResource() } }
                let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                    .appendingPathExtension(source.pathExtension)
                do { try FileManager.default.copyItem(at: source, to: url) }
                catch { try? FileManager.default.removeItem(at: url); throw error }
                return url
            }
        }
        .sheet(item: $share) { item in ActivitySheet(items: [item.url]) }
        .onChange(of: settings) { _, _ in if job == nil { invalidate() } }
        .onChange(of: inspection) { _, _ in
            if job == nil && (pair != nil || motionSample != nil) { invalidate(keepDelivery: true) }
        }
        .onDisappear {
            job?.cancel()
            invalidate()
            if let clip { try? FileManager.default.removeItem(at: clip.url) }
        }
    }

    private func controls(_ clip: VideoEnhancer.Clip) -> some View {
        VStack(spacing: 14) {
            HStack {
                Text("Preview frame").font(.subheadline)
                Spacer()
                Text(String(format: "%.2f s", seconds)).monospacedDigit()
            }
            Slider(value: $seconds, in: clip.previewLimits)
                .onChange(of: seconds) { _, _ in if job == nil { invalidate(keepDelivery: true) } }
                .accessibilityLabel("Preview time")
            comparisonControls
            Divider()
            Picker("Output size", selection: $settings.doubleSize) {
                Text("Keep Resolution").tag(false)
                if clip.canDouble { Text("Upscale 2×").tag(true) }
            }.pickerStyle(.segmented)
            if clip.hardware && clip.canDouble {
                if settings.doubleSize {
                    Picker("Upscale method", selection: $settings.useHardwareUpscale) {
                        Text("Apple Super Resolution").tag(true)
                        Text("Lanczos").tag(false)
                    }.pickerStyle(.menu).disabled(settings.originalOnly)
                } else {
                    Toggle("Reconstruct at 2× then downsample", isOn: $settings.reconstruct)
                        .font(.subheadline).disabled(settings.originalOnly)
                }
            }
            let factor = settings.doubleSize ? 2 : 1
            let hardware = clip.hardware && clip.canDouble && settings.needsSuperResolution
            let method = settings.doubleSize ? (hardware ? "Apple super resolution" : "Lanczos resize")
                                             : (hardware ? "Super resolution to original" : "Native resolution")
            let portrait = abs(clip.transform.b) > 0.5
            let width = (portrait ? clip.height : clip.width) * factor
            let height = (portrait ? clip.width : clip.height) * factor
            Text("\(width) × \(height)  ·  \(method)  ·  SDR")
                .font(.caption).foregroundStyle(Theme.textDim)
            let rate = VideoEnhancer.videoBitrate(width: width, height: height, nominalFPS: clip.nominalFPS)
            Text(String(format: "Source timing  ·  H.264 target %.1f Mb/s", Double(rate) / 1_000_000))
                .font(.caption).foregroundStyle(Theme.textDim)
            Divider()
            row("Temporal denoise", $settings.temporal)
            if settings.temporal > 0 {
                Text("Uses the previous frame in still areas. Compare 2 seconds to check fine motion.")
                    .font(.caption).foregroundStyle(Theme.textDim)
            }
            row("Spatial denoise", $settings.noise)
            row("Compression cleanup", $settings.compression)
            row("Sharpen", $settings.detail)
            row("Local contrast", $settings.texture)
            row("Halo protection", $settings.protection)
            row("Original mix", $settings.originalMix)
            Text("Restore some of the source texture after cleanup. At 100% you see the original frame at the chosen output size.")
                .font(.caption).foregroundStyle(Theme.textDim)
            HStack {
                Text("Reduce sharpening if outlines shimmer.").font(.caption).foregroundStyle(Theme.textDim)
                Spacer()
                Button("Reset filters") {
                    settings = EnhanceSettings(doubleSize: settings.doubleSize, reconstruct: settings.reconstruct,
                                               useHardwareUpscale: settings.useHardwareUpscale)
                }
            }
        }.padding(14).glass()
    }

    private var comparisonControls: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Preview zoom").font(.subheadline)
            Picker("Preview zoom", selection: $inspection.zoom) {
                Text("Fit").tag(1)
                Text("2×").tag(2)
                Text("4×").tag(4)
            }.pickerStyle(.segmented)
            if inspection.zoom > 1 {
                HStack {
                    Text("Left").frame(width: 48, alignment: .leading)
                    Slider(value: $inspection.horizontal).accessibilityLabel("Horizontal inspection position")
                    Text("Right").frame(width: 48, alignment: .trailing)
                }
                HStack {
                    Text("Top").frame(width: 48, alignment: .leading)
                    Slider(value: $inspection.vertical).accessibilityLabel("Vertical inspection position")
                    Text("Bottom").frame(width: 48, alignment: .trailing)
                }
                Text("Choose Preview to inspect the same area in a frame or in motion. Your saved video keeps the full picture.")
                    .foregroundStyle(Theme.textDim)
            }
        }.font(.caption)
    }

    private func row(_ name: String, _ value: Binding<Double>) -> some View {
        VStack(spacing: 1) {
            HStack {
                Text(name)
                Spacer()
                Text(value.wrappedValue, format: .percent.precision(.fractionLength(0))).monospacedDigit()
            }.font(.subheadline)
            Slider(value: value).accessibilityLabel(name)
        }
    }

    @ViewBuilder private var footer: some View {
        if job != nil {
            HStack(spacing: 16) {
                if stage == "Rendering" { ProgressView(stage, value: progress) }
                else { ProgressView(); Text(stage); Spacer() }
                Button("Cancel") { job?.cancel() }
            }.padding().background(Theme.surface)
        } else if let clip {
            HStack {
                Menu {
                    Button("Compare frame") { process(clip, preview: true) }
                    Button("Compare 2 seconds") { process(clip, preview: false, motion: true) }
                } label: { Label("Preview", systemImage: "rectangle.split.2x1") }.buttonStyle(.bordered)
                Spacer()
                if let result {
                    Button("Save or Share") { share = SharedFile(url: result) }.buttonStyle(.borderedProminent)
                } else {
                    Button("Render Video") { process(clip, preview: false) }.buttonStyle(.borderedProminent)
                }
            }.padding().background(Theme.surface)
        }
    }

    private func invalidate(keepDelivery: Bool = false) {
        player?.pause()
        player?.replaceCurrentItem(with: nil)
        player = nil
        if let motionSample { try? FileManager.default.removeItem(at: motionSample) }
        motionSample = nil
        pair = nil
        if !keepDelivery {
            if let result { try? FileManager.default.removeItem(at: result) }
            result = nil
        }
    }

    private func load(_ copy: @escaping @Sendable () async throws -> URL) {
        guard job == nil else { return }
        stage = "Reading clip"
        error = nil
        job = Task {
            defer { job = nil }
            do {
                let url = try await copy()
                do {
                    try Task.checkCancellation()
                    let info = try await VideoEnhancer.Clip.read(url)
                    try Task.checkCancellation()
                    invalidate()
                    if let clip { try? FileManager.default.removeItem(at: clip.url) }
                    clip = info
                    inspection = EnhanceInspection()
                    let span = info.pictureRange.duration.seconds
                    seconds = info.pictureRange.start.seconds + min(span * 0.25, max(0, span - 0.1))
                    if !info.canDouble { settings.doubleSize = false }
                    settings.reconstruct = info.canDouble && info.hardware
                } catch { try? FileManager.default.removeItem(at: url); throw error }
            } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
            if !Task.isCancelled, error == nil, let clip {
                await render(clip, preview: true)
            }
        }
    }

    private func process(_ clip: VideoEnhancer.Clip, preview: Bool, motion: Bool = false) {
        guard job == nil else { return }
        job = Task { await render(clip, preview: preview, motion: motion); job = nil }
    }

    private func render(_ clip: VideoEnhancer.Clip, preview: Bool, motion: Bool = false) async {
        let id = UUID()
        token = id
        // Do not hold a decoded comparison pair or the old player's frame
        // queue while a new decoder and encoder are working. Keep any saved export.
        invalidate(keepDelivery: true)
        error = nil
        progress = 0
        stage = preview ? "Preparing comparison" : "Rendering"
        defer { token = UUID() }
        do {
            let url = try await VideoEnhancer.run(clip, settings: settings, previewAt: preview ? seconds : nil,
                                                  motionAt: motion ? seconds : nil, inspection: inspection) { fraction in
                Task { @MainActor in
                    guard token == id else { return }
                    progress = fraction
                    if fraction >= 0.97 { stage = "Finishing" }
                }
            }
            if Task.isCancelled { try? FileManager.default.removeItem(at: url); return }
            if motion {
                motionSample = url
                player = AVPlayer(url: url)
                player?.play()
            } else if preview {
                defer { try? FileManager.default.removeItem(at: url) }
                guard let image = UIImage(contentsOfFile: url.path) else { throw VideoEnhancer.Failure.buffer }
                pair = image
                player = nil
            } else {
                result = url
                player = AVPlayer(url: url)
            }
        } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
    }
}

private struct EnhanceComparison: View {
    let pair: UIImage
    @Binding var split: Double
    var body: some View {
        VStack(spacing: 8) {
            if let cg = pair.cgImage {
                let w = cg.width / 2, h = cg.height
                if let before = cg.cropping(to: CGRect(x: 0, y: 0, width: w, height: h)),
                   let after = cg.cropping(to: CGRect(x: w, y: 0, width: w, height: h)) {
                    Image(decorative: after, scale: 1).resizable().scaledToFit()
                        .overlay {
                            GeometryReader { box in
                                let x = box.size.width * CGFloat(split)
                                Image(decorative: before, scale: 1).resizable()
                                    .mask(alignment: .leading) { Rectangle().frame(width: x) }
                                Rectangle().fill(.white).frame(width: 1).offset(x: x)
                            }
                        }
                        .frame(maxHeight: 330).clipShape(RoundedRectangle(cornerRadius: 12))
                }
            }
            HStack {
                Text("Original")
                Slider(value: $split).accessibilityLabel("Comparison divider")
                Text("Enhanced")
            }.font(.caption.weight(.medium))
        }
    }
}
