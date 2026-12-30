import SwiftUI
import UIKit

/// AWIeffect's own color control (replaces the system color sheet everywhere): a swatch that opens a compact
/// picker beside it — saturation/brightness square, hue + opacity bars, typable HEX / RGB / HSB, recent and
/// saved swatches, and an eyedropper that picks from anything on screen (canvas, clip, UI).
@MainActor
final class CanvasColorPicker: ObservableObject {
    static let shared = CanvasColorPicker()
    @Published var active = false
    var available = false
    var apply: ((Color) -> Void)?
    func begin(_ apply: @escaping (Color) -> Void) { self.apply = apply; active = true }
    func finish(_ color: Color?) { if let color { apply?(color) }; active = false; apply = nil }
}

struct AWIColorWell: View {
    let title: String
    @Binding var selection: Color
    var supportsOpacity = true
    let sampleArtwork: (() -> Void)?
    @State private var open = false
    @State private var picking = false
    @State private var shot: UIImage?

    init(_ title: String, selection: Binding<Color>, supportsOpacity: Bool = true, sampleArtwork: (() -> Void)? = nil) {
        self.sampleArtwork = sampleArtwork
        self.title = title
        _selection = selection
        self.supportsOpacity = supportsOpacity
    }

    var body: some View {
        HStack {
            if !title.isEmpty { Text(title) }
            if !title.isEmpty { Spacer() }
            Button { open = true } label: {
                ZStack {
                    CheckerBoard().clipShape(RoundedRectangle(cornerRadius: 7))
                    RoundedRectangle(cornerRadius: 7).fill(selection)
                    RoundedRectangle(cornerRadius: 7).strokeBorder(Color.white.opacity(0.35), lineWidth: 1)
                }
                .frame(width: 34, height: 28)
                // 44 pt touch target around the swatch.
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(title.isEmpty ? "Color" : title)
            .popover(isPresented: $open) {
                ColorEditor(title: title.isEmpty ? "Color" : title, color: $selection, supportsOpacity: supportsOpacity, onClose: { open = false }, onEyedropper: {
                    // The picker steps out of the way first, so you pick from the real screen (canvas, clips…).
                    open = false
                    // Art Studio owns the foreground canvas. The editor's scene
                    // picker is behind its full-screen presentation.
                    if let sampleArtwork { sampleArtwork(); return }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) {
                        if CanvasColorPicker.shared.available { CanvasColorPicker.shared.begin { picked in
                            let alpha = UIColor(selection).cgColor.alpha
                            selection = picked.opacity(Double(alpha))
                            ColorSwatches.pushRecent(HSBA(picked).hex)
                        } }
                        else { shot = ScreenEyedropper.capture(); picking = true }
                    }
                })
                .awiPopoverSurface()
            }
            .fullScreenCover(isPresented: $picking) {
                ScreenEyedropper(snapshot: shot) { c in
                    picking = false
                    if let c {
                        let a = UIColor(selection).cgColor.alpha
                        selection = c.opacity(Double(a))
                        ColorSwatches.pushRecent(HSBA(c).hex)
                    }
                }
                .presentationBackground(.clear)
            }
        }
    }
}

struct CheckerBoard: View {
    var body: some View {
        Canvas { ctx, size in
            let s: CGFloat = 5
            for y in stride(from: 0, to: size.height, by: s) {
                for x in stride(from: 0, to: size.width, by: s) where (Int(x / s) + Int(y / s)) % 2 == 0 {
                    ctx.fill(Path(CGRect(x: x, y: y, width: s, height: s)), with: .color(Color(white: 0.75)))
                }
            }
        }
        .background(Color(white: 0.95))
    }
}

/// Recent + saved colors, kept across projects.
enum ColorSwatches {
    private static let recentKey = "awi.colors.recent", savedKey = "awi.colors.saved"
    static func load(_ key: String) -> [String] { (UserDefaults.standard.array(forKey: key) as? [String]) ?? [] }
    static var recent: [String] { load(recentKey) }
    static var saved: [String] { load(savedKey) }
    static func pushRecent(_ hex: String) {
        var r = recent.filter { $0 != hex }
        r.insert(hex, at: 0)
        UserDefaults.standard.set(Array(r.prefix(12)), forKey: recentKey)
    }
    static func save(_ hex: String) {
        var s = saved.filter { $0 != hex }
        s.append(hex)
        UserDefaults.standard.set(Array(s.suffix(24)), forKey: savedKey)
    }
    static func remove(_ hex: String) { UserDefaults.standard.set(saved.filter { $0 != hex }, forKey: savedKey) }
}

struct HSBA: Equatable {
    var h: Double, s: Double, b: Double, a: Double

    init(_ c: Color) {
        var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 1
        UIColor(c).getHue(&h, saturation: &s, brightness: &b, alpha: &a)
        self.h = Double(h); self.s = Double(s); self.b = Double(b); self.a = Double(a)
    }
    init(h: Double, s: Double, b: Double, a: Double) { self.h = h; self.s = s; self.b = b; self.a = a }

    var color: Color { Color(hue: h, saturation: s, brightness: b, opacity: a) }
    var rgb: (Double, Double, Double) {
        var r: CGFloat = 0, g: CGFloat = 0, bl: CGFloat = 0, a: CGFloat = 0
        UIColor(hue: h, saturation: s, brightness: b, alpha: 1).getRed(&r, green: &g, blue: &bl, alpha: &a)
        return (Double(r), Double(g), Double(bl))
    }
    var hex: String {
        let (r, g, bl) = rgb
        return String(format: "%02X%02X%02X", Int((r * 255).rounded()), Int((g * 255).rounded()), Int((bl * 255).rounded()))
    }
    static func fromHex(_ raw: String, alpha: Double) -> HSBA? {
        let t = raw.trimmingCharacters(in: CharacterSet(charactersIn: "# ")).uppercased()
        guard t.count == 6, let v = UInt32(t, radix: 16) else { return nil }
        let c = Color(red: Double((v >> 16) & 255) / 255, green: Double((v >> 8) & 255) / 255, blue: Double(v & 255) / 255)
        var out = HSBA(c); out.a = alpha
        return out
    }
}

struct ColorEditor: View {
    let title: String
    @Binding var color: Color
    var supportsOpacity = true
    @State private var hsb = HSBA(h: 0, s: 0, b: 1, a: 1)
    @State private var hexText = ""
    private enum Tab: String, CaseIterable { case spectrum = "Spectrum", values = "Values", palette = "Swatches" }
    @State private var tab = Tab.spectrum
    @State private var mode = 0
    @State private var recent = ColorSwatches.recent
    @State private var saved = ColorSwatches.saved
    @State private var picking = false
    @State private var shot: UIImage?
    let onClose: () -> Void
    /// Set by the color well: closes the picker, then picks from the live screen.
    var onEyedropper: (() -> Void)? = nil

    private func push(_ v: HSBA) {
        hsb = v
        color = v.color
        hexText = v.hex
    }

    var body: some View {
        VStack(spacing: 6) {
            PopoverHeading(title: title, icon: "paintpalette") {
                commitHex()
                onClose()
            }
            hexControl
            TSSegmented(options: Tab.allCases.map { ($0, $0.rawValue) }, selection: tab,
                        label: "Color editor") { tab = $0 }
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    switch tab {
                    case .spectrum: spectrum
                    case .values: values
                    case .palette: palette
                    }
                }
                .padding(1)
            }
            .id(tab)
            .scrollDismissesKeyboard(.interactively)
        }
        .padding(12)
        .frame(idealWidth: 320, maxWidth: 320, idealHeight: 357, maxHeight: 382)
        .foregroundStyle(Theme.text)
        .onAppear { hsb = HSBA(color); hexText = hsb.hex }
        .fullScreenCover(isPresented: $picking) {
            ScreenEyedropper(snapshot: shot) { picked in
                picking = false
                if let picked { var n = HSBA(picked); n.a = hsb.a; push(n); ColorSwatches.pushRecent(n.hex) }
            }
            .presentationBackground(.clear)
        }
    }

    private var spectrum: some View {
        VStack(spacing: 7) {
            // Saturation (x) / brightness (y) square for the current hue.
            GeometryReader { g in
                ZStack(alignment: .topLeading) {
                    Rectangle().fill(LinearGradient(colors: [.white, Color(hue: hsb.h, saturation: 1, brightness: 1)], startPoint: .leading, endPoint: .trailing))
                    Rectangle().fill(LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom))
                    Circle().strokeBorder(.white, lineWidth: 2).background(Circle().strokeBorder(.black.opacity(0.5), lineWidth: 3))
                        .frame(width: 20, height: 20)
                        .position(x: min(max(10, g.size.width * hsb.s), max(10, g.size.width - 10)),
                                  y: min(max(10, g.size.height * (1 - hsb.b)), max(10, g.size.height - 10)))
                        .allowsHitTesting(false)
                }
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).onChanged { v in
                    var n = hsb
                    n.s = min(max(v.location.x / max(g.size.width, 1), 0), 1)
                    n.b = 1 - min(max(v.location.y / max(g.size.height, 1), 0), 1)
                    push(n)
                }.onEnded { _ in remember() })
            }
            .frame(height: 142)
            bar(LinearGradient(colors: (0...6).map { Color(hue: Double($0) / 6, saturation: 1, brightness: 1) }, startPoint: .leading, endPoint: .trailing),
                value: hsb.h) { var n = hsb; n.h = min($0, 0.9999); push(n) }
            if supportsOpacity {
                bar(LinearGradient(colors: [hsb.color.opacity(0), hsb.color.opacity(1)], startPoint: .leading, endPoint: .trailing),
                    value: hsb.a, checker: true) { var n = hsb; n.a = $0; push(n) }
            }
        }
    }

    private var hexControl: some View {
            HStack(spacing: 8) {
                CheckerBoard().overlay { hsb.color }.clipShape(RoundedRectangle(cornerRadius: 8)).frame(width: 40, height: 38)
                    .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.white.opacity(0.3)))
                Text("#").foregroundStyle(Theme.textDim)
                TextField("HEX", text: $hexText)
                    .font(.system(size: 14, weight: .semibold, design: .monospaced))
                    .textInputAutocapitalization(.characters).autocorrectionDisabled()
                    .submitLabel(.done)
                    .onSubmit(commitHex)
                    .accessibilityIdentifier("color-field-hex")
                    .padding(.horizontal, 8).frame(height: 44).background(RoundedRectangle(cornerRadius: 8).fill(Theme.surface))
                Button { if let f = onEyedropper { f() } else { shot = ScreenEyedropper.capture(); picking = true } } label: {
                    Image(systemName: "eyedropper").frame(width: 44, height: 44).contentShape(Rectangle())
                }
                    .background(RoundedRectangle(cornerRadius: 8).fill(Theme.surface))
                    .accessibilityLabel("Pick color from screen")
            }
    }

    private var values: some View {
        VStack(spacing: 7) {
            TSSegmented(options: [(0, "RGB"), (1, "HSB")], selection: mode, label: "Color format") { mode = $0 }
            if mode == 0 {
                let (r, g, b) = hsb.rgb
                numberRow("R", r * 255, 0...255) { v in setRGB(v / 255, g, b) }
                numberRow("G", g * 255, 0...255) { v in setRGB(r, v / 255, b) }
                numberRow("B", b * 255, 0...255) { v in setRGB(r, g, v / 255) }
            } else {
                numberRow("H", hsb.h * 360, 0...360) { v in var n = hsb; n.h = min(v / 360, 0.9999); push(n) }
                numberRow("S", hsb.s * 100, 0...100) { v in var n = hsb; n.s = v / 100; push(n) }
                numberRow("B", hsb.b * 100, 0...100) { v in var n = hsb; n.b = v / 100; push(n) }
            }
            if supportsOpacity { numberRow("Opacity", hsb.a * 100, 0...100) { v in var n = hsb; n.a = v / 100; push(n) } }
        }
    }

    private var palette: some View {
        VStack(alignment: .leading, spacing: 5) {
            swatches("Recent", recent, removable: false)
            HStack {
                Text("Saved").font(.system(size: 10, weight: .bold)).foregroundStyle(Theme.textDim)
                Spacer()
                Button { ColorSwatches.save(hsb.hex); saved = ColorSwatches.saved } label: { Label("Save Color", systemImage: "plus") }
                    .font(.system(size: 12, weight: .semibold)).frame(minHeight: 44)
            }
            swatches(nil, saved, removable: true)
        }
    }

    private func remember() {
        ColorSwatches.pushRecent(hsb.hex)
        recent = ColorSwatches.recent
    }

    private func commitHex() {
        guard hexText != hsb.hex else { return }
        guard let value = HSBA.fromHex(hexText, alpha: hsb.a) else { hexText = hsb.hex; return }
        push(value)
        remember()
    }

    private func setRGB(_ r: Double, _ g: Double, _ b: Double) {
        var n = HSBA(Color(red: min(max(r, 0), 1), green: min(max(g, 0), 1), blue: min(max(b, 0), 1)))
        n.a = hsb.a
        push(n)
    }

    private func bar(_ fill: LinearGradient, value: Double, checker: Bool = false, set: @escaping (Double) -> Void) -> some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                if checker { CheckerBoard() }
                Rectangle().fill(fill)
                Capsule().fill(.white).frame(width: 6, height: 16).shadow(radius: 1)
                    .offset(x: max(0, g.size.width - 6) * value)
            }
            .clipShape(RoundedRectangle(cornerRadius: 7))
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { v in set(min(max(v.location.x / max(g.size.width, 1), 0), 1)) }
                .onEnded { _ in remember() })
        }
        .frame(height: 22)
    }

    private func numberRow(_ t: String, _ v: Double, _ r: ClosedRange<Double>, _ set: @escaping (Double) -> Void) -> some View {
        HStack {
            Text(t).font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.text).frame(width: 56, alignment: .leading)
            ValueScrubber(value: v, range: r, step: 1, onChange: { set(min(max($0, r.lowerBound), r.upperBound)) })
        }
    }

    @ViewBuilder private func swatches(_ title: String?, _ list: [String], removable: Bool) -> some View {
        if let title { Text(title).font(.system(size: 10, weight: .bold)).foregroundStyle(Theme.textDim) }
        if list.isEmpty {
            Text(removable ? "Tap Save Color to keep colors for every project." : "Colors you use show up here.")
                .font(.caption).foregroundStyle(Theme.textDim)
        } else {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 44), spacing: 4)], alignment: .leading, spacing: 6) {
                ForEach(list, id: \.self) { hex in
                    Button { if let v = HSBA.fromHex(hex, alpha: hsb.a) { push(v); remember() } } label: {
                        RoundedRectangle(cornerRadius: 6).fill(HSBA.fromHex(hex, alpha: 1)?.color ?? .clear).frame(width: 28, height: 28)
                            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.white.opacity(0.25)))
                            .overlay {
                                if hex == hsb.hex { Image(systemName: "checkmark").font(.caption.bold()).foregroundStyle(.white).shadow(radius: 2) }
                            }
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Color #\(hex)")
                    .accessibilityAddTraits(hex == hsb.hex ? .isSelected : [])
                    .contextMenu { if removable { Button(role: .destructive) { ColorSwatches.remove(hex); saved = ColorSwatches.saved } label: { Label("Remove", systemImage: "trash") } } }
                }
            }
        }
    }
}

struct EyedropperCanvasAnchor: PreferenceKey {
    static let defaultValue: Anchor<CGRect>? = nil
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) { value = nextValue() ?? value }
}

struct CanvasEyedropper: View {
    let frame: CGRect
    let viewport: CGRect
    let done: (Color?) -> Void
    @State private var snapshot: UIImage?

    var body: some View {
        ScreenEyedropper(snapshot: snapshot, canvasRect: frame, samplingViewport: viewport, done: done)
            .onAppear {
                snapshot = ScreenEyedropper.sceneProvider?()
                if snapshot == nil { done(nil) }
            }
    }
}

/// Scene eyedropper (like AE / Alight Motion): shows the current frame of the edit only, never the app UI; drag with
/// a magnifying loupe and a live color readout, lift to pick.
struct ScreenEyedropper: View {
    /// The frame of the edit at the playhead.
    let snapshot: UIImage?
    var canvasRect: CGRect? = nil
    var samplingViewport: CGRect? = nil
    let done: (Color?) -> Void
    @State private var probe: CGPoint?
    /// Renders the edit's current frame (set by the editor). Falls back to the screen only outside the editor.
    static var sceneProvider: (() -> UIImage?)?

    var body: some View {
        GeometryReader { g in
            let frame = canvasRect ?? imageRect(in: g.size)
            let sampleArea = frame.intersection(samplingViewport ?? CGRect(origin: .zero, size: g.size))
            ZStack {
                if canvasRect == nil { Color.black } else { Color.black.opacity(0.001) }
                if canvasRect == nil, let snapshot {
                    Image(uiImage: snapshot).resizable().frame(width: frame.width, height: frame.height)
                        .position(x: frame.midX, y: frame.midY)
                }
                if let p = probe, let c = color(at: p, frame: frame) {
                    let above = p.y - 111 >= 62
                    let center = CGPoint(x: min(max(56, p.x), max(56, g.size.width - 56)),
                                         y: min(max(62, p.y + (above ? -111 : 111)), max(62, g.size.height - 63)))
                    loupe(at: p, frame: frame, color: c)
                        .position(center)
                        .allowsHitTesting(false)
                    Path { path in
                        path.move(to: CGPoint(x: p.x - 10, y: p.y)); path.addLine(to: CGPoint(x: p.x + 10, y: p.y))
                        path.move(to: CGPoint(x: p.x, y: p.y - 10)); path.addLine(to: CGPoint(x: p.x, y: p.y + 10))
                    }
                    .stroke(.white, lineWidth: 1.5).shadow(radius: 1)
                    .allowsHitTesting(false)
                } else {
                    Text("Drag over the frame · lift to pick")
                        .font(.system(size: 13, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.8)
                        .padding(.horizontal, 12).padding(.vertical, 8)
                        .background(Capsule().fill(.black.opacity(0.7))).foregroundStyle(.white)
                        .position(x: g.size.width / 2, y: sampleArea.isNull ? g.size.height / 2 : min(g.size.height - 28, max(28, sampleArea.midY)))
                        .allowsHitTesting(false)
                }
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { v in
                    guard !sampleArea.isNull, !sampleArea.isEmpty, sampleArea.contains(v.startLocation) else { return }
                    probe = CGPoint(x: min(max(v.location.x, sampleArea.minX), sampleArea.maxX.nextDown),
                                    y: min(max(v.location.y, sampleArea.minY), sampleArea.maxY.nextDown))
                }
                .onEnded { _ in done(probe.flatMap { color(at: $0, frame: frame) }) })
            .accessibilityAction(.escape) { done(nil) }
        }
    }

    /// The crop stays centered on the sampled pixel, including at image edges.
    private func loupe(at p: CGPoint, frame: CGRect, color c: Color) -> some View {
        let size: CGFloat = 96
        let pixelSize = size / 15
        return VStack(spacing: 4) {
            ZStack {
                Rectangle().fill(c)
                if let cg = snapshot?.cgImage, let pixel = pixel(at: p, frame: frame, image: cg) {
                    let ideal = CGRect(x: pixel.x - 7, y: pixel.y - 7, width: 15, height: 15)
                    let bounds = CGRect(x: 0, y: 0, width: CGFloat(cg.width), height: CGFloat(cg.height))
                    let clipped = ideal.intersection(bounds)
                    if let crop = cg.cropping(to: clipped) {
                        Image(uiImage: UIImage(cgImage: crop)).interpolation(.none).resizable()
                            .frame(width: clipped.width * pixelSize, height: clipped.height * pixelSize)
                            .position(x: (clipped.midX - ideal.minX) * pixelSize, y: (clipped.midY - ideal.minY) * pixelSize)
                    }
                }
                Rectangle().strokeBorder(.white, lineWidth: 1.5).frame(width: 8, height: 8)
            }
            .frame(width: size, height: size)
            .clipShape(Circle()).overlay(Circle().strokeBorder(c, lineWidth: 6)).overlay(Circle().strokeBorder(.white, lineWidth: 1))
            Text({ let r = c.rgba; return String(format: "#%02X%02X%02X", Int(r.r * 255), Int(r.g * 255), Int(r.b * 255)) }())
                .font(.system(size: 11, weight: .bold, design: .monospaced)).foregroundStyle(.white)
                .padding(.horizontal, 6).padding(.vertical, 2).background(Capsule().fill(.black.opacity(0.7)))
        }
        .accessibilityIdentifier("eyedropper-loupe")
    }

    private func pixel(at p: CGPoint, frame: CGRect, image: CGImage) -> CGPoint? {
        guard frame.width > 0, frame.height > 0, p.x.isFinite, p.y.isFinite else { return nil }
        return CGPoint(x: min(CGFloat(image.width - 1), max(0, floor((p.x - frame.minX) / frame.width * CGFloat(image.width)))),
                       y: min(CGFloat(image.height - 1), max(0, floor((p.y - frame.minY) / frame.height * CGFloat(image.height)))))
    }

    private func imageRect(in size: CGSize) -> CGRect {
        guard let s = snapshot?.size, s.width > 0, s.height > 0 else { return CGRect(origin: .zero, size: size) }
        let k = min(size.width / s.width, max(1, size.height - 108) / s.height)
        let w = s.width * k, h = s.height * k
        return CGRect(x: (size.width - w) / 2, y: (size.height - h) / 2, width: w, height: h)
    }

    static func capture() -> UIImage? {
        if let scene = sceneProvider?() { return scene }
        guard let keyWindow = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).flatMap(\.windows).first(where: \.isKeyWindow)
        else { return nil }
        let window = (keyWindow as? AssistantOverlayWindow)?.editorWindow ?? keyWindow
        let r = UIGraphicsImageRenderer(bounds: window.bounds)
        return r.image { _ in window.drawHierarchy(in: window.bounds, afterScreenUpdates: false) }
    }

    private func color(at p: CGPoint, frame: CGRect) -> Color? {
        guard let cg = snapshot?.cgImage, let sample = pixel(at: p, frame: frame, image: cg) else { return nil }
        let x = Int(sample.x), y = Int(sample.y)
        var px = [UInt8](repeating: 0, count: 4)
        guard let ctx = CGContext(data: &px, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.draw(cg, in: CGRect(x: -x, y: y - cg.height + 1, width: cg.width, height: cg.height))
        return Color(red: Double(px[0]) / 255, green: Double(px[1]) / 255, blue: Double(px[2]) / 255)
    }
}
