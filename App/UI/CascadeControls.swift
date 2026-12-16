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
                row("Spread", \.spread, 0...94)
                row("Rebound", \.bounce, 0...80)
                if motion.bounce > 0 { row("Settle time", \.settle, 0...80) }
                Text("Spread spaces the starts. Rebound carries each unit past its landing. Settle time reserves the end of each move for recovery.")
                    .font(.caption).foregroundStyle(Theme.textDim)
                    .frame(maxWidth: .infinity, alignment: .leading)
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
