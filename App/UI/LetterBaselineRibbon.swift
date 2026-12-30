import SwiftUI

/// The gesture belongs only to the plotting surface. The rest of the inspector
/// keeps its normal scroll behavior, including the Raise value scrubber.
struct LetterBaselineRibbon: View {
    @ObservedObject var state: EditorState
    let layerID: UUID
    let letters: [LetterBaselineSlot]
    let fontSize: Double
    @State private var stroke: LetterBaselineStroke?
    @State private var ownsEdit = false
    @GestureState private var dragging = false

    private var amplitude: Double {
        let current = letters.reduce(0.0) { max($0, abs($1.lift)) }
        return max(current, min(300, max(16, fontSize * 0.65)).rounded())
    }

    private var available: Bool {
        state.selectedLayerID == layerID && state.selectedLayer?.isLocked == false
    }

    var body: some View {
        let range = amplitude
        let values = stroke?.lifts ?? letters.map(\.lift)
        VStack(spacing: 4) {
            HStack {
                Label("Draw baseline", systemImage: "pencil.and.scribble")
                Spacer()
                Text("±\(range, specifier: "%.0f") px").monospacedDigit()
            }
            .font(.caption).foregroundStyle(Theme.textDim)
            GeometryReader { geo in
                Canvas { context, size in
                    draw(&context, size: size, range: range, values: values)
                }
                .background(Theme.surface, in: RoundedRectangle(cornerRadius: 10))
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .contentShape(Rectangle())
                .highPriorityGesture(DragGesture(minimumDistance: 0)
                    .updating($dragging) { _, active, _ in active = true }
                    .onChanged { value in
                        update(value.location, size: geo.size, range: range)
                    }
                    .onEnded { _ in finish() })
            }
            .frame(height: 76)
            .accessibilityIdentifier("text.baseline.ribbon")
            .accessibilityRepresentation {
                ForEach(Array(letters.enumerated()), id: \.element.id) { index, slot in
                    Slider(value: Binding(get: { slot.lift }, set: { adjust(slot.id, to: $0) }),
                           in: -range...range, step: 1) {
                        Text("Raise letter \(index + 1), \(String(slot.glyph))")
                    }
                    .accessibilityValue(Text("\(slot.lift, specifier: "%.0f") pixels"))
                }
            }
        }
        .onChange(of: dragging) { _, active in if !active { finish() } }
        .onChange(of: letters.map(\.id)) { _, _ in finish() }
        .onDisappear { finish() }
    }

    private func draw(_ context: inout GraphicsContext, size: CGSize, range: Double, values: [Double]) {
        guard letters.count > 1, values.count == letters.count else { return }
        let mid = size.height * 0.5
        let step = max(1, size.width - 28) / CGFloat(letters.count - 1)
        var guide = Path()
        guide.move(to: CGPoint(x: 6, y: mid))
        guide.addLine(to: CGPoint(x: size.width - 6, y: mid))
        context.stroke(guide, with: .color(Theme.textDim.opacity(0.55)),
                       style: StrokeStyle(lineWidth: 1, dash: [3, 4]))
        var line = Path()
        for i in letters.indices {
            let point = CGPoint(x: 14 + CGFloat(i) * step, y: mid - CGFloat(values[i] / range) * (mid - 12))
            if i == 0 { line.move(to: point) } else { line.addLine(to: point) }
        }
        context.stroke(line, with: .color(Theme.accentGlow), style: StrokeStyle(lineWidth: 1.5, lineJoin: .round))
        for i in letters.indices {
            let point = CGPoint(x: 14 + CGFloat(i) * step, y: mid - CGFloat(values[i] / range) * (mid - 12))
            if step >= 15 {
                let glyph = letters[i].glyph
                let label = Text(verbatim: glyph.isWhitespace ? "·" : String(glyph))
                    .font(.system(size: 13, weight: .semibold)).foregroundColor(Theme.text)
                context.fill(Path(ellipseIn: CGRect(x: point.x - 9, y: point.y - 9, width: 18, height: 18)),
                             with: .color(Theme.surface))
                context.draw(label, at: point)
            } else if step >= 4 {
                context.fill(Path(ellipseIn: CGRect(x: point.x - 1.5, y: point.y - 1.5, width: 3, height: 3)),
                             with: .color(Theme.text))
            }
        }
    }

    private func update(_ point: CGPoint, size: CGSize, range: Double) {
        guard available, size.width > 28, size.height > 24,
              ownsEdit ? (state.isLiveGesture && state.editGroupOpen) : (!state.isLiveGesture && !state.editGroupOpen)
        else { finish(); return }
        if stroke == nil { stroke = LetterBaselineStroke(letters) }
        let x = Double((point.x - 14) / (size.width - 28))
        let y = Double((size.height / 2 - point.y) / (size.height / 2 - 12))
        let lift = (min(1, max(-1, y)) * range * 10).rounded() / 10
        guard let changes = stroke?.sample(x: x, lift: lift), !changes.isEmpty else { return }
        if !ownsEdit {
            state.beginPanelGesture("Draw Letter Baseline")
            ownsEdit = true
        }
        state.editTextContinuous { LetterBaselineSlot.apply(changes, to: &$0) }
    }

    private func finish() {
        stroke = nil
        guard ownsEdit else { return }
        ownsEdit = false
        if state.editGroupOpen && state.isLiveGesture { state.endPanelGesture() }
    }

    private func adjust(_ id: UInt32, to lift: Double) {
        guard available, !state.editGroupOpen, !state.isLiveGesture,
              let old = letters.first(where: { $0.id == id }), old.lift != lift else { return }
        state.editText("Raise Letter") { LetterBaselineSlot.apply([id: lift], to: &$0) }
    }
}
