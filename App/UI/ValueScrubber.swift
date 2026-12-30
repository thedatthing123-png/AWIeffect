import SwiftUI

/// Lets every slider tell the editor when a drag starts / ends (the editor then keeps edits live until the end).
struct ScrubSession {
    var begin: () -> Void = {}
    var end: () -> Void = {}
}

private struct ScrubSessionKey: EnvironmentKey { static let defaultValue = ScrubSession() }
extension EnvironmentValues {
    var scrubSession: ScrubSession {
        get { self[ScrubSessionKey.self] }
        set { self[ScrubSessionKey.self] = newValue }
    }
}

/// Alight Motion-style value control: a bar showing where the value sits in its range.
/// Drag sideways to adjust relative to the starting value, or tap to enter an exact number.
struct ValueScrubber: View {
    let value: Double
    let range: ClosedRange<Double>
    var step: Double = 0
    var unit: String = ""
    var onBegin: () -> Void = {}
    let onChange: (Double) -> Void
    var onEnd: () -> Void = {}
    /// Typed numbers may go past the bar's ends (positions, rotations). Effect settings stay inside their range,
    /// since some effects loop by their values and far-out numbers could stall the GPU.
    var allowBeyond = false
    /// Fixed units per bar width for precision transform controls.
    var precisionTravel: Double? = nil
    var controlHeight: CGFloat = 32
    var playbackRate = false

    private var formatSpan: Double { playbackRate ? 1 : span }

    // Equal travel doubles the rate at any scale. The GIF bar approaches its
    // right edge gradually so 1x is still easy to find on a looping clip.
    private var barPosition: Double {
        guard playbackRate else { return (shown - range.lowerBound) / span }
        let steps = log2(max(shown, range.lowerBound) / range.lowerBound)
        let total = log2(range.upperBound / range.lowerBound)
        return total > 32 ? steps / (steps + 5) : steps / max(total, 0.001)
    }

    @State private var dragBase: Double?
    @State private var lastTranslation: CGFloat = 0
    @State private var dragTravel: Double = 0
    @State private var editing = false
    @State private var text = ""
    @FocusState private var focused: Bool
    @Environment(\.scrubSession) private var session
    /// True only while a finger is down. iOS cancels a drag without calling onEnded when a scroll view takes the
    /// touch over; this resets anyway, so the drag is always finished (otherwise edits stayed in the live copy).
    @GestureState private var touching = false
    /// Display the gesture value while the live preview updates.
    private var shown: Double { dragBase.map(quantize) ?? value }

    private var span: Double { max(range.upperBound - range.lowerBound, 1e-9) }
    /// How far typed values may go past the bar (keeps renders sane).
    /// Transform values (position, Z, rotation…) are effectively unlimited when typed, like Alight Motion / AE.
    private var hardRange: ClosedRange<Double> { allowBeyond ? -10_000_000...10_000_000 : range }

    static func format(_ v: Double, step: Double, span: Double) -> String {
        if step >= 1 || (step == 0 && span >= 100) { return String(format: "%.0f", v) }
        if span >= 10 { return String(format: "%.1f", v) }
        return String(format: "%.2f", v)
    }

    private func quantize(_ v: Double) -> Double {
        if playbackRate && v >= range.upperBound { return range.upperBound }
        let q = step > 0 ? (v / step).rounded() * step : v
        return min(max(q, hardRange.lowerBound), hardRange.upperBound)
    }

    static func travelPerWidth(value: Double, span: Double) -> Double {
        min(span, max(150, abs(value))) * 0.65
    }

    var body: some View {
        GeometryReader { geo in
            let frac = CGFloat(min(max(barPosition, 0), 1))
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 8).fill(Theme.stage.opacity(0.68))
                if !editing {
                    RoundedRectangle(cornerRadius: 2).fill(dragBase == nil ? Theme.accent : Theme.accentGlow)
                        .frame(width: max(0, (geo.size.width - 12) * frac), height: 2)
                        .padding(.leading, 6)
                        .padding(.bottom, 4)
                        .frame(maxHeight: .infinity, alignment: .bottomLeading)
                }
                if editing {
                    TextField("", text: $text)
                        .keyboardType(.numbersAndPunctuation)
                        .submitLabel(.done)
                        .focused($focused)
                        .multilineTextAlignment(.center)
                        .font(.system(size: 14, weight: .semibold, design: .monospaced))
                        .foregroundStyle(Theme.text)
                        .onSubmit(commitText)
                        .onChange(of: focused) { _, f in if !f { commitText() } }
                        .padding(.horizontal, 8)
                } else {
                    Text(Self.format(shown, step: step, span: formatSpan) + unit).minimumScaleFactor(0.65).lineLimit(1)
                        .font(.system(size: 13, weight: .semibold, design: .monospaced))
                        .foregroundStyle(Theme.text)
                        .frame(maxWidth: .infinity)
                }
            }
            .overlay(RoundedRectangle(cornerRadius: 8)
                .strokeBorder(editing ? Theme.accentGlow : Theme.stroke).allowsHitTesting(false))
            .contentShape(Rectangle())
            .onTapGesture {
                guard !editing else { return }
                text = precisionTravel == nil && !playbackRate ? Self.format(value, step: step, span: span) : String(value)
                editing = true
                focused = true
            }
            .gesture(DragGesture(minimumDistance: 2)
                .updating($touching) { _, s, _ in s = true }
                .onChanged { g in
                    if dragBase == nil {
                        guard abs(g.translation.width) > abs(g.translation.height) else { return }
                        dragBase = value
                        lastTranslation = 0
                        dragTravel = precisionTravel ?? Self.travelPerWidth(value: value, span: span)
                        session.begin()
                        onBegin()
                        UISelectionFeedbackGenerator().selectionChanged()
                    }
                    let delta = Double(g.translation.width - lastTranslation)
                    lastTranslation = g.translation.width
                    let current = dragBase ?? value
                    let distance = delta / Double(max(geo.size.width, 1))
                    let next = playbackRate
                        ? max(current, range.lowerBound) * exp2(4 * distance)
                        : current + distance * dragTravel
                    let bounds = precisionTravel == nil ? range : hardRange
                    // A saved value outside the usual drag range can move back toward it gradually.
                    let pending = min(max(next, min(current, bounds.lowerBound)), max(current, bounds.upperBound))
                    dragBase = pending
                    let accepted = quantize(pending)
                    if accepted != quantize(current) { onChange(accepted) }
                }
                .onEnded { _ in finishDrag() }, including: editing ? .none : .all)
            .onChange(of: touching) { _, down in if !down { finishDrag() } }
            .onDisappear { finishDrag() }
        }
        .frame(height: controlHeight)
        .accessibilityElement()
        .accessibilityValue(Self.format(value, step: step, span: formatSpan) + unit)
        .accessibilityAdjustableAction { dir in
            let d = (step > 0 ? step : span / 100) * (dir == .increment ? 1 : -1)
            let next = quantize(value + d)
            guard next != value else { return }
            onBegin(); onChange(next); onEnd()
        }
    }

    private func finishDrag() {
        guard dragBase != nil else { return }
        dragBase = nil; onEnd(); session.end()
    }

    private func commitText() {
        guard editing else { return }
        editing = false
        let cleaned = text.replacingOccurrences(of: ",", with: ".").trimmingCharacters(in: .whitespaces)
        guard let v = Double(cleaned), v.isFinite else { return }
        let accepted = precisionTravel == nil && !playbackRate ? quantize(v) : min(max(v, hardRange.lowerBound), hardRange.upperBound)
        guard accepted != value else { return }
        onBegin(); onChange(accepted); onEnd()
    }
}
