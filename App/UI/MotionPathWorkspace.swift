import SwiftUI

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

/// Converts a take into position keys while preserving authored keys outside the take.
enum MotionPathTake {
    static func frameTime(_ time: Double, from start: Double, through end: Double, fps: Double) -> Double {
        min(end, max(start, (time * fps).rounded() / fps))
    }

    static func replacing(_ base: Animated<Vec2>, with samples: [(time: Double, value: Vec2)],
                          from start: Double, through end: Double, fps: Double) -> Animated<Vec2> {
        guard fps.isFinite, fps >= 1, fps <= 1000, end > start, start.isFinite, end.isFinite else { return base }
        var positions: [Double: Vec2] = [:]
        for sample in samples where sample.time.isFinite && sample.value.x.isFinite && sample.value.y.isFinite {
            positions[frameTime(sample.time, from: start, through: end, fps: fps)] = sample.value
        }
        guard positions.count > 1 else { return base }
        let first = positions.keys.min() ?? start
        let last = positions.keys.max() ?? end
        var result = base
        result.keyframes.removeAll { $0.time >= first - keyframeTimeEpsilon && $0.time <= last + keyframeTimeEpsilon }
        for time in positions.keys.sorted() {
            if let value = positions[time] { result.insertKeyframe(Keyframe(time: time, value: value)) }
        }
        return result
    }
}

struct MotionPathPanel: View {
    @ObservedObject var state: EditorState
    @AppStorage("awi.drawPathDuration") private var duration = 1.0
    @AppStorage("awi.simplifyTolerance") private var tolerance = 6.0

    var body: some View {
        VStack(spacing: 0) {
            PanelHeader(state: state, title: "Motion Path")
            if let layer = state.selectedLayer {
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 8) {
                            launch("Draw", icon: "pencil.tip", mode: .draw(duration), layer: layer)
                            launch("Record", icon: "record.circle", mode: .record, layer: layer)
                        }
                        if state.motionPathCapture == nil, layer.transform.position.isAnimated {
                            Text("\(layer.transform.position.keyframes.count) Position Keys")
                                .font(.caption.monospacedDigit()).foregroundStyle(Theme.textDim)
                                .accessibilityIdentifier("motion-path-key-count")
                        }
                        if let capture = state.motionPathCapture {
                            HStack {
                                Label(capture.title, systemImage: "hand.draw")
                                Spacer()
                                Button("Cancel") { state.motionPathCapture = nil }
                                    .frame(minHeight: 44)
                            }
                            .font(.subheadline)
                            .foregroundStyle(Theme.playhead)
                        }
                        HStack(spacing: 8) {
                            Text("Draw duration").font(.subheadline)
                            ValueScrubber(value: duration, range: 0.2...10, step: 0.1, unit: " s", onChange: { duration = $0 })
                        }
                        Toggle("Show path and handles", isOn: $state.showMotionPath)
                        Toggle("Orient along path", isOn: Binding(get: { layer.transform.autoOrient }, set: { state.setAutoOrient($0) }))
                        Toggle("Record by moving layer", isOn: $state.motionSketch)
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

    private func launch(_ title: String, icon: String, mode: MotionPathCaptureMode, layer: Layer) -> some View {
        Button {
            state.pause()
            state.showMotionPath = true
            state.motionPathCapture = mode
        } label: {
            Label(title, systemImage: icon)
        }
        .buttonStyle(PrimaryButtonStyle())
        .disabled(state.motionPathCapture != nil || state.canvasMode != .comp || layer.isLocked ||
                  layer.content == .camera || state.currentTime >= layer.outPoint)
    }
}

/// A stage gesture independent of the layer's current position. The overlay draws the live trace
/// and mutates the project once on release, so a take is a single Undo step.
struct MotionPathCaptureOverlay: View {
    @ObservedObject var state: EditorState
    let fit: CGRect
    let origin: CGPoint
    let mode: MotionPathCaptureMode
    @State private var points: [(point: CGPoint, elapsed: Double)] = []
    @State private var started: Date?

    var body: some View {
        ZStack {
            Color.clear.contentShape(Rectangle())
            Canvas { context, size in
                let trace = points.map { Optional($0.point) }
                context.stroke(ViewportStroke.path(trace, in: size), with: .color(Theme.playhead),
                               style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
            }
            .allowsHitTesting(false)
        }
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 0)
            .onChanged { gesture in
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
        let start = max(layer.inPoint, state.currentTime)
        let duration: Double
        switch mode {
        case .draw(let seconds): duration = seconds
        case .record: duration = points.last?.elapsed ?? 0
        }
        let end = min(layer.outPoint, start + duration)
        guard end > start, duration.isFinite, duration > 0 else { return }
        let project = state.canvasViewProject(state.project)
        let scale = Double(project.width) / Double(fit.width)
        var total = 0.0
        var lengths: [Double] = [0]
        for (lhs, rhs) in zip(points, points.dropFirst()) {
            total += Double(hypot(lhs.point.x - rhs.point.x, lhs.point.y - rhs.point.y))
            lengths.append(total)
        }
        var previous = first
        let samples: [(time: Double, value: Vec2)] = points.enumerated().compactMap { index, sample in
            defer { previous = sample }
            var point = sample.point
            let time: Double
            switch mode {
            case .draw: time = start + (end - start) * (lengths[index] / max(total, 0.001))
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
            return MotionPathMath.value(layer, at: comp, project: project, time: frame).map { (frame, $0) }
        }
        let track = MotionPathTake.replacing(layer.transform.position, with: samples, from: start, through: end, fps: fps)
        guard track != layer.transform.position else { return }
        state.mutate("Motion Path") { project in
            guard let index = project.layers.firstIndex(where: { $0.id == layer.id }) else { return }
            project.layers[index].transform.position = track
        }
    }
}
