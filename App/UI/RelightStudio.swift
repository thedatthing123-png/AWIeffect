import AVFoundation
import ImageIO
import SwiftUI
import simd
import UniformTypeIdentifiers

struct RelightStudio: View {
    @ObservedObject var state: EditorState
    let layer: Layer

    private enum Tab: String, CaseIterable { case prepare = "Prepare", surface = "Surface", light = "Light", compare = "Compare" }
    @State private var tab: Tab = .prepare
    @State private var requestedPass: RelightPass?
    @State private var importing = false
    @State private var busy = false
    @State private var depthTask: Task<Void, Never>?
    @State private var depthProgress = 0.0
    @State private var error: String?
    @State private var comparing = false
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
                    case .surface, .light:
                        LiveReader(live: state.live) { live in
                            let current = live?.layers.first(where: { $0.id == layer.id })?.relight ?? material
                            if tab == .surface { surface(current) }
                            else { lightWorkspace(current) }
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
            else { state.relightLightID = material.localLights?.first?.id }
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
                        if pass == .depth || pass == .normal { showPass(.normals) }
                    }
                    catch { self.error = error.localizedDescription }
                }
            }
        }
    }

    private var passes: some View {
        VStack(alignment: .leading, spacing: 7) {
            if RelightDepthAuthoring.available && layer.mediaFile != nil {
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
                                       : "Estimate depth for clips up to eight seconds. AWI smooths small changes and resets at detected cuts.")
                        .font(.caption).foregroundStyle(Theme.textDim)
                }
            }
            if material.generated == nil && material.maps.isEmpty {
                TSButton(title: "Generate Relief", icon: "sparkles", filled: true) { generate() }
                    .disabled(busy || depthTask != nil || layer.isLocked)
                Text(layer.isRelightContainer
                     ? "Build relief from the composited scene at the current frame."
                     : "Build an editable relief from tones and cutout edges. Video uses the current source frame.")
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
            if material.generated != nil || material.maps[.depth] != nil {
                TSSection(title: "Depth and Shape")
                Text("Range adjusts near-to-far contrast. Height sets how far the surface rises. Normal Strength changes how strongly it turns the light.")
                    .font(.caption).foregroundStyle(Theme.textDim)
                if material.maps[.depth]?.usesEstimatedDepth == true {
                    shapeControl("Depth Cleanup", material, \.depthCleanup, fallback: 0.72)
                    Text("Reduce blocky steps before turning depth into normals.")
                        .font(.caption).foregroundStyle(Theme.textDim)
                }
                control("Relief Height", material, \.depth, 0...500, " px")
                shapeControl("Depth Range", material, \.depthRange, fallback: 1, range: 10...200)
                if material.maps[.normal] == nil {
                    shapeControl("Surface Fit", material, \.formSmoothing, fallback: 0)
                    Text("Smooth depth terraces while preserving matte boundaries. Set to zero for the original slope.")
                        .font(.caption).foregroundStyle(Theme.textDim)
                }
                shapeControl("Relief Smoothness", material, \.reliefSoftness, fallback: 0.24)
                shapeControl("Edge Refinement", material, \.edgeRefinement, fallback: 0)
                Toggle("Invert Depth", isOn: toggle("Invert Depth", \.invertDepth)).frame(minHeight: 44)
                Toggle("Relief Shadows", isOn: toggle("Relief Shadows", \.reliefShadows)).frame(minHeight: 44)
            }
            if material.generated != nil || material.maps[.normal] != nil || material.maps[.depth] != nil {
                control("Normal Strength", material, \.normalStrength,
                        material.maps[.depth]?.usesEstimatedDepth == true && material.maps[.normal] == nil ? 0...400 : 0...200, "%")
            }
            if material.maps[.normal] != nil {
                if material.generated == nil && material.maps[.depth] == nil {
                    shapeControl("Normal Smoothness", material, \.reliefSoftness, fallback: 0.24)
                }
                Toggle("Flip Normal Y", isOn: toggle("Flip Normal Y", \.flipNormalY)).frame(minHeight: 44)
            }
            if material.hasSurface {
                TSSection(title: "Surface Response")
                Text("Roughness spreads highlights. Specular sets their strength. Wrap softens the light-to-shadow edge.")
                    .font(.caption).foregroundStyle(Theme.textDim)
                control("Roughness", material, \.roughness, 4...100, "%")
                control("Specular", material, \.specular, 0...100, "%")
                optionalControl("Light Wrap", material, \.lightWrap, fallback: 0)
                optionalControl("Ink Protection", material, \.inkProtection, fallback: 0)
                Text("Ink Protection preserves dark linework. Relief Shadow controls how much raised areas shade nearby surfaces.")
                    .font(.caption).foregroundStyle(Theme.textDim)
                if material.reliefShadows && (material.generated != nil || material.maps[.depth] != nil) {
                    optionalControl("Relief Shadow", material, \.reliefOcclusion, fallback: 80)
                }
            }
        }
        .font(.system(size: 13))
        .tint(Theme.accent)
        .disabled(layer.isLocked)
    }

    private func lightWorkspace(_ surface: RelightSurface) -> some View {
        let lights = surface.localLights ?? []
        return VStack(alignment: .leading, spacing: 8) {
            TSToggleRow(title: "Relight Surface", isOn: surface.hasSurface && surface.enabled) { enabled in
                set("Relight Surface") { $0.enabled = enabled }
            }.disabled(!surface.hasSurface)
            if surface.hasSurface {
                HStack(spacing: 7) {
                    TSButton(title: lights.isEmpty ? "Add Key Light" : "Add Point", icon: "lightbulb",
                             filled: lights.isEmpty) { addLight(.point) }
                    TSButton(title: "Add Spot", icon: "light.cylindrical.ceiling") { addLight(.spot) }
                }.disabled(lights.count >= 6)
                if !lights.isEmpty { lightRail(lights) }
                if let selected = lights.first(where: { $0.id == state.relightLightID }) {
                    localLightCard(selected)
                }
                if !lights.isEmpty { shapeControl("Base Fill", surface, \.localFill, fallback: 0.42) }
                TSToggleRow(title: "Use Scene Lights", detail: "Include the composition’s lights on this surface.",
                            isOn: surface.usesSceneLights) { enabled in
                    set("Use Scene Lights on Relight") { $0.sceneLights = enabled }
                }
            } else {
                TSButton(title: "Prepare This Layer", icon: "square.3.layers.3d") { tab = .prepare }
            }
        }
        .disabled(layer.isLocked)
    }

    private func lightRail(_ lights: [RelightLocalLight]) -> some View {
        ScrollView(.horizontal) {
            HStack(spacing: 6) {
                ForEach(lights) { light in
                    Button { state.relightLightID = light.id } label: {
                        Label(light.name, systemImage: light.enabled ? "lightbulb.fill" : "lightbulb.slash")
                            .font(.caption.weight(.semibold)).lineLimit(1)
                            .padding(.horizontal, 12).frame(minHeight: 44)
                            .background(state.relightLightID == light.id ? Theme.accent.opacity(0.35) : Theme.surface,
                                        in: RoundedRectangle(cornerRadius: 9))
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(state.relightLightID == light.id ? .isSelected : [])
                }
            }
        }.scrollIndicators(.hidden)
    }

    private func localPoint(_ light: RelightLocalLight, aim: Bool) -> some View {
        let key: WritableKeyPath<RelightLocalLight, Animated<Vec2>> = aim ? \.target : \.position
        let track = light[keyPath: key]
        let time = state.currentTime
        let name = aim ? "Aim Local Light" : "Move Local Light"
        func axis(_ label: String, _ component: WritableKeyPath<Vec2, Double>) -> some View {
            NumberField(value: track.value(at: time)[keyPath: component], label: label, step: 0.1, controlHeight: 44,
                        onDragBegin: { state.beginPanelGesture(name) }, onDragEnd: state.endPanelGesture) { number in
                edit(light.id, name) { value in
                    var point = value[keyPath: key].value(at: time)
                    point[keyPath: component] = number
                    value[keyPath: key].set(point, at: time)
                }
            }
        }
        return HStack(spacing: 6) {
            axis(aim ? "Aim X" : "X", \.x)
            axis(aim ? "Aim Y" : "Y", \.y)
            TSDiamond(filled: track.hasKeyframe(at: time), animated: track.isAnimated, label: aim ? "Spot Aim" : "Light XY") {
                edit(light.id, aim ? "Key Spot Aim" : "Key Local Light XY") { $0[keyPath: key].toggleKeyframe(at: time) }
            }
        }
    }

    private func localLightCard(_ light: RelightLocalLight) -> some View {
        let time = state.currentTime
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                TSSection(title: light.name)
                TSIconButton(icon: light.enabled ? "eye" : "eye.slash", label: "Toggle Local Light") {
                    edit(light.id, "Toggle Local Light") { $0.enabled.toggle() }
                }
                TSIconButton(icon: "trash", label: "Remove Local Light", tint: Theme.danger) {
                    set("Remove Local Light") { $0.localLights?.removeAll { $0.id == light.id } }
                    state.relightLightID = material.localLights?.first(where: { $0.id != light.id })?.id
                }
            }
            localPoint(light, aim: false)
            if light.options.type == .spot { localPoint(light, aim: true) }
            HStack {
                AWIColorWell("Light Color", selection: Binding(get: { Color(light.options.color.value(at: time)) }, set: { color in
                    edit(light.id, "Local Light Color") { $0.options.color.set(color.rgba, at: time) }
                }))
                TSDiamond(filled: light.options.color.hasKeyframe(at: time), animated: light.options.color.isAnimated, label: "Light Color") {
                    edit(light.id, "Key Local Light Color") { $0.options.color.toggleKeyframe(at: time) }
                }
            }
            lightTrack("Height", light, \.elevation, -5000...5000, " px")
            lightTrack("Intensity", light, \.options.intensity, 0...600, "%")
            let radius = light.options.falloffRadius.value(at: time)
            if radius > 0 {
                LightFalloffControl(current: light.options.falloffProfile ?? .linear) { profile in
                    edit(light.id, "Local Light Falloff") { $0.options.falloffProfile = profile == .linear ? nil : profile }
                }
                lightTrack("Falloff Radius", light, \.options.falloffRadius, 1...50_000, " px")
                if light.options.falloffProfile == .smooth {
                    lightTrack("Fade Distance", light, \.options.fadeDistance, 0...50_000, " px")
                }
            }
            TSButton(title: radius > 0 ? "Unlimited Reach" : "Limit Reach", icon: "circle.dashed") {
                let size = layer.size.value(at: time)
                let next = radius > 0 ? 0 : min(50_000, max(10, hypot(hypot(size.x, size.y), light.elevation.value(at: time)) * 1.5))
                edit(light.id, "Local Light Reach") { $0.options.falloffRadius.set(next, at: time) }
            }
            if light.options.type == .spot {
                lightTrack("Cone Angle", light, \.options.coneAngle, 1...175, "°")
                lightTrack("Edge Hardness", light, \.options.coneFeather, 0...100, "%")
            }
            surfaceRow("Shadow Softness", light.options.shadowBlur, 0...60, " px") { value in
                edit(light.id, "Local Shadow Softness") { $0.options.shadowBlur = value }
            }
        }
        .padding(10)
        .background(Theme.panel, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Theme.stroke))
    }

    private func lightTrack(_ name: String, _ light: RelightLocalLight,
                            _ key: WritableKeyPath<RelightLocalLight, Animated<Double>>,
                            _ range: ClosedRange<Double>, _ unit: String) -> some View {
        let time = state.currentTime
        let track = light[keyPath: key]
        return TSNumberRow(title: name, value: track.value(at: time), range: range, step: 1, unit: unit,
                           key: (track.hasKeyframe(at: time), track.isAnimated, {
                               edit(light.id, "Key \(name)") { $0[keyPath: key].toggleKeyframe(at: time) }
                           }), onBegin: { state.beginPanelGesture(name) },
                           onChange: { value in edit(light.id, name) { $0[keyPath: key].set(value, at: time) } },
                           onEnd: state.endPanelGesture)
    }

    private func edit(_ id: UUID, _ label: String, _ change: (inout RelightLocalLight) -> Void) {
        state.editRelightLight(layer.id, id, label: label, change)
    }

    private func shapeControl(_ title: String, _ surface: RelightSurface, _ key: WritableKeyPath<RelightSurface, Double?>,
                              fallback: Double, range: ClosedRange<Double> = 0...100) -> some View {
        surfaceRow(title, (surface[keyPath: key] ?? fallback) * 100, range, "%") { value in
            set(title) { $0[keyPath: key] = value / 100 }
        }
    }

    private var comparison: some View {
        VStack(alignment: .leading, spacing: 6) {
            TSSegmented(options: [(nil, "Composite"), (.split, "Split"), (.depth, "Depth")],
                        selection: state.relightPreview, label: "Relight Preview") { state.relightPreview = $0 }
            TSSegmented(options: [(.normals, "Normals"), (.matte, "Matte"), (.baseColor, "Base")],
                        selection: state.relightPreview, label: "Relight Pass") { state.relightPreview = $0 }
            TSSegmented(options: [(.rawDepth, "Raw Z"), (.diffuse, "Diffuse"), (.specular, "Specular")],
                        selection: state.relightPreview, label: "Inspect Lighting") { state.relightPreview = $0 }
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
                TSButton(title: "Light This Layer", icon: "lightbulb", filled: true) {
                    if material.localLights?.isEmpty != false && !layer.isLocked { addLight(.point) }
                    else { tab = .light }
                }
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
        guard material.hasSurface, !layer.isLocked, (material.localLights?.count ?? 0) < 6 else { return }
        let light = RelightLocalLight.starter(type: type, size: layer.size.value(at: state.currentTime),
                                             number: (material.localLights?.count ?? 0) + 1)
        set("Add Local Relight Light") {
            $0.enabled = true
            if $0.localLights == nil {
                $0.sceneLights = false
                $0.localLights = []
            }
            $0.localLights?.append(light)
        }
        tab = .light
        state.relightLightID = light.id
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
                showPass(.normals)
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
        showPass(.normals)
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
            ValueScrubber(value: value, range: range, step: 1, unit: unit, onBegin: { state.beginPanelGesture(title) },
                          onChange: change, onEnd: state.endPanelGesture)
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

/// Intersect the light's world-space reach sphere with the artwork plane. The
/// local outline can be an ellipse when a layer or its parent is stretched.
enum RelightReach {
    static func outline(_ light: RelightLocalLight, layer: Layer, time: Double) -> [Vec2] {
        let radius = light.options.reachGuide(at: time)
        guard radius.isFinite, radius > 0 else { return [] }
        let world = Renderer.relightWorld(layer, time: time)
        guard abs(world.determinant) > 1e-10 else { return [] }
        let u = SIMD3(world[0].x, world[0].y, world[0].z)
        let v = SIMD3(world[1].x, world[1].y, world[1].z)
        let normal = simd_normalize(simd_cross(u, v))
        let xy = light.position.value(at: time)
        let offset = world * SIMD4(0, 0, -light.elevation.value(at: time), 0)
        let delta = SIMD3(offset.x, offset.y, offset.z)
        let height = simd_dot(delta, normal)
        guard let section = LightReachGeometry.section(radius: radius, lightZ: height, planeZ: 0) else { return [] }
        let center = delta - normal * height
        let x = simd_normalize(u)
        let y = simd_cross(normal, x)
        let inverse = world.inverse
        return (0...36).map { sample in
            let angle = Double(sample) * .pi / 18
            let shift = center + (x * cos(angle) + y * sin(angle)) * section
            let local = inverse * SIMD4(shift, 0)
            return xy + Vec2(local.x, local.y)
        }
    }
}

/// Handles stay on the artwork's XY plane. Height is edited independently in the inspector.
struct RelightCanvasControls: View {
    @ObservedObject var state: EditorState
    let fit: CGRect
    @State private var drag: Drag?
    @GestureState private var touching = false

    private struct Drag {
        let offset: Vec2
        let inverse: simd_double3x3
        let light: UUID
        let aim: Bool
    }

    private func placement(of id: UUID) -> (matrix: simd_double3x3, layer: Layer, near: Double)? {
        let time = state.currentTime
        let view = state.canvasViewProject(state.live.project ?? state.project)
        let posed = Renderer.resolveParenting(ExpressionResolver.resolve(view, time: time), time: time)
        guard let layer = posed.layers.first(where: { $0.id == id }) else { return nil }
        let camera = Renderer.activeCamera(posed, time: time)
        let matrix = Renderer.placementMatrix(layer, camera: camera, time: time, renderScale: 1)
        guard abs(matrix.determinant) > 1e-10 else { return nil }
        return (matrix, layer, layer.is3D ? max(1, abs(camera.zoom) * 0.01) : 0)
    }

    var body: some View {
        if let id = state.selectedLayerID,
           let layer = (state.live.project ?? state.project).layers.first(where: { $0.id == id }),
           let light = layer.relight?.localLights?.first(where: { $0.id == state.relightLightID }),
           let placement = placement(of: id), fit.width > 0 {
            let matrix = placement.matrix
            let time = state.currentTime
            let s = fit.width / CGFloat(max(state.project.width, 1))
            let xy = light.position.value(at: time)
            let aim = light.target.value(at: time)
            let origin = point(xy, matrix: matrix, scale: s, near: placement.near)
            let target = light.options.type == .spot ? point(aim, matrix: matrix, scale: s, near: placement.near) : nil
            let outline = RelightReach.outline(light, layer: placement.layer, time: time)
            ZStack {
                Canvas { context, size in
                    if let origin, let target {
                        context.stroke(ViewportStroke.path([origin, target], in: size), with: .color(Theme.warning),
                                       style: StrokeStyle(lineWidth: 1.4, dash: [5, 4]))
                    }
                    if !outline.isEmpty {
                        let points = outline.map { point($0, matrix: matrix, scale: s, near: placement.near) }
                        context.stroke(ViewportStroke.path(points, in: size), with: .color(Theme.playhead),
                                       style: StrokeStyle(lineWidth: 1.2, dash: [4, 3]))
                    }
                }.allowsHitTesting(false)
                if let origin {
                    handle(isAim: false, position: origin, value: xy, layer: layer, light: light, matrix: matrix, scale: s)
                }
                if let target {
                    handle(isAim: true, position: target, value: aim, layer: layer, light: light, matrix: matrix, scale: s)
                }
            }
            .coordinateSpace(name: "relightCanvas")
            .onChange(of: touching) { _, active in if !active { finish() } }
            .onDisappear { finish() }
        }
    }

    private func point(_ local: Vec2, matrix: simd_double3x3, scale: CGFloat, near: Double) -> CGPoint? {
        let q = matrix * SIMD3(local.x, local.y, 1)
        guard q.z.isFinite, q.z > near else { return nil }
        let x = fit.minX + CGFloat(q.x / q.z) * scale
        let y = fit.minY + CGFloat(q.y / q.z) * scale
        guard x.isFinite, y.isFinite, abs(x) < 1e6, abs(y) < 1e6 else { return nil }
        return CGPoint(x: x, y: y)
    }

    private func handle(isAim: Bool, position: CGPoint, value: Vec2, layer: Layer, light: RelightLocalLight,
                        matrix: simd_double3x3, scale: CGFloat) -> some View {
        Image(systemName: isAim ? "scope" : "lightbulb.fill")
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(isAim ? Theme.warning : Theme.stage)
            .frame(width: 26, height: 26)
            .background(isAim ? Theme.stage : Theme.warning, in: Circle())
            .overlay(Circle().strokeBorder(Theme.warning, lineWidth: 1))
            .frame(width: 44, height: 44).contentShape(Rectangle())
            .position(position)
            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .named("relightCanvas"))
                .updating($touching) { _, active, _ in active = true }
                .onChanged { input in
                    guard !layer.isLocked else { return }
                    func comp(_ point: CGPoint) -> Vec2 {
                        Vec2(Double((point.x - fit.minX) / scale), Double((point.y - fit.minY) / scale))
                    }
                    if drag == nil {
                        let inverse = matrix.inverse
                        guard let start = LayerPlacement.projected(comp(input.startLocation), by: inverse),
                              start.x.isFinite, start.y.isFinite else { return }
                        drag = Drag(offset: value - start, inverse: inverse, light: light.id, aim: isAim)
                        state.beginPanelGesture(isAim ? "Aim Local Light" : "Move Local Light")
                    }
                    guard let drag, drag.light == light.id, drag.aim == isAim,
                          let point = LayerPlacement.projected(comp(input.location), by: drag.inverse) else { return }
                    let next = point + drag.offset
                    guard next.x.isFinite, next.y.isFinite, abs(next.x) <= 1e7, abs(next.y) <= 1e7 else { return }
                    state.editRelightLight(layer.id, light.id, label: isAim ? "Aim Local Light" : "Move Local Light") {
                        if isAim { $0.target.set(next, at: state.currentTime) }
                        else { $0.position.set(next, at: state.currentTime) }
                    }
                }
                .onEnded { _ in finish() })
            .accessibilityLabel(isAim ? "Aim Local Spot" : "Move Local Light Position")
    }

    private func finish() {
        guard drag != nil else { return }
        drag = nil
        state.endPanelGesture()
    }
}

extension EditorState {
    func editRelightLight(_ owner: UUID, _ light: UUID, label: String, _ change: (inout RelightLocalLight) -> Void) {
        mutate(label) { project in
            guard let index = project.layers.firstIndex(where: { $0.id == owner && !$0.isLocked }),
                  let slot = project.layers[index].relight?.localLights?.firstIndex(where: { $0.id == light }) else { return }
            if var value = project.layers[index].relight?.localLights?[slot] {
                change(&value)
                project.layers[index].relight?.localLights?[slot] = value
            }
        }
    }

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
        let sourceName = layer.mediaFile
        guard layer.supportsRelight, !layer.isLocked else { throw RelightImportError.layerChanged }
        let opened = url.startAccessingSecurityScopedResource()
        defer { if opened { url.stopAccessingSecurityScopedResource() } }
        let ext = url.pathExtension.lowercased()
        guard !ext.isEmpty else { throw RelightImportError.incompatible }
        let movie = UTType(filenameExtension: ext)?.conforms(to: .movie) == true
        let width: Double, height: Double, passWidth: Double, passHeight: Double
        switch layer.content {
        case .image(_, let w, let h), .video(_, let w, let h, _): width = Double(w); height = Double(h)
        case _ where layer.isRelightContainer:
            let size = layer.groupCanvasSize ?? layer.size.value(at: currentTime)
            width = size.x; height = size.y
        default: throw RelightImportError.layerChanged
        }
        if movie {
            guard !layer.isImage, let sourceName else { throw RelightImportError.incompatible }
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
              abs(passHeight * width / height - passWidth) <= 1.5 else {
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
