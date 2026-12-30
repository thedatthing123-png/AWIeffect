import SwiftUI

struct CascadeControls: View {
    @ObservedObject var state: EditorState
    let animatorID: UUID
    let motion: TextCascade
    let timing: Bool

    private var edits: AnimatorEdits { AnimatorEdits(state: state, animatorID: animatorID) }

    var body: some View {
        if timing {
            VStack(spacing: 7) {
                TSSegmented(options: [(false, "Enter"), (true, "Exit")], selection: motion.exit,
                            label: "Cascade direction") { value in
                    edits.edit("Cascade Direction") { $0.cascade?.exit = value }
                }
                TSMenuRow(title: "Animate by", options: TextUnit.allCases.map { ($0, $0.title) },
                          selection: motion.unit) { value in
                    edits.edit("Cascade Unit") { $0.cascade?.unit = value }
                }
                TSMenuRow(title: "Order", options: TextStagger.Order.allCases.map { ($0, $0.rawValue) },
                          selection: motion.order) { value in
                    edits.edit("Cascade Order") { $0.cascade?.order = value }
                }
                if motion.order == .shuffled {
                    HStack {
                        Text("Shuffle seed").font(.subheadline)
                        ValueScrubber(value: Double(motion.seed), range: 0...9999, step: 1,
                            onBegin: { state.beginEdit("Shuffle Seed") },
                            onChange: { n in edits.live { $0.cascade?.seed = Int(n.rounded()) } },
                            onEnd: { state.endEdit() })
                    }
                }
                if let config = motion.timing {
                    timingEditor(config)
                } else {
                    row("Spread", \.spread, 0...94)
                    Button("Use Cascade II timing") {
                        edits.edit("Upgrade Cascade Timing") { $0.cascade?.timing = TextCascade.Timing() }
                    }.frame(minHeight: 44)
                }
                row("Rebound", \.bounce, 0...80)
                if motion.bounce > 0 {
                    row("Settle time", \.settle, 0...80)
                    if let config = motion.timing {
                        timingValue("Cycles", config, \.frequency, 0.25...5, step: 0.05)
                        timingValue("Damping", config, \.damping, 0...12, step: 0.1)
                    }
                }
                if motion.timing == nil {
                    Text("Spread spaces the starts. Rebound carries each unit past its landing. Settle time reserves the end of each move for recovery.")
                        .font(.caption).foregroundStyle(Theme.textDim)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        } else {
            HStack(spacing: 6) {
                TextRows(state: state).number("Progress", motion.progress, 0...100, unit: "%") { text, write in
                    guard let i = TextStudioLogic.index(text, animatorID), var cascade = text.animators[i].cascade else { return }
                    write(&cascade.progress)
                    text.animators[i].cascade = cascade
                }
                Button {
                    state.openInspectorGraph(.text(animatorID, [.cascade]))
                } label: {
                    Image(systemName: "chart.line.uptrend.xyaxis")
                        .frame(width: 40, height: 42).background(Theme.surface, in: RoundedRectangle(cornerRadius: 10))
                }
                .buttonStyle(.plain).foregroundStyle(Theme.accentGlow)
                .disabled(motion.progress.keyframes.count < 2)
                .accessibilityLabel("Progress Graph")
                .accessibilityIdentifier("text-cascade-graph")
            }
        }
    }

    @ViewBuilder private func timingEditor(_ config: TextCascade.Timing) -> some View {
        if let layer = state.selectedLayer, let text = layer.text, let window = motion.window,
           let animator = text.animators.first(where: { $0.id == animatorID }), layer.outPoint > layer.inPoint {
            let layout = TextEngine.shared.layout(text, time: state.currentTime)
            let last = motion.rankedUnits(animator, layout: layout).last
            CascadeTimeline(state: state, animatorID: animatorID, motion: motion, window: window,
                            limits: layer.inPoint...layer.outPoint, last: last)
            TSToggleRow(title: "Pin end", detail: "Keep the landing beat when moving Start or Spacing.", isOn: config.pinEnd) { pin in
                edits.edit("Pin Cascade End") { $0.cascade?.timing?.pinEnd = pin }
            }
        } else {
            Text("Add two progress keys to adjust the timing window.").font(.caption).foregroundStyle(Theme.textDim)
        }
        TSMenuRow(title: "Departures", options: TextStagger.Curve.allCases.map { ($0, $0.rawValue) },
                  selection: config.distribution) { curve in
            edits.edit("Cascade Distribution") { $0.cascade?.timing?.distribution = curve }
        }
        TSMenuRow(title: "Travel", options: TextCascade.Timing.Response.allCases.map { ($0, $0.rawValue) },
                  selection: config.response) { curve in
            edits.edit("Cascade Response") { $0.cascade?.timing?.response = curve }
        }
        TSToggleRow(title: "Use visual order", detail: "Follow the shaped text runs instead of typed order.", isOn: config.visualOrder) { on in
            edits.edit("Cascade Visual Order") { $0.cascade?.timing?.visualOrder = on }
        }
        DisclosureGroup("Channel timing") {
            Text("Fraction of each unit’s travel used by the channel.").font(.caption).foregroundStyle(Theme.textDim)
            timingValue("Opacity", config, \.opacitySpan, 0.05...1, step: 0.01)
            timingValue("Scale", config, \.scaleSpan, 0.05...1, step: 0.01)
            timingValue("Rotation", config, \.rotationSpan, 0.05...1, step: 0.01)
        }
        .tint(Theme.accentGlow)
    }

    private func timingValue(_ title: String, _ config: TextCascade.Timing,
                             _ key: WritableKeyPath<TextCascade.Timing, Double>,
                             _ range: ClosedRange<Double>, step: Double) -> some View {
        HStack {
            Text(title).font(.subheadline).frame(width: 96, alignment: .leading)
            ValueScrubber(value: config[keyPath: key], range: range, step: step,
                          onBegin: { state.beginEdit(title) },
                          onChange: { n in edits.live { $0.cascade?.timing?[keyPath: key] = n } },
                          onEnd: { state.endEdit() }, controlHeight: 44)
        }
    }

    private func row(_ title: String, _ key: WritableKeyPath<TextCascade, Double>,
                     _ range: ClosedRange<Double>) -> some View {
        HStack {
            Text(title).font(.subheadline).frame(width: 96, alignment: .leading)
            ValueScrubber(value: motion[keyPath: key], range: range, step: 0.5, unit: "%",
                          onBegin: { state.beginEdit(title) },
                          onChange: { value in edits.live { $0.cascade?[keyPath: key] = value } },
                          onEnd: { state.endEdit() }, allowBeyond: false)
        }
    }
}

/// Three independent drag targets remain reachable even when all the letters depart together.
private struct CascadeTimeline: View {
    @ObservedObject var state: EditorState
    let animatorID: UUID
    let motion: TextCascade
    let window: TextCascade.Window
    let limits: ClosedRange<Double>
    let last: Int
    @State private var initial: TextCascade?

    private var fps: Double { max(1, state.project.fps) }
    private var duration: Double { window.spacing + window.travel }
    private var travel: Double { last == 0 ? duration : window.travel }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Timing · frames").font(.caption.bold())
                Spacer()
                Text(String(format: "%.1f f per move", travel * fps)).monospacedDigit()
            }.font(.caption)
            Canvas { context, size in
                let rows = min(9, last + 1)
                let height = size.height / CGFloat(rows)
                let width = size.width / CGFloat(max(0.0001, duration))
                for i in 0..<rows {
                    let rank = Double(i) / Double(max(1, rows - 1))
                    let start = (motion.timing?.distribution ?? .linear).progress(rank) * window.spacing
                    let rect = CGRect(x: width * CGFloat(start), y: height * CGFloat(i) + 1,
                                      width: max(1, width * CGFloat(travel)), height: max(1, height - 2))
                    context.fill(Path(roundedRect: rect, cornerRadius: 3), with: .color(Theme.accentGlow))
                }
            }
            .frame(height: CGFloat(min(9, last + 1)) * 7 + 6)
            .background(Theme.stage, in: RoundedRectangle(cornerRadius: 6))
            HStack(spacing: 6) {
                handle("Start", .start, window.start)
                handle("Spacing", .spacing, last > 0 ? window.spacing : 0).disabled(last == 0)
                handle("Land", .land, window.end)
            }
            if travel * fps < 4 {
                Text("Short move. Reduce spacing or group by word for more overlap.").font(.caption).foregroundStyle(Theme.keyframe)
            }
            Text("Spacing runs from first to last departure. The Progress graph retimes this whole window.")
                .font(.caption).foregroundStyle(Theme.textDim)
        }
    }

    private func handle(_ label: String, _ kind: TextCascade.Handle, _ seconds: Double) -> some View {
        let frames = (limits.upperBound - limits.lowerBound) * fps
        let values = kind == .spacing ? 0...frames : (limits.lowerBound * fps)...(limits.upperBound * fps)
        return VStack(spacing: 3) {
            Text(label).font(.caption)
            ValueScrubber(value: seconds * fps, range: values, step: 1, unit: "f",
                          onBegin: { initial = motion; state.beginEdit("Cascade " + label) },
                          onChange: { n in
                              var result = initial ?? motion
                              if last == 0 { result.spread = 0 }
                              result.set(kind, seconds: n / fps, limits: limits, frame: 1 / fps)
                              AnimatorEdits(state: state, animatorID: animatorID).live { $0.cascade = result }
                          }, onEnd: { state.endEdit(); initial = nil },
                          precisionTravel: min(90, max(1, frames)), controlHeight: 44)
                .accessibilityLabel("Cascade " + label + " in frames")
        }
    }
}
