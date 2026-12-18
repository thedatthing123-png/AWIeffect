import SwiftUI

struct LetterRepeatEditor: View {
    @ObservedObject var state: EditorState
    let text: TextData
    let selection: [UInt32]
    @ObservedObject private var session = TextStudioSession.shared
    @State private var open = false
    @State private var tab = 0
    @State private var index = 1

    private var last: [UInt32] {
        guard let i = Array(text.string).lastIndex(where: { !$0.isWhitespace }) else { return [] }
        return [text.resolvedCharIDs[i]]
    }

    private var chosen: [UInt32] {
        guard !selection.isEmpty else { return [] }
        let valid = Set(selection)
        return zip(text.resolvedCharIDs, text.string).compactMap { id, character in
            valid.contains(id) && !character.isWhitespace ? id : nil
        }
    }

    var body: some View {
        if let r = text.letterRepeat {
            DisclosureGroup(isExpanded: $open) {
                VStack(alignment: .leading, spacing: 8) {
                    targeting(r)
                    TSSegmented(options: [(0,"Layout"), (1,"Motion"), (2,"Copy")], selection: tab) { tab = $0 }
                    switch tab {
                    case 0:
                        number("Copies", r, \.count, 0...48, step: 1)
                        number("Spread", r, \.spread, 0...100, "%")
                        number("Spacing", r, \.spacing, -500...500, " px")
                        number("Direction", r, \.direction, -180...180, "\u{00B0}")
                        if let id = state.selectedLayerID {
                            let aiming = session.repeatDirectionLayer == id
                            Button {
                                session.repeatDirectionLayer = aiming ? nil : id
                            } label: {
                                Label(aiming ? "Done aiming" : "Aim on canvas", systemImage: aiming ? "checkmark" : "location.north.line")
                                    .font(.subheadline.weight(.semibold)).frame(maxWidth: .infinity, minHeight: 40)
                                    .background(RoundedRectangle(cornerRadius: 10).fill(aiming ? Theme.accent.opacity(0.35) : Theme.raised))
                            }
                            .disabled(!r.enabled || state.selectedLayer?.isLocked == true)
                            .onDisappear {
                                if session.repeatDirectionLayer == id { session.repeatDirectionLayer = nil }
                            }
                            .onChange(of: r.enabled) { _, enabled in if !enabled { session.repeatDirectionLayer = nil } }
                        }
                        number("Depth per copy", r, \.depth, -500...500, " px")
                    case 1:
                        TSSegmented(options: [(0,"Build angles"), (1,"Same angles")], selection: r.sharedTurn == true ? 1 : 0) { mode in
                            state.editText("Repeat angles") { $0.letterRepeat?.sharedTurn = mode == 1 }
                        }
                        TextRows(state: state).number("Animator lag", r.sourceLag ?? Animated(0.0), -500...500, unit: " ms", step: 1) { td, write in
                            guard td.letterRepeat != nil else { return }
                            var lag = td.letterRepeat?.sourceLag ?? Animated(0.0)
                            write(&lag)
                            td.letterRepeat?.sourceLag = lag
                        }
                        Text("Zero keeps the source animator in sync. Try 60 ms to pass its pose down the line. Negative values anticipate it.")
                            .font(.caption).foregroundStyle(Theme.textDim)
                        number("Slide", r, \.travel, -1000...1000, " px")
                        number("Delay per copy", r, \.delay, -500...500, " ms")
                        number(r.sharedTurn == true ? "Shared turn" : "Turn per copy", r, \.rotation, -180...180, "\u{00B0}")
                        number("Scale per copy", r, \.scale, 1...200, "%")
                        number("Fade per copy", r, \.falloff, 0...100, "%")
                        hingeRows(r.hinge, copy: nil)
                        Text("Keyframe Spread or Slide, then add Delay to stagger the copies.")
                            .font(.caption).foregroundStyle(Theme.textDim)
                    default:
                        individual(r)
                    }
                    HStack {
                        Button(r.enabled ? "Bypass" : "Enable") {
                            state.editText("Toggle Letter Repeat") { $0.letterRepeat?.enabled.toggle() }
                        }
                        Spacer()
                        Button("Remove", role: .destructive) {
                            state.editText("Remove Letter Repeat") { $0.letterRepeat = nil }
                        }
                    }.font(.subheadline).padding(.vertical, 6)
                }
            } label: {
                Label("Letter Repeat", systemImage: "square.stack.3d.forward.dottedline")
                    .font(.subheadline.weight(.semibold))
            }.tint(Theme.accentGlow).padding(.vertical, 5)
        } else {
            Button {
                let ids = chosen.isEmpty ? last : chosen
                state.editText("Add Letter Repeat") {
                    $0.ensureCharIDs()
                    $0.letterRepeat = LetterRepeat(targets: ids)
                }
                tab = 0
                index = 1
                open = true
            } label: {
                HStack {
                    Label("Letter Repeat", systemImage: "plus.circle")
                    Spacer()
                    Text(chosen.isEmpty ? "Last letter" : "Selection").foregroundStyle(Theme.textDim)
                }.font(.subheadline).frame(minHeight: 38).contentShape(Rectangle())
            }.disabled(last.isEmpty)
        }
    }

    private func targeting(_ r: LetterRepeat) -> some View {
        let label = r.targets.isEmpty ? "Whole text" : TextStudioLogic.letters(text, ids: r.targets)
        return HStack {
            Text(label.isEmpty ? "Choose new letters" : label).lineLimit(1)
            Spacer()
            Menu {
                Button("Use selection") { target(chosen) }.disabled(chosen.isEmpty)
                Button("Last letter") { target(last) }.disabled(last.isEmpty)
                Button("Whole text") { target([]) }
            } label: {
                Label("Repeat", systemImage: "scope").frame(minHeight: 36)
            }
        }.font(.subheadline)
    }

    private func target(_ ids: [UInt32]) {
        state.editText("Change repeated letters") { $0.letterRepeat?.targets = ids }
    }

    private func number(_ name: String, _ r: LetterRepeat, _ key: WritableKeyPath<LetterRepeat, Animated<Double>>,
                        _ range: ClosedRange<Double>, _ unit: String = "", step: Double = 0) -> some View {
        TextRows(state: state).number(name, r[keyPath: key], range, unit: unit, step: step) { td, write in
            if td.letterRepeat != nil { write(&td.letterRepeat![keyPath: key]) }
        }
    }

    private func hingeRows(_ pose: LetterRepeat.Hinge?, copy: Int?) -> some View {
        let value = pose ?? LetterRepeat.Hinge()
        return DisclosureGroup(copy == nil ? "Tilt per copy & pivot" : "Adjust tilt & pivot") {
            VStack(alignment: .leading, spacing: 7) {
                axis("Tilt X", value, \.tiltX, copy, true)
                axis("Tilt Y", value, \.tiltY, copy, true)
                axis("Pivot X", value, \.pivotX, copy, false)
                axis("Pivot Y", value, \.pivotY, copy, false)
                Text(copy == nil ? "Same angles repeats the tilt. Build angles adds it per copy. Negative Y raises the pivot." :
                     "These offsets only affect copy \(copy ?? 1).")
                    .font(.caption).foregroundStyle(Theme.textDim)
            }
        }.font(.subheadline)
    }

    private func axis(_ label: String, _ pose: LetterRepeat.Hinge,
                      _ key: WritableKeyPath<LetterRepeat.Hinge, Animated<Double>>,
                      _ copy: Int?, _ angle: Bool) -> some View {
        TextRows(state: state).number(label, pose[keyPath: key], angle ? -180...180 : -500...500,
                                      unit: angle ? "°" : " px") { td, write in
            guard var current = td.letterRepeat else { return }
            if let copy {
                var extra = current.adjustments[copy] ?? LetterRepeat.Adjustment()
                var hinge = extra.hinge ?? LetterRepeat.Hinge()
                write(&hinge[keyPath: key])
                extra.hinge = hinge
                current.adjustments[copy] = extra
            } else {
                var hinge = current.hinge ?? LetterRepeat.Hinge()
                write(&hinge[keyPath: key])
                current.hinge = hinge
            }
            td.letterRepeat = current
        }
    }

    private func individual(_ r: LetterRepeat) -> some View {
        let n = index
        let a = r.adjustments[n] ?? LetterRepeat.Adjustment()
        return VStack(alignment: .leading, spacing: 8) {
            Stepper("Copy \(n)", value: $index, in: 1...48).font(.subheadline)
            if Double(n - 1) >= r.count.value(at: state.currentTime) {
                Text("This copy is outside the current count. Increase Copies to see it.")
                    .font(.caption).foregroundStyle(Theme.textDim)
            }
            offset("X", n, a, \.x, -500...500, " px")
            offset("Y", n, a, \.y, -500...500, " px")
            offset("Z", n, a, \.z, -500...500, " px")
            offset("Rotation", n, a, \.turn, -360...360, "\u{00B0}")
            offset("Opacity", n, a, \.opacity, 0...100, "%")
            hingeRows(a.hinge, copy: n)
            Button("Reset copy \(n)") {
                state.editText("Reset copy") { $0.letterRepeat?.adjustments[n] = nil }
            }.disabled(r.adjustments[n] == nil).font(.subheadline)
        }
    }

    private func offset(_ name: String, _ n: Int, _ a: LetterRepeat.Adjustment,
                        _ key: WritableKeyPath<LetterRepeat.Adjustment, Animated<Double>>,
                        _ range: ClosedRange<Double>, _ unit: String) -> some View {
        TextRows(state: state).number(name, a[keyPath: key], range, unit: unit) { td, write in
            guard var r = td.letterRepeat else { return }
            var item = r.adjustments[n] ?? LetterRepeat.Adjustment()
            write(&item[keyPath: key])
            r.adjustments[n] = item
            td.letterRepeat = r
        }
    }
}
