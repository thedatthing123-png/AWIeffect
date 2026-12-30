import SwiftUI
import simd

@MainActor final class CutoutSession: ObservableObject {
    @Published var model: CutoutStudioModel?
    func close() { model?.finish(); model = nil }
}

extension EditorState {
    func cutoutDisplayProject(_ base: Project) -> Project {
        guard cutoutPreview != nil || cutoutPeekOriginal != nil else { return base }
        var p = base
        if let preview = cutoutPreview, let i = p.layers.firstIndex(where: { $0.id == preview.layer }) { p.layers[i].cutout = preview.settings }
        if let id = cutoutPeekOriginal, let i = p.layers.firstIndex(where: { $0.id == id }) { p.layers[i].cutout = nil }
        return p
    }
}

private struct CutoutPeekStyle: ButtonStyle {
    var changed: (Bool) -> Void
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.onChange(of: configuration.isPressed) { _, active in changed(active) }
    }
}

struct InlineCutoutControls: View {
    @ObservedObject var model: CutoutStudioModel
    @EnvironmentObject private var drawLauncher: DrawLauncher
    @State private var copyingArtwork = false
    @State private var inspecting = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button { model.automatic() } label: {
                Label("Auto Remove Background", systemImage: "person.crop.rectangle.badge.minus")
            }.buttonStyle(PrimaryButtonStyle()).disabled(model.autoProgress != nil)
            TSSegmented(options: [(CutoutMode.realistic, "People"), (.object, "Object"), (.drawn, "Anime")],
                        selection: model.settings.mode, label: "Subject") { mode in
                model.edge("Cutout Subject") { $0.mode = mode }
            }
            .disabled(model.autoProgress != nil)
            TSSegmented(options: [(CutoutEdgeMode.original, "Original"), (.soft, "Soft Detail"), (.ink, "Ink Edges")],
                        selection: model.settings.edgeMode, label: "Edges") { mode in
                model.edge("Cutout Edges") { $0.edgeMode = mode }
            }.disabled(model.autoProgress != nil)
            Group {
                switch model.settings.edgeMode {
                case .original: Text("Keep the original mask. Choose Soft Detail for hair or Ink Edges for drawn outlines.")
                case .soft: Text("Protect translucent areas while tightening nearby edges. Applies to live masks and new Auto Box passes.")
                case .ink: Text("Sharpen drawn outlines on live masks and new Auto Box passes. Saved frames stay intact.")
                }
            }.font(.caption).foregroundStyle(Theme.textDim).frame(maxWidth: .infinity, alignment: .leading)
            if model.state.selectedLayer?.cutout != nil {
                Button("Restore Original") { model.restoreOriginal() }.frame(maxWidth: .infinity, minHeight: 44).buttonStyle(.bordered)
            }
            HStack(spacing: 8) {
                mode("Keep", icon: "paintbrush.pointed", on: model.tool == .brush && model.keepBrush) { model.state.pause(); model.tool = .brush; model.keepBrush = true; model.followPlayhead() }
                mode("Cut", icon: "scissors", on: model.tool == .brush && !model.keepBrush) { model.state.pause(); model.tool = .brush; model.keepBrush = false; model.followPlayhead() }
                mode("Auto Box", icon: "viewfinder", on: model.tool == .box) { model.state.pause(); model.tool = .box; model.followPlayhead() }
            }
            if model.settings.mode != .realistic {
                mode(model.tool == .guide ? "Close Guided Box" : "Guided Box · This Frame",
                     icon: "scope", on: model.tool == .guide) {
                    model.state.pause()
                    model.tool = model.tool == .guide ? .none : .guide
                    model.followPlayhead()
                }
                if model.tool == .guide { guideControls }
            }
            if model.guidePreview != nil || model.bakedFrames.contains(model.frame) {
                artworkCopy
            }
            if let progress = model.autoProgress {
                HStack {
                    if model.tool == .guide && !model.trackingPart {
                        ProgressView("Finding subject").tint(Theme.accent)
                    } else {
                        ProgressView(value: progress).tint(Theme.accent)
                        Text("\(Int(progress * 100))%").font(.caption.monospacedDigit())
                    }
                    Button("Stop") { model.cancelAuto() }.frame(minWidth: 60, minHeight: 44)
                }
            }
            if model.frameLoading && model.tool != .none { ProgressView("Loading frame").frame(minHeight: 44) }
            if model.tool == .brush {
            HStack {
                Text("Brush Size").font(.caption).frame(width: 88, alignment: .leading)
                ValueScrubber(value: model.brushSize, range: 4...180, step: 1, onChange: { model.brushSize = $0 })
            }.frame(minHeight: 44)
            HStack(spacing: 8) {
                Toggle("Smart Edges", isOn: $model.snapEdges).toggleStyle(.button).frame(maxWidth: .infinity, minHeight: 44)
                compare
            }
            } else if !model.retargeting {
                compare
            }
            if model.tool != .guide {
                Text(model.tool == .none ? "Tap Auto Remove Background. Use Keep, Cut or Auto Box only when you want to refine the result." : model.tool == .box ? "Drag a box around the subject. Video adapts across frames and keeps your manual fixes." : "Paint to \(model.keepBrush ? "keep" : "remove"). The canvas shows the cut result as you work.")
                    .font(.caption).foregroundStyle(Theme.textDim)
            }
            Group {
                edge("Choke / Grow", model.settings.choke, -20...20) { $0.choke = $1 }
                edge("Edge Feather", model.settings.feather, 0...20) { $0.feather = $1 }
                edge("Edge Contrast", model.settings.edgeContrast, 0...100) { $0.edgeContrast = $1 }
                Toggle("Hair-safe Edge", isOn: Binding(get: { model.settings.edgeContrast <= 5 }, set: { on in
                    model.edge("Hair-safe Edge") { $0.edgeContrast = on ? 0 : 40; if on { $0.feather = max(1, $0.feather) } }
                })).frame(minHeight: 44)
                Toggle("Invert", isOn: Binding(get: { model.settings.invert }, set: { value in model.edge("Invert Cutout") { $0.invert = value } })).frame(minHeight: 44)
                if model.isVideo {
                    edge("Stability", model.settings.stability, 0...100) { $0.stability = $1 }
                    FrameMarks(last: model.lastFrame, baked: model.bakedFrames, manual: model.manualFrames,
                               review: model.settings.review, current: model.frame).frame(height: 10)
                    if model.autoProgress == nil, let review = model.settings.review, !review.frames.isEmpty {
                        reviewControls(review)
                    }
                    HStack {
                        Button { model.state.stepFrame(-1); model.followPlayhead() } label: { Label("Frame", systemImage: "chevron.left").frame(maxWidth: .infinity, minHeight: 44) }
                            .accessibilityLabel("Previous Cutout Frame")
                        Text("\(model.frame + 1) / \(model.lastFrame + 1)").font(.caption.monospacedDigit()).frame(maxWidth: .infinity)
                        Button { model.state.stepFrame(1); model.followPlayhead() } label: { Label("Frame", systemImage: "chevron.right").frame(maxWidth: .infinity, minHeight: 44) }
                            .accessibilityLabel("Next Cutout Frame")
                    }
                    Menu("Frame Actions") {
                        Button("Copy Previous Matte") { model.copyAdjacent(-1) }
                            .disabled(model.frameLoading || !model.bakedFrames.contains(model.frame - 1))
                        Button("Copy Next Matte") { model.copyAdjacent(1) }
                            .disabled(model.frameLoading || !model.bakedFrames.contains(model.frame + 1))
                        Button("Reset to Automatic") { model.resetFrame() }
                    }.frame(minHeight: 44)
                }
            }.disabled(model.autoProgress != nil)
        }.foregroundStyle(Theme.text).tint(Theme.accent).disabled(model.autoProgress != nil && model.tool == .box)
            .accessibilityIdentifier("remove-bg-tools")
            .awiSheet(isPresented: $inspecting, heightFraction: 0.91) {
                CutoutProofView(model: model, open: $inspecting)
            }
            .onDisappear {
                model.endRetarget(cancel: true)
                if model.state.cutoutPeekOriginal == model.layer.id { model.state.cutoutPeekOriginal = nil }
            }
    }

    private var artworkCopy: some View {
        VStack(alignment: .leading, spacing: 4) {
            Button { inspecting = true } label: {
                Label("Inspect edges", systemImage: "viewfinder.circle")
            }
            .frame(minHeight: 44)
            .accessibilityIdentifier("cutout-inspect-edges")
            .disabled(!model.canCopyArtwork || copyingArtwork)
            Button { copyingArtwork = true } label: {
                if copyingArtwork {
                    ProgressView("Copying frame")
                } else {
                    Label(model.guidePreview == nil ? "Copy Cutout to Art Studio" : "Copy Preview to Art Studio",
                          systemImage: "paintbrush.pointed")
                }
            }
            .frame(minHeight: 44)
            .disabled(!model.canCopyArtwork || copyingArtwork)
            .accessibilityIdentifier("cutout-copy-artwork")
            .task(id: copyingArtwork) {
                guard copyingArtwork else { return }
                defer { copyingArtwork = false }
                if let copy = await model.artworkCopy(), !Task.isCancelled { drawLauncher.session = copy }
            }
            Text("Edit this frame as a separate still. The source layer and its saved mask stay unchanged.")
                .font(.caption).foregroundStyle(Theme.textDim)
        }
    }

    private func reviewControls(_ review: CutoutReview) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Button { model.visitReview(forward: false) } label: {
                    Image(systemName: "chevron.left").frame(width: 44, height: 44)
                }.accessibilityLabel("Previous flagged frame")
                Label("Review · \(review.frames.count) flagged", systemImage: "flag.fill")
                    .font(.caption.weight(.semibold)).foregroundStyle(Theme.warning)
                    .frame(maxWidth: .infinity)
                Button { model.visitReview(forward: true) } label: {
                    Image(systemName: "chevron.right").frame(width: 44, height: 44)
                }.accessibilityLabel("Next flagged frame")
            }
            if !model.reviewAvailable {
                Text("Apply or close Guided Box before moving to another flagged frame.")
            } else if let issue = review.frames[model.frame] {
                let saved = model.bakedFrames.contains(model.frame)
                Text(saved && issue == .tentative ? "Tracking was uncertain. Check the subject, then keep or repair this matte."
                     : saved ? "Auto Box left the earlier matte in place. Keep it or repair this frame."
                     : "Auto Box skipped this frame. Paint a fix or copy a nearby matte in Frame Actions.")
                Button(saved ? "Keep and Lock This Matte" : "Dismiss This Flag") { model.acceptReview() }
                    .frame(minHeight: 44).disabled(model.state.isPlaying || model.frameLoading)
            } else {
                Text("Amber marks skipped or uncertain source frames. The arrows visit those visible in this edit.")
            }
        }
        .font(.caption).foregroundStyle(Theme.textDim)
        .disabled(!model.reviewAvailable)
        .accessibilityIdentifier("cutout-frame-review")
    }

    private var guideControls: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button(model.retargeting ? "Cancel Retarget" : "Retarget on Original") {
                if model.retargeting { model.endRetarget(cancel: true) }
                else { model.beginRetarget() }
            }.frame(minHeight: 44)
            Text(model.retargeting ? "Original visible. Redraw the box to keep only taps inside it. Preview before applying."
                 : model.guide == nil ? "Draw a box and tap the subject to preview this frame."
                 : "Tap + on the subject or − on a different object. A new box clears the taps.")
                .font(.caption).foregroundStyle(Theme.textDim)
            if let guide = model.guide {
                let target = guide.target ?? .margin
                TSSegmented(options: [(false, "Subject"), (true, "Part · SAM")],
                            selection: guide.partSelection == true, label: "Select") { model.setPartSelection($0) }
                if guide.partSelection == true {
                    if model.guidePreview != nil && model.partChoiceCount > 1 {
                        TSSegmented(options: (0..<model.partChoiceCount).map { ($0, "Mask \($0 + 1)") },
                                    selection: model.selectedPartChoice, label: "Compare masks") { model.comparePart($0) }
                            .disabled(model.autoProgress != nil)
                    } else if model.guidePreview == nil {
                        Text("Box a detail like a sleeve. Tap + inside it and − on anything to leave out. Preview checks this frame only.")
                            .font(.caption).foregroundStyle(Theme.textDim)
                    }
                }
                TSSegmented(options: [(CutoutGuide.Target.whole, "Whole"), (.margin, "Margin"), (.inside, "Box Only")],
                            selection: target, label: "Keep") { model.setGuideTarget($0) }
                Text(target == .whole ? "Keep the entire detected subject, even beyond the box."
                     : target == .inside ? "Crop the subject to the box. Shape a hand or sleeve with Keep and Cut."
                     : "Keep the detected subject within the box plus a 20% margin.")
                    .font(.caption).foregroundStyle(Theme.textDim)
                TSSegmented(options: [(false, "+ Subject"), (true, "− Exclude")],
                            selection: model.excluding) { model.excluding = $0 }
                if model.canTrackSavedPart {
                    Text("Track Part · source time").font(.caption.weight(.semibold))
                    TSSegmented(options: [(0.5, "½ sec"), (1.0, "1 sec"), (2.0, "2 sec")],
                                selection: model.trackSeconds, label: "Range") { model.trackSeconds = $0 }
                    HStack {
                        Button { model.trackPart(forward: false) } label: {
                            Label("Earlier", systemImage: "arrow.backward")
                        }.disabled(model.frame == 0)
                        Spacer()
                        Button { model.trackPart(forward: true) } label: {
                            Label("Later", systemImage: "arrow.forward")
                        }.disabled(model.frame >= model.lastFrame)
                    }.frame(minHeight: 44)
                    Text("Replaces automatic masks. Stops at a hand edit or two missed frames. Undo restores the previous masks.")
                        .font(.caption).foregroundStyle(Theme.textDim)
                }
                if model.guidePreview != nil {
                    Text("Apply replaces this frame’s saved matte, including brush edits.")
                        .font(.caption).foregroundStyle(Theme.textDim)
                }
                HStack {
                    if model.guidePreview != nil {
                        Button("Discard Preview") { model.clearGuidePreview() }
                    } else {
                        Button(guide.marks.isEmpty ? "Clear Box" : "Undo Tap") { model.undoGuideMark() }
                    }
                    Spacer()
                    if model.guidePreview == nil {
                        Button("Preview") { model.previewGuide() }
                            .disabled(guide.partSelection == true ? !guide.marks.contains(where: { !$0.exclude }) : guide.marks.isEmpty)
                    } else {
                        Button("Apply Frame") { model.applyGuide() }.buttonStyle(.borderedProminent)
                    }
                }.frame(minHeight: 44)
            }
        }.disabled(model.autoProgress != nil || model.frameLoading)
    }

    private var compare: some View {
        // A zero-distance drag takes the whole row away from the parent
        // ScrollView. A button press is cancelled naturally when the pan wins.
        Button(action: {}) {
            Label("Hold Original", systemImage: "square.on.square")
                .font(.caption.weight(.semibold))
                .frame(maxWidth: .infinity, minHeight: 44)
                .foregroundStyle(model.state.cutoutPeekOriginal == model.layer.id ? Theme.playhead : Theme.text)
                .glass(radius: 8)
                .contentShape(Rectangle())
        }
        .buttonStyle(CutoutPeekStyle { active in
            if active { model.state.cutoutPeekOriginal = model.layer.id }
            else if model.state.cutoutPeekOriginal == model.layer.id { model.state.cutoutPeekOriginal = nil }
        })
            .accessibilityValue(model.state.cutoutPeekOriginal == model.layer.id ? "Showing original" : "Showing cutout")
            .accessibilityAction {
                model.state.cutoutPeekOriginal = model.state.cutoutPeekOriginal == model.layer.id ? nil : model.layer.id
            }
    }
    private func mode(_ title: String, icon: String, on: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon).font(.system(size: 12, weight: .semibold))
                .frame(maxWidth: .infinity, minHeight: 44)
                .background(RoundedRectangle(cornerRadius: 9).fill(on ? Theme.accent : Theme.raised))
        }.buttonStyle(.plain).disabled(model.autoProgress != nil)
    }
    private func edge(_ title: String, _ value: Double, _ range: ClosedRange<Double>, _ set: @escaping (inout CutoutSettings, Double) -> Void) -> some View {
        HStack {
            Text(title).font(.caption).frame(width: 96, alignment: .leading)
            ValueScrubber(value: value, range: range, onChange: { value in model.edge(title) { set(&$0, value) } }, onEnd: { model.state.endEdit() })
        }.frame(minHeight: 44)
    }
}

struct InlineCutoutOverlay: View {
    @ObservedObject var model: CutoutStudioModel
    let fit: CGRect
    @State private var points: [CGPoint] = []
    @State private var boxStart: CGPoint?
    @State private var end: CGPoint?
    var body: some View {
        if model.tool != .none, let m = model.state.displayPlacement(of: model.layer.id) {
            let hs = Renderer.layerHalfSize(model.layer, time: model.state.currentTime)
            let scale = Double(fit.width) / Double(model.state.project.width)
            ZStack(alignment: .topLeading) {
                Color.clear.contentShape(Rectangle())
                Canvas { context, _ in
                    if model.tool == .guide, let guide = model.guide, boxStart == nil {
                        drawGuide(guide, context: &context, matrix: m, half: hs, scale: scale)
                    }
                    if !points.isEmpty {
                        var p = Path(); p.addLines(points)
                        context.stroke(p, with: .color((model.keepBrush ? Theme.ok : Theme.danger).opacity(0.7)), style: StrokeStyle(lineWidth: 2, lineCap: .round))
                    }
                    if let a = boxStart, let b = end {
                        context.stroke(Path(CGRect(x: min(a.x,b.x), y: min(a.y,b.y), width: abs(a.x-b.x), height: abs(a.y-b.y))), with: .color(Theme.ok), lineWidth: 2)
                    }
                }.allowsHitTesting(false)
            }.contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { g in
                guard model.autoProgress == nil, !model.frameLoading else { return }
                if points.isEmpty && boxStart == nil { model.state.pause(); model.followPlayhead() }
                if model.tool == .brush {
                    points.append(g.location)
                    model.previewStroke(points.map { uv($0, matrix: m, half: hs, scale: scale) }, radius: model.brushSize / 2 / max(1, max(hs.x, hs.y) * 2 * scale))
                } else { boxStart = g.startLocation; end = g.location }
            }.onEnded { g in
                guard model.autoProgress == nil else { points = []; boxStart = nil; end = nil; return }
                if model.frameLoading { points = []; boxStart = nil; end = nil; return }
                if model.tool == .brush {
                    model.endStroke(points.map { uv($0, matrix: m, half: hs, scale: scale) }, radius: model.brushSize / 2 / max(1, max(hs.x,hs.y) * 2 * scale))
                    points = []
                } else {
                    let a = uv(boxStart ?? g.startLocation, matrix: m, half: hs, scale: scale), b = uv(g.location, matrix: m, half: hs, scale: scale)
                    boxStart = nil; end = nil
                    let box = CGRect(x: min(a.x,b.x), y: min(a.y,b.y), width: abs(a.x-b.x), height: abs(a.y-b.y))
                    if model.tool == .guide {
                        if hypot(g.translation.width, g.translation.height) < 8 { model.markGuide(b) }
                        else { model.drawGuide(box) }
                    } else if box.width > 0.02 && box.height > 0.02 { model.runAuto(box: box) }
                }
            })
            .accessibilityIdentifier("inline-cutout-canvas")
        }
    }
    private func drawGuide(_ guide: CutoutGuide, context: inout GraphicsContext,
                           matrix: simd_double3x3, half: Vec2, scale: Double) {
        func screen(_ x: Double, _ y: Double) -> CGPoint? {
            let q = matrix * SIMD3((x-0.5)*half.x*2, (y-0.5)*half.y*2, 1)
            guard abs(q.z) > 1e-8, q.x.isFinite, q.y.isFinite, q.z.isFinite else { return nil }
            return CGPoint(x: fit.minX + q.x/q.z*scale, y: fit.minY + q.y/q.z*scale)
        }
        let b = guide.box
        guard let a = screen(b.minX, b.minY), let c = screen(b.maxX, b.minY),
              let d = screen(b.maxX, b.maxY), let e = screen(b.minX, b.maxY) else { return }
        var border = Path()
        border.addLines([a, c, d, e, a])
        context.stroke(border, with: .color(.black.opacity(0.6)), lineWidth: 4)
        context.stroke(border, with: .color(Theme.ok), lineWidth: 2)
        for mark in guide.marks {
            guard let p = screen(mark.x, mark.y) else { continue }
            let disc = Path(ellipseIn: CGRect(x: p.x-10, y: p.y-10, width: 20, height: 20))
            context.fill(disc, with: .color(mark.exclude ? Theme.danger : Theme.ok))
            context.stroke(disc, with: .color(.white), lineWidth: 1)
            context.draw(Text(mark.exclude ? "−" : "+").font(.system(size: 16, weight: .bold)).foregroundColor(.white), at: p)
        }
    }

    private func uv(_ p: CGPoint, matrix: simd_double3x3, half: Vec2, scale: Double) -> CGPoint {
        let q = matrix.inverse * SIMD3(Double(p.x - fit.minX) / scale, Double(p.y - fit.minY) / scale, 1)
        return CGPoint(x: min(1,max(0,q.x/q.z/max(1,half.x*2)+0.5)), y: min(1,max(0,q.y/q.z/max(1,half.y*2)+0.5)))
    }
}
