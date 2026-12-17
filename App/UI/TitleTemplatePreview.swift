import SwiftUI

/// Only the selected template gets a frame buffer. The library never holds
/// one render per row. Use the existing large-stack, serial title renderer.
enum TitleTemplatePreview {
    // The title preview is always 2:1. Trade resolution for cadence on longer
    // clips and budget decoded RGBA bytes independently of the library size.
    static func samples(span: Double, moving: Bool) -> (count: Int, width: Int) {
        guard moving, span.isFinite, span > 0 else { return (1, 640) }
        let count = Int(min(192, max(2, (span * 24).rounded())))
        let limit = Int(sqrt(Double(16 * 1024 * 1024) / (2 * Double(count))))
        return (count, min(384, (limit / 16) * 16))
    }

    static func scene(_ template: TitleTemplate, on target: Layer, fit: Bool,
                      markers: [Double]) -> Project? {
        let span = target.outPoint - target.inPoint
        guard span.isFinite, span > 0, target.text != nil else { return nil }
        var p = Project.new(name: "Title preview", width: 960, height: 480, fps: 60,
                            duration: target.outPoint, background: RGBA(hex: 0x101116))
        p.markers = markers
        var l = p.makeLayer(name: "Preview", content: .text, size: target.size.staticValue)
        l.inPoint = target.inPoint
        l.outPoint = target.outPoint
        l.text = target.text
        if target.text?.onPath == true { l.masks = target.masks }
        guard template.apply(to: &l, fit: fit) else { return nil }
        // Frame the same authored pose in both modes, even with a font cue.
        let framingTime = l.inPoint + (fit ? span : min(span, template.duration)) / 2
        if let rect = Renderer.textBounds(l, time: framingTime), !rect.isEmpty,
           rect.width.isFinite, rect.height.isFinite {
            let factor = min(4.0, 800 / Double(rect.width), 320 / Double(rect.height))
            l.transform.scale = Animated(Vec2(factor * 100, factor * 100))
            l.transform.anchor = Animated(Vec2(Double(rect.midX), Double(rect.midY)))
        }
        p.layers = [l]
        return p
    }

    static func render(_ item: TitleTemplate, on layer: Layer, fit: Bool, markers: [Double],
                       assets: URL, request: TextPresetPreviewRequest,
                       poster: @escaping (UIImage) -> Void, completion: @escaping ([UIImage]) -> Void) {
        TextPresetBrowserPreviews.renderStack.submit {
            guard !request.isCancelled else { return }
            guard let renderer = Renderer.shared,
                  let p = scene(item, on: layer, fit: fit, markers: markers), var sample = p.layers.first else {
                DispatchQueue.main.async { if !request.isCancelled { completion([]) } }
                return
            }
            let span = sample.outPoint - sample.inPoint
            var inspection = AnimationTraversal(operation: .inspect)
            sample.traverseAnimations(&inspection)
            let moving = item.hasMotion || item.effectCount > 0 || !inspection.times.isEmpty
            let (count, width) = samples(span: span, moving: moving)
            var frames = [UIImage?](repeating: nil, count: count)
            let names = item.files
            // Show the settled lettering while the rest of the loop renders.
            let middle = fit ? count / 2 : min(count / 2, Int(min(1, item.duration / span) * Double(count) / 2))
            let order = [middle] + (0..<count).filter { $0 != middle }
            for i in order {
                guard !request.isCancelled else { return }
                let t = sample.inPoint + span * Double(i) / Double(count)
                autoreleasepool {
                    let image = renderer.renderImage(project: p, time: t, maxDimension: Double(width)) { file in
                        names.contains(file) ? assets.appendingPathComponent(file) : URL(fileURLWithPath: "/dev/null")
                    }
                    frames[i] = image
                    if i == middle, count > 1, let image {
                        DispatchQueue.main.async { if !request.isCancelled { poster(image) } }
                    }
                }
            }
            // Never compress the timeline around failed frames.
            let result = frames.contains(where: { $0 == nil }) ? [] : frames.compactMap { $0 }
            DispatchQueue.main.async { if !request.isCancelled { completion(result) } }
        }
    }
}

private struct TitlePreviewPlayer: View {
    let frames: [UIImage]
    let duration: Double
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var start = Date()
    @State private var pausedAt: Double?
    private func position(_ date: Date) -> Double {
        pausedAt ?? (max(0, date.timeIntervalSince(start)) / max(0.01, duration)).truncatingRemainder(dividingBy: 1)
    }
    var body: some View {
        SwiftUI.TimelineView(.animation(minimumInterval: 1.0 / 24, paused: pausedAt != nil || frames.count < 2)) { tick in
            let u = position(tick.date)
            let index = min(frames.count - 1, max(0, Int(u * Double(frames.count))))
            VStack(spacing: 0) {
                Image(uiImage: frames[index]).resizable().scaledToFit().frame(maxWidth: .infinity, maxHeight: .infinity)
                if frames.count > 1 {
                    HStack(spacing: 8) {
                        Button {
                            if let saved = pausedAt {
                                start = Date().addingTimeInterval(-saved * duration)
                                pausedAt = nil
                            } else { pausedAt = u }
                        } label: {
                            Image(systemName: pausedAt == nil ? "pause.fill" : "play.fill")
                                .frame(width: 42, height: 42)
                        }.accessibilityLabel(pausedAt == nil ? "Pause preview" : "Play preview")
                        Slider(value: Binding(get: { u }, set: { pausedAt = $0 }), in: 0...1)
                            .accessibilityLabel("Preview time")
                        Text("\(u * duration, specifier: "%.2f")s").monospacedDigit().font(.caption)
                            .foregroundStyle(Theme.textDim).frame(minWidth: 50)
                    }.padding(.trailing, 12)
                }
            }
        }
        .onAppear { if reduceMotion { pausedAt = 0.5 } }
    }
}

struct TitleTemplateStage: View {
    let template: TitleTemplate
    let layer: Layer
    let fit: Bool
    let markers: [Double]
    let assets: URL
    @State private var request: TextPresetPreviewRequest?
    @State private var images: [UIImage]?
    @State private var still: UIImage?
    var body: some View {
        ZStack {
            Theme.stage
            if let images {
                if images.isEmpty {
                    Label("Preview unavailable", systemImage: "exclamationmark.circle").font(.callout)
                } else {
                    TitlePreviewPlayer(frames: images, duration: layer.outPoint - layer.inPoint)
                }
            } else {
                if let still {
                    Image(uiImage: still).resizable().scaledToFit()
                    ProgressView().padding(10).background(.ultraThinMaterial, in: Circle())
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing).padding(9)
                } else {
                    ProgressView("Rendering preview").font(.caption)
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(Theme.stroke))
        .onAppear {
            let job = TextPresetPreviewRequest()
            request = job
            TitleTemplatePreview.render(template, on: layer, fit: fit, markers: markers,
                                        assets: assets, request: job, poster: { still = $0 }) { still = nil; images = $0 }
        }
        .onDisappear {
            request?.cancel()
            request = nil
            images = nil
            still = nil
        }
    }
}
