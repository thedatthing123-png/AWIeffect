import SwiftUI

extension EditorState {
    func addCamera(spatial: Bool = false, startingAt: Double = 0) {
        mutate("Add Camera") { p in
            var l = p.makeLayer(name: "Camera \(p.layers.filter { $0.content == .camera }.count + 1)", content: .camera, size: Vec2(1, 1))
            let zoom = CameraState.defaultZoom(p)
            l.transform.positionZ = Animated(-zoom)
            l.camera = CameraOptions(zoom: Animated(zoom), focusDistance: Animated(zoom))
            // Alight Motion-style: a new camera is a 2D camera that films the whole scene. In a 3D scene it can be
            // switched to a 3D camera (Lens & 3D).
            l.camera?.affects2D = !spatial && !p.layers.contains { $0.is3D }
            l.tag = .amber
            l.inPoint = p.insertionTime(startingAt)
            p.layers.insert(l, at: 0)
            selectedLayerID = l.id
        }
        cameraView = true
        panel = .transform
    }
}

extension EditorState {
    static func isLightingArtwork(_ layer: Layer) -> Bool {
        !layer.isAudioOnly && !layer.isNull && layer.content != .camera && layer.content != .light
            && layer.content != .adjustment
    }

    /// Adds a light without changing the composition geometry.
    @discardableResult
    func addLight(_ type: LightType = .spot, select: Bool = true, intensity: Double = 100, startingAt: Double = 0) -> UUID {
        let id = UUID()
        mutate("Add Light") { p in
            var l = p.makeLayer(name: "\(type.title) Light", content: .light, size: Vec2(1, 1))
            l.transform.position = Animated(Vec2(Double(p.width) * 0.5, Double(p.height) * 0.5))
            l.transform.positionZ = Animated(-CameraState.defaultZoom(p) * 0.6)
            l.id = id
            l.light = LightOptions(type: type, intensity: Animated(intensity))
            l.tag = .amber
            l.inPoint = p.insertionTime(startingAt)
            p.layers.insert(l, at: 0)
            if select { selectedLayerID = l.id }
            for i in p.layers.indices where select && Self.isLightingArtwork(p.layers[i]) {
                if !p.layers[i].is3D && p.layers[i].receivesLightOverride == nil {
                    p.layers[i].receivesLightOverride = true
                }
            }
        }
        if select { panel = .threeD }
        return id
    }
}

extension EditorState {
    nonisolated static func zoom(forFocalLength mm: Double, compWidth: Int) -> Double { Double(compWidth) * mm / 36 }
    nonisolated static func focalLength(zoom: Double, compWidth: Int) -> Double { zoom * 36 / Double(max(1, compWidth)) }

    /// Never replace intervening keys or change the outgoing timing of a held frame.
    func focusPullEnd(for layer: Layer, duration: Double) -> Double? {
        let start = currentTime
        guard let track = layer.camera?.focusDistance, !track.hasActiveExpression, !layer.isLocked,
              layer.isActive(at: start), Self.cameraIs3D(layer), project.fps.isFinite, project.fps > 0,
              duration.isFinite, duration > 0 else { return nil }
        let end = project.snapToFrame(start + max(project.frameDuration, duration))
        guard end > start, layer.isActive(at: end), end < project.duration,
              !track.keyframes.contains(where: { $0.time > start + keyframeTimeEpsilon && $0.time < end - keyframeTimeEpsilon })
        else { return nil }
        if let index = track.keyframeIndex(at: start), track.keyframes[index].interpolation == .hold { return nil }
        return end
    }

    /// Resolve the camera and subject at the landing frame. A different camera may be
    /// on top in the timeline, and both the selected lens and its subject can be moving.
    @discardableResult
    func focusCamera(on id: UUID, pullDuration: Double = 0) -> Bool {
        let start = currentTime
        guard let ci = selectedIndex, let selected = selectedLayer, selected.content == .camera,
              !selected.isLocked, var options = selected.camera, selected.isActive(at: start),
              pullDuration.isFinite, pullDuration >= 0 else { return false }
        let end: Double
        if pullDuration > 0 {
            guard let landing = focusPullEnd(for: selected, duration: pullDuration) else { return false }
            end = landing
        } else {
            end = start
        }
        let scoped = SmoothScene.applying(to: project, at: end)
        var resolved = Renderer.resolveParenting(ExpressionResolver.resolve(scoped, time: end), time: end)
        guard let target = resolved.layers.first(where: { $0.id == id }), target.isActive(at: end),
              Self.isSceneArtwork(target), pullDuration == 0 || target.is3D,
              let lens = resolved.layers.first(where: { $0.id == selected.id }) else { return false }
        // Keep the entire scene for parenting, then isolate this camera for projection.
        resolved.layers = [lens]
        let camera = Renderer.activeCamera(resolved, time: end)
        let distance = Renderer.layerDepth(target, camera: camera, time: end)
        guard distance.isFinite, distance > max(1, abs(camera.zoom) * 0.01) else { return false }
        if pullDuration > 0 && !options.focusDistance.hasKeyframe(at: start) {
            let original = options.focusDistance.value(at: start)
            guard original.isFinite else { return false }
            options.focusDistance.insertKeyframe(Keyframe(time: start, value: original, interpolation: .bezier))
        }
        options.depthOfField = true
        options.focusDistance.set(distance, at: end)
        let label = pullDuration > 0 ? "Pull Focus to" : "Focus on"
        mutate("\(label) \(target.name)") { $0.layers[ci].camera = options }
        return true
    }
}

/// 3D layer switch + Z / X / Y controls, and camera options for camera layers.
struct ThreeDPanel: View {
    @ObservedObject var state: EditorState

    var body: some View {
        if let layer = state.selectedLayer, layer.content == .light, layer.light != nil {
            LiveReader(live: state.live) { live in
                LightingStudio(state: state, authoredLayer: layer, liveLayer: live?.layers.first(where: { $0.id == layer.id }))
            }.id(layer.id)
        } else {
            geometryPanel
        }
    }

    private var geometryPanel: some View {
        VStack(spacing: 0) {
            PanelHeader(state: state, title: state.selectedLayer?.content == .camera ? "Camera" : "3D")
            if let l = state.selectedLayer {
                let t = state.currentTime
                ScrollView {
                    VStack(spacing: 8) {
                        if l.content == .camera {
                            SmoothSceneControls(state: state, layer: l)
                        }
                        if l.content == .adjustment {
                            Text("Adjustment layers apply their effects in 2D to everything below them.").font(.caption).foregroundStyle(Theme.textDim)
                        }
                        if l.content != .camera && l.content != .light && l.content != .adjustment {
                            Toggle("3D Layer", isOn: Binding(get: { l.is3D }, set: { b in
                                state.mutate("3D Layer") { p in if let i = state.selectedIndex { p.layers[i].is3D = b } }
                            }))
                            .tint(Theme.accent).foregroundStyle(Theme.text)
                        }
                        SpatialRepeaterPanel(state: state, layer: l).id(l.id)
                        if l.content != .camera && l.content != .model && l.content != .light && l.content != .adjustment {
                            Button { state.makeSelected3DObject() } label: {
                                Label(Self.convertTitle(l), systemImage: "cube.transparent.fill").frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.borderedProminent).tint(Theme.accent)
                            .accessibilityLabel("Make 3D Object")
                        }
                        if l.is3D && l.content != .camera && l.content != .light {
                            HStack {
                                Toggle("Casts Shadows", isOn: Binding(get: { l.castsShadows }, set: { b in
                                    state.mutate("Casts Shadows") { p in if let i = state.selectedIndex { p.layers[i].castsShadows = b } }
                                })).tint(Theme.accent)
                                Toggle("Accepts Shadows", isOn: Binding(get: { l.acceptsShadows }, set: { b in
                                    state.mutate("Accepts Shadows") { p in if let i = state.selectedIndex { p.layers[i].acceptsShadows = b } }
                                })).tint(Theme.accent)
                            }
                            .font(.system(size: 13)).foregroundStyle(Theme.text)
                        }
                        if l.is3D && l.content != .camera && l.content != .model && l.content != .light {
                            row("Extrude", l.extrude.value(at: t), 0...600, anim: l.extrude,
                                set: { v in state.mutateLayer { $0.extrude.set(v, at: t) } },
                                keyed: { state.mutateLayer { $0.extrude.toggleKeyframe(at: t) } })
                        }
                        if l.is3D || l.content == .camera || l.content == .light {
                            row("Position Z", l.transform.positionZ.value(at: t), -6000...6000, anim: l.transform.positionZ, precisionTravel: 240,
                                set: { v in state.mutateLayer { $0.transform.positionZ.set(v, at: t) } },
                                keyed: { state.toggleKeyframe(.positionZ) })
                            row("X Rotation", l.transform.rotationX.value(at: t), -360...360, anim: l.transform.rotationX,
                                set: { v in state.mutateLayer { $0.transform.rotationX.set(v, at: t) } },
                                keyed: { state.mutateLayer { $0.transform.rotationX.toggleKeyframe(at: t) } })
                            row("Y Rotation", l.transform.rotationY.value(at: t), -360...360, anim: l.transform.rotationY,
                                set: { v in state.mutateLayer { $0.transform.rotationY.set(v, at: t) } },
                                keyed: { state.mutateLayer { $0.transform.rotationY.toggleKeyframe(at: t) } })
                            if let depth = l.transform.sourceDepth {
                                row("Anchor Z", depth.anchor.value(at: t), -6000...6000, anim: depth.anchor,
                                    set: { v in state.mutateLayer { $0.transform.sourceDepth?.anchor.set(v, at: t) } },
                                    keyed: { state.mutateLayer { $0.transform.sourceDepth?.anchor.toggleKeyframe(at: t) } })
                                row("Scale Z %", depth.scale.value(at: t), -500...500, anim: depth.scale,
                                    set: { v in state.mutateLayer { $0.transform.sourceDepth?.scale.set(v, at: t) } },
                                    keyed: { state.mutateLayer { $0.transform.sourceDepth?.scale.toggleKeyframe(at: t) } })
                            }
                            if let angles = l.transform.sourceOrientation {
                                SourceOrientationRows(state: state, angles: angles)
                            }
                        }
                        if l.content == .camera, let c = l.camera {
                            CameraModeSwitch(state: state, layer: l)
                            if c.affects2D {
                                // 2D lens: zoom = how close the shot is (100% = the whole frame).
                                row("Zoom %", l.transform.scale.value(at: t).x, 10...1000, anim: { var a = Animated(l.transform.scale.staticValue.x); a.keyframes = l.transform.scale.keyframes.map { Keyframe(time: $0.time, value: $0.value.x) }; return a }(),
                                    set: { v in state.mutateLayer { $0.transform.scale.set(Vec2(v, v), at: t) } },
                                    keyed: { state.mutateLayer { $0.transform.scale.toggleKeyframe(at: t) } })
                                Text("Depth of field needs the 3D camera (it blurs layers by their distance).").font(.caption).foregroundStyle(Theme.textDim)
                            } else {
                                // 3D lens: focal length. Low = wide angle (strong depth), high = telephoto.
                                row("Lens (focal)", c.lensZoom(at: t), 100...8000, anim: c.zoom,
                                    set: { v in state.mutateLayer { $0.camera?.zoom.set(v, at: t) } },
                                    keyed: { state.mutateLayer { $0.camera?.zoom.toggleKeyframe(at: t) } })
                                Text("Low = wide angle, high = telephoto (zoomed in, flatter depth).").font(.caption).foregroundStyle(Theme.textDim)
                        // Like a real lens on a full-frame camera (AE uses the same 36 mm film width).
                        // Three per row, 44 pt each.
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 3), spacing: 6) {
                            ForEach([18.0, 24, 35, 50, 85, 135], id: \.self) { mm in
                                Button {
                                    state.mutate("Lens \(Int(mm)) mm") { p in
                                        if let i = state.selectedIndex { p.layers[i].camera?.zoom.set(EditorState.zoom(forFocalLength: mm, compWidth: p.width), at: t) }
                                    }
                                } label: {
                                    Text("\(Int(mm)) mm").font(.system(size: 12, weight: .bold)).frame(maxWidth: .infinity, minHeight: 44)
                                        .background(RoundedRectangle(cornerRadius: 8).fill(abs(EditorState.focalLength(zoom: c.lensZoom(at: t), compWidth: state.project.width) - mm) < 0.5 ? Theme.accent : Theme.raised))
                                        .foregroundStyle(Theme.text)
                                }
                            }
                        }
                        Text(String(format: "%.0f mm lens", EditorState.focalLength(zoom: c.lensZoom(at: t), compWidth: state.project.width)))
                            .font(.caption).foregroundStyle(Theme.textDim)
                            }
                            Text("Effects on this camera (shake, glitch, grade…) apply to the whole shot.")
                                .font(.caption).foregroundStyle(Theme.textDim)
                            Toggle("Depth of Field", isOn: Binding(get: { c.depthOfField }, set: { b in
                                state.mutate("Depth of Field") { p in if let i = state.selectedIndex { p.layers[i].camera?.depthOfField = b } }
                            }))
                            .tint(Theme.accent).foregroundStyle(Theme.text)
                            if c.depthOfField {
                                row("Focus Distance", c.focusDistance.value(at: t), 10...10000, anim: c.focusDistance,
                                    set: { v in state.mutateLayer { $0.camera?.focusDistance.set(v, at: t) } },
                                    keyed: { state.mutateLayer { $0.camera?.focusDistance.toggleKeyframe(at: t) } })
                                // Tap the layer on the canvas (like Link) instead of hunting for its name.
                                Button { state.pickCameraFocus() } label: {
                                    Label("Focus on a Layer (tap it)", systemImage: "hand.tap").font(.system(size: 13, weight: .semibold))
                                        .frame(maxWidth: .infinity, minHeight: 44).background(RoundedRectangle(cornerRadius: 9).fill(Theme.raised)).foregroundStyle(Theme.text)
                                }
                                .buttonStyle(.plain)
                                .disabled(l.isLocked || !l.isActive(at: t))
                                row("Aperture", c.aperture.value(at: t), 0...400, anim: c.aperture,
                                    set: { v in state.mutateLayer { $0.camera?.aperture.set(v, at: t) } },
                                    keyed: { state.mutateLayer { $0.camera?.aperture.toggleKeyframe(at: t) } })
                                row("Blur Level", c.blurLevel.value(at: t), 0...300, anim: c.blurLevel,
                                    set: { v in state.mutateLayer { $0.camera?.blurLevel.set(v, at: t) } },
                                    keyed: { state.mutateLayer { $0.camera?.blurLevel.toggleKeyframe(at: t) } })
                                if !c.affects2D {
                                    CameraFocusPull(state: state, camera: l).id(l.id)
                                }
                            }
                            Text("Move the camera with Position (X/Y) and Z, turn it with the rotations. 3D layers sort by depth automatically.")
                                .font(.caption).foregroundStyle(Theme.textDim)
                        }
                    }
                    .padding(.horizontal, 12).padding(.bottom, 14)
                }
            }
        }
    }

    static func convertTitle(_ l: Layer) -> String {
        if l.isGroup { return "Make Live 3D Group" }
        switch l.content {
        case .precomp: return "Make Live 3D Composition"
        case .shape: return "Make 3D Object (extrude shape)"
        case .text: return "Make 3D Text Object"
        case .image: return l.drawingID != nil ? "Make Drawing 3D (extrude)" : "Make Image 3D (cut-out extrude)"
        default: return "Make 3D (thick card)"
        }
    }

    private func row(_ title: String, _ v: Double, _ r: ClosedRange<Double>, anim: Animated<Double>? = nil, precisionTravel: Double? = nil, set: @escaping (Double) -> Void,
                     keyed: @escaping () -> Void) -> some View {
        HStack(spacing: 6) {
            let t = state.currentTime
            KeyframeDiamond(filled: anim?.keyframes.contains { abs($0.time - t) < 1e-4 } ?? false, animated: anim?.isAnimated ?? false) {
                state.beginEdit("Keyframe \(title)"); keyed(); state.endEdit()
            }
            Text(title).font(.system(size: 12)).foregroundStyle(Theme.text).frame(width: 92, alignment: .leading)
            ValueScrubber(value: v, range: r, step: precisionTravel == nil ? 0 : 0.1, onBegin: { state.beginEdit(title) }, onChange: set, onEnd: { state.endEdit() }, allowBeyond: true, precisionTravel: precisionTravel)
        }
    }
}

private struct CameraFocusPull: View {
    @ObservedObject var state: EditorState
    let camera: Layer
    @State private var duration = 0.5
    @State private var failedTarget: String?

    var body: some View {
        let end = state.focusPullEnd(for: camera, duration: duration)
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Pull Focus").font(.subheadline.weight(.semibold))
                ValueScrubber(value: duration, range: 0.01...10, step: 0.01, unit: " s",
                              onChange: { duration = $0; failedTarget = nil }, controlHeight: 44)
                    .accessibilityLabel("Focus Pull Duration")
            }
            if let end {
                let targets = state.project.layers.filter { $0.is3D && EditorState.isSceneArtwork($0) && $0.isActive(at: end) }
                Text(targets.isEmpty ? "No 3D layers are visible at the end of the pull." :
                        String(format: "Tap a layer to key focus from here to its depth at %.2f s.", end))
                    .font(.caption).foregroundStyle(Theme.textDim)
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: 6) {
                        ForEach(targets) { target in
                            Button {
                                failedTarget = state.focusCamera(on: target.id, pullDuration: duration) ? nil : target.name
                            } label: {
                                Label(target.name, systemImage: "scope").lineLimit(1)
                                    .font(.caption.weight(.semibold))
                                    .padding(.horizontal, 12).frame(minHeight: 44)
                                    .background(Theme.raised, in: RoundedRectangle(cornerRadius: 8))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }.frame(height: 44)
                if let failedTarget {
                    Text("Check that \(failedTarget) is in front of this camera at the end of the pull.")
                        .font(.caption).foregroundStyle(Theme.warning)
                }
            } else {
                Text(camera.camera?.focusDistance.hasActiveExpression == true ?
                     "Disable the Focus Distance expression to key a pull." :
                     "Use an unlocked, active camera. End before the camera cuts and avoid crossing focus keys or starting on a hold.")
                    .font(.caption).foregroundStyle(Theme.textDim)
            }
        }
        .foregroundStyle(Theme.text)
        .onChange(of: state.currentTime) { _, _ in failedTarget = nil }
    }
}

/// Imported local orientation is independent of the ordinary rotation channels.
struct SourceOrientationRows: View {
    @ObservedObject var state: EditorState
    let angles: SourceOrientation

    var body: some View {
        Group {
            axis("Orientation X", \.x)
            axis("Orientation Y", \.y)
            axis("Orientation Z", \.z)
        }
    }

    private func axis(_ title: String, _ key: WritableKeyPath<SourceOrientation, Animated<Double>>) -> some View {
        let t = state.currentTime, track = angles[keyPath: key]
        return HStack(spacing: 6) {
            KeyframeDiamond(filled: track.keyframes.contains { abs($0.time - t) < 1e-4 }, animated: track.isAnimated) {
                state.beginEdit("Keyframe \(title)")
                state.mutateLayer { $0.transform.sourceOrientation?[keyPath: key].toggleKeyframe(at: t) }
                state.endEdit()
            }
            Text(title).font(.system(size: 12)).foregroundStyle(Theme.text).frame(width: 92, alignment: .leading)
            ValueScrubber(value: track.value(at: t), range: -360...360, step: 0,
                          onBegin: { state.beginEdit(title) },
                          onChange: { v in state.mutateLayer { $0.transform.sourceOrientation?[keyPath: key].set(v, at: t) } },
                          onEnd: { state.endEdit() }, allowBeyond: true)
        }
    }
}
