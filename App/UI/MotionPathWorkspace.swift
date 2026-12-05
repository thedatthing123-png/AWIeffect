import SwiftUI
import simd

enum MotionPathCaptureMode: Equatable {
    case draw(Double)
    case record

    var title: String {
        switch self {
        case .draw: return "Draw on the canvas"
        case .record: return "Drag to record timing"
        }
    }
}

enum MotionPathPlane: String, CaseIterable, Codable {
    case front = "XY", top = "XZ", side = "ZY"

    func project(_ xy: Vec2, depth: Double, referenceZ: Double, size: Vec2) -> Vec2 {
        switch self {
        case .front: return xy
        case .top: return Vec2(xy.x, depth - referenceZ + size.y / 2)
        case .side: return Vec2(depth - referenceZ + size.x / 2, xy.y)
        }
    }

    func unproject(_ point: Vec2, xy: Vec2, depth: Double, referenceZ: Double, size: Vec2) -> (Vec2, Double) {
        switch self {
        case .front: return (point, depth)
        case .top: return (Vec2(point.x, xy.y), point.y + referenceZ - size.y / 2)
        case .side: return (Vec2(xy.x, point.y), point.x + referenceZ - size.x / 2)
        }
    }
}

/// Converts between the camera transform's parent space and the path editing plane.
struct CameraPathCoordinates {
    let layer: Layer
    let project: Project
    let plane: MotionPathPlane
    let referenceZ: Double

    private func parent(at time: Double) -> simd_double3x3 {
        guard let id = layer.parentID else { return matrix_identity_double3x3 }
        return Renderer.parentAffine(id, in: project, time: time)?.m ?? matrix_identity_double3x3
    }

    func point(at time: Double, evaluated: Bool = false) -> Vec2? {
        let transform = layer.transform
        let follow = evaluated ? transform.positionFollow : nil
        let local = follow?.position(transform.position, at: time, anchor: layer.inPoint) ?? transform.position.value(at: time)
        guard let xy = LayerPlacement.projected(local, by: parent(at: time)) else { return nil }
        let z = (follow?.depth(transform.positionZ, at: time) ?? transform.positionZ.value(at: time))
            + Renderer.chainZ(layer.parentID, in: project, time: time)
        return plane.project(xy, depth: z, referenceZ: referenceZ, size: Vec2(Double(project.width), Double(project.height)))
    }

    func values(at point: Vec2, time: Double) -> (Vec2, Double)? {
        let matrix = parent(at: time)
        guard abs(matrix.determinant) > 1e-10,
              let xy = LayerPlacement.projected(layer.transform.position.value(at: time), by: matrix) else { return nil }
        let parentZ = Renderer.chainZ(layer.parentID, in: project, time: time)
        let mapped = plane.unproject(point, xy: xy, depth: layer.transform.positionZ.value(at: time) + parentZ,
                                     referenceZ: referenceZ, size: Vec2(Double(project.width), Double(project.height)))
        guard let local = LayerPlacement.projected(mapped.0, by: matrix.inverse) else { return nil }
        return (local, mapped.1 - parentZ)
    }
}

struct CameraPathOverlay: View {
    @ObservedObject var state: EditorState
    let layer: Layer
    let fit: CGRect
    @State private var dragTime: Double?

    var body: some View {
        let view = state.canvasViewProject(state.project)
        let plane = EditorState.cameraIs3D(layer) ? state.motionPathPlane : .front
        let referenceZ = layer.transform.positionZ.staticValue + Renderer.chainZ(layer.parentID, in: view, time: layer.inPoint)
        let mapping = CameraPathCoordinates(layer: layer, project: view, plane: plane, referenceZ: referenceZ)
        let times = Array(Set(layer.transform.position.keyframes.map(\.time) + layer.transform.positionZ.keyframes.map(\.time))).sorted()
        let scale = fit.width / CGFloat(max(view.width, 1))
        if scale > 0, let first = times.first, let last = times.last, last > first {
            let visibleKeys = times.indices.filter { $0 % max(1, (times.count + 239) / 240) == 0 || $0 == times.count - 1 }
            ZStack {
                Canvas { ctx, size in
                    let steps = Int(min(180, max(2, (last - first) * 30)))
                    let samples = (0...steps).map { first + (last - first) * Double($0) / Double(steps) }
                    func trace(_ evaluated: Bool) -> Path {
                        ViewportStroke.path(samples.map { t in
                            mapping.point(at: t, evaluated: evaluated).map { screen($0, scale: scale) }
                        }, in: size)
                    }
                    ctx.stroke(trace(false), with: .color(.white.opacity(0.8)), style: StrokeStyle(lineWidth: 1.3, dash: [4, 3]))
                    if layer.transform.positionFollow != nil {
                        ctx.stroke(trace(true), with: .color(Theme.playhead), lineWidth: 2)
                    }
                }.allowsHitTesting(false)
                ForEach(visibleKeys, id: \.self) { index in
                    let time = times[index]
                    if let point = mapping.point(at: time) {
                        Circle().fill(Theme.playhead)
                            .overlay(Circle().stroke(Theme.background, lineWidth: 1))
                            .frame(width: 10, height: 10)
                            .frame(width: 34, height: 34).contentShape(Rectangle())
                            .position(screen(point, scale: scale))
                            .gesture(DragGesture(minimumDistance: 2, coordinateSpace: .named("cameraPath"))
                                .onChanged { value in
                                    guard !layer.isLocked, dragTime == nil || dragTime == time else { return }
                                    let p = Vec2(Double((value.location.x - fit.minX) / scale), Double((value.location.y - fit.minY) / scale))
                                    guard let (xy, depth) = mapping.values(at: p, time: time) else { return }
                                    if dragTime == nil { state.beginPanelGesture("Move Camera Path Point"); dragTime = time }
                                    state.mutate("Move Camera Path Point") { project in
                                        guard let i = project.layers.firstIndex(where: { $0.id == layer.id }) else { return }
                                        var transform = project.layers[i].transform
                                        if let key = transform.position.keyframeIndex(at: time) { transform.position.keyframes[key].value = xy }
                                        else { transform.position.insertKeyframe(Keyframe(time: time, value: xy)) }
                                        if plane != .front {
                                            if let key = transform.positionZ.keyframeIndex(at: time) { transform.positionZ.keyframes[key].value = depth }
                                            else { transform.positionZ.insertKeyframe(Keyframe(time: time, value: depth)) }
                                        }
                                        project.layers[i].transform = transform
                                    }
                                }
                                .onEnded { _ in finish() })
                            .accessibilityLabel("Camera path point \(index + 1)")
                    }
                }
            }
            .coordinateSpace(name: "cameraPath")
            .onDisappear { finish() }
        }
    }

    private func screen(_ point: Vec2, scale: CGFloat) -> CGPoint {
        CGPoint(x: fit.minX + CGFloat(point.x) * scale, y: fit.minY + CGFloat(point.y) * scale)
    }

    private func finish() {
        guard dragTime != nil else { return }
        dragTime = nil
        state.endPanelGesture()
    }
}

struct MotionPathRange: Codable, Equatable {
    var start: Double
    var end: Double
    var matchEnds = true
}

struct MotionPathSource: Codable, Equatable {
    struct Sample: Codable, Equatable {
        let time: Double
        let position: Vec2
        let depth: Double
    }

    let samples: [Sample]
    let start: Double
    let end: Double
    let plane: MotionPathPlane
    let scope: MotionPathRange?

    func retimed(_ operation: AnimationTraversal.Operation) -> Self {
        let map: (Double) -> Double
        switch operation {
        case .shift(let delta): map = { $0 + delta }
        case .scaleTime(let origin, let scale): map = { origin + ($0 - origin) * scale }
        case .reverse(let sum): map = { sum - $0 }
        default: return self
        }
        let mapped = samples.map { Sample(time: map($0.time), position: $0.position, depth: $0.depth) }
        let lower = min(map(start), map(end)), upper = max(map(start), map(end))
        let scope = scope.map { MotionPathRange(start: min(map($0.start), map($0.end)),
                                                end: max(map($0.start), map($0.end)), matchEnds: $0.matchEnds) }
        return Self(samples: mapped.sorted { $0.time < $1.time }, start: lower, end: upper, plane: plane, scope: scope)
    }

    func apply(to transform: inout LayerTransform, fps: Double, smoothing: Double, ease: Bool = false) {
        transform.position = MotionPathTake.replacing(transform.position, with: samples.map { ($0.time, $0.position) },
                                                       from: start, through: end, fps: fps, range: scope, smooth: smoothing, ease: ease)
        if plane != .front {
            transform.positionZ = MotionPathTake.replacing(transform.positionZ, with: samples.map { ($0.time, $0.depth) },
                                                            from: start, through: end, fps: fps, range: scope, smooth: smoothing, ease: ease)
        }
    }
}

struct MotionPathShot: Equatable {
    let mode: MotionPathCaptureMode
    var range: MotionPathRange?
    var plane = MotionPathPlane.front
    var smooth = 0.0
    var ease = false
    var countdown = false
}

/// Converts a take into position keys while preserving authored keys outside the take.
enum MotionPathTake {
    static func frameTime(_ time: Double, from start: Double, through end: Double, fps: Double) -> Double {
        min(end, max(start, (time * fps).rounded() / fps))
    }

    static func replacing<Value: Interpolatable>(_ base: Animated<Value>, with samples: [(time: Double, value: Value)],
                          from start: Double, through end: Double, fps: Double, range: MotionPathRange? = nil,
                          smooth: Double = 0, ease: Bool = false) -> Animated<Value> {
        guard fps.isFinite, fps >= 1, fps <= 1000, end > start, start.isFinite, end.isFinite else { return base }
        var positions: [Double: Value] = [:]
        for sample in samples where sample.time.isFinite {
            if let point = sample.value as? Vec2, !point.x.isFinite || !point.y.isFinite { continue }
            if let scalar = sample.value as? Double, !scalar.isFinite { continue }
            positions[frameTime(sample.time, from: start, through: end, fps: fps)] = sample.value
        }
        guard positions.count > 1 else { return base }
        let first = range?.start ?? positions.keys.min() ?? start
        let last = range?.end ?? positions.keys.max() ?? end
        guard last > first else { return base }
        if let range {
            positions[first] = range.matchEnds ? base.value(at: first) : positions[positions.keys.min() ?? first]
            positions[last] = range.matchEnds ? base.value(at: last) : positions[positions.keys.max() ?? last]
        }
        var result = base
        result.keyframes.removeAll { $0.time >= first - keyframeTimeEpsilon && $0.time <= last + keyframeTimeEpsilon }
        if range != nil {
            // Restore the original frame values of the two segments cut by the splice.
            let previous = base.keyframes.last { $0.time < first }
            let next = base.keyframes.first { $0.time > last }
            let before = first - 1 / fps
            let after = last + 1 / fps
            for (lower, upper) in [(previous?.time ?? before, before), (after, next?.time ?? after)] where upper >= lower {
                let frameCount = Int(min(3600, ((upper - lower) * fps).rounded(.down)))
                for index in 0...frameCount {
                    let t = lower + (upper - lower) * Double(index) / Double(max(1, frameCount))
                    if !result.hasKeyframe(at: t) {
                        result.insertKeyframe(Keyframe(time: t, value: base.value(at: t)))
                    }
                }
                if !result.hasKeyframe(at: upper) {
                    result.insertKeyframe(Keyframe(time: upper, value: base.value(at: upper)))
                }
            }
        }
        let times = positions.keys.sorted()
        for (index, time) in times.enumerated() {
            guard var value = positions[time] else { continue }
            if smooth > 0, index > 0, index < times.count - 1,
               let a = positions[times[index - 1]], let b = positions[times[index + 1]], a != value, b != value {
                let weight = (time - times[index - 1]) / (times[index + 1] - times[index - 1])
                value = Value.lerp(value, Value.lerp(a, b, weight), min(1, smooth))
            }
            var key = Keyframe(time: time, value: value)
            if ease, times.count == 2, index == 0 { key.interpolation = .bezier }
            if range?.matchEnds == false, time == last { key.interpolation = .hold }
            result.insertKeyframe(key)
        }
        if range?.matchEnds == false,
           let before = result.keyframes.lastIndex(where: { $0.time < first }) {
            result.keyframes[before].interpolation = .hold
        }
        return result
    }
}

/// Records both axes as one editable track, preserving the surrounding animation.
struct MotionPadTake {
    let track: Animated<Vec2>
    let start: Double
    private let started = ProcessInfo.processInfo.systemUptime
    private var samples: [(time: Double, value: Vec2)]

    init(track: Animated<Vec2>, start: Double) {
        self.track = track
        self.start = start
        samples = [(start, track.value(at: start))]
    }

    mutating func add(_ value: Vec2) {
        guard samples.count < 1200 else { return }
        samples.append((start + ProcessInfo.processInfo.systemUptime - started, value))
    }

    func keys(through limit: Double, fps: Double) -> Animated<Vec2>? {
        guard fps.isFinite, fps >= 1, let last = samples.last, samples.count > 1,
              samples.contains(where: { $0.value != samples[0].value }) else { return nil }
        let end = min(limit, MotionPathTake.frameTime(last.time, from: start, through: limit, fps: fps))
        let count = samples.prefix { $0.time <= end }.count
        var take = Array(samples.prefix(count))
        if count < samples.count, let before = take.last {
            let after = samples[count]
            let u = min(1, max(0, (end - before.time) / max(0.000001, after.time - before.time)))
            take.append((end, Vec2.lerp(before.value, after.value, u)))
        }
        let result = MotionPathTake.replacing(track, with: take, from: start, through: end, fps: fps,
                                              range: MotionPathRange(start: start, end: end, matchEnds: false))
        return result == track ? nil : result
    }
}

struct MotionPathPanel: View {
    @ObservedObject var state: EditorState
    @AppStorage("awi.drawPathDuration") private var duration = 1.0
    @AppStorage("awi.simplifyTolerance") private var tolerance = 6.0
    @State private var scoped = false
    @State private var start: Double?
    @State private var end: Double?
    @State private var matchEnds = true
    @State private var smoothing = 0.0
    @State private var ease = false
    @State private var countdown = false
    @State private var page = "Path"

    private func range(for layer: Layer) -> MotionPathRange? {
        guard scoped else { return nil }
        let lower = min(layer.outPoint, max(layer.inPoint, start ?? state.currentTime))
        let upper = min(layer.outPoint, max(lower, end ?? (lower + duration)))
        return MotionPathRange(start: lower, end: upper, matchEnds: matchEnds)
    }

    var body: some View {
        VStack(spacing: 0) {
            PanelHeader(state: state, title: "Motion Path")
            if let layer = state.selectedLayer {
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        TSSegmented(options: ["Path", "Timing", "Dynamics"].map { ($0, $0) }, selection: page, label: "Motion Path") { page = $0 }
                        if page == "Dynamics" {
                            pathDynamics(layer)
                        } else if page == "Timing" {
                            timing(layer)
                        } else {
                            if layer.content == .camera { cameraControls(layer) }
                            HStack(spacing: 8) {
                                launch("Draw", icon: "pencil.tip", mode: .draw(duration), layer: layer)
                                launch("Record", icon: "record.circle", mode: .record, layer: layer)
                            }
                            if let capture = state.motionPathCapture {
                                HStack {
                                    Label(capture.mode.title, systemImage: "hand.draw")
                                    Spacer()
                                    Button("Cancel") { state.motionPathCapture = nil }.frame(minHeight: 44)
                                }
                                .font(.subheadline)
                                .foregroundStyle(Theme.playhead)
                            } else if layer.transform.position.isAnimated {
                                Text("\(layer.transform.position.keyframes.count) Position Keys")
                                    .font(.caption.monospacedDigit()).foregroundStyle(Theme.textDim)
                                    .accessibilityIdentifier("motion-path-key-count")
                            }
                        }
                        Toggle("Show path and handles", isOn: $state.showMotionPath)
                        if layer.content != .camera {
                        Toggle("Orient along path", isOn: Binding(get: { layer.transform.autoOrient }, set: { state.setAutoOrient($0) }))
                        Toggle("Record by moving layer", isOn: $state.motionSketch)
                        }
                        if layer.transform.position.keyframes.count >= 4 {
                            HStack(spacing: 8) {
                                Text("Simplify").font(.subheadline)
                                ValueScrubber(value: tolerance, range: 0.5...40, step: 0.5, unit: " px", onChange: { tolerance = $0 })
                                Button("Apply") { state.simplifyPositionKeys(tolerance: tolerance) }
                                    .font(.subheadline.weight(.semibold)).frame(minWidth: 52, minHeight: 44)
                            }
                        }
                    }
                    .foregroundStyle(Theme.text)
                    .tint(Theme.accent)
                    .padding(12)
                }
            }
        }
        .onAppear { state.transformTool = .move }
    }

    private func pathDynamics(_ layer: Layer) -> some View {
        let track = layer.transform.position
        let settings = layer.transform.positionFollow
        let start = max(layer.inPoint, settings?.window?.start ?? layer.inPoint)
        let end = min(layer.outPoint, settings?.window?.end ?? layer.outPoint)
        let fps = state.project.fps
        let depth = layer.transform.positionZ
        let followsDepth = layer.content == .camera && depth.keyframes.count > 1
        let followsXY = track.keyframes.count > 1 || settings?.hasSway == true
        let canBake = settings != nil && (followsXY || followsDepth) && end > start && (end - start) * fps <= 3600
        let bake: (() -> Void)? = canBake ? {
            guard let settings else { return }
            let xyKeys = followsXY
                ? FollowMotion.bake(track, from: start, to: end, fps: fps, value: { settings.position(track, at: $0, anchor: start) }) : nil
            let depthKeys = followsDepth
                ? FollowMotion.bake(depth, from: start, to: end, fps: fps, value: { settings.depth(depth, at: $0) }) : nil
            guard xyKeys != nil || depthKeys != nil else { return }
            state.mutate("Bake Path Spring") { project in
                guard let i = project.layers.firstIndex(where: { $0.id == layer.id }), !project.layers[i].isLocked else { return }
                if let xyKeys { project.layers[i].transform.position = xyKeys }
                if let depthKeys { project.layers[i].transform.positionZ = depthKeys }
                project.layers[i].transform.positionFollow = nil
            }
        } : nil
        return VStack(alignment: .leading, spacing: 6) {
            FollowMotionControls(settings: settings, update: { setPathFollow($0, layer: layer.id) },
                                 bake: bake, begin: { state.beginEdit("Path Spring Follow") }, end: state.endEdit)
            if let settings {
                TSSegmented(options: [(false, "Free Drift"), (true, "Along Path")],
                            selection: settings.alongPath == true, label: "Spring Direction") { selected in
                    var next = settings
                    next.alongPath = selected ? true : nil
                    setPathFollow(next, layer: layer.id)
                }
                TSToggleRow(title: "Limit to Range", isOn: settings.window != nil) { enabled in
                    var next = settings
                    let lower = min(layer.outPoint, max(layer.inPoint, state.currentTime))
                    next.window = enabled ? FollowMotionWindow(start: lower < layer.outPoint ? lower : layer.inPoint,
                                                               end: layer.outPoint) : nil
                    setPathFollow(next, layer: layer.id)
                }
                if let window = settings.window {
                    HStack(spacing: 8) {
                        NumberField(value: window.start, label: "In (s)", step: state.project.frameDuration, precision: 3) { time in
                            var next = settings
                            next.window?.start = min(window.end - state.project.frameDuration, max(layer.inPoint, state.project.snapToFrame(time)))
                            setPathFollow(next, layer: layer.id)
                        }
                        NumberField(value: window.end, label: "Out (s)", step: state.project.frameDuration, precision: 3) { time in
                            var next = settings
                            next.window?.end = max(window.start + state.project.frameDuration, min(layer.outPoint, state.project.snapToFrame(time)))
                            setPathFollow(next, layer: layer.id)
                        }
                    }
                }
            }
        }.disabled(layer.isLocked)
    }

    private func setPathFollow(_ settings: FollowMotion?, layer: UUID) {
        state.mutate("Path Spring Follow") { project in
            guard let i = project.layers.firstIndex(where: { $0.id == layer }), !project.layers[i].isLocked else { return }
            project.layers[i].transform.positionFollow = settings
        }
    }

    private func timing(_ layer: Layer) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle("Replace a Range", isOn: $scoped)
            if let range = range(for: layer) {
                HStack {
                    NumberField(value: range.start, label: "In (s)", step: state.project.frameDuration, precision: 3, controlHeight: 44) {
                        start = state.project.snapToFrame($0)
                    }
                    Button("Set In") { start = state.currentTime }.frame(minHeight: 44)
                }
                HStack {
                    NumberField(value: range.end, label: "Out (s)", step: state.project.frameDuration, precision: 3, controlHeight: 44) {
                        end = state.project.snapToFrame($0)
                    }
                    Button("Set Out") { end = state.currentTime }.frame(minHeight: 44)
                }
                TSSegmented(options: [(true, "Match Ends"), (false, "Cut")], selection: matchEnds) { matchEnds = $0 }
            } else {
                ValueScrubber(value: duration, range: 0.2...10, step: 0.1, unit: " s", onChange: { duration = $0 })
                    .accessibilityLabel("Draw Duration")
            }
            Toggle("Ease Draw Timing", isOn: $ease)
            Toggle("3-Second Record Countdown", isOn: $countdown)
            TSNumberRow(title: "Smooth Shape", value: smoothing, range: 0...100, step: 1, unit: "%",
                        onBegin: {}, onChange: { smoothing = $0 }, onEnd: {})
            if let source = layer.transform.motionPathSource, source.start >= layer.inPoint, source.end <= layer.outPoint {
                TSButton(title: "Resmooth Recorded Path", icon: "point.topleft.down.to.point.bottomright.curvepath") {
                    let fps = state.project.fps
                    state.mutate("Resmooth Motion Path") { project in
                        guard let i = project.layers.firstIndex(where: { $0.id == layer.id }), !project.layers[i].isLocked else { return }
                        source.apply(to: &project.layers[i].transform, fps: fps, smoothing: smoothing / 100)
                    }
                }.disabled(layer.isLocked)
            }
        }
    }

    @ViewBuilder private func cameraControls(_ layer: Layer) -> some View {
        TSButton(title: state.cameraView ? "Edit Camera Path" : "Preview Shot", icon: "video") {
            state.viewMode = .comp
            state.cameraView.toggle()
        }.disabled(state.motionPathCapture != nil)
        if EditorState.cameraIs3D(layer) {
            TSSegmented(options: MotionPathPlane.allCases.map { ($0, $0.rawValue) },
                        selection: state.motionPathPlane, label: "Camera Path Plane") { state.motionPathPlane = $0 }
            let time = state.currentTime
            let z = layer.transform.positionZ
            TSNumberRow(title: "Camera Depth", value: z.value(at: time), range: -6000...6000,
                        step: 0.1, unit: "px", allowBeyond: true,
                        key: (z.hasKeyframe(at: time), z.isAnimated, { state.toggleKeyframe(.positionZ) }),
                        onBegin: { state.beginEdit("Camera Path Depth") },
                        onChange: { value in state.mutateLayer { $0.transform.positionZ.set(value, at: time) } },
                        onEnd: { state.endEdit() })
            if let camera = layer.camera {
                TSToggleRow(title: "Aim at a Point", isOn: camera.pointOfInterest != nil) { active in
                    let center = Vec2(Double(state.project.width) / 2, Double(state.project.height) / 2)
                    state.mutate("Camera Aim") { project in
                        guard let index = project.layers.firstIndex(where: { $0.id == layer.id }) else { return }
                        let parent = Renderer.parentAffine(layer.parentID ?? layer.id, in: project, time: time)
                        let aim = layer.parentID.flatMap { _ in parent }.flatMap {
                            LayerPlacement.projected(center, by: $0.m.inverse)
                        } ?? center
                        project.layers[index].camera?.pointOfInterest = active ? Animated(aim) : nil
                        if active {
                            let aimDepth = -Renderer.chainZ(layer.parentID, in: project, time: time)
                            project.layers[index].camera?.pointOfInterestZ = Animated(aimDepth)
                        }
                    }
                }
                if let target = camera.pointOfInterest {
                    let point = target.value(at: time)
                    HStack {
                        NumberField(value: point.x, label: "Aim X", step: 1) { x in
                            state.mutate("Camera Aim X") { p in
                                if let i = p.layers.firstIndex(where: { $0.id == layer.id }) {
                                    p.layers[i].camera?.pointOfInterest?.set(Vec2(x, point.y), at: time)
                                }
                            }
                        }
                        NumberField(value: point.y, label: "Aim Y", step: 1) { y in
                            state.mutate("Camera Aim Y") { p in
                                if let i = p.layers.firstIndex(where: { $0.id == layer.id }) {
                                    p.layers[i].camera?.pointOfInterest?.set(Vec2(point.x, y), at: time)
                                }
                            }
                        }
                        KeyframeDiamond(filled: target.hasKeyframe(at: time), animated: target.isAnimated) {
                            state.mutate("Key Camera Aim") { p in
                                if let i = p.layers.firstIndex(where: { $0.id == layer.id }) {
                                    p.layers[i].camera?.pointOfInterest?.toggleKeyframe(at: time)
                                }
                            }
                        }.accessibilityLabel("Key Camera Aim")
                    }
                    let depth = camera.pointOfInterestZ ?? Animated(0)
                    TSNumberRow(title: "Aim Depth", value: depth.value(at: time), range: -6000...6000,
                                step: 0.1, unit: "px", allowBeyond: true,
                                key: (depth.hasKeyframe(at: time), depth.isAnimated, {
                                    state.mutate("Key Camera Aim Depth") { p in
                                        guard let i = p.layers.firstIndex(where: { $0.id == layer.id }), !p.layers[i].isLocked else { return }
                                        var track = p.layers[i].camera?.pointOfInterestZ ?? Animated(0)
                                        track.toggleKeyframe(at: time)
                                        p.layers[i].camera?.pointOfInterestZ = track
                                    }
                                }), onBegin: { state.beginEdit("Camera Aim Depth") }, onChange: { value in
                                    state.mutate("Camera Aim Depth") { p in
                                        guard let i = p.layers.firstIndex(where: { $0.id == layer.id }), !p.layers[i].isLocked else { return }
                                        var track = p.layers[i].camera?.pointOfInterestZ ?? Animated(0)
                                        track.set(value, at: time)
                                        p.layers[i].camera?.pointOfInterestZ = track
                                    }
                                }, onEnd: state.endEdit)
                    .disabled(layer.isLocked)
                }
            }
        }
    }

    private func launch(_ title: String, icon: String, mode: MotionPathCaptureMode, layer: Layer) -> some View {
        Button {
            state.pause()
            state.showMotionPath = true
            if layer.content == .camera { state.cameraView = false }
            state.viewMode = .comp
            state.motionPathCapture = MotionPathShot(mode: mode, range: range(for: layer),
                                                     plane: layer.content == .camera && EditorState.cameraIs3D(layer) ? state.motionPathPlane : .front,
                                                     smooth: smoothing / 100, ease: ease, countdown: mode == .record && countdown)
        } label: {
            Label(title, systemImage: icon)
        }
        .buttonStyle(PrimaryButtonStyle())
        .disabled(state.motionPathCapture != nil || layer.isLocked ||
                  (range(for: layer).map { $0.end <= $0.start } ?? (state.currentTime >= layer.outPoint)))
    }
}

/// A stage gesture independent of the layer's current position. The overlay draws the live trace
/// and mutates the project once on release, so a take is a single Undo step.
struct MotionPathCaptureOverlay: View {
    @ObservedObject var state: EditorState
    let fit: CGRect
    let origin: CGPoint
    let shot: MotionPathShot
    private var mode: MotionPathCaptureMode { shot.mode }
    @State private var points: [(point: CGPoint, elapsed: Double)] = []
    @State private var started: Date?
    @State private var seconds = 3

    var body: some View {
        ZStack {
            Color.clear.contentShape(Rectangle())
            Canvas { context, size in
                let trace = points.map { Optional($0.point) }
                context.stroke(ViewportStroke.path(trace, in: size), with: .color(Theme.playhead),
                               style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
            }
            .allowsHitTesting(false)
            if shot.countdown && seconds > 0 {
                Text(seconds, format: .number)
                    .font(.system(size: 42, weight: .semibold, design: .monospaced))
                    .padding(20).background(Theme.surface, in: Circle())
                    .accessibilityLabel("Recording begins in \(seconds) seconds")
            }
        }
        .task {
            guard shot.countdown else { return }
            for tick in [2, 1, 0] {
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                seconds = tick
            }
        }
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 0)
            .onChanged { gesture in
                guard !shot.countdown || seconds == 0 else { return }
                if started == nil {
                    started = gesture.time
                    points = [(gesture.startLocation, 0)]
                }
                guard let started, points.count < 1200 else { return }
                let elapsed = gesture.time.timeIntervalSince(started)
                if let last = points.last, elapsed - last.elapsed < 1 / 120.0 { return }
                append(gesture.location, elapsed: elapsed)
            }
            .onEnded { gesture in
                guard let started else { return }
                append(gesture.location, elapsed: gesture.time.timeIntervalSince(started))
                finish()
            })
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(mode.title)
        .accessibilityIdentifier("motion-path-capture")
    }

    private func append(_ point: CGPoint, elapsed: Double) {
        if mode == .record, let last = points.last, elapsed - last.elapsed > 0.06 {
            let frameDuration = 1 / max(1, state.project.fps)
            points.append((last.point, max(last.elapsed, elapsed - frameDuration)))
        }
        points.append((point, elapsed))
    }

    private func finish() {
        defer { state.motionPathCapture = nil }
        guard let layer = state.selectedLayer, !layer.isLocked,
              let first = points.first, points.contains(where: { hypot($0.point.x - first.point.x, $0.point.y - first.point.y) > 3 }),
              fit.width > 0 else { return }
        let fps = state.project.fps
        guard fps >= 1, fps <= 1000 else { return }
        let start = shot.range?.start ?? max(layer.inPoint, state.currentTime)
        let duration: Double
        switch mode {
        case .draw(let seconds): duration = seconds
        case .record: duration = points.last?.elapsed ?? 0
        }
        let end = shot.range?.end ?? min(layer.outPoint, state.project.snapToFrame(start + duration))
        guard end > start, duration.isFinite, duration > 0 else { return }
        let project = state.canvasViewProject(state.project)
        let scale = Double(project.width) / Double(fit.width)
        var total = 0.0
        var lengths: [Double] = [0]
        for (lhs, rhs) in zip(points, points.dropFirst()) {
            total += Double(hypot(lhs.point.x - rhs.point.x, lhs.point.y - rhs.point.y))
            lengths.append(total)
        }
        let camera = layer.content == .camera
        let referenceZ = layer.transform.positionZ.staticValue + Renderer.chainZ(layer.parentID, in: project, time: layer.inPoint)
        let cameraMap = CameraPathCoordinates(layer: layer, project: project, plane: shot.plane, referenceZ: referenceZ)
        var previous = first
        let samples: [(time: Double, xy: Vec2, depth: Double)] = points.enumerated().compactMap { index, sample in
            defer { previous = sample }
            var point = sample.point
            let time: Double
            switch mode {
            case .draw:
                let progress = lengths[index] / max(total, 0.001)
                let paced = shot.ease ? acos(1 - 2 * min(1, max(0, progress))) / .pi : progress
                time = start + (end - start) * paced
            case .record:
                let limit = end - start
                guard previous.elapsed <= limit else { return nil }
                time = min(end, start + sample.elapsed)
                if sample.elapsed > limit && sample.elapsed > previous.elapsed {
                    let amount = CGFloat((limit - previous.elapsed) / (sample.elapsed - previous.elapsed))
                    point = CGPoint(x: previous.point.x + (point.x - previous.point.x) * amount,
                                    y: previous.point.y + (point.y - previous.point.y) * amount)
                }
            }
            let frame = MotionPathTake.frameTime(time, from: start, through: end, fps: fps)
            let comp = Vec2(Double(point.x + origin.x - fit.minX) * scale,
                            Double(point.y + origin.y - fit.minY) * scale)
            let z = layer.transform.positionZ.value(at: frame)
            if camera {
                guard let (xy, depth) = cameraMap.values(at: comp, time: frame) else { return nil }
                return (frame, xy, depth)
            }
            return MotionPathMath.value(layer, at: comp, project: project, time: frame).flatMap {
                $0.x.isFinite && $0.y.isFinite ? (frame, $0, z) : nil
            }
        }
        let source = MotionPathSource(samples: samples.map { .init(time: $0.time, position: $0.xy, depth: $0.depth) },
                                      start: start, end: end, plane: shot.plane, scope: shot.range)
        var transform = layer.transform
        source.apply(to: &transform, fps: fps, smoothing: shot.smooth, ease: shot.ease)
        guard transform != layer.transform else { return }
        transform.motionPathSource = source
        state.mutate("Motion Path") { project in
            guard let index = project.layers.firstIndex(where: { $0.id == layer.id }), !project.layers[index].isLocked else { return }
            project.layers[index].transform = transform
        }
    }
}
