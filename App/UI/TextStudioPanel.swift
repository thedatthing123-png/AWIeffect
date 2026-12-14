import SwiftUI
import UIKit

extension EditorState {
    /// Starts typing on the canvas: the editor makes room above the keyboard and dims everything else.
    func beginTyping() {
        guard !textTyping, let layer = selectedLayer, layer.text != nil, !layer.isLocked else { return }
        pause()
        beginEdit("Type Text")
        textTyping = true
    }

    func endTyping() {
        textTyping = false
        TextStudioSession.shared.caret = nil
        endEdit()
    }

    /// Live text while typing (one undo step for the whole typing session).
    func setTextLive(_ s: String) {
        guard let layer = selectedLayer, layer.text != nil, !layer.isLocked else { return }
        mutate("Type Text") { p in
            // Keeps the ids of untouched letters, so colors / letter styles / split parts stay on their letters.
            guard let index = p.layers.firstIndex(where: { $0.id == layer.id }) else { return }
            p.layers[index].text?.setString(s)
        }
    }

    /// Prefix of animators the Letters section owns (per-word / per-letter style, split parts).
    static let styleAnimatorPrefix = "✦ "
    static let partAnimatorPrefix = "◆ "

    /// Style just these characters (size, raise, turn, opacity, blur) with an animator on exactly those letters.
    func styleRange(_ start: Int, _ end: Int, _ change: (inout TextAnimatorProperties) -> Void) {
        guard selectedLayer?.text != nil else { return }
        let name = Self.styleAnimatorPrefix + "\(start)-\(end)"
        editTextContinuous { td in
            if let i = td.animators.firstIndex(where: { $0.name == name }) {
                change(&td.animators[i].properties)
            } else {
                td.migrateToCharIDs()
                var a = TextAnimator(name: name)
                a.selector.targetIDs = TextStudioLogic.ids(td, range: start..<end)
                change(&a.properties)
                td.animators.append(a)
            }
        }
    }

    /// Split mode: one animator per word (or letter) so each part animates on its own inside one layer.
    func setSplit(_ unit: TextUnit?) {
        guard let t = selectedLayer?.text else { return }
        editText(unit == nil ? "Join Text" : "Split Text") { td in
            td.animators.removeAll { $0.name.hasPrefix(Self.partAnimatorPrefix) }
            guard let unit else { return }
            td.migrateToCharIDs()
            let parts = TextParts.ranges(t.string, unit: unit)
            for (k, r) in parts.enumerated() {
                var a = TextAnimator(name: Self.partAnimatorPrefix + "\(unit == .words ? "Word" : "Letter") \(k + 1) · \(r.text)")
                a.selector.targetIDs = TextStudioLogic.ids(td, range: r.start..<r.end)
                a.properties.position = Animated(Vec2(0, 0))
                a.properties.scale = Animated(Vec2(100, 100))
                a.properties.rotation = Animated(0)
                a.properties.opacity = Animated(100)
                td.animators.append(a)
            }
        }
    }
}

enum TextParts {
    struct Part { let text: String; let start: Int; let end: Int }

    static func ranges(_ s: String, unit: TextUnit) -> [Part] {
        let chars = Array(s)
        if unit != .words {
            return chars.enumerated().compactMap { i, c in c.isWhitespace ? nil : Part(text: String(c), start: i, end: i + 1) }
        }
        var out: [Part] = []
        var i = 0
        while i < chars.count {
            if chars[i].isWhitespace { i += 1; continue }
            var j = i
            while j < chars.count, !chars[j].isWhitespace { j += 1 }
            out.append(Part(text: String(chars[i..<j]), start: i, end: j))
            i = j
        }
        return out
    }
}

enum TextStudioTab: String, CaseIterable {
    case style = "Style", layout = "Layout", animate = "Animate", threeD = "3D", presets = "Presets"

    var icon: String {
        switch self {
        case .style: return "textformat"
        case .layout: return "text.alignleft"
        case .animate: return "diamond"
        case .threeD: return "cube"
        case .presets: return "square.stack"
        }
    }
}

/// Text Studio stays alongside the live canvas and timeline.
/// On the canvas: tap a letter to type at that spot, drag across letters to select them, drag selected letters to move
/// them (writes an animator), pinch to size the selection or the whole text.
struct TextPanel: View {
    @ObservedObject var state: EditorState
    @ObservedObject private var session = TextStudioSession.shared
    let startPen: (PenTarget, PenStyle) -> Void
    @AppStorage("awi.textStudioTab") private var tabRaw = TextStudioTab.style.rawValue
    @State private var pickingTextRange = false

    private var tab: TextStudioTab { TextStudioTab(rawValue: tabRaw) ?? .style }

    var body: some View {
        VStack(spacing: 0) {
            header
                .background(Theme.panel)
            if state.selectedLayer?.text != nil {
                tabBar
                Divider().overlay(Theme.stroke)
                if tab == .presets {
                    TextPresetBrowser(state: state)
                } else {
                    ScrollViewReader { scroll in
                        ScrollView {
                            VStack(alignment: .leading, spacing: 10) {
                                switch tab {
                                case .style: TextStyleTab(state: state)
                                case .layout: TextLayoutTab(state: state, startPen: startPen)
                                case .animate:
                                    if let text = state.selectedLayer?.text, text.animators.contains(where: { $0.importedStart != nil }) {
                                        HStack {
                                            Text("Imported Motion Speed").font(.caption).foregroundStyle(Theme.textDim)
                                            ValueScrubber(value: (text.importedAnimationSpeed ?? 1) * 100, range: 10...400, step: 1,
                                                          unit: "%", onBegin: { state.beginEdit("Imported Text Speed") },
                                                          onChange: { percent in state.mutateLayer { $0.text?.importedAnimationSpeed = percent / 100 } },
                                                          onEnd: { state.endEdit() })
                                                .frame(height: 44)
                                                .accessibilityLabel("Imported Motion Speed")
                                        }
                                    }
                                    TextAnimateTab(state: state) { id in
                                        withAnimation(.easeOut(duration: 0.2)) { scroll.scrollTo(id, anchor: .top) }
                                    }
                                case .presets: EmptyView()
                                case .threeD: Text3DTab(state: state)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 12).padding(.top, 6).padding(.bottom, 24)
                            .disabled(state.selectedLayer?.isLocked == true)
                        }
                        .id(tabRaw)
                        .transaction { $0.animation = nil }
                    }
                }
            }
        }
        .onAppear { session.follow(state.selectedLayerID) }
        .onChange(of: state.selectedLayerID) { _, id in
            pickingTextRange = false
            session.follow(id)
        }
        .onChange(of: state.selectedLayer?.text?.string) {
            guard let text = state.selectedLayer?.text, session.hasSelection else { return }
            let live = Set(text.resolvedCharIDs)
            let selected = session.selectedIDs.filter { live.contains($0) }
            if selected != session.selectedIDs { session.selectedIDs = selected }
        }
        .awiSheet(isPresented: $pickingTextRange, heightFraction: 0.57) {
            if let text = state.selectedLayer?.text {
                TextRangePicker(text: text, selectedIDs: session.selectedIDs) { ids in
                    session.selectedIDs = ids
                    pickingTextRange = false
                }
            }
        }
    }

    private var header: some View {
        HStack(spacing: 6) {
            Button { session.expanded = false; state.panel = .none } label: {
                Image(systemName: "chevron.down").font(.system(size: 15, weight: .semibold)).frame(width: TS.tap, height: TS.tap)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain).foregroundStyle(Theme.text)
            .accessibilityLabel("Panel Back")
            Text("Text Studio")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Theme.text)
                .lineLimit(1)
            Spacer(minLength: 4)
            if let text = state.selectedLayer?.text { rangeButton(text) }
            TSIconButton(icon: session.expanded ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
                         label: session.expanded ? "Shrink Text Studio" : "Expand Text Studio", active: session.expanded) {
                session.expanded.toggle()
            }
            Button { state.beginTyping() } label: {
                Label("Type", systemImage: "character.cursor.ibeam").font(.system(size: 13, weight: .bold))
                    .padding(.horizontal, 11).frame(minHeight: 34)
                    .background(Theme.action, in: RoundedRectangle(cornerRadius: 8))
                    .foregroundStyle(.white)
                    .frame(minHeight: TS.tap)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Type Text")
            .disabled(state.selectedLayer?.isLocked == true)
        }
        .padding(.horizontal, 8)
    }

    private func rangeButton(_ text: TextData) -> some View {
        let selected = TextStudioLogic.letters(text, ids: session.selectedIDs)
        return Button { pickingTextRange = true } label: {
            HStack(spacing: 4) {
                Image(systemName: selected.isEmpty ? "text.alignleft" : "selection.pin.in.out")
                Text(selected.isEmpty ? "Layer" : selected).lineLimit(1).frame(maxWidth: 92)
                Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold))
            }
            .font(.system(size: 11, weight: .semibold))
            .padding(.horizontal, 8)
            .frame(minWidth: TS.tap, minHeight: 33)
            .background(Theme.stage.opacity(0.66), in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.stroke))
            .frame(minHeight: TS.tap)
            .foregroundStyle(selected.isEmpty ? Theme.text : Theme.accentGlow)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Choose Text Range")
        .accessibilityValue(selected.isEmpty ? "Whole layer" : selected)
    }

    private var tabBar: some View {
        HStack(spacing: 3) {
            ForEach(TextStudioTab.allCases, id: \.self) { item in
                Button { tabRaw = item.rawValue } label: {
                    VStack(spacing: 4) {
                        Image(systemName: item.icon).font(.system(size: 13, weight: .semibold))
                        Text(item.rawValue).font(.system(size: 10, weight: .semibold))
                            .lineLimit(1).minimumScaleFactor(0.75)
                    }
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .foregroundStyle(tab == item ? Theme.accentGlow : Theme.textDim)
                    .background {
                        if tab == item {
                            RoundedRectangle(cornerRadius: 9).fill(Theme.panel)
                                .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(Theme.accent.opacity(0.7)))
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Text Studio Tab " + item.rawValue)
                .accessibilityAddTraits(tab == item ? .isSelected : [])
            }
        }
        .padding(3)
        .background(Theme.stage.opacity(0.75), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Theme.stroke))
        .padding(.horizontal, 10).padding(.vertical, 4)
    }
}

private struct TextRangePicker: View {
    let text: TextData
    let selectedIDs: [UInt32]
    let choose: ([UInt32]) -> Void
    @State private var unit = TextUnit.words

    private var choices: [TextParts.Part] {
        if unit == .lines {
            var start = 0
            return text.string.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).compactMap { line in
                let lower = start
                start += line.count + 1
                guard !line.isEmpty else { return nil }
                return TextParts.Part(text: String(line), start: lower, end: lower + line.count)
            }
        }
        return TextParts.ranges(text.string, unit: unit)
    }

    var body: some View {
        VStack(spacing: 10) {
            Text("Edit Text Range").font(.headline).foregroundStyle(Theme.text)
                .frame(maxWidth: .infinity, alignment: .leading)
            TSButton(title: "Whole Layer", icon: selectedIDs.isEmpty ? "checkmark" : "text.alignleft") { choose([]) }
            TSSegmented(options: [(TextUnit.words, "Words"), (.characters, "Letters"), (.lines, "Lines")],
                        selection: unit, label: "Range Units") { unit = $0 }
            ScrollView {
                let ids = text.resolvedCharIDs
                let selected = Set(selectedIDs)
                LazyVStack(spacing: 1) {
                    ForEach(choices, id: \.start) { part in
                        let slice = ids[part.start..<part.end]
                        let active = slice.count == selected.count && slice.allSatisfy(selected.contains)
                        Button { choose(Array(slice)) } label: {
                            HStack {
                                Text(part.text).lineLimit(2)
                                Spacer()
                                if active { Image(systemName: "checkmark") }
                            }
                            .font(.system(size: 15, weight: .medium))
                            .foregroundStyle(active ? Theme.accentGlow : Theme.text)
                            .padding(.horizontal, 12).frame(minHeight: TS.tap)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(active ? .isSelected : [])
                        Divider().overlay(Theme.stroke)
                    }
                }
            }
        }
        .padding(16)
        .background(Theme.shell.ignoresSafeArea())
    }
}

/// Typing bar shown above the keyboard while you type (the rest of the editor steps aside). The field's caret and the
/// caret drawn on the canvas are the same: tap a letter on the canvas to move it there.
struct TypeBar: View {
    @ObservedObject var state: EditorState
    @ObservedObject private var session = TextStudioSession.shared
    @State private var draft = ""
    @State private var showFonts = false
    @State private var fontTargetIDs: [UInt32] = []
    @State private var fontLayerID: UUID?

    private var selectedCharacters: [UInt32] {
        guard let text = state.selectedLayer?.text, let range = session.caret, !range.isEmpty else { return [] }
        return TextStudioLogic.ids(text, range: range)
    }

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                Button {
                    fontLayerID = state.selectedLayerID
                    fontTargetIDs = selectedCharacters
                    showFonts = true
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "textformat").font(.system(size: 13, weight: .bold))
                        if let text = state.selectedLayer?.text {
                            Text(TextStudioLogic.fontName(text, ids: selectedCharacters).map(FontLibrary.displayName) ?? "Mixed Fonts")
                                .lineLimit(1)
                        }
                    }
                    .font(.system(size: 13, weight: .semibold))
                    .padding(.horizontal, 10).frame(minHeight: TS.tap)
                    .background(RoundedRectangle(cornerRadius: 9).fill(Theme.surface))
                    .foregroundStyle(Theme.text)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Font")
                Spacer()
                if let range = session.caret, !range.isEmpty {
                    Button {
                        guard let text = state.selectedLayer?.text else { return }
                        let ids = TextStudioLogic.ids(text, range: range)
                        state.endTyping()
                        session.selectedIDs = ids
                    } label: {
                        Label("Select", systemImage: "character.cursor.ibeam")
                            .font(.system(size: 13, weight: .semibold))
                            .padding(.horizontal, 10).frame(minHeight: TS.tap)
                            .background(RoundedRectangle(cornerRadius: 9).fill(Theme.surface))
                            .foregroundStyle(Theme.text)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Edit Selected Text")
                }
                Button { state.endTyping() } label: {
                    Image(systemName: "checkmark").font(.system(size: 16, weight: .bold))
                        .frame(width: 52, height: TS.tap).background(RoundedRectangle(cornerRadius: 9).fill(Theme.accent))
                        .foregroundStyle(.white)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Done Typing")
            }
            ZStack(alignment: .topLeading) {
                CaretTextView(text: $draft, selection: $session.caret, focus: true)
                    .frame(minHeight: TS.tap, maxHeight: 96)
                if draft.isEmpty {
                    Text("Type your text").font(.system(size: 16, weight: .semibold)).foregroundStyle(Theme.textDim)
                        .padding(.horizontal, 11).padding(.vertical, 10).allowsHitTesting(false)
                }
            }
            .background(RoundedRectangle(cornerRadius: 10).fill(Theme.surface))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(Theme.accent, lineWidth: 1.5))
            .onChange(of: draft) { _, s in if s != state.selectedLayer?.text?.string { state.setTextLive(s) } }
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background(Theme.background)
        .onAppear {
            draft = state.selectedLayer?.text?.string ?? ""
            if session.caret == nil { let n = draft.count; session.caret = n..<n }
        }
        .awiSheet(isPresented: $showFonts) {
            if let text = state.selectedLayer?.text {
                let font = TextStudioLogic.fontName(text, ids: fontTargetIDs) ?? text.fontName
                let sample = fontTargetIDs.isEmpty ? draft : TextStudioLogic.letters(text, ids: fontTargetIDs)
                FontPicker(current: font, sample: sample) { name in
                    guard state.selectedLayerID == fontLayerID else { return }
                    state.editText(fontTargetIDs.isEmpty ? "Font" : "Selection Font") {
                        TextStudioLogic.applyFont(name, to: &$0, ids: fontTargetIDs)
                    }
                }
            }
        }
    }
}

/// UITextView-backed field whose caret / selection is shared (in Character indices) with the canvas.
struct CaretTextView: UIViewRepresentable {
    @Binding var text: String
    @Binding var selection: Range<Int>?
    var focus: Bool

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> UITextView {
        let v = UITextView()
        v.backgroundColor = .clear
        v.font = .systemFont(ofSize: 16, weight: .semibold)
        v.textColor = UIColor(Theme.text)
        v.tintColor = UIColor(Theme.accentGlow)
        v.autocorrectionType = .no
        v.spellCheckingType = .no
        v.smartQuotesType = .no
        v.textContainerInset = UIEdgeInsets(top: 10, left: 6, bottom: 10, right: 6)
        v.delegate = context.coordinator
        v.accessibilityLabel = "Text Input"
        v.text = text
        return v
    }

    func updateUIView(_ v: UITextView, context: Context) {
        context.coordinator.parent = self
        guard v.markedTextRange == nil else { return }       // never interrupt IME composition
        if v.text != text {
            context.coordinator.applying = true
            v.text = text
            context.coordinator.applying = false
        }
        if let sel = selection {
            let s = v.text ?? ""
            let a = TextStudioLogic.utf16Offset(ofCharacter: sel.lowerBound, in: s)
            let b = TextStudioLogic.utf16Offset(ofCharacter: sel.upperBound, in: s)
            let ns = NSRange(location: a, length: max(0, b - a))
            if v.selectedRange != ns {
                context.coordinator.applying = true
                v.selectedRange = ns
                context.coordinator.applying = false
            }
        }
        if focus, !v.isFirstResponder, v.window != nil { DispatchQueue.main.async { v.becomeFirstResponder() } }
        else if focus, !v.isFirstResponder { DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { v.becomeFirstResponder() } }
    }

    final class Coordinator: NSObject, UITextViewDelegate {
        var parent: CaretTextView
        var applying = false
        init(_ p: CaretTextView) { parent = p }

        func textViewDidChange(_ v: UITextView) {
            guard !applying else { return }
            parent.text = v.text ?? ""
            report(v)
        }

        func textViewDidChangeSelection(_ v: UITextView) {
            guard !applying, v.markedTextRange == nil else { return }
            report(v)
        }

        private func report(_ v: UITextView) {
            let s = v.text ?? ""
            let r = v.selectedRange
            let a = TextStudioLogic.characterIndex(ofUTF16: r.location, in: s)
            let b = TextStudioLogic.characterIndex(ofUTF16: r.location + r.length, in: s)
            let new = a..<max(a, b)
            let binding = parent.$selection
            if binding.wrappedValue != new { DispatchQueue.main.async { binding.wrappedValue = new } }
        }
    }
}

extension FontLibrary {
    /// Readable font name for buttons ("AvenirNext-HeavyItalic" -> "Avenir Next Heavy Italic").
    static func displayName(_ postScript: String) -> String {
        guard !postScript.isEmpty else { return "Font" }
        var out = ""
        for (i, ch) in postScript.replacingOccurrences(of: "-", with: " ").enumerated() {
            if i > 0, ch.isUppercase, let last = out.last, last.isLowercase { out.append(" ") }
            out.append(ch)
        }
        return out
    }
}
