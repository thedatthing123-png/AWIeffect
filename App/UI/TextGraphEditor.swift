import SwiftUI

/// What the text graph edits: an animator property, or one of a selector's timing values.
enum TextEaseTarget: Hashable {
    case cascade
    case property(TextPropKey)
    case selector(Int, SelectorValue)

    enum SelectorValue: String, CaseIterable, Hashable {
        case start = "Start", end = "End", offset = "Offset", amount = "Amount"
        var path: WritableKeyPath<TextSelector, Animated<Double>> {
            switch self { case .start: return \.start; case .end: return \.end; case .offset: return \.offset; case .amount: return \.amount }
        }
    }

    var title: String {
        switch self {
        case .cascade: return "Progress"
        case .property(let k): return k.title
        case .selector(_, let v): return v.rawValue
        }
    }
}

/// Easing for a text animator property: same curve editor and presets as the layer graph editor, applied to the
/// property's keyframes (position, glow, tracking…) inside one animator.
extension EditorState {
    private func withTextAnimated(_ animatorID: UUID, _ target: TextEaseTarget,
                                  _ f: (inout [Interpolation], inout [EaseHandle], inout [EaseHandle], inout [EaseCurve?], inout [Bool?]) -> Void,
                                  label: String, continuous: Bool) {
        func apply<V>(_ a: inout Animated<V>) {
            var interps = a.keyframes.map(\.interpolation), outs = a.keyframes.map(\.easeOut)
            var ins = a.keyframes.map(\.easeIn), curves = a.keyframes.map(\.curve)
            var reversed = a.keyframes.map(\.reversedSegment)
            f(&interps, &outs, &ins, &curves, &reversed)
            for k in a.keyframes.indices {
                a.keyframes[k].interpolation = interps[k]
                a.keyframes[k].easeOut = outs[k]
                a.keyframes[k].easeIn = ins[k]
                a.keyframes[k].curve = curves[k]
                a.keyframes[k].reversedSegment = reversed[k]
            }
        }
        let change: (inout TextData) -> Void = { td in
            guard let i = td.animators.firstIndex(where: { $0.id == animatorID }) else { return }
            switch target {
            case .cascade:
                if var motion = td.animators[i].cascade {
                    apply(&motion.progress)
                    td.animators[i].cascade = motion
                }
            case .property(let key):
                switch key.access {
                case .scalar(let kp): if var a = td.animators[i].properties[keyPath: kp] { apply(&a); td.animators[i].properties[keyPath: kp] = a }
                case .vector(let kp): if var a = td.animators[i].properties[keyPath: kp] { apply(&a); td.animators[i].properties[keyPath: kp] = a }
                case .color(let kp): if var a = td.animators[i].properties[keyPath: kp] { apply(&a); td.animators[i].properties[keyPath: kp] = a }
                }
            case .selector(let k, let v):
                td.animators[i].setSelector(k) { sel in
                    var a = sel[keyPath: v.path]
                    apply(&a)
                    sel[keyPath: v.path] = a
                }
            }
        }
        if continuous { beginEdit(label); editTextContinuous(change) } else { editText(label, change) }
    }

    func textEaseSegments(_ animatorID: UUID, _ target: TextEaseTarget) -> [EaseSegment] {
        guard let td = selectedLayer?.text, let an = td.animators.first(where: { $0.id == animatorID }) else { return [] }
        func segs<V>(_ a: Animated<V>?) -> [EaseSegment] {
            guard let a, a.keyframes.count >= 2 else { return [] }
            return (0..<(a.keyframes.count - 1)).map { k in
                EaseSegment(t0: a.keyframes[k].time, t1: a.keyframes[k + 1].time, interpolation: a.keyframes[k].interpolation,
                            out: a.keyframes[k].easeOut, into: a.keyframes[k + 1].easeIn, curve: a.keyframes[k].curve,
                            reversedSegment: a.keyframes[k].reversedSegment)
            }
        }
        switch target {
        case .cascade: return segs(an.cascade?.progress)
        case .property(let key):
            switch key.access {
            case .scalar(let kp): return segs(an.properties[keyPath: kp])
            case .vector(let kp): return segs(an.properties[keyPath: kp])
            case .color(let kp): return segs(an.properties[keyPath: kp])
            }
        case .selector(let k, let v):
            let sels = an.allSelectors
            return sels.indices.contains(k) ? segs(sels[k][keyPath: v.path]) : []
        }
    }

    /// Segment k = keyframe k -> k+1; nil = every segment.
    func setTextEase(_ animatorID: UUID, _ target: TextEaseTarget, segment: Int?, interpolation: Interpolation,
                     out: EaseHandle, into: EaseHandle, curve: EaseCurve? = nil, reversed: Bool? = nil,
                     continuous: Bool = false) {
        withTextAnimated(animatorID, target, { interps, outs, ins, curves, reversals in
            let n = interps.count
            guard n >= 2 else { return }
            for k in segment.map({ [$0] }) ?? Array(0..<(n - 1)) where k >= 0 && k + 1 < n {
                interps[k] = interpolation; outs[k] = out; ins[k + 1] = into; curves[k] = curve; reversals[k] = reversed
            }
        }, label: "Ease \(target.title)", continuous: continuous)
    }
}

struct TextGraphPanel: View {
    @ObservedObject var state: EditorState
    let animatorID: UUID
    let targets: [TextEaseTarget]
    @State private var picked: TextEaseTarget?
    @State private var applyToAll = false
    @State private var speedView = false
    @State private var clipboard: SavedEase?

    private var key: TextEaseTarget { picked ?? targets.first ?? .selector(0, .start) }

    var body: some View {
        VStack(spacing: 0) {
            PanelHeader(state: state, title: "\(key.title) Easing", showKeyNav: false, onBack: state.closeInspectorGraph)
            let segments = state.textEaseSegments(animatorID, key)
            if segments.isEmpty {
                Text("Add two keyframes on \(key.title) to shape its easing.")
                    .accessibilityIdentifier("text-easing-needs-keys")
                    .font(.subheadline).foregroundStyle(Theme.textDim).padding()
            } else {
                let index = segmentIndex(in: segments)
                HStack {
                    if targets.count > 1 {
                        Picker("Property", selection: Binding(get: { key }, set: { picked = $0 })) {
                            ForEach(targets, id: \.self) { Text($0.title).tag($0) }
                        }.pickerStyle(.menu)
                    }
                    Picker("Segment", selection: Binding(get: { index }, set: { i in
                        state.pause()
                        if segments.indices.contains(i) { state.seek(segments[i].t0) }
                    })) {
                        ForEach(segments.indices, id: \.self) { i in
                            Text(String(format: "%.2fs to %.2fs", segments[i].t0, segments[i].t1)).tag(i)
                        }
                    }.pickerStyle(.menu)
                    Spacer(minLength: 4)
                    Toggle("All", isOn: $applyToAll).fixedSize().accessibilityLabel("Apply to all segments")
                }
                .font(.caption).frame(minHeight: 44).padding(.horizontal, 12)
                GeometryReader { viewport in
                    ScrollView {
                        let segment = segments[index]
                        let ease = SavedEase(name: "", interpolation: segment.interpolation, out: segment.out,
                                             into: segment.into, curve: segment.curve, reversedSegment: segment.reversedSegment)
                        VStack(alignment: .leading, spacing: 8) {
                            plot(ease, segment: segment, index: index)
                                .frame(height: min(225, max(110, viewport.size.height - 28)))
                            TSSegmented(options: [(false, "Value"), (true, "Speed")], selection: speedView) { speedView = $0 }
                            HStack(spacing: 6) {
                                Button("Copy") { clipboard = ease; FlowGraphPanel.clipboard = ease }
                                    .frame(maxWidth: .infinity, minHeight: 44)
                                Button("Paste") { if let clipboard { applyTiming(clipboard, index: index) } }
                                    .disabled(clipboard == nil).frame(maxWidth: .infinity, minHeight: 44)
                                Button("Mirror") { applyTiming(ease.mirroredTiming(), index: index) }
                                    .disabled(ease.interpolation == .linear).frame(maxWidth: .infinity, minHeight: 44)
                            }
                            .buttonStyle(.bordered)
                            if ease.curve != nil || ease.interpolation != .bezier {
                                Button("Edit Bézier Handles") {
                                    apply(.bezier, out: .linearOut, into: .linearIn, index: index)
                                }.frame(minHeight: 44)
                            }
                            LazyVGrid(columns: [GridItem(.adaptive(minimum: 95), spacing: 8)], spacing: 8) {
                                ForEach(EasePreset.all) { p in
                                    tile(SavedEase(name: p.name, interpolation: p.interpolation, out: p.out, into: p.into), index: index)
                                }
                                ForEach(EaseCurve.Kind.additionalTiming + EaseCurve.Kind.additionalMotion, id: \.self) { kind in
                                    tile(SavedEase(name: kind.title, interpolation: .bezier, out: .easyOut, into: .easyIn,
                                                   curve: EaseCurve(kind)), index: index)
                                }
                            }
                        }
                        .padding(.horizontal, 12).padding(.bottom, 12)
                    }
                    .accessibilityIdentifier("text-graph-scroll")
                }
            }
        }
        .onDisappear { state.endEdit() }
        .onAppear { clipboard = FlowGraphPanel.clipboard }
    }

    private func segmentIndex(in segments: [EaseSegment]) -> Int {
        segments.firstIndex { state.currentTime < $0.t1 - keyframeTimeEpsilon } ?? segments.count - 1
    }

    @ViewBuilder private func plot(_ ease: SavedEase, segment: EaseSegment, index: Int) -> some View {
        if speedView {
            CurvePlot(ease: ease, speed: true, segmentDuration: segment.t1 - segment.t0)
        } else if let curve = ease.curve, curve.kind.paramA != nil {
            ParameterCurveEditor(ease: ease) { adjusted, done in
                apply(.bezier, out: ease.out, into: ease.into, curve: adjusted, reversed: ease.reversedSegment,
                      index: index, continuous: true)
                if done { state.endEdit() }
            }
        } else if ease.interpolation == .bezier, ease.curve == nil {
            CurveEditor(segment: segment) { out, into, done in
                apply(.bezier, out: out, into: into, index: index, continuous: true)
                if done { state.endEdit() }
            }
        } else {
            CurvePlot(ease: ease, speed: false)
        }
    }

    private func applyTiming(_ ease: SavedEase, index: Int) {
        apply(ease.interpolation, out: ease.out, into: ease.into, curve: ease.curve,
              reversed: ease.reversedSegment, index: index)
    }

    private func tile(_ ease: SavedEase, index: Int) -> some View {
        Button {
            apply(ease.interpolation, out: ease.out, into: ease.into, curve: ease.curve, index: index)
        } label: {
            HStack(spacing: 4) {
                CurvePlot(ease: ease, speed: false, thumb: true).frame(width: 28, height: 22)
                Text(ease.name).font(.caption.weight(.semibold)).lineLimit(2)
                Spacer(minLength: 0)
            }.padding(.horizontal, 6).frame(minHeight: 44).glass(radius: 8)
        }
        .buttonStyle(.plain)
    }

    private func apply(_ interpolation: Interpolation, out: EaseHandle, into: EaseHandle,
                       curve: EaseCurve? = nil, reversed: Bool? = nil, index: Int, continuous: Bool = false) {
        state.setTextEase(animatorID, key, segment: applyToAll ? nil : index, interpolation: interpolation,
                          out: out, into: into, curve: curve, reversed: reversed, continuous: continuous)
    }
}
