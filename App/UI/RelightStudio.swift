import AVFoundation
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

struct RelightStudio: View {
    @ObservedObject var state: EditorState
    let layer: Layer

    private enum Tab: String, CaseIterable { case prepare = "Prepare", light = "Light", compare = "Compare" }
    @State private var tab: Tab = .prepare
    @State private var requestedPass: RelightPass?
    @State private var importing = false
    @State private var busy = false
    @State private var depthTask: Task<Void, Never>?
    @State private var depthProgress = 0.0
    @State private var error: String?
    @State private var comparing = false
    private var sceneLights: [Layer] {
        (state.live.project ?? state.project).layers.filter { $0.content == .light && $0.light != nil }
    }
    private var activeSceneLight: Layer? {
        let active = sceneLights.filter { $0.isActive(at: state.currentTime) }
        return active.first { $0.light?.type == .point || $0.light?.type == .spot } ?? active.first
    }
    private var material: RelightSurface { layer.relight ?? RelightSurface() }

    var body: some View {
        VStack(spacing: 5) {
            PanelHeader(state: state, title: "Relight Studio", showKeyNav: false)
            TSSegmented(options: Tab.allCases.map { ($0, $0.rawValue) }, selection: tab,
                        label: "Relight controls") { tab = $0 }
                .padding(.horizontal, 12)

            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    switch tab {
                    case .prepare: passes
                    case .light:
                        LiveReader(live: state.live) { live in
                            surface(live?.layers.first(where: { $0.id == layer.id })?.relight ?? material)
                        }
                    case .compare: comparison
                    }
                    if let error { Text(error).font(.caption).foregroundStyle(Theme.textDim) }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .foregroundStyle(Theme.text)
            }
            .id(tab)
            .accessibilityIdentifier("relight-studio-scroll")
        }
        .onDisappear {
            depthTask?.cancel()
            endComparison()
            state.relightLightID = nil
        }
        .onChange(of: tab) { _, page in
            if page != .compare { endComparison() }
            if page != .light { state.relightLightID = nil }
            else { state.relightLightID = activeSceneLight?.id }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: layer.isImage ? [.image] : [.image, .movie]) { result in
            guard let pass = requestedPass else { return }
            switch result {
            case .failure(let failure): error = failure.localizedDescription
            case .success(let url):
                busy = true
                Task { @MainActor in
                    defer { busy = false }
                    do {
                        try await state.importRelightPass(pass, from: url, layer: layer)
                        error = nil
                        if pass == .depth || pass == .normal { showPass(pass == .depth ? .depth : .normals) }
                    }
                    catch { self.error = error.localizedDescription }
                }
            }
        }
    }

    private var passes: some View {
        VStack(alignment: .leading, spacing: 7) {
            if RelightDepthAuthoring.available {
                if depthTask != nil {
                    ProgressView(value: depthProgress) {
                        Text(layer.isImage ? "Estimating Depth" : "Estimating Clip Depth")
                    }
                    Button("Stop Depth Processing") { depthTask?.cancel() }
                        .frame(minHeight: 44)
                } else {
                    TSButton(title: "Estimate Depth", icon: "viewfinder", filled: true) {
                        estimateDepth()
                    }.disabled(busy || depthTask != nil || layer.isLocked)
                    Text(layer.isImage ? "Estimate distance and derive surface normals from this image."
                                       : "Create an aligned depth pass from clips up to eight seconds.")
                        .font(.caption).foregroundStyle(Theme.textDim)
                }
            }
            if material.generated == nil && material.maps.isEmpty {
                TSButton(title: "Generate Relief", icon: "sparkles", filled: true) { generate() }
                    .disabled(busy || depthTask != nil || layer.isLocked)
                Text("Build an editable relief from tones and cutout edges. Video uses the current source frame.")
                    .font(.caption).foregroundStyle(Theme.textDim)
            }
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 7) {
                ForEach(RelightPass.allCases) { pass in passTile(pass) }
            }
            if material.generated == nil && !material.maps.isEmpty {
                TSButton(title: "Generate Relief", icon: "sparkles") { generate() }
                    .disabled(busy || depthTask != nil || layer.isLocked)
            }
            if material.generated != nil {
                TSSection(title: "Generated Relief")
                if material.maps[.depth] != nil {
                    Text("The imported depth map takes priority. Remove it to use generated relief.")
                        .font(.caption).foregroundStyle(Theme.textDim)
                } else {
                    generationControl("Detail", \.detail)
                    generationControl("Softness", \.softness)
                }
                Button("Remove Generated Relief") { set("Remove Generated Relief") { $0.generated = nil } }
                    .frame(minHeight: 44).disabled(layer.isLocked)
            }
            if busy { ProgressView("Importing pass…").font(.caption) }
        }
    }

    private func passTile(_ pass: RelightPass) -> some View {
        let media = material.maps[pass]
        let generated = material.generated != nil && (pass == .depth || pass == .normal)
        return HStack(spacing: 0) {
            Button {
                requestedPass = pass
                importing = true
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: pass.icon).frame(width: 17).foregroundStyle(Theme.accentGlow)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(pass.title).font(.system(size: 12, weight: .semibold))
                        Text(media?.name ?? (generated ? "Generated from source" : passPurpose(pass))).font(.caption2).foregroundStyle(Theme.textDim)
                    }
                    .lineLimit(1)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 8).frame(maxWidth: .infinity, minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(media == nil ? "Import \(pass.title)" : "Replace \(pass.title)")
            .disabled(busy || depthTask != nil || layer.isLocked)
            if media != nil {
                Button {
                    set("Remove \(pass.title)") { $0.maps[pass] = nil }
                } label: {
                    Image(systemName: "xmark").font(.system(size: 10, weight: .medium))
                        .frame(width: 44, height: 44)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Remove \(pass.title)")
                .disabled(busy || depthTask != nil || layer.isLocked)
            }
        }
        .glass(radius: 9)
    }

    private func passPurpose(_ pass: RelightPass) -> String {
        switch pass {
        case .depth: "Surface distance"
        case .normal: "Surface direction"
        case .alpha: "Cutout mask"
        case .baseColor: "Unlit color"
        }
    }

    private func surface(_ material: RelightSurface) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if !material.hasSurface {
                TSButton(title: "Prepare This Layer", icon: "square.3.layers.3d") { tab = .prepare }
            }
            Toggle("Relight Surface", isOn: Binding(get: { material.hasSurface && material.enabled }, set: { value in
                endComparison()
                set("Relight Surface") { $0.enabled = value }
            })).frame(minHeight: 44)
                .disabled(!material.hasSurface)
            sceneLightControls
            if material.generated != nil || material.maps[.depth] != nil {
                control("Relief Height", material, \.depth, 0...500, " px")
                Toggle("Invert Depth", isOn: toggle("Invert Depth", \.invertDepth)).frame(minHeight: 44)
                Toggle("Relief Shadows", isOn: toggle("Relief Shadows", \.reliefShadows)).frame(minHeight: 44)
            }
            if material.generated != nil || material.maps[.normal] != nil || material.maps[.depth] != nil {
                control("Normal Strength", material, \.normalStrength,
                        material.maps[.depth]?.usesEstimatedDepth == true && material.maps[.normal] == nil ? 0...400 : 0...200, "%")
            }
            if material.maps[.normal] != nil {
                Toggle("Flip Normal Y", isOn: toggle("Flip Normal Y", \.flipNormalY)).frame(minHeight: 44)
            }
            if material.hasSurface {
                TSSection(title: "Surface Response")
                control("Roughness", material, \.roughness, 4...100, "%")
                control("Specular", material, \.specular, 0...100, "%")
                optionalControl("Light Wrap", material, \.lightWrap, fallback: 0)
                optionalControl("Ink Protection", material, \.inkProtection, fallback: 0)
                if material.reliefShadows && (material.generated != nil || material.maps[.depth] != nil) {
                    optionalControl("Relief Shadow", material, \.reliefOcclusion, fallback: 80)
                }
            }
        }
        .font(.system(size: 13))
        .tint(Theme.accent)
        .disabled(layer.isLocked)
    }

    @ViewBuilder private var sceneLightControls: some View {
        TSSection(title: "Scene Light")
        if activeSceneLight == nil {
            Text("Add a light to see the surface respond.")
                .font(.caption).foregroundStyle(Theme.textDim)
        }
        HStack(spacing: 6) {
            TSButton(title: "Add Point", icon: "lightbulb", filled: activeSceneLight == nil) { addLight(.point) }
            TSButton(title: "Add Spot", icon: "light.cylindrical.ceiling") { addLight(.spot) }
        }
        if !sceneLights.isEmpty {
            Menu {
                ForEach(sceneLights) { light in
                    Button(light.name) { state.relightLightID = light.id }
                }
            } label: {
                Label(sceneLights.first(where: { $0.id == state.relightLightID })?.name ?? "Choose Light",
                      systemImage: "lightbulb").frame(maxWidth: .infinity, minHeight: 44)
                    .glass(radius: 9)
            }
            if let light = sceneLights.first(where: { $0.id == state.relightLightID }),
               let options = light.light {
                if !light.isActive(at: state.currentTime) {
                    Text("This light is off or outside the playhead range.").font(.caption).foregroundStyle(Theme.textDim)
                }
                HStack {
                    AWIColorWell("Light Color", selection: Binding(get: {
                        Color(options.color.value(at: state.currentTime))
                    }, set: { color in
                        state.editSpatialLight(light.id, label: "Relight Color") { $0.light?.color.set(color.rgba, at: $1) }
                    }))
                    if options.type == .point || options.type == .spot {
                        NumberField(value: light.transform.positionZ.value(at: state.currentTime), label: "Z", step: 1,
                                    onDragBegin: { state.beginPanelGesture("Relight Depth") },
                                    onDragEnd: state.endPanelGesture) { value in
                            state.editSpatialLight(light.id, label: "Relight Depth") { $0.transform.positionZ.set(value, at: $1) }
                        }
                    }
                }
                .disabled(light.isLocked)
                if options.type == .point || options.type == .spot {
                    Text("Drag the light handle on the canvas to move it.")
                        .font(.caption).foregroundStyle(Theme.textDim)
                }
                Group {
                    lightControl("Intensity", light: light, key: \.intensity, range: 0...400, unit: "%")
                    if options.type == .point || options.type == .spot {
                        let radius = options.falloffRadius.value(at: state.currentTime)
                        if radius > 0 {
                            lightControl("Falloff Radius", light: light, key: \.falloffRadius,
                                         range: 1...max(6000, ceil(radius)), unit: " px")
                        }
                        Button(radius > 0 ? "Unlimited Reach" : "Limit Reach") {
                            let diagonal = hypot(Double(state.project.width), Double(state.project.height))
                            let depth = abs(light.transform.positionZ.value(at: state.currentTime))
                            let next = radius > 0 ? 0 : ceil(hypot(diagonal, depth) * 1.5)
                            state.editSpatialLight(light.id, label: "Light Reach") { $0.light?.falloffRadius.set(next, at: $1) }
                        }.frame(minHeight: 44)
                    }
                    if options.type == .spot {
                        lightControl("Cone Angle", light: light, key: \.coneAngle, range: 1...180, unit: "°")
                    }
                }.disabled(light.isLocked)
                TSButton(title: "Full Scene Lighting", icon: "slider.horizontal.3") {
                    state.select(light.id)
                    state.panel = .threeD
                }
            }
        }
    }

    private func lightControl(_ title: String, light: Layer, key: WritableKeyPath<LightOptions, Animated<Double>>,
                              range: ClosedRange<Double>, unit: String) -> some View {
        let t = state.currentTime
        let track = light.light?[keyPath: key] ?? Animated(0)
        return TSNumberRow(title: title, value: track.value(at: t), range: range, step: 1, unit: unit,
                           key: (track.hasKeyframe(at: t), track.isAnimated, {
                               state.editSpatialLight(light.id, label: "Keyframe \(title)") { layer, time in
                                   layer.light?[keyPath: key].toggleKeyframe(at: time)
                               }
                           }),
                           onBegin: { state.beginEdit(title) }, onChange: { value in
                               state.editSpatialLight(light.id, label: title) { $0.light?[keyPath: key].set(value, at: $1) }
                           }, onEnd: state.endEdit)
    }

    private var comparison: some View {
        VStack(alignment: .leading, spacing: 6) {
            TSSegmented(options: [(nil, "Composite"), (.split, "Split"), (.depth, "Depth")],
                        selection: state.relightPreview, label: "Relight Preview") { state.relightPreview = $0 }
            TSSegmented(options: [(.normals, "Normals"), (.matte, "Matte"), (.baseColor, "Base")],
                        selection: state.relightPreview, label: "Relight Pass") { state.relightPreview = $0 }
            if state.relightPreview == .split {
                HStack {
                    Text("Original light")
                    Spacer()
                    Text("Relit")
                }.font(.caption).foregroundStyle(Theme.textDim)
                ValueScrubber(value: state.relightSplit * 100, range: 0...100, step: 1, unit: "%",
                              onChange: { state.relightSplit = $0 / 100 })
                    .accessibilityLabel("Split Position")
            }
            if material.hasSurface {
                TSButton(title: "Light This Layer", icon: "lightbulb", filled: true) { tab = .light }
            }
            TSButton(title: comparing ? "Show Relight" : "Bypass Relight", icon: "eye") {
                comparing.toggle()
                state.relightPreview = nil
                state.relightComparisonLayer = comparing ? layer.id : nil
            }.disabled(!material.hasSurface || !material.enabled)
        }
        .onChange(of: state.relightPreview) { _, value in
            if value != nil {
                comparing = false
                state.relightComparisonLayer = nil
            }
        }
    }

    private func addLight(_ type: LightType) {
        state.relightLightID = state.addLight(type, select: false)
    }

    private func estimateDepth() {
        guard let sourceName = layer.mediaFile, !layer.isLocked, depthTask == nil else { return }
        let root = state.rootProject.id
        let comp = state.project.id
        let id = layer.id
        let source = state.mediaURL(sourceName)
        let video = !layer.isImage
        depthProgress = 0
        error = nil
        depthTask = Task { @MainActor in
            defer { depthTask = nil }
            let processing = Task.detached(priority: .utility) {
                try await RelightDepthAuthoring.generate(source: source, video: video) { progress in
                    Task { @MainActor in
                        if depthTask != nil { depthProgress = progress }
                    }
                }
            }
            do {
                let file = try await withTaskCancellationHandler {
                    try await processing.value
                } onCancel: {
                    processing.cancel()
                }
                defer { try? FileManager.default.removeItem(at: file) }
                try Task.checkCancellation()
                guard state.rootProject.id == root, state.project.id == comp,
                      state.project.layers.contains(where: { $0.id == id && $0.mediaFile == sourceName && !$0.isLocked }) else {
                    throw RelightImportError.layerChanged
                }
                let key = try state.store.importMedia(fileAt: file, ext: file.pathExtension, into: root)
                set("Estimate Depth") {
                    $0.maps[.depth] = RelightMedia(file: key, name: "Estimated Depth", isVideo: video, estimatedDepth: true)
                    $0.enabled = true
                    $0.invertDepth = false
                    if $0.inkProtection == nil { $0.inkProtection = 65 }
                    if $0.lightWrap == nil { $0.lightWrap = 15 }
                }
                showPass(.depth)
            } catch is CancellationError {
                return
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    private func showPass(_ pass: RelightPreview) {
        comparing = false
        state.relightComparisonLayer = nil
        state.relightPreview = pass
        tab = .compare
    }

    private func generate() {
        set("Generate Relief") {
            $0.generated = GeneratedRelief()
            $0.enabled = true
            if $0.maps.isEmpty {
                $0.inkProtection = 80
                $0.lightWrap = 15
            }
        }
        showPass(.depth)
    }

    private func generationControl(_ title: String, _ key: WritableKeyPath<GeneratedRelief, Double>) -> some View {
        let value = material.generated?[keyPath: key] ?? 0
        return surfaceRow(title, value, 0...100, "%") { value in
            set(title) { $0.generated?[keyPath: key] = value }
        }.disabled(layer.isLocked)
    }

    private func optionalControl(_ title: String, _ material: RelightSurface, _ key: WritableKeyPath<RelightSurface, Double?>, fallback: Double) -> some View {
        surfaceRow(title, material[keyPath: key] ?? fallback, 0...100, "%") { value in
            set(title) { $0[keyPath: key] = value }
        }
    }

    private func endComparison() {
        comparing = false
        state.relightPreview = nil
        if state.relightComparisonLayer == layer.id { state.relightComparisonLayer = nil }
    }

    private func toggle(_ label: String, _ key: WritableKeyPath<RelightSurface, Bool>) -> Binding<Bool> {
        Binding(get: { material[keyPath: key] }, set: { value in set(label) { $0[keyPath: key] = value } })
    }

    private func control(_ label: String, _ material: RelightSurface, _ key: WritableKeyPath<RelightSurface, Double>,
                         _ range: ClosedRange<Double>, _ unit: String) -> some View {
        surfaceRow(label, material[keyPath: key], range, unit) { value in
            set(label) { $0[keyPath: key] = value }
        }
    }

    private func surfaceRow(_ title: String, _ value: Double, _ range: ClosedRange<Double>, _ unit: String,
                            _ change: @escaping (Double) -> Void) -> some View {
        HStack(spacing: 9) {
            Text(title).font(.caption).frame(width: 100, alignment: .leading)
            ValueScrubber(value: value, range: range, step: 1, unit: unit, onBegin: { state.beginEdit(title) },
                          onChange: change, onEnd: state.endEdit)
                .frame(height: 44)
                .accessibilityLabel(title)
        }
    }

    private func set(_ label: String, _ change: (inout RelightSurface) -> Void) {
        state.mutate(label) { p in
            guard let index = p.layers.firstIndex(where: { $0.id == layer.id && !$0.isLocked }) else { return }
            var updated = p.layers[index].relight ?? RelightSurface()
            change(&updated)
            p.layers[index].relight = updated
        }
    }
}

extension EditorState {
    func projectComparingRelight(_ source: Project) -> Project {
        guard panel == .relight, let id = selectedLayerID, relightComparisonLayer == id || relightPreview != nil,
              let index = source.layers.firstIndex(where: { $0.id == id && $0.supportsRelight }) else { return source }
        var preview = source
        if let relightPreview {
            var material = preview.layers[index].relight ?? RelightSurface()
            material.enabled = true
            material.preview = relightPreview
            material.splitPosition = relightSplit
            preview.layers[index].relight = material
        } else {
            preview.layers[index].relight?.enabled = false
        }
        return preview

    }

    func editSpatialLight(_ id: UUID, label: String, change: (inout Layer, Double) -> Void) {
        let time = currentTime
        mutate(label) { project in
            guard let i = project.layers.firstIndex(where: { $0.id == id && $0.content == .light && !$0.isLocked }) else { return }
            let previous = project.layers[i].transform
            change(&project.layers[i], time)
            project.layers[i].transform.pairPositionKeys(previous: previous, at: time)
        }
    }

    func importRelightPass(_ pass: RelightPass, from url: URL, layer: Layer) async throws {
        let projectID = rootProject.id, compositionID = project.id
        guard let sourceName = layer.mediaFile, !layer.isLocked else { throw RelightImportError.layerChanged }
        let opened = url.startAccessingSecurityScopedResource()
        defer { if opened { url.stopAccessingSecurityScopedResource() } }
        let ext = url.pathExtension.lowercased()
        guard !ext.isEmpty else { throw RelightImportError.incompatible }
        let movie = UTType(filenameExtension: ext)?.conforms(to: .movie) == true
        let width: Int, height: Int, passWidth: Double, passHeight: Double
        switch layer.content {
        case .image(_, let w, let h), .video(_, let w, let h, _): width = w; height = h
        default: throw RelightImportError.layerChanged
        }
        if movie {
            guard !layer.isImage else { throw RelightImportError.incompatible }
            let asset = AVURLAsset(url: url)
            guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw RelightImportError.incompatible }
            let size = try await track.load(.naturalSize)
            let transform = try await track.load(.preferredTransform)
            let bounds = CGRect(origin: .zero, size: size).applying(transform)
            passWidth = Double(abs(bounds.width)); passHeight = Double(abs(bounds.height))
            let length = try await asset.load(.duration).seconds
            let originalLength = try await AVURLAsset(url: mediaURL(sourceName)).load(.duration).seconds
            let fps = try await track.load(.nominalFrameRate)
            guard length.isFinite, originalLength.isFinite,
                  abs(length - originalLength) <= 1.5 / max(1, Double(fps)) else {
                throw RelightImportError.duration
            }
        } else {
            guard let image = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let properties = CGImageSourceCopyPropertiesAtIndex(image, 0, nil) as? [CFString: Any],
                  let w = properties[kCGImagePropertyPixelWidth] as? NSNumber,
                  let h = properties[kCGImagePropertyPixelHeight] as? NSNumber else { throw RelightImportError.incompatible }
            let rotation = (properties[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
            passWidth = (rotation >= 5 ? h : w).doubleValue
            passHeight = (rotation >= 5 ? w : h).doubleValue
        }
        guard width > 0, height > 0, passWidth > 0, passHeight > 0,
              abs(passHeight * Double(width) / Double(height) - passWidth) <= 1.5 else {
            throw RelightImportError.framing
        }
        guard rootProject.id == projectID, project.id == compositionID,
              project.layers.contains(where: { $0.id == layer.id && !$0.isLocked && $0.mediaFile == sourceName }) else {
            throw RelightImportError.layerChanged
        }
        let file = try store.importMedia(fileAt: url, ext: ext, into: projectID)
        mutate("Import \(pass.title)") { project in
            guard let index = project.layers.firstIndex(where: { $0.id == layer.id }) else { return }
            var surface = project.layers[index].relight ?? RelightSurface()
            surface.maps[pass] = RelightMedia(file: file, name: url.lastPathComponent, isVideo: movie)
            surface.enabled = true
            project.layers[index].relight = surface
        }
    }
}

private enum RelightImportError: LocalizedError {
    case incompatible, duration, framing, layerChanged
    var errorDescription: String? {
        switch self {
        case .incompatible: return "Choose a compatible image or a video pass for footage."
        case .duration: return "Video passes need to match the source video’s duration."
        case .framing: return "This pass needs the same aspect ratio as the source."
        case .layerChanged: return "The source layer changed or is locked. Select the layer again."
        }
    }
}
