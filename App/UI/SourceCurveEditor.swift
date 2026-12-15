import SwiftUI

struct SourceCurveEditor: View {
    @ObservedObject var state: EditorState
    let effect: EffectInstance
    @State private var channel = 0
    @State private var draft: [UInt8]?
    @State private var last: (Int, Int)?
    @GestureState private var dragging = false

    private var ink: Color {
        switch channel {
        case 1: return .red
        case 2: return .green
        case 3: return .cyan
        case 4: return .white
        default: return Theme.accentGlow
        }
    }

    var body: some View {
        if let original = effect.imported?.sourceCurves, original.count == SourceCurves.count {
            let samples = effect.imported?.editedCurves ?? original
            if samples.count == original.count {
                VStack(spacing: 8) {
                    Picker("Channel", selection: $channel) {
                        ForEach(SourceCurves.names.indices, id: \.self) { i in Text(SourceCurves.names[i]).tag(i) }
                    }.pickerStyle(.segmented).disabled(dragging)
                    graph(draft ?? samples, original: original)
                    HStack {
                        if let point = last {
                            Text("Input \(point.0)   Output \(point.1)").monospacedDigit()
                        } else {
                            Text("Draw • dashed line shows original")
                        }
                        Spacer()
                        Button("Restore") {
                            var result = samples
                            let start = channel * 256
                            let range = start..<(start + 256)
                            result.replaceSubrange(range, with: original[range])
                            save(result, original: original)
                        }.foregroundStyle(Theme.accentGlow).disabled(dragging)
                    }.font(.caption).foregroundStyle(Theme.textDim)
                }
                .onChange(of: dragging) { active in
                    if !active { draft = nil; last = nil }
                }
            }
        }
    }

    private func graph(_ samples: [UInt8], original: [UInt8]) -> some View {
        GeometryReader { geo in
            Canvas { context, size in
                let w = size.width, h = size.height
                var grid = Path()
                for i in 1...3 {
                    let x = w * CGFloat(i) / 4, y = h * CGFloat(i) / 4
                    grid.move(to: CGPoint(x: x, y: 0))
                    grid.addLine(to: CGPoint(x: x, y: h))
                    grid.move(to: CGPoint(x: 0, y: y))
                    grid.addLine(to: CGPoint(x: w, y: y))
                }
                grid.move(to: CGPoint(x: 0, y: h))
                grid.addLine(to: CGPoint(x: w, y: 0))
                context.stroke(grid, with: .color(.white.opacity(0.14)), lineWidth: 1)
                func path(_ values: [UInt8]) -> Path {
                    var line = Path()
                    for x in 0..<256 {
                        let v = CGFloat(values[channel * 256 + x])
                        let point = CGPoint(x: w * CGFloat(x) / 255, y: h * (1 - v / 255))
                        if x == 0 { line.move(to: point) } else { line.addLine(to: point) }
                    }
                    return line
                }
                context.stroke(path(original), with: .color(.white.opacity(0.52)), style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
                context.stroke(path(samples), with: .color(ink), style: StrokeStyle(lineWidth: 2, lineJoin: .round))
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .updating($dragging) { _, active, _ in active = true }
                .onChanged { event in
                    let size = geo.size
                    guard size.width > 0, size.height > 0 else { return }
                    let x = max(0, min(1, event.location.x / size.width))
                    let y = max(0, min(1, 1 - event.location.y / size.height))
                    let point = (Int((255 * x).rounded()), Int((255 * y).rounded()))
                    var next = draft ?? samples
                    SourceCurves.draw(&next, channel: channel, from: last ?? point, to: point)
                    last = point
                    draft = next
                }
                .onEnded { _ in
                    if let draft { save(draft, original: original) }
                    draft = nil
                    last = nil
                })
        }
        .frame(height: 146).padding(6).background(Color.black.opacity(0.32), in: RoundedRectangle(cornerRadius: 9))
        .accessibilityLabel("Draw \(SourceCurves.names[channel]) curve")
    }

    private func save(_ samples: [UInt8], original: [UInt8]) {
        guard samples != (effect.imported?.editedCurves ?? original),
              let i = state.selectedIndex else { return }
        state.mutate("Draw Curve") { project in
            guard let j = project.layers[i].effects.firstIndex(where: { $0.id == effect.id }) else { return }
            project.layers[i].effects[j].imported?.editedCurves = samples == original ? nil : samples
        }
    }
}
