import SwiftUI

/// One saved / copied ease (bezier handles or a math curve).
struct SavedEase: Codable, Equatable, Identifiable {
    var id = UUID()
    var name: String
    var interpolation: Interpolation
    var out: EaseHandle
    var into: EaseHandle
    var curve: EaseCurve?
    var reversedSegment: Bool? = nil

    /// Mirror the timing definition, leaving the keyed values and times in place.
    func mirroredTiming() -> SavedEase {
        var result = self
        if interpolation == .bezier, curve == nil {
            result.out = EaseHandle(x: 1 - into.x, y: 1 - into.y)
            result.into = EaseHandle(x: 1 - out.x, y: 1 - out.y)
        } else if interpolation != .linear {
            result.reversedSegment = reversedSegment == true ? nil : true
        }
        return result
    }

    func velocity(at x: Double, valueDelta: Double, duration: Double) -> Double {
        guard duration > 1e-9, interpolation != .hold, curve?.kind != .steps else { return 0 }
        if interpolation == .bezier, let slope = curve?.cyclicSlope(at: x, reversed: reversedSegment == true) {
            return slope * valueDelta / duration
        }
        let a = max(0, x - 0.0001), b = min(1, x + 0.0001)
        guard b > a else { return 0 }
        return (progress(b) - progress(a)) / (b - a) * valueDelta / duration
    }

    func progress(_ x: Double) -> Double {
        switch interpolation {
        case .hold: return x >= 1 ? 1 : (reversedSegment == true && x > 0 ? 1 : 0)
        case .linear: return x
        case .bezier:
            if let curve { return reversedSegment == true ? 1 - curve.progress(1 - x) : curve.progress(x) }
            return BezierTiming.progress(x: x, p1: out, p2: into)
        }
    }
}

/// Flow-style graph editor, inside the bottom panel: pick a property (or All), the segment under the playhead,
/// then tap a curve or drag the handles. Changes apply live; the dot replays the motion so you feel the timing.
struct FlowGraphPanel: View {
    @ObservedObject var state: EditorState
    @State private var key: PropertyKey?            // nil = all animated properties
    @State private var speedView = false
    @State private var family = "Easing"
    @State private var scrubbingHandle = false
    @State private var clipboardEase: SavedEase?
    @State private var presetRevision = 0
    @AppStorage("awi.myCurves") private var savedData = Data()
    static var clipboard: SavedEase?

    private var saved: [SavedEase] { (try? JSONDecoder().decode([SavedEase].self, from: savedData)) ?? [] }

    var body: some View {
        VStack(spacing: 0) {
            PanelHeader(state: state, title: "Graph", showKeyNav: false, onBack: state.closeInspectorGraph)
            if state.animatedKeys.isEmpty && state.effectGraphTargets.isEmpty && state.selectedLayer?.timeRemap == nil {
                VStack(spacing: 8) {
                    Image(systemName: "point.topleft.down.to.point.bottomright.curvepath").font(.system(size: 28)).foregroundStyle(Theme.textDim)
                    Text("Add two keyframes on a property, then shape its motion here.")
                        .font(.system(size: 13)).foregroundStyle(Theme.textDim).multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity).padding()
            } else {
                propertyChips
                GeometryReader { available in
                    ScrollViewReader { scroll in
                        ScrollView {
                            VStack(spacing: 10) {
                                graph.frame(height: min(240, max(108, available.size.height - 52)))
                                    .id("selected-curve")
                                if current != nil {
                                    TSSegmented(options: [(false, "Value"), (true, "Speed")], selection: speedView) { speedView = $0 }
                                }
                                if let e = current, !speedView, e.interpolation != .bezier || e.curve != nil {
                                    Button("Edit Bézier Handles") {
                                        var custom = e
                                        custom.interpolation = .bezier
                                        custom.curve = nil
                                        custom.reversedSegment = nil
                                        if e.interpolation == .linear {
                                            custom.out = .linearOut
                                            custom.into = .linearIn
                                        }
                                        apply(custom)
                                        presetRevision += 1
                                    }
                                    .frame(minHeight: 44)
                                }
                                let families = state.graphTimeRemap ? ["Easing", "Motion"] : ["Easing", "Motion", "Loops"]
                                TSSegmented(options: families.map { ($0, $0) }, selection: family) { family = $0 }
                                presetColumn
                                controls
                            }.padding(.horizontal, 12).padding(.bottom, 12)
                                .frame(maxWidth: .infinity).contentShape(Rectangle())
                        }
                        .accessibilityIdentifier("graph-scroll")
                        .onChange(of: presetRevision) { _, _ in
                            scroll.scrollTo("selected-curve", anchor: .top)
                        }
                    }
                }
            }
        }
        .onDisappear { state.endEdit(); scrubbingHandle = false }
        .onChange(of: state.graphTimeRemap) { _, remap in if remap && family == "Loops" { family = "Easing" } }
        .onChange(of: current?.curve?.kind) { _, _ in selectFamily() }
        .onAppear {
            clipboardEase = Self.clipboard
            selectFamily()
            if let k = key, !state.animatedKeys.contains(k) { key = nil }
            if state.graphTimeRemap && state.selectedLayer?.timeRemap == nil { state.graphTimeRemap = false }
            if !state.graphTimeRemap, state.graphEffect == nil, state.animatedKeys.isEmpty {
                if state.selectedLayer?.timeRemap != nil { state.graphTimeRemap = true }
                else { state.graphEffect = state.effectGraphTargets.first?.target }
            }
        }
    }

    // MARK: Current segment

    /// The property the graph shows (the chosen one, else the first animated).
    /// With All, the first property that has a curve to show (two or more keys), so the graph never sits empty
    /// while another property could be drawn.
    private var shownKey: PropertyKey? {
        key ?? state.animatedKeys.first { !state.easeSegments($0).isEmpty } ?? state.animatedKeys.first
    }

    /// Segments of what the graph shows: a keyframed effect setting, else a transform property.
    private var shownSegs: [EaseSegment] {
        if state.graphTimeRemap { return state.remapSegments }
        if let g = state.graphEffect { return state.effectSegments(g) }
        return shownKey.map { state.easeSegments($0) } ?? []
    }

    private var segmentIndex: Int? {
        let segs = shownSegs
        guard !segs.isEmpty else { return nil }
        let t = state.currentTime
        return segs.firstIndex { t >= $0.t0 - 1e-4 && t < $0.t1 - 1e-4 } ?? (t < segs[0].t0 ? 0 : segs.count - 1)
    }

    private var current: SavedEase? {
        guard let i = segmentIndex else { return nil }
        let s = shownSegs[i]
        return SavedEase(name: "", interpolation: s.interpolation, out: s.out, into: s.into, curve: s.interpolation == .bezier ? s.curve : nil, reversedSegment: s.reversedSegment)
    }

    private func apply(_ e: SavedEase, continuous: Bool = false) {
        if state.graphTimeRemap {
            state.setRemapEase(segment: segmentIndex, ease: e, continuous: continuous)
        } else if let g = state.graphEffect {
            state.setEffectEase(g, segment: segmentIndex, interpolation: e.interpolation, out: e.out, into: e.into, curve: e.curve, reversedSegment: e.reversedSegment, continuous: continuous)
        } else if let k = key {
            state.setEase(k, segment: segmentIndex, interpolation: e.interpolation, out: e.out, into: e.into, curve: e.curve, reversedSegment: e.reversedSegment, continuous: continuous)
        } else {
            let t = shownKey.flatMap { k in segmentIndex.map { state.easeSegments(k)[$0].t0 } }
            state.setEaseAll(segmentAt: t, interpolation: e.interpolation, out: e.out, into: e.into, curve: e.curve, reversedSegment: e.reversedSegment, continuous: continuous)
        }
        if !continuous { UISelectionFeedbackGenerator().selectionChanged() }
    }

    // MARK: Pieces

    private var propertyChips: some View {
        HStack(spacing: 2) {
            Menu {
                if !state.animatedKeys.isEmpty {
                    Button("All") { key = nil; state.graphEffect = nil; state.graphTimeRemap = false }
                }
                ForEach(state.animatedKeys) { k in
                    Button(k.title) { key = k; state.graphEffect = nil; state.graphTimeRemap = false }
                }
                ForEach(state.effectGraphTargets, id: \.target) { e in
                    Button(e.title) { state.graphEffect = e.target; state.graphTimeRemap = false }
                }
                if state.selectedLayer?.timeRemap != nil {
                    Button("Time Remap") { state.graphTimeRemap = true }
                }
            } label: {
                Label(targetTitle, systemImage: "chevron.up.chevron.down")
                    .lineLimit(1).font(.system(size: 12, weight: .semibold))
                    .frame(minHeight: 44).padding(.horizontal, 8).contentShape(Rectangle())
            }
            .accessibilityLabel(targetTitle)
            .accessibilityHint("Choose the property to graph")
            Spacer(minLength: 0)
            segmentButton(-1)
            Text(segmentLabel).font(.system(size: 10, weight: .medium, design: .monospaced))
                .lineLimit(1).minimumScaleFactor(0.75).foregroundStyle(Theme.textDim)
            segmentButton(1)
        }
        .foregroundStyle(Theme.text)
        .padding(.horizontal, 10)
        .frame(height: 44)
    }

    private var targetTitle: String {
        if state.graphTimeRemap { return "Time Remap" }
        if let target = state.graphEffect {
            return state.effectGraphTargets.first { $0.target == target }?.title ?? "Effect"
        }
        return key?.title ?? "All Properties"
    }

    private func segmentButton(_ direction: Int) -> some View {
        let next = segmentIndex.map { $0 + direction }
        return Button {
            if let next, shownSegs.indices.contains(next) {
                state.pause()
                state.seek(shownSegs[next].t0)
            }
        } label: {
            Image(systemName: direction < 0 ? "chevron.left" : "chevron.right")
                .font(.system(size: 12, weight: .semibold))
                .frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(next.map { !shownSegs.indices.contains($0) } ?? true)
        .accessibilityLabel(direction < 0 ? "Previous graph segment" : "Next graph segment")
    }

    private var currentSegmentDuration: Double {
        guard let k = segmentIndex, shownSegs.indices.contains(k) else { return 1 }
        return shownSegs[k].t1 - shownSegs[k].t0
    }

    private var remapValueDelta: Double? {
        guard state.graphTimeRemap, let k = segmentIndex, let a = state.selectedLayer?.timeRemap,
              k + 1 < a.keyframes.count else { return nil }
        return a.keyframes[k + 1].value - a.keyframes[k].value
    }

    private var segmentLabel: String {
        guard let i = segmentIndex else { return "" }
        let s = shownSegs[i]
        return String(format: "%.2fs → %.2fs", s.t0, s.t1)
    }

    @ViewBuilder private var graph: some View {
        if let e = current {
            ZStack(alignment: .topTrailing) {
                if e.curve == nil && e.interpolation == .bezier && !speedView {
                    CurveEditor(segment: EaseSegment(t0: 0, t1: 1, interpolation: .bezier, out: e.out, into: e.into)) { out, into, done in
                        var n = e; n.out = out; n.into = into; n.curve = nil; n.reversedSegment = nil
                        apply(n, continuous: true)
                        if done { state.endEdit() }
                    }
                } else if let curve = e.curve, curve.kind.paramA != nil, !speedView {
                    ParameterCurveEditor(ease: e) { value, done in
                        var n = e; n.curve = value
                        apply(n, continuous: true)
                        if done { state.endEdit() }
                    }
                } else {
                    CurvePlot(ease: e, speed: speedView, valueDelta: remapValueDelta,
                              segmentDuration: currentSegmentDuration)
                }
                if !speedView { ReplayDot(ease: e).allowsHitTesting(false) }
            }
            .frame(minHeight: 100)
        } else {
            // One keyframe only: there's no segment yet. Draw the curve a new segment would get and say why.
            ZStack {
                CurvePlot(ease: SavedEase(name: "", interpolation: .bezier, out: .easyOut, into: .easyIn, curve: nil), speed: speedView)
                    .opacity(0.35)
                Text("Add a second keyframe to shape this curve.")
                    .font(.system(size: 12)).foregroundStyle(Theme.textDim).multilineTextAlignment(.center).padding(.horizontal, 24)
            }
            .frame(minHeight: 100)
        }
    }

    @ViewBuilder private var controls: some View {
        if let e = current {
            VStack(spacing: 6) {
                if e.curve == nil && e.interpolation == .bezier {
                    handleFields(e, outgoing: true)
                    handleFields(e, outgoing: false)
                }
                if let c = e.curve, let pa = c.kind.paramA {
                    paramRow(pa.0, value: c.a, range: pa.1) { v in var n = e; n.curve?.a = c.kind.hasIntegerCount ? v.rounded() : v; apply(n, continuous: true) }
                }
                if let c = e.curve, let pb = c.kind.paramB {
                    paramRow(pb.0, value: c.b, range: pb.1) { v in var n = e; n.curve?.b = v; apply(n, continuous: true) }
                }
                HStack(spacing: 6) {
                    small("Copy", "doc.on.doc") { Self.clipboard = e; clipboardEase = e }
                    small("Paste", "doc.on.clipboard") {
                        if let c = clipboardEase { apply(c); presetRevision += 1 }
                    }
                    .disabled(clipboardEase == nil || (state.graphTimeRemap && !Self.isAllowedForRemap(clipboardEase?.curve?.kind)))
                    small("Mirror", "arrow.left.and.right") { apply(e.mirroredTiming()); presetRevision += 1 }
                        .disabled(e.interpolation == .linear)
                    small("Save", "star") {
                        var list = saved
                        var n = e; n.id = UUID(); n.name = "My Curve \(list.count + 1)"
                        list.append(n)
                        savedData = (try? JSONEncoder().encode(list)) ?? savedData
                    }
                }
            }
        }
    }

    private func handleFields(_ e: SavedEase, outgoing: Bool) -> some View {
        let h = outgoing ? e.out : e.into
        return HStack(spacing: 6) {
            NumberField(value: h.x, label: outgoing ? "Out X" : "In X", step: 0.01, precision: 2, controlHeight: 44,
                        onDragBegin: { scrubbingHandle = true; state.beginEdit("Edit Easing") }, onDragEnd: { state.endEdit(); scrubbingHandle = false }) { v in
                var n = e
                if outgoing { n.out.x = min(1, max(0, v)) } else { n.into.x = min(1, max(0, v)) }
                apply(n, continuous: scrubbingHandle)
            }
            NumberField(value: h.y, label: outgoing ? "Out Y" : "In Y", step: 0.01, precision: 2, controlHeight: 44,
                        onDragBegin: { scrubbingHandle = true; state.beginEdit("Edit Easing") }, onDragEnd: { state.endEdit(); scrubbingHandle = false }) { v in
                var n = e
                guard v.isFinite else { return }
                if outgoing { n.out.y = v } else { n.into.y = v }
                apply(n, continuous: scrubbingHandle)
            }
        }.frame(minHeight: 44)
    }

    private func paramRow(_ label: String, value: Double, range: ClosedRange<Double>, _ set: @escaping (Double) -> Void) -> some View {
        HStack(spacing: 8) {
            Text(label).font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.textDim).frame(width: 74, alignment: .leading)
            ValueScrubber(value: value, range: range, step: ["Cycles", "Bounces", "Steps"].contains(label) ? 1 : 0.01, onChange: set, onEnd: { state.endEdit() })
        }
    }

    private func small(_ title: String, _ icon: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 2) {
                Image(systemName: icon).font(.system(size: 12, weight: .semibold))
                Text(title).font(.system(size: 9, weight: .semibold))
            }
            .frame(maxWidth: .infinity, minHeight: 44)
            .background(RoundedRectangle(cornerRadius: 8).fill(Theme.raised))
            .foregroundStyle(Theme.text)
        }
        .buttonStyle(.plain)
    }

    static func isAllowedForRemap(_ kind: EaseCurve.Kind?) -> Bool {
        guard let kind else { return true }
        return ![.cycleRepeat, .cyclePingPong, .spring, .swing].contains(kind)
    }

    private func selectFamily() {
        guard let kind = current?.curve?.kind else { family = "Easing"; return }
        if [.cycleRepeat, .cyclePingPong].contains(kind) && !state.graphTimeRemap { family = "Loops" }
        else if EaseCurve.Kind.additionalMotion.contains(kind) { family = "Motion" }
        else { family = "Easing" }
    }

    private var presetColumn: some View {
        VStack(alignment: .leading, spacing: 8) {
            if family == "Easing" {
                section("Easing")
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 3), spacing: 6) {
                    ForEach(EasePreset.all.filter { ["linear", "easy", "in", "out", "hold"].contains($0.id) }) { p in
                        presetTile(p.name, ease: SavedEase(name: p.name, interpolation: p.interpolation, out: p.out, into: p.into, curve: nil))
                    }
                    ForEach(EaseCurve.Kind.additionalTiming, id: \.self) { curveTile($0) }
                    presetTile("Custom", ease: SavedEase(name: "Custom", interpolation: .bezier, out: current?.out ?? .easyOut, into: current?.into ?? .easyIn, curve: nil))
                }
            } else if family == "Motion" {
                section("Motion")
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 3), spacing: 6) {
                    ForEach(EaseCurve.Kind.additionalMotion.filter { !state.graphTimeRemap || $0 != .spring && $0 != .swing }, id: \.self) { curveTile($0) }
                }
            } else {
                section("Loops between these keys")
                HStack(spacing: 6) { curveTile(.cycleRepeat); curveTile(.cyclePingPong) }
                Text("Repeat snaps to the first value. Back & Forth returns to it. Cycles controls the forward passes; Smoothness rounds each turn. Both land on the final key.")
                    .font(.caption).foregroundStyle(Theme.textDim)
            }
            if !saved.isEmpty {
                section("My Curves")
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 3), spacing: 6) {
                    ForEach(saved.filter { !state.graphTimeRemap || Self.isAllowedForRemap($0.curve?.kind) }) { presetTile($0.name, ease: $0) }
                }
            }
        }
    }

    private func section(_ t: String) -> some View {
        Text(t.uppercased()).font(.system(size: 9, weight: .bold)).foregroundStyle(Theme.textDim).padding(.top, 4)
    }

    private func curveTile(_ k: EaseCurve.Kind) -> some View {
        presetTile(k.title, ease: SavedEase(name: k.title, interpolation: .bezier, out: .easyOut, into: .easyIn, curve: EaseCurve(k)))
    }

    private func presetTile(_ title: String, ease: SavedEase) -> some View {
        let on = current.map { $0.interpolation == ease.interpolation && $0.curve?.kind == ease.curve?.kind
            && (ease.curve != nil || ($0.out == ease.out && $0.into == ease.into)) } ?? false
        return Button {
            if !on {
                apply(ease)
                presetRevision += 1
            }
        } label: {
            HStack(spacing: 6) {
                CurvePlot(ease: ease, speed: false, thumb: true).frame(width: 30, height: 22)
                Text(title).font(.system(size: 11, weight: .semibold)).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .padding(6).frame(maxWidth: .infinity, minHeight: 44)
            .background(RoundedRectangle(cornerRadius: 8).fill(on ? Theme.accent.opacity(0.35) : Theme.raised))
            .foregroundStyle(Theme.text)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
    }
}

/// Read-only curve (value or speed view); also used for thumbnails.
struct CurvePlot: View {
    let ease: SavedEase
    var speed: Bool
    var thumb = false
    var valueDelta: Double? = nil
    var segmentDuration: Double = 1

    var body: some View {
        Canvas { ctx, size in
            let inset: CGFloat = thumb ? 2 : 24
            let box = CGRect(x: inset, y: size.height * (thumb ? 0.12 : 0.2), width: size.width - inset * 2, height: size.height * (thumb ? 0.76 : 0.6))
            if !thumb {
                ctx.fill(Path(roundedRect: CGRect(origin: .zero, size: size), cornerRadius: 14), with: .color(Theme.surface))
                var grid = Path()
                for i in 0...4 {
                    let y = box.minY + box.height * CGFloat(i) / 4
                    grid.move(to: CGPoint(x: box.minX, y: y)); grid.addLine(to: CGPoint(x: box.maxX, y: y))
                }
                ctx.stroke(grid, with: .color(Theme.stroke), lineWidth: 1)
            }
            let n = thumb ? 40 : 160
            var ys: [Double] = (0...n).map { ease.progress(Double($0) / Double(n)) }
            if speed {
                let rates = (0...n).map { ease.velocity(at: Double($0) / Double(n), valueDelta: valueDelta ?? 1, duration: segmentDuration) }
                do {
                    let low = min(0, rates.min() ?? 0), high = max(0.01, rates.max() ?? 0)
                    ys = rates.map { ($0 - low) / (high - low) }
                    let y = box.maxY - CGFloat(-low / (high - low)) * box.height
                    var zero = Path(); zero.move(to: CGPoint(x: box.minX, y: y)); zero.addLine(to: CGPoint(x: box.maxX, y: y))
                    ctx.stroke(zero, with: .color(Theme.textDim), style: StrokeStyle(lineWidth: 1, dash: [3,3]))
                    ctx.draw(Text(String(format: "%+.2f / %+.2f", low, high) + (valueDelta != nil ? " ×" : " progress/s")).font(.system(size: 10, design: .monospaced)).foregroundColor(Theme.textDim),
                             at: CGPoint(x: box.minX, y: 4), anchor: .topLeading)
                }
            }
            // Fit overshoot and anticipation without changing the mathematical curve.
            let low = speed ? 0 : min(0, ys.min() ?? 0)
            let high = speed ? 1 : max(1, ys.max() ?? 1)
            var path = Path()
            for (i, y) in ys.enumerated() {
                let p = CGPoint(x: box.minX + CGFloat(i) / CGFloat(n) * box.width, y: box.maxY - CGFloat((y - low) / (high - low)) * box.height)
                if i == 0 {
                    path.move(to: p)
                } else {
                    if !speed, ease.curve?.kind == .steps || ease.interpolation == .hold {
                        let previousY = box.maxY - CGFloat((ys[i - 1] - low) / (high - low)) * box.height
                        path.addLine(to: CGPoint(x: p.x, y: previousY))
                    }
                    path.addLine(to: p)
                }
            }
            ctx.stroke(path, with: .color(Theme.accentGlow), style: StrokeStyle(lineWidth: thumb ? 1.6 : 3, lineCap: .round, lineJoin: .round))
        }
    }
}

/// A dot that keeps replaying the eased motion (left → right), so the timing can be felt at a glance.
struct ReplayDot: View {
    let ease: SavedEase

    var body: some View {
        if isUITesting {
            EmptyView()
        } else {
            SwiftUI.TimelineView(.animation) { tl in
                let cycle = 1.4
                let t = tl.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: cycle) / cycle
                let x = min(1, t / 0.75)
                let p = ease.progress(x)
                GeometryReader { geo in
                    let w = geo.size.width - 48
                    Circle().fill(Theme.keyframe).frame(width: 12, height: 12)
                        .shadow(color: Theme.keyframe.opacity(0.7), radius: 5)
                        .position(x: 24 + CGFloat(p) * w, y: 10)
                }
            }
            .frame(height: 20)
        }
    }
}
