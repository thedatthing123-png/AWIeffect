import SwiftUI

/// A snapshot of the actual source mask before feather and edge contrast.
/// It never enters the project, consumes an undo, or moves the brush.
struct CutoutProof {
    let source: UIImage
    let alpha: UIImage
    let ribbon: UIImage
    let frame: Int
    let size: CGSize
    let patches: [CGPoint]

    init?(image: CGImage, matte: MatteFrame, inverted: Bool, frame: Int) {
        let w = matte.width, h = matte.height
        guard w > 0, h > 0, w <= 8192, h <= 8192, w*h == matte.bytes.count else { return nil }
        var coverage = matte
        if inverted { for i in coverage.bytes.indices { coverage.bytes[i] = 255 - coverage.bytes[i] } }
        guard let alpha = coverage.image() else { return nil }
        let tile = max(16, max(w,h)/24)
        let columns = (w + tile - 1) / tile, rows = (h + tile - 1) / tile
        var mass = [Int](repeating: 0, count: rows*columns)
        var sumX = mass, sumY = mass
        // A hard contour gets a thin marker. Tint fractional coverage in
        // proportion to uncertainty. The artist decides whether it is intended.
        for y in 0..<h {
            if y % 32 == 0 && Task.isCancelled { return nil }
            for x in 0..<w {
                let i = y*w+x, a = matte.bytes[i]
                let edge = (x > 0 && (matte.bytes[i-1] >= 128) != (a >= 128)) ||
                           (y > 0 && (matte.bytes[i-w] >= 128) != (a >= 128))
                let uncertainty = Int(min(a, 255-a))
                coverage.bytes[i] = UInt8(max(edge ? 115 : 0, uncertainty*2))
                guard uncertainty > 6 else { continue }
                let id = (y/tile)*columns + x/tile
                mass[id] += uncertainty
                sumX[id] += uncertainty*x
                sumY[id] += uncertainty*y
            }
        }
        guard let ribbon = coverage.image(color: (255, 74, 152)) else { return nil }
        let ranked = mass.indices.filter { mass[$0] > 0 }.sorted { a,b in
            mass[a] == mass[b] ? a < b : mass[a] > mass[b]
        }
        var points = [CGPoint]()
        for index in ranked {
            let x = CGFloat(sumX[index])/CGFloat(mass[index]), y = CGFloat(sumY[index])/CGFloat(mass[index])
            let point = CGPoint(x: x/CGFloat(w), y: y/CGFloat(h))
            if points.contains(where: { abs($0.x-point.x) < 0.1 && abs($0.y-point.y) < 0.1 }) { continue }
            points.append(point)
            if points.count == 12 { break }
        }
        self.source = UIImage(cgImage: image)
        self.alpha = alpha
        self.ribbon = ribbon
        self.frame = frame
        self.size = CGSize(width: w, height: h)
        self.patches = points
    }
}

struct CutoutProofView: View {
    @ObservedObject var model: CutoutStudioModel
    @Binding var open: Bool
    @State private var proof: CutoutProof?
    @State private var failed = false
    @State private var mode = Mode.dark
    @State private var zoom: CGFloat = 1
    @State private var offset: CGSize = .zero
    @GestureState private var scale: CGFloat = 1
    @GestureState private var drag: CGSize = .zero
    @State private var patch = 0

    private enum Mode: String, CaseIterable {
        case dark = "Black", light = "White", alpha = "Alpha", edge = "Edges", original = "Source", removed = "Removed"
    }

    var body: some View {
        VStack(spacing: 8) {
            HStack {
                Text("Inspect edges").font(.headline)
                Spacer()
                Button("Done") { open = false }.frame(minWidth: 52, minHeight: 44)
            }
            if let proof {
                GeometryReader { geo in
                    let factor = min(geo.size.width/proof.size.width, geo.size.height/proof.size.height)
                    let fit = CGSize(width: proof.size.width*factor, height: proof.size.height*factor)
                    let active = max(1, min(20, zoom*scale))
                    let p = limited(offset, adding: drag, fit: fit, zoom: active)
                    ZStack {
                        Color.black.opacity(0.7)
                        plate(proof)
                            .frame(width: fit.width, height: fit.height)
                            .clipped()
                            .scaleEffect(active)
                            .offset(p)
                    }
                    .contentShape(Rectangle())
                    .clipped()
                    .gesture(DragGesture().updating($drag) { value,state,_ in
                        state = value.translation
                    }.onEnded { delta in
                        offset = limited(offset, adding: delta.translation, fit: fit, zoom: zoom)
                    })
                    .simultaneousGesture(MagnificationGesture().updating($scale) { value,state,_ in
                        state = value
                    }.onEnded { value in
                        let next = min(20, max(1, zoom*value))
                        let adjusted = CGSize(width: offset.width*next/zoom, height: offset.height*next/zoom)
                        offset = limited(adjusted, adding: .zero, fit: fit, zoom: next)
                        zoom = next
                    })
                    .overlay(alignment: .bottom) {
                        HStack {
                            Button("Fit") { zoom = 1; offset = .zero }
                            Spacer()
                            if !proof.patches.isEmpty {
                                Button("Soft edge \(patch+1)/\(proof.patches.count)") {
                                    let point = proof.patches[patch]
                                    zoom = 6
                                    offset = CGSize(width: (0.5-point.x)*fit.width*zoom, height: (0.5-point.y)*fit.height*zoom)
                                    mode = .edge
                                    patch = (patch+1) % proof.patches.count
                                }
                            }
                        }.buttonStyle(.borderedProminent).padding(8)
                    }
                }
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack {
                        ForEach(Mode.allCases, id: \.self) { item in
                            Button(item.rawValue) { mode = item }
                                .frame(minWidth: 44, minHeight: 44).padding(.horizontal, 6)
                                .background(mode == item ? Theme.accent : Theme.raised, in: Capsule())
                        }
                    }
                }
                Text("Frame \(proof.frame) · \(Int(proof.size.width)) × \(Int(proof.size.height)) mask before edge effects. Pink marks the contour and soft coverage.")
                    .font(.caption).foregroundStyle(Theme.textDim)
            } else if failed {
                Text("Couldn’t read this mask. Return to the frame and try again.")
            } else { ProgressView("Reading mask") }
        }
        .padding(.horizontal, 14).padding(.bottom, 12)
        .foregroundStyle(Theme.text)
        .task {
            proof = await model.inspection()
            failed = proof == nil
        }
    }

    private func limited(_ value: CGSize, adding delta: CGSize, fit: CGSize, zoom: CGFloat) -> CGSize {
        let x = fit.width*(zoom-1)/2, y = fit.height*(zoom-1)/2
        return CGSize(width: max(-x, min(x, value.width+delta.width)),
                      height: max(-y, min(y, value.height+delta.height)))
    }

    @ViewBuilder private func plate(_ proof: CutoutProof) -> some View {
        let source = Image(uiImage: proof.source).resizable()
        let alpha = Image(uiImage: proof.alpha).resizable()
        switch mode {
        case .original: source
        case .alpha: alpha.background(.black)
        case .edge: source.overlay { Image(uiImage: proof.ribbon).resizable() }
        case .dark, .light: source.mask(alpha).background(mode == .dark ? Color.black : Color.white)
        case .removed: source.mask(alpha.background(.black).colorInvert().luminanceToAlpha()).background(.black)
        }
    }
}
