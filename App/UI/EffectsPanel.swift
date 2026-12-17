import SwiftUI
import PhotosUI
import ImageIO
import UniformTypeIdentifiers

/// Image every effect / preset thumbnail renders on. Owner-chosen image (Settings) or a built-in test image.
enum PreviewImage {
    static var userURL: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("preview-image.jpg")
    }
    static var builtinURL: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("awi-test-image-v1.png")
    }

    /// The URL to use, generating the built-in test image on first use.
    static func url() -> URL {
        if FileManager.default.fileExists(atPath: userURL.path) { return userURL }
        // The owner's default preview picture ships inside the app.
        if let b = Bundle.main.url(forResource: "default-preview", withExtension: "jpg") { return b }
        if !FileManager.default.fileExists(atPath: builtinURL.path) { generateBuiltin() }
        return builtinURL
    }

    // Bound the decode before rasterizing, even for a panoramic or 48 MP photo.
    // Scale one is intentional. 720 points on a 3x display was 9x the pixels.
    static func squareJPEG(_ data: Data) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetCount(source) > 0,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              min(width, height) > 0 else { return nil }
        let ratio = Double(max(width, height)) / Double(min(width, height))
        let maxDimension = min(max(width, height), Int(ceil(720 * min(4, ratio))))
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxDimension
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        let side = min(image.width, image.height)
        let rect = CGRect(x: (image.width - side) / 2, y: (image.height - side) / 2, width: side, height: side)
        guard let crop = image.cropping(to: rect) else { return nil }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let square = CGRect(x: 0, y: 0, width: 720, height: 720)
        return UIGraphicsImageRenderer(size: square.size, format: format).jpegData(withCompressionQuality: 0.9) { ctx in
            ctx.cgContext.setFillColor(UIColor.black.cgColor)
            ctx.cgContext.fill(square)
            ctx.cgContext.interpolationQuality = .high
            UIImage(cgImage: crop).draw(in: square)
        }
    }

    static func saveSquare(_ jpeg: Data) throws {
        try jpeg.write(to: userURL, options: .atomic)
        Renderer.shared?.clearImageCache()
        EffectThumbnails.shared.clear()
    }

    static func resetToBuiltin() {
        try? FileManager.default.removeItem(at: userURL)
        Renderer.shared?.clearImageCache()
        EffectThumbnails.shared.clear()
    }

    /// Procedural test card: sky gradient, sun, mountains, bright shapes and fine detail
    /// so blur, glow, color and distortion effects all read clearly.
    private static func generateBuiltin() {
        let side: CGFloat = 720
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let img = UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format).image { ctx in
            let cg = ctx.cgContext
            let sky = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                                 colors: [UIColor(red: 0.16, green: 0.10, blue: 0.35, alpha: 1).cgColor,
                                          UIColor(red: 0.85, green: 0.42, blue: 0.62, alpha: 1).cgColor,
                                          UIColor(red: 1.0, green: 0.78, blue: 0.45, alpha: 1).cgColor] as CFArray,
                                 locations: [0, 0.6, 1])!
            cg.drawLinearGradient(sky, start: .zero, end: CGPoint(x: 0, y: side * 0.7), options: [.drawsAfterEndLocation])
            UIColor(red: 1, green: 0.95, blue: 0.8, alpha: 1).setFill()
            cg.fillEllipse(in: CGRect(x: side * 0.58, y: side * 0.22, width: side * 0.22, height: side * 0.22))
            for (i, color) in [UIColor(red: 0.35, green: 0.18, blue: 0.55, alpha: 1), UIColor(red: 0.18, green: 0.09, blue: 0.32, alpha: 1)].enumerated() {
                let path = UIBezierPath()
                let base = side * (0.62 + CGFloat(i) * 0.1)
                path.move(to: CGPoint(x: 0, y: side))
                path.addLine(to: CGPoint(x: 0, y: base))
                for k in 0...8 {
                    let x = side * CGFloat(k) / 8
                    let y = base - (k % 2 == 0 ? 0 : side * (0.12 - CGFloat(i) * 0.04))
                    path.addLine(to: CGPoint(x: x, y: y))
                }
                path.addLine(to: CGPoint(x: side, y: side))
                path.close()
                color.setFill()
                path.fill()
            }
            // Bright neon stripes for glow, checker detail for blur/sharpness.
            UIColor(red: 0.6, green: 1, blue: 0.95, alpha: 1).setFill()
            cg.fill(CGRect(x: side * 0.08, y: side * 0.12, width: side * 0.3, height: 8))
            UIColor(red: 1, green: 0.4, blue: 0.85, alpha: 1).setFill()
            cg.fill(CGRect(x: side * 0.08, y: side * 0.17, width: side * 0.22, height: 8))
            for y in 0..<6 {
                for x in 0..<6 where (x + y) % 2 == 0 {
                    UIColor.white.setFill()
                    cg.fill(CGRect(x: side * 0.1 + CGFloat(x) * 14, y: side * 0.3 + CGFloat(y) * 14, width: 14, height: 14))
                }
            }
            UIColor(red: 0.1, green: 0.85, blue: 0.3, alpha: 1).setFill()
            cg.fillEllipse(in: CGRect(x: side * 0.4, y: side * 0.4, width: side * 0.12, height: side * 0.12))
        }
        try? img.pngData()?.write(to: builtinURL, options: .atomic)
    }
}

/// Renders and caches effect thumbnails on the preview image.
final class EffectThumbnails {
    static let shared = EffectThumbnails()
    private var cache = FrameBudgetCache<String, UIImage>(bytes: 12 << 20, entries: 96)
    private var frameCache = FrameBudgetCache<String, [UIImage]>(bytes: 20 << 20, entries: 32)
    private let queue = DispatchQueue(label: "awi.thumbnails", qos: .userInitiated)
    private let lock = NSLock()
    private var generation = 0
    private var requests: Set<UUID> = []

    func begin() -> UUID {
        lock.lock(); defer { lock.unlock() }
        let token = UUID()
        requests.insert(token)
        return token
    }

    func cancel(_ token: UUID) {
        lock.lock(); defer { lock.unlock() }
        requests.remove(token)
    }

    private func active(_ token: UUID, _ version: Int) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return version == generation && requests.contains(token)
    }

    private static func bytes(_ image: UIImage) -> Int {
        guard let cg = image.cgImage else { return 256 * 256 * 4 }
        return cg.bytesPerRow * cg.height
    }

    func clear() {
        lock.lock(); defer { lock.unlock() }
        generation += 1
        cache.removeAll()
        frameCache.removeAll()
    }

    func cached(_ id: String) -> UIImage? { lock.lock(); defer { lock.unlock() }; return cache.lookup(id) }

    func thumbnail(for def: EffectDefinition, token: UUID, completion: @escaping (UIImage?) -> Void) {
        if let c = cached(def.id) { completion(c); return }
        lock.lock(); let version = generation; lock.unlock()
        queue.async {
            guard self.active(token, version) else { return }
            let img = self.cached(def.id) ?? autoreleasepool { Self.render(def) }
            self.lock.lock()
            guard self.generation == version else { self.lock.unlock(); return }
            if let img { self.cache.store(img, key: def.id, cost: Self.bytes(img)) }
            self.lock.unlock()
            DispatchQueue.main.async { if self.active(token, version) { completion(img) } }
        }
    }

    func frames(for def: EffectDefinition, token: UUID, completion: @escaping ([UIImage]) -> Void) {
        lock.lock()
        if let f = frameCache.lookup(def.id) { lock.unlock(); completion(f); return }
        let version = generation
        lock.unlock()
        queue.async {
            guard self.active(token, version), let r = Renderer.shared else { return }
            let url = PreviewImage.url()
            var p = Self.previewProject(effect: Self.showcase(def))
            p.fps = 12
            Self.animateReveal(&p, definition: def)
            var imgs = [UIImage]()
            for i in 0..<14 {
                guard self.active(token, version) else { return }
                let frame = autoreleasepool {
                    r.renderInspectorImage(project: p, time: 0.1 + Double(i) / 12, maxDimension: 120, mediaURL: { _ in url })
                }
                guard let frame else { return }
                imgs.append(frame)
            }
            let loop = imgs
            self.lock.lock()
            guard self.generation == version else { self.lock.unlock(); return }
            self.frameCache.store(loop, key: def.id, cost: loop.reduce(0) { $0 + Self.bytes($1) })
            self.lock.unlock()
            DispatchQueue.main.async { if self.active(token, version) { completion(loop) } }
        }
    }

    /// Preview a complete crossing on the thumbnail's own clock. Never
    /// insert these example keys into the effect applied by the editor.
    static func animateReveal(_ p: inout Project, definition: EffectDefinition) {
        // Animate one recognizable physical control on the disposable copy.
        // Match both position and speed where the browser loop wraps.
        let demo: (String, Double, Double)?
        switch definition.id {
        case "awi.depthHoldout": demo = ("plane", 8, 95)
        case "awi.depthDefocus": demo = ("focus", 10, 92)
        case "awi.reliefParallax": demo = ("travel", -38, 38)
        case "awi.normalSelector": demo = ("azimuth", -130, 130)
        case "awi.velocityBlur": demo = ("shutter", 0, 350)
        case "awi.coordinateRemap", "awi.channelSplice", "awi.frequencyGraft", "awi.blendRanges": demo = ("amount", 0, 100)
        case "awi.photographicTone": demo = ("white", 1, 5)
        case "awi.bradfordBalance": demo = ("adapt", 0, 120)
        case "awi.hueHarmony": demo = ("axis", 0, 120)
        case "awi.gamutShoulder": demo = ("threshold", 30, 96)
        case "awi.negativePrint": demo = ("density", 0.8, 2.1)
        case "awi.exposureZone": demo = ("center", -4, 2)
        case "awi.chromaRepair": demo = ("amount", 0, 100)
        case "awi.jacquardWeave": demo = ("light", -65, 120)
        case "awi.guilloche": demo = ("azimuth", -55, 110)
        case "awi.waxDiffusion": demo = ("radius", 0, 38)
        case "awi.rakingShadows": demo = ("angle", -30, 160)
        case "awi.pigmentGlaze": demo = ("thickness", 0, 220)
        case "awi.quadraticLattice": demo = ("strength", -90, 100)
        case "awi.compactGrab": demo = ("travel", -40, 45)
        case "awi.squareDisc": demo = ("strength", 0, 100)
        case "awi.nineSlice": demo = ("width", 45, 100)
        case "awi.lensDecenter": demo = ("p2", -0.08, 0.08)
        case "awi.spiralTypeset": demo = ("rotation", -80, 60)
        case "awi.sineFlow": demo = ("phase", 0, 360)
        case "awi.processProof": demo = ("limit", 100, 320)
        case "awi.colorTrap": demo = ("width", 0, 9)
        case "awi.whiteUnderbase": demo = ("strength", 0, 100)
        case "awi.inkCenterline": demo = ("weight", 0.75, 4)
        case "awi.reliefPlot": demo = ("lift", 0, 3)
        case "awi.flowBrush": demo = ("length", 0, 22)
        case "awi.spotPalette": demo = ("density", 25, 100)
        case "awi.fieldRepair": demo = ("mix", 0, 100)
        case "awi.chromaSiting": demo = ("shiftX", -1.5, 1.5)
        case "awi.waveletGate": demo = ("threshold", 0, 80)
        case "awi.cableReflection": demo = ("delay", 2, 36)
        case "awi.scanExposure": demo = ("depth", 0, 70)
        case "awi.coverageBoolean", "awi.trimapResolve", "awi.screenPeel": demo = ("amount", 0, 100)
        case "awi.coverageSplit": demo = ("width", 1, 19)
        case "awi.alphaRegister": demo = ("x", -14, 14)
        case "awi.matteDistance": demo = ("range", 3, 64)
        case "awi.shadowPlane": demo = ("lean", -42, 42)
        case "awi.surroundSpill": demo = ("width", 0, 34)
        case "awi.bracketFusion": demo = ("bias", -4, 4)
        case "awi.illuminationSplit": demo = ("contrast", 100, 12)
        case "awi.darkChannel": demo = ("strength", 0, 92)
        case "awi.radiancePanel": demo = ("slide", -35, 35)
        case "awi.typeEnvelope": demo = ("bow", -42, 42)
        case "awi.broadNib": demo = ("angle", -68, 105)
        case "awi.inlineLettering": demo = ("inset", 1.5, 12)
        case "awi.counterFill": demo = ("amount", 0, 100)
        case "awi.stencilBridges": demo = ("position", 35, 65)
        case "awi.paniniProjection": demo = ("compression", 0, 150)
        case "awi.stereoAnaglyph": demo = ("convergence", -14, 14)
        case "awi.fieldAstigmatism": demo = ("focus", -100, 100)
        case "awi.focusBreathing": demo = ("focus", 0.32, 1.6)
        case "awi.inkSeparate", "awi.inkAdaptive", "awi.inkDescreen", "awi.inkBridge": demo = ("mix", 0, 100)
        case "awi.diffractionGrating": demo = ("axis", -28, 52)
        // The thin ECHO study has already disappeared by about 60%.
        // Show the edge return rather than holding on an empty thumbnail.
        case "awi.contourRetreat": demo = ("progress", 3, 62)
        case "awi.glassFissure": demo = ("progress", 0, 100)
        case "awi.dovePrism": demo = ("angle", 0, 180)
        case "awi.calciteDisplacer": demo = ("analyzer", 0, 180)
        case "awi.axiconHalo": demo = ("distance", 32, 150)
        case "awi.lensComa": demo = ("amount", -40, 40)
        case "awi.predictorDrift": demo = ("slope", 28, 2)
        case "awi.bayerPhase": demo = ("pitch", 3, 20)
        case "awi.scanInterleave": demo = ("density", 10, 90)
        case "awi.bandStop": demo = ("gain", -100, 200)
        case "awi.bitplaneSlip": demo = ("distance", 0, 48)
        case "awi.dualBacking", "awi.guidedCoverage", "awi.idCoverage", "awi.undoOver",
             "awi.zebraMonitor": demo = ("amount", 0, 100)
        case "awi.catEyeBokeh": demo = ("radius", 0, 26)
        case "awi.photoelasticStress": demo = ("load", 3, 52)
        case "awi.mobiusFlow": demo = ("travel", -0.75, 1.1)
        default: demo = nil
        }
        if let (parameter, lo, hi) = demo,
           let i = p.layers.firstIndex(where: { $0.effects.first?.typeID == definition.id }) {
            var curve = Animated(lo)
            for frame in 0...14 {
                let phase = Double(frame) * Double.pi / 7
                let sample = lo + (hi - lo) * (0.5 - 0.5 * cos(phase))
                curve.insertKeyframe(Keyframe(time: 0.1 + Double(frame) / 12, value: sample, interpolation: .linear))
            }
            p.layers[i].effects[0].params[parameter] = .number(curve)
            if definition.id == "awi.contourRetreat" {
                // ECHO has narrow stems. Keep a visible contour as the
                // demo turns around, without changing the applied distance.
                p.layers[i].effects[0].params["reach"] = .number(Animated(8))
            }
            return
        }
        if ["awi.projectedLight","awi.volumetricBacklight"].contains(definition.id),
           let i = p.layers.firstIndex(where: { $0.effects.first?.typeID == definition.id }) {
            let backlight = definition.id == "awi.volumetricBacklight"
            var center = Animated(Vec2(0.42, 0.37))
            for k in 0...14 {
                let phase = Double(k) * 2 * .pi / 14
                center.insertKeyframe(Keyframe(time: 0.1 + Double(k)/12,
                    value: backlight ? Vec2(0.5 + 0.28*cos(phase), 0.29 + 0.04*sin(phase)) : Vec2(0.45 + 0.18*cos(phase), 0.42 + 0.085*sin(phase)), interpolation: .linear))
            }
            p.layers[i].effects[0].params["center"] = .point(center)
            return
        }
        guard definition.category == .transition,
              let progress = definition.params.first(where: { $0.id == "progress" }),
              case .number(let lo, let hi, _, _) = progress.kind, lo == 0, hi == 100,
              let index = p.layers.firstIndex(where: { $0.effects.first?.typeID == definition.id }) else { return }
        var animation = Animated(0.0)
        animation.keyframes = [Keyframe(time: 0.1, value: 0, interpolation: .linear),
                               Keyframe(time: 0.1 + 13.0 / 12, value: 100)]
        p.layers[index].effects[0].params["progress"] = .number(animation)
    }

    static func previewProject(effect: EffectInstance?) -> Project {
        if let effect, let demo = EffectPlates.example(effect) { return demo }
        if let effect, let demo = EffectRegistry.matteProcessPreview(effect) { return demo }
        if let effect, let demo = EffectRegistry.colorBenchPreview(effect) { return demo }
        if let effect, let demo = EffectRegistry.cutBenchPreview(effect) { return demo }
        if let effect, let demo = EffectRegistry.surfaceBenchPreview(effect) { return demo }
        if let effect, let demo = EffectRegistry.signalBenchPreview(effect) { return demo }
        if let effect, let demo = EffectRegistry.matteBenchPreview(effect) { return demo }
        if let effect, let demo = EffectRegistry.lightBenchPreview(effect) { return demo }
        if let effect, let demo = EffectRegistry.warpBenchPreview(effect) { return demo }
        if let effect, let demo = EffectRegistry.printBenchPreview(effect) { return demo }
        if let effect, let demo = EffectRegistry.typeBenchPreview(effect) { return demo }
        if let effect, let demo = EffectRegistry.spatialBenchPreview(effect) { return demo }
        if let effect, let demo = EffectRegistry.mapBenchPreview(effect) { return demo }
        if let effect, let demo = EffectRegistry.opticalBenchPreview(effect) { return demo }
        if let effect, let demo = EffectRegistry.inkBenchPreview(effect) { return demo }
        var p = Project.new(name: "thumb", width: 360, height: 360, fps: 30, duration: 2, background: RGBA(0.05, 0.04, 0.08))
        var l = p.makeLayer(name: "img", content: .image(fileName: "preview", pixelWidth: 720, pixelHeight: 720), size: Vec2(720, 720))
        l.transform.scale = Animated(Vec2(50, 50))
        if var morph = effect, morph.typeID == LandmarkMorph.id {
            // Two real title layers demonstrate curved travel and local rotation.
            // Link the hidden endpoint only in the disposable preview project.
            let turn = 24.0
            let radians = turn * Double.pi / 180
            let offset = Vec2(45, -32)
            var source = p.makeLayer(name: "Ink", content: .text, size: Vec2(260, 300))
            source.transform.position = Animated(p.center - offset)
            source.transform.rotation = Animated(-turn)
            var face = TextData(string: "R", fontName: "HelveticaNeue-CondensedBlack", fontSize: 304)
            face.fill = Animated(RGBA(1, 0.44, 0.24))
            source.text = face
            var target = source
            target.id = UUID()
            target.name = "Print"
            target.isVisible = false
            target.transform.position = Animated(p.center + offset)
            target.transform.rotation = Animated(turn)
            face.fill = Animated(RGBA(0.29, 0.89, 0.98))
            target.text = face
            morph.text = ["layer": target.id.uuidString]
            morph.params["pairs"] = .choice(3)
            morph.params["bend"] = .number(Animated(-28))
            morph.params["influence"] = .number(Animated(145))
            // Only the source adjustment contains the composition background.
            // Use a matching black backing and extend the empty frame edges.
            p.background = .black
            morph.params["extend"] = .choice(1)
            morph.params["pinEdges"] = .number(Animated(0))
            morph.params["fit"] = .number(Animated(100))
            let features = [Vec2(-53,-83), Vec2(53,-67), Vec2(-53,83), Vec2(53,83)]
            for (i, q) in features.enumerated() {
                for (prefix, sign) in [("from", -1.0), ("to", 1.0)] {
                    let x = q.x * cos(radians) - sign * q.y * sin(radians) + sign * offset.x
                    let y = q.y * cos(radians) + sign * q.x * sin(radians) + sign * offset.y
                    morph.params[prefix + String(i)] = .point(Animated(Vec2(0.5 + x / 360, 0.5 + y / 360)))
                }
            }
            var composite = p.makeLayer(name: "Morph", content: .adjustment, size: Vec2(360, 360))
            composite.effects = [morph]
            p.layers = [composite, source, target]
            return p
        }
        if effect?.typeID == "awi.edgeCurrent" || effect?.typeID == "awi.volumetricBacklight" {
            let current = effect?.typeID == "awi.edgeCurrent"
            l.content = .text
            l.size = Animated(Vec2(340, 240))
            l.transform.scale = Animated(Vec2(100, 100))
            var type = TextData(string: current ? "EDGE" : "LIGHT", fontSize: current ? 108 : 94)
            type.fontName = "HelveticaNeue-CondensedBlack"
            type.fill = Animated(current ? RGBA(0.25, 0.28, 0.41) : RGBA(0.15, 0.125, 0.175))
            l.text = type
        }
        if effect?.typeID == MotionTrail.id {
            l.content = .shape(.ellipse)
            l.size = Animated(Vec2(36, 36))
            l.transform.scale = Animated(Vec2(100, 100))
            l.fill = Animated(RGBA(0.9, 0.78, 1))
            for index in 0...24 {
                let angle = Double(index) / 24 * 2 * .pi
                let position = Vec2(180 - 113 * cos(angle), 180 - 88 * sin(angle))
                l.transform.position.insertKeyframe(Keyframe(time: Double(index) / 12, value: position, interpolation: .linear))
            }
        }
        if effect.flatMap({ EffectRegistry.definition($0.typeID)?.id }) == "awi23.drawProgress" {
            l.content = .shape(.path); l.size = Animated(Vec2(300, 250)); l.transform.scale = Animated(Vec2(100, 100))
            l.path = Animated(BezierPath.smoothed([Vec2(-130, 80), Vec2(-80, -90), Vec2(0, 60), Vec2(80, -90), Vec2(130, 80)], closed: false, tolerance: 1))
            l.fill = Animated(RGBA(0, 0, 0, 0)); l.stroke.enabled = true; l.stroke.width = Animated(12); l.stroke.color = Animated(.white)
        }
        if let effect {
            // Shake shows nothing in a still; give the thumbnail a visible offset frame instead.
            l.effects = [effect]
        }
        p.layers = [l]
        if let effect, EffectRegistry.transitionBench.contains(where: { $0.id == effect.typeID }) {
            // Show the second shot through the moving alpha. The study stays
            // in the browser and never becomes a layer in the user's edit.
            var negative = p.makeLayer(name: "Paper", content: .solid, size: Vec2(360, 360))
            negative.fill = Animated(RGBA(hex: 0xffd8af))
            var word = p.makeLayer(name: "Next shot", content: .text, size: Vec2(338, 129))
            var title = TextData(string: "CUT", fontSize: 118)
            title.fontName = "HelveticaNeue-CondensedBlack"
            title.fill = Animated(RGBA(hex: 0x291e37))
            word.text = title
            p.layers += [word, negative]
        }
        return p
    }

    private static func render(_ def: EffectDefinition) -> UIImage? {
        guard let r = Renderer.shared else { return nil }
        let url = PreviewImage.url()
        let p = previewProject(effect: showcase(def))
        return r.renderInspectorImage(project: p, time: 0.37, maxDimension: 180, mediaURL: { _ in url })
    }

    /// Default instance with settings pushed far enough that a still thumbnail shows what the effect does.
    static func showcase(_ def: EffectDefinition) -> EffectInstance {
        var inst = def.makeInstance()
        // Make subtle defaults visible in a thumbnail.
        switch def.id {
        case "awi.glassFissure":
            inst.params["width"] = .number(Animated(47))
            inst.params["spread"] = .number(Animated(22))
            inst.params["slip"] = .number(Animated(24))
        case "awi.bandStop": inst.params["period"] = .number(Animated(14))
        case "awi.bayerPhase": inst.params["pitch"] = .number(Animated(10))
        case "awi.volumetricBacklight":
            inst.params["center"] = .point(Animated(Vec2(0.43,0.29)))
            inst.params["spread"] = .number(Animated(84))
            inst.params["intensity"] = .number(Animated(203))
            inst.params["haze"] = .number(Animated(85))
            inst.params["rim"] = .number(Animated(71))
            inst.params["falloff"] = .number(Animated(1.35))
        case "awi.ref.liquidLensWipe", "awi.ref.voronoiPeel": inst.params["progress"] = .number(Animated(55))
        case "awi.amref.ec2cdadc6c8df": inst.params["hue"] = .choice(2); inst.params["sat"] = .choice(0)
        case "awi23.drawProgress":
            var end = Animated(0.0)
            end.insertKeyframe(Keyframe(time: 0, value: 0)); end.insertKeyframe(Keyframe(time: 1.2, value: 100))
            inst.params["end"] = .number(end)
        case "ae.gaussianBlur": inst.params["blurriness"] = .number(Animated(14))
        case "awi18.grade":
            inst.params["temp"] = .number(Animated(45)); inst.params["contrast"] = .number(Animated(35))
            inst.params["liftB"] = .number(Animated(40)); inst.params["gainR"] = .number(Animated(30))
        case "awi18.transform":
            inst.params["x"] = .number(Animated(120)); inst.params["rotation"] = .number(Animated(18)); inst.params["scale"] = .number(Animated(80))
        case "awi18.puppet":
            inst.params["pinR0"] = .point(Animated(Vec2(0, 200))); inst.params["pinD0"] = .point(Animated(Vec2(0, 200)))
            inst.params["pinR1"] = .point(Animated(Vec2(0, -250))); inst.params["pinD1"] = .point(Animated(Vec2(220, -200)))
        case "awi18.negativeFlash": inst.params["rate"] = .number(Animated(3))
        case "ae.exposure": inst.params["exposure"] = .number(Animated(1.2))
        case "ae.brightnessContrast": inst.params["contrast"] = .number(Animated(45))
        case "ae.hueSaturation": inst.params["hue"] = .number(Animated(120))
        case "ae.glow": inst.params["threshold"] = .number(Animated(45)); inst.params["radius"] = .number(Animated(30))
        case "ae.invert": break
        case "ae.levels": inst.params["inBlack"] = .number(Animated(50)); inst.params["inWhite"] = .number(Animated(200))
        case "awi.shake": inst.params["amplitude"] = .number(Animated(40))
        case "ae.curves": inst.params["mids"] = .number(Animated(78))
        case "awi.looks": inst.params["contrast"] = .number(Animated(50)); inst.params["temp"] = .number(Animated(60))
        case "ae.offset": inst.params["shift"] = .point(Animated(Vec2(0.75, 0.5)))
        case "ae.motionTile": inst.params["tileW"] = .number(Animated(40)); inst.params["tileH"] = .number(Animated(40))
        case "ae.turbulentDisplace": inst.params["amount"] = .number(Animated(40)); inst.params["size"] = .number(Animated(60))
        case "awi.saber": inst.params["spread"] = .number(Animated(30))
        case "ae.linearWipe", "ae.radialWipe", "ae.irisWipe", "ae.blockDissolve", "ae.venetianBlinds", "ae.gradientWipe":
            inst.params["completion"] = .number(Animated(45))
        case "ae.cornerPin": inst.params["ul"] = .point(Animated(Vec2(0.15, 0.12))); inst.params["lr"] = .point(Animated(Vec2(0.92, 0.85)))
        case "ae.colorBalance": inst.params["mr"] = .number(Animated(60)); inst.params["sb"] = .number(Animated(50))
        case "ae.strobe": inst.params["duration"] = .number(Animated(0.3))
        default: break
        }
        return inst
    }
}

// MARK: - Effects panel (stack on the selected layer)

struct EffectsPanel: View {
    @ObservedObject var state: EditorState
    @State private var showBrowser = false
    @State private var showFFX = false
    @State private var ffxMessage: String?
    @State private var expanded: Set<UUID> = []
    /// Cards already auto-opened once (a newly added effect opens; scrolling back to it must not re-open it).
    @State private var autoOpened: Set<UUID> = []
    @State private var draggingEffect: UUID?
    @State private var savingPreset = false
    @State private var presetName = ""

    /// The newest effect opens the first time its card appears, never again on later appearances (scrolling).
    static func shouldAutoOpen(_ id: UUID, last: UUID?, opened: Set<UUID>) -> Bool { last == id && !opened.contains(id) }

    var body: some View {
        VStack(spacing: 0) {
            PanelHeader(state: state, title: "Effects", effectTools: true)
            let effects = state.selectedLayer?.effects.filter { !EffectsPresentation.studioIDs.contains($0.typeID) } ?? []
            stackToolbar(effects)
            ScrollView {
                LazyVStack(spacing: 8) {
                    if let layer = state.selectedLayer, layer.content == .adjustment {
                        SmoothSceneControls(state: state, layer: layer)
                    }
                    if let m = ffxMessage { Text(m).font(.caption).foregroundStyle(Theme.textDim) }
                    if let layer = state.selectedLayer {
                        if effects.isEmpty {
                            Text(layer.content == .adjustment ? "Effects on an adjustment layer apply to every layer below it."
                                                               : "No effects yet.")
                                .font(.caption).foregroundStyle(Theme.textDim).padding(.top, 6)
                        }
                        ForEach(Array(effects.enumerated()), id: \.element.id) { idx, e in
                            // An applied preset shows once above its effects, with one button to remove them all.
                            if let tag = e.text?["stack"], idx == 0 || effects[idx - 1].text?["stack"] != tag {
                                presetHeader(tag)
                            }
                            SwipeToDelete(content: { effectCard(e) }, isEnabled: !expanded.contains(e.id), onDelete: { state.removeEffect(e.id) })
                                .onDrop(of: [UTType.text], delegate: EffectDropDelegate(target: e.id, dragging: $draggingEffect) { from, to in
                                    state.moveEffect(from, to: to)
                                })
                                .opacity(draggingEffect == e.id ? 0.5 : 1)
                        }
                    }
                }
                .padding(.horizontal, 12)
                .padding(.top, 4)
                .padding(.bottom, 16)
            }
        }
        .alert("Save Effect Preset", isPresented: $savingPreset) {
            TextField("Preset name", text: $presetName)
            Button("Save") {
                let n = presetName.trimmingCharacters(in: .whitespaces)
                if !n.isEmpty { state.saveEffectStack(n) }
            }
            Button("Cancel", role: .cancel) {}
        } message: { Text("Saves this layer's effects (with their keyframes) to use on any layer or project.") }
        .fileImporter(isPresented: $showFFX, allowedContentTypes: [.ffx, .data]) { result in
            guard case .success(let url) = result else { return }
            if let r = state.applyFFX(url: url) {
                ffxMessage = "Preset: \(r.nativeCount + r.approximateCount) effects applied, \(r.missingCount) not built yet."
            } else {
                ffxMessage = "That file isn't an After Effects preset."
            }
        }
        .awiSheet(isPresented: $showBrowser) {
            EffectBrowser(vectorPaths: state.selectedLayer.map { if case .shape = $0.content { return true }; return false } ?? false,
                          previewContext: state.selectedLayer.map { layer in
                EffectAuditionContext(project: state.project, layerID: layer.id, time: state.currentTime,
                                      store: state.store, root: state.rootProject.id) { def, instance in
                    guard state.selectedLayerID == layer.id else { return }
                    state.addAuditionedEffect(def, instance: instance)
                    showBrowser = false
                }
            }) { def in
                state.addEffect(def)
                showBrowser = false
            }
            .presentationDetents([.large])
        }
    }

    private func stackToolbar(_ effects: [EffectInstance]) -> some View {
        let ids = Set(effects.map(\.id))
        let allOpen = ids.isSubset(of: expanded)
        return HStack(spacing: 8) {
            Button { showBrowser = true } label: {
                Label("Add Effect", systemImage: "plus")
            }
            .buttonStyle(PrimaryButtonStyle())
            if !ids.isEmpty {
                Button {
                    if allOpen { expanded.subtract(ids) } else { expanded.formUnion(ids) }
                } label: {
                    Image(systemName: allOpen ? "rectangle.compress.vertical" : "rectangle.expand.vertical")
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .glass(radius: 8)
                .accessibilityLabel(allOpen ? "Collapse All" : "Expand All")
            }
            stackMenu.frame(width: 70)
        }
        .foregroundStyle(Theme.text)
        .padding(.horizontal, 12)
        .padding(.bottom, 6)
    }

    /// How much of the effect shows over its input (keyframable; 100 % = the effect as it is).
    private func mixRow(_ e: EffectInstance) -> some View {
        let key = EffectStackR4.mixKey
        let a: Animated<Double>? = { if case .number(let a)? = e.params[key] { return a }; return nil }()
        return HStack(spacing: 6) {
            KeyframeDiamond(filled: a?.hasKeyframe(at: state.currentTime) ?? false, animated: a?.isAnimated ?? false) {
                state.toggleEffectNumberKeyR4(e.id, key, default: 100)
            }
            Text("Mix").font(.system(size: 12, weight: .medium)).foregroundStyle(Theme.text).frame(width: 96, alignment: .leading)
            ValueScrubber(value: EffectStackR4.mix(e, state.currentTime), range: 0...100, step: 0, unit: "%",
                          onBegin: { state.beginEdit("Edit Mix") },
                          onChange: { state.setEffectNumberR4(e.id, key, default: 100, $0) },
                          onEnd: { state.endEdit() })
                .accessibilityIdentifier("effect-mix-\(e.typeID)")
        }
    }

    private func presetHeader(_ tag: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "square.stack.3d.up").foregroundStyle(Theme.accentGlow)
            Text(String(tag.split(separator: "|", maxSplits: 1).first ?? "Preset")).font(.system(size: 12, weight: .bold)).foregroundStyle(Theme.text)
                .lineLimit(1)
            Spacer()
            Button(role: .destructive) { state.removeEffectGroup(tag) } label: {
                Label("Remove", systemImage: "minus.circle").font(.system(size: 12, weight: .semibold))
                    .padding(.horizontal, 10).frame(minHeight: 44)
            }
            .buttonStyle(.plain).foregroundStyle(Theme.danger)
        }
        .padding(.horizontal, 6)
    }

    private var stackMenu: some View {
        Menu {
            if state.selectedLayer?.effects.isEmpty == false {
                Button { presetName = ""; savingPreset = true } label: { Label("Save Stack as Preset…", systemImage: "square.and.arrow.down.on.square") }
            }
            let names = EffectStackLibrary.allNames(project: state.project)
            if !names.isEmpty {
                Menu {
                    ForEach(names, id: \.self) { n in Button(n) { state.applyEffectStack(n) } }
                } label: { Label("Apply Preset", systemImage: "square.stack.3d.up") }
                Menu {
                    ForEach(names, id: \.self) { n in
                        Button(role: .destructive) {
                            EffectStackLibrary.remove(n)
                            if state.project.effectStackPresets?[n] != nil {
                                state.mutate("Delete Preset") { p in p.effectStackPresets?[n] = nil; if p.effectStackPresets?.isEmpty == true { p.effectStackPresets = nil } }
                            }
                        } label: { Text(n) }
                    }
                } label: { Label("Delete Preset", systemImage: "trash") }
            }
            Button { showFFX = true } label: { Label("Apply AE Preset (.ffx)…", systemImage: "square.and.arrow.down") }
        } label: {
            Label("More", systemImage: "ellipsis.circle").font(.system(size: 13, weight: .semibold))
                .frame(maxWidth: .infinity, minHeight: 44).glass(radius: 12)
        }
        .foregroundStyle(Theme.text)
    }

    private func effectCard(_ e: EffectInstance) -> some View {
        let def = EffectRegistry.definition(e.typeID)
        let isOpen = expanded.contains(e.id)
        return VStack(spacing: 6) {
            HStack(spacing: 8) {
                Button {
                    if isOpen { expanded.remove(e.id) } else { expanded.insert(e.id) }
                        state.keyframeFocusEffects.removeAll { $0 == e.id }
                        if !isOpen { state.keyframeFocusEffects.append(e.id) }
                } label: {
                    Image(systemName: "chevron.right").rotationEffect(.degrees(isOpen ? 90 : 0))
                        .frame(width: 44, height: 44).contentShape(Rectangle())
                }
                .accessibilityIdentifier("effect-expand-\(e.typeID)")
                .accessibilityLabel(isOpen ? "Collapse Effect" : "Expand Effect")
                // Long-press the name to drag the card to a new place in the stack.
                HStack(spacing: 6) {
                    Image(systemName: "line.3.horizontal").font(.system(size: 11, weight: .bold)).foregroundStyle(Theme.textDim)
                    Text(e.imported?.stackTitle ?? def?.name ?? "Missing effect: \(e.typeID)")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(def == nil && e.imported?.support != .layerSettings ? Theme.danger : (e.isEnabled && !EffectStackR4.isMuted(e) ? Theme.text : Theme.textDim))
                        .lineLimit(2)
                    if EffectStackR4.isSolo(e) {
                        Text("SOLO").font(.system(size: 9, weight: .heavy)).padding(.horizontal, 5).padding(.vertical, 2)
                            .background(Capsule().fill(Theme.warning)).foregroundStyle(.black)
                    }
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity, minHeight: 44)
                .contentShape(Rectangle())
                .onDrag {
                    draggingEffect = e.id
                    return NSItemProvider(object: e.id.uuidString as NSString)
                }
                Button { state.toggleEffect(e.id) } label: {
                    Image(systemName: e.isEnabled ? "eye" : "eye.slash").frame(width: 44, height: 44).contentShape(Rectangle())
                }
                Menu {
                    Button { state.moveEffect(e.id, up: true) } label: { Label("Move Up", systemImage: "arrow.up") }
                    Button { state.moveEffect(e.id, up: false) } label: { Label("Move Down", systemImage: "arrow.down") }
                    Button { state.toggleEffectSolo(e.id) } label: {
                        Label(EffectStackR4.isSolo(e) ? "End Solo" : "Solo (show only this)", systemImage: "s.circle")
                    }
                    Button { state.copyEffects([e.id]) } label: { Label("Copy Effect", systemImage: "doc.on.doc") }
                    Button { state.duplicateEffect(e.id) } label: { Label("Duplicate", systemImage: "plus.square.on.square") }
                    Button(role: .destructive) { state.removeEffect(e.id) } label: { Label("Delete", systemImage: "trash") }
                } label: { Image(systemName: "ellipsis").frame(width: 44, height: 44).contentShape(Rectangle()) }
            }
            .foregroundStyle(Theme.text)
            if isOpen, let source = e.imported {
                SourceEffectInfo(source: source)
            }
            if isOpen, let def {
                if def.id == ImportedEffectRenderers.layerControl.id || def.id == ImportedEffectRenderers.setMatteID || EffectRegistry.layerRefIDs.contains(def.id) || (EffectRegistry.spriteRefIDs.contains(def.id) && e.choice("sprite") == 6) { layerPicker(e) }
                if def.id == SourceCurves.definition.id {
                    SourceCurveEditor(state: state, effect: e).id(e.id)
                }
                if def.id == "ae.motionTile" {
                    Text("Output Width and Height extend the repeated image beyond the layer edges.")
                        .font(.caption).foregroundStyle(Theme.textDim)
                    Button("Fit Output to Canvas") {
                        guard let layer = state.selectedLayer else { return }
                        let size = layer.size.value(at: state.currentTime)
                        let scale = layer.transform.scale.value(at: state.currentTime)
                        state.beginEdit("Fit Motion Tile")
                        for (key, extent, source, percent) in [("outW", Double(state.project.width), size.x, scale.x), ("outH", Double(state.project.height), size.y, scale.y)] {
                            let value = min(1000, max(100, extent / max(1, source * abs(percent) / 100) * 100))
                            state.setEffectParam(e.id, key) { pv, time in
                                if case .number(var a) = pv { a.set(value, at: time); pv = .number(a) }
                            }
                        }
                        state.endEdit()
                    }.font(.caption).foregroundStyle(Theme.accentGlow)
                }
                if def.id == "awi23.drawProgress" {
                    Text("Use on Vector Shape or Freehand paths. Animate End from 0% to 100% to draw on; use Stroke settings for width and color. Raster paintings have no stroke history.")
                        .font(.caption).foregroundStyle(Theme.textDim)
                }
                if def.id == EffectRegistry.grade.id {
                    // The grade has well over a hundred controls; they are edited in CC Studio (wheels, curves, scopes).
                    Button { state.panel = .ccStudio } label: {
                        Label("Open in CC Studio", systemImage: "camera.filters").font(.system(size: 13, weight: .semibold))
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .buttonStyle(PrimaryButtonStyle())
                }
                let shown = EffectStackR4.resolved(e, at: state.currentTime) ?? e
                ForEach(def.params.filter { pd in
                    guard def.id != EffectRegistry.grade.id else { return false }
                    if def.id == LandmarkMorph.id && (pd.id.hasPrefix("from") || pd.id.hasPrefix("to")) { return false }
                    if def.id == "awi.ignition", pd.id == "protectSource" { return shown.choice("fuel") == 0 }
                    if def.id == "awi.edgeCurrent", (pd.id == "spill" || pd.id == "halo") { return shown.bool("filament") }
                    if def.id == "awi.impactGlass" { return EffectRegistry.glassControlVisible(pd.id, in: shown) }
                    guard ReferenceFragmentControls.isVisible(pd.id, effect: shown, time: state.currentTime) else { return false }
                    if def.id == MotionTrail.id && (pd.id == "middleColor" || pd.id == "middlePosition") {
                        return shown.bool("middleEnabled")
                    }
                    guard def.id == "awi.halftone" else { return true }
                    let version = e.choice("version")
                    if version == 0 { return ["size", "angle", "color", "version"].contains(pd.id) }
                    return pd.id != (version == 2 ? "size" : "amount")
                }) { pd in ParamRow(state: state, effect: e, def: pd) }
                if def.id == LandmarkMorph.id { MorphLandmarks(state: state, effect: shown).id(e.id) }
                if def.id != EffectRegistry.grade.id && (e.imported == nil || e.params[EffectStackR4.mixKey] != nil) { mixRow(e) }
            }
        }
        .padding(.horizontal, 8).padding(.vertical, 6)
        .glass(radius: 12)
        .onAppear {
            if e.imported?.support != .unavailable,
               Self.shouldAutoOpen(e.id, last: state.selectedLayer?.effects.last?.id, opened: autoOpened) {
                expanded.insert(e.id)
            }
            autoOpened.insert(e.id)
        }
    }

    /// Which layer the effect reads.
    private func layerPicker(_ e: EffectInstance) -> some View {
        let current = e.text?["layer"]
        let expressionLink = e.typeID == ImportedEffectRenderers.layerControl.id
        let others = state.project.layers.filter {
            expressionLink || ($0.id != state.selectedLayerID && !$0.isAudioOnly && $0.content != .camera && $0.content != .light)
        }
        return HStack {
            Text(EffectPlates.referenceTitle(e.typeID)).font(.system(size: 12, weight: .medium)).foregroundStyle(Theme.text).frame(width: 96, alignment: .leading)
            Menu {
                Button(e.typeID == "awi.projectedLight" ? "Blinds" : e.typeID == "awi.fogBank" ? "Vertical Slope" : "None") { setRef(e, nil) }
                ForEach(others) { l in Button(l.name) { setRef(e, l.id.uuidString) } }
            } label: {
                Text(others.first { $0.id.uuidString == current }?.name ?? (e.typeID == "awi18.displacementMap" && e.choice("target") == 1 ? "This layer is the map" : e.typeID == "awi.projectedLight" ? "Blinds" : e.typeID == "awi.fogBank" ? "Vertical Slope" : "Choose a layer…"))
                    .font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.accentGlow)
                    .frame(maxWidth: .infinity, minHeight: 32).background(RoundedRectangle(cornerRadius: 9).fill(Theme.surface))
            }
        }
    }

    private func setRef(_ e: EffectInstance, _ id: String?) {
        state.mutate("Effect Layer") { p in
            guard let i = state.selectedIndex, let j = p.layers[i].effects.firstIndex(where: { $0.id == e.id }) else { return }
            var t = p.layers[i].effects[j].text ?? [:]
            t["layer"] = id
            p.layers[i].effects[j].text = t.isEmpty ? nil : t
        }
    }
}

/// Drop target for drag-to-reorder: dropping a card on another moves it to that place (one undo step).
struct EffectDropDelegate: DropDelegate {
    let target: UUID
    @Binding var dragging: UUID?
    let move: (UUID, UUID) -> Void

    func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: .move) }
    func performDrop(info: DropInfo) -> Bool {
        defer { dragging = nil }
        guard let from = dragging, from != target else { return false }
        move(from, target)
        return true
    }
}

/// One editable effect parameter with keyframe diamond.
struct ParamRow: View {
    @ObservedObject var state: EditorState
    let effect: EffectInstance
    let def: ParamDef

    /// Points and angles have two values: they get their own line under the name (max 3 controls per row).
    private var twoLine: Bool { switch def.kind { case .point, .angle: return true; default: return false } }

    var body: some View {
        let t = state.currentTime
        if twoLine {
            VStack(spacing: 4) {
                HStack(spacing: 6) { diamond; nameLabel.frame(maxWidth: .infinity, alignment: .leading); graphButton }
                HStack(spacing: 6) { control(t: t) }.padding(.leading, 40)
            }
        } else {
            HStack(spacing: 6) { diamond; nameLabel.frame(width: 96, alignment: .leading); control(t: t); graphButton }
        }
    }

    @ViewBuilder private var diamond: some View {
        switch def.kind {
        case .toggle, .choice:
            // Switches and menus key as holds: the value jumps at each key.
            let hk = state.holdState(effect, def.id)
            KeyframeDiamond(filled: hk.filled, animated: hk.animated) {
                state.toggleHoldKeyR4(effect.id, def.id, current: heldValue)
            }
        default:
            let kf = state.effectParamHasKeyframe(effect.id, def.id)
            KeyframeDiamond(filled: kf.filled, animated: kf.animated) { state.toggleEffectKeyframe(effect.id, def.id) }
        }
    }

    private var nameLabel: some View {
        Text(def.name).font(.system(size: 12, weight: .medium)).foregroundStyle(Theme.text).lineLimit(2).minimumScaleFactor(0.8)
    }

    @ViewBuilder private var graphButton: some View {
        if state.effectSegments(GraphEffectTarget(effect: effect.id, key: def.id)).count > 0 {
            // Keyframed: shape its motion in the Graph (bounce, ease, elastic…).
            Button { state.graphEffect = GraphEffectTarget(effect: effect.id, key: def.id); state.panel = .graph } label: {
                Image(systemName: "point.topleft.down.to.point.bottomright.curvepath").font(.system(size: 13, weight: .semibold))
                    .frame(width: 44, height: 44).foregroundStyle(Theme.accentGlow).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Graph for \(def.name)")
        }
    }

    private var heldValue: Int {
        if case .toggle = def.kind { return effect.bool(def.id) ? 1 : 0 }
        return effect.choice(def.id)
    }

    @ViewBuilder private func control(t: Double) -> some View {
        switch def.kind {
        case .number(let lo, let hi, let step, let unit):
            let isGlow = effect.typeID == "awi.edgeCurrent" && (def.id == "spill" || def.id == "halo")
            let initial = isGlow && effect.value(def.id) == nil ? def.defaultValue.number(at:t) : effect.number(def.id,t)
            ValueScrubber(value: initial, range: lo...hi, step: step, unit: unit,
                          onBegin: { state.beginEdit("Edit \(def.name)") },
                          onChange: { setNumber($0) }, onEnd: { state.endEdit() }, precisionTravel: def.scrubTravel, controlHeight: 44)
                .accessibilityIdentifier("effect-param-\(effect.typeID)-\(def.id)")
        case .angle:
            // AE angle: whole turns + degrees (value = turns x 360 + degrees), both scrubbable and typeable.
            let v = effect.number(def.id, t)
            let turns = (v / 360).rounded(.towardZero), deg = v - turns * 360
            ValueScrubber(value: turns, range: -50...50, step: 1, unit: "x",
                          onBegin: { state.beginEdit("Edit \(def.name)") },
                          onChange: { setNumber($0.rounded() * 360 + deg) }, onEnd: { state.endEdit() })
                .frame(width: 64)
                .accessibilityLabel("\(def.name) revolutions")
            ValueScrubber(value: deg, range: -359...359, step: 1, unit: "°",
                          onBegin: { state.beginEdit("Edit \(def.name)") },
                          onChange: { setNumber(turns * 360 + $0) }, onEnd: { state.endEdit() })
                .accessibilityIdentifier("effect-param-\(effect.typeID)-\(def.id)")
        case .point:
            let v = effect.params[def.id]?.point(at: t) ?? def.defaultValue.point(at: t)
            let native = ReferenceFragmentControls.pointParameter(effect.typeID, def.id)
            let scale = native == nil ? 100.0 : 1.0
            let low = native?.pointMinimum ?? Vec2(native == nil ? -1 : -10000, native == nil ? -1 : -10000)
            let high = native?.pointMaximum ?? Vec2(native == nil ? 2 : 10000, native == nil ? 2 : 10000)
            let unit = native == nil ? "%" : ""
            ValueScrubber(value: v.x * scale, range: (low.x*scale)...max(low.x*scale+0.001,high.x*scale), step: native == nil ? 0.1 : 0.01, unit: unit,
                          onBegin: { state.beginEdit("Edit \(def.name)") },
                          onChange: { nv in setPointLive(Vec2(nv / scale, effect.params[def.id]?.point(at: state.currentTime).y ?? def.defaultValue.point(at: state.currentTime).y), axis: 0, nv / scale) },
                          onEnd: { state.endEdit() })
                .accessibilityLabel("\(def.name) X")
            ValueScrubber(value: v.y * scale, range: (low.y*scale)...max(low.y*scale+0.001,high.y*scale), step: native == nil ? 0.1 : 0.01, unit: unit,
                          onBegin: { state.beginEdit("Edit \(def.name)") },
                          onChange: { nv in setPointLive(Vec2(effect.params[def.id]?.point(at: state.currentTime).x ?? def.defaultValue.point(at: state.currentTime).x, nv / scale), axis: 1, nv / scale) },
                          onEnd: { state.endEdit() })
                .accessibilityLabel("\(def.name) Y")
        case .color:
            let c = effect.color(def.id, t)
            AWIColorWell("", selection: Binding(get: { Color(c) }, set: { col in
                // A picker drag sets the color many times: one undo step per drag (like Fill), not one per event.
                let value = col.rgba, key = def.id, fallback = def.defaultValue, effectID = effect.id, time = state.currentTime
                state.coalescedEdit("Edit \(def.name)") { l in
                    guard let j = l.effects.firstIndex(where: { $0.id == effectID }) else { return }
                    var pv = l.effects[j].params[key] ?? fallback
                    if case .color(var a) = pv { a.set(value, at: time); pv = .color(a) }
                    l.effects[j].params[key] = pv
                }
            }), supportsOpacity: false).labelsHidden()
            Spacer()
        case .toggle:
            Toggle("", isOn: Binding(get: { effect.bool(def.id) }, set: { b in
                state.setHeldParamR4(effect.id, def.id, value: b ? 1 : 0, asParam: .toggle(b), label: "Edit \(def.name)")
            })).labelsHidden().tint(Theme.accent)
            Spacer()
        case .choice(let options):
            Menu {
                ForEach(options.indices, id: \.self) { i in
                    Button(options[i]) {
                        state.setHeldParamR4(effect.id, def.id, value: i, asParam: .choice(i), label: "Edit \(def.name)")
                    }
                }
            } label: {
                HStack {
                    Text(options[safe: effect.choice(def.id)] ?? "—").font(.system(size: 12, weight: .semibold)).lineLimit(1)
                    Image(systemName: "chevron.up.chevron.down").font(.system(size: 10))
                }
                .foregroundStyle(Theme.accentGlow)
                .padding(.horizontal, 10).frame(minHeight: 44)
                .background(RoundedRectangle(cornerRadius: 8).fill(Theme.surface))
            }
            Spacer()
        }
    }

    private func setNumber(_ v: Double) {
        state.setEffectParam(effect.id, def.id) { pv, time in
            if case .number(var a) = pv { a.set(v, at: time); pv = .number(a) }
        }
    }

    /// Point edit inside a scrub: the other axis is read from the live copy so the two never fight.
    private func setPointLive(_ v: Vec2, axis: Int, _ n: Double) {
        state.setEffectParam(effect.id, def.id) { pv, time in
            if case .point(var a) = pv {
                var cur = a.value(at: time)
                if axis == 0 { cur.x = n } else { cur.y = n }
                a.set(cur, at: time); pv = .point(a)
            }
        }
    }

    private func setPoint(_ v: Vec2) {
        state.beginEdit("Edit \(def.name)")
        state.setEffectParam(effect.id, def.id) { pv, time in
            if case .point(var a) = pv { a.set(v, at: time); pv = .point(a) }
        }
        state.endEdit()
    }
}

extension Array {
    subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}

// MARK: - Effect browser

struct EffectBrowser: View {
    let vectorPaths: Bool
    var previewContext: EffectAuditionContext? = nil
    let pick: (EffectDefinition) -> Void
    @State private var audition: EffectDefinition?
    @State private var query = ""
    @State private var tab: Tab = .all
    @AppStorage("awi.favEffects") private var favRaw = ""
    @AppStorage("awi.recentEffects") private var recentRaw = ""
    @Environment(\.dismiss) private var dismiss

    enum Tab: Hashable { case all, additions, favorites, recent, section(EffectSection) }

    private var favorites: [String] { favRaw.split(separator: ",").map(String.init) }
    private var recents: [String] { recentRaw.split(separator: ",").map(String.init) }

    private var filtered: [EffectDefinition] {
        let base: [EffectDefinition]
        switch tab {
        case .all: base = EffectsPresentation.browseable
        case .additions: base = EffectsPresentation.additions
        case .favorites: base = favorites.compactMap { EffectRegistry.definition($0) }.filter(EffectsPresentation.canBrowse)
        case .recent: base = recents.compactMap { EffectRegistry.definition($0) }.filter(EffectsPresentation.canBrowse)
        case .section(let sec): base = EffectsPresentation.browseable.filter { EffectSection.of($0) == sec }
        }
        return EffectsPresentation.search(query, in: base)
    }

    var body: some View {
        NavigationStack {
            let filtered = self.filtered
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            chip("All", .all)
                            chip("New \(EffectsPresentation.additions.count)", .additions)
                            chip("★ Favorites", .favorites)
                            chip("Recent", .recent)
                            ForEach(EffectSection.allCases) { sec in
                                if let n = EffectSection.counts[sec], n > 0 { chip("\(sec.rawValue) \(n)", .section(sec)) }
                            }
                        }
                    }
                    if tab == .all && query.isEmpty {
                        featuredRow("Quick picks", EffectsPresentation.quickPicks)
                        let rec = recents.compactMap { EffectRegistry.definition($0) }.filter(EffectsPresentation.canBrowse)
                        if !rec.isEmpty { featuredRow("Recent", Array(rec.prefix(12))) }
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 8) {
                            ForEach(EffectSection.allCases) { sec in
                                if let n = EffectSection.counts[sec], n > 0 {
                                    Button { tab = .section(sec) } label: {
                                        VStack(spacing: 5) {
                                            Image(systemName: sec.symbol).font(.system(size: 20, weight: .semibold)).foregroundStyle(Theme.accentGlow)
                                            Text(sec.rawValue).font(.system(size: 11, weight: .bold)).foregroundStyle(Theme.text).lineLimit(1).minimumScaleFactor(0.7)
                                            Text("\(n)").font(.system(size: 10, design: .monospaced)).foregroundStyle(Theme.textDim)
                                        }
                                        .frame(maxWidth: .infinity, minHeight: 74)
                                        .glass(radius: 10)
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityLabel(sec.rawValue)
                                }
                            }
                        }
                    }
                    HStack(spacing: 6) {
                        Text(filtered.count == 1 ? "1 effect" : "\(filtered.count) effects")
                        Spacer()
                        Label("Layer input", systemImage: "link")
                        Text("· Hold for options")
                    }.font(.caption).foregroundStyle(Theme.textDim)
                    if filtered.isEmpty {
                        Text(tab == .favorites ? "No favorites yet — hold any effect and tap Favorite." : "Nothing here yet.")
                            .font(.footnote).foregroundStyle(Theme.textDim).padding(.top, 20)
                    }
                    LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 14) {
                        ForEach(filtered) { d in
                            tile(d)
                        }
                    }
                }
                .padding(16)
            }
            .background(Theme.shell)
            .searchable(text: $query, prompt: "Search \(EffectsPresentation.browseable.count) effects")
            .navigationTitle("Add Effect")
            .toolbarBackground(Theme.background, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } } }
            .navigationDestination(isPresented: Binding(get: { audition != nil }, set: { if !$0 { audition = nil } })) {
                if let audition, let previewContext {
                    EffectAuditionPanel(context: previewContext, definition: audition) { instance in
                        remember(audition.id)
                        previewContext.applyPreview(audition, instance)
                    }
                }
            }
        }
    }

    private func tile(_ d: EffectDefinition) -> some View {
        Button { remember(d.id); pick(d) } label: {
            EffectTile(def: d)
                .overlay(alignment: .topTrailing) {
                    if favorites.contains(d.id) {
                        Image(systemName: "star.fill").font(.system(size: 10)).foregroundStyle(Theme.warning).padding(5)
                    }
                }
        }
        .buttonStyle(.plain)
        .disabled(d.id == "awi23.drawProgress" && !vectorPaths)
        .contextMenu {
            if previewContext != nil {
                Button { audition = d } label: { Label("Preview on Layer", systemImage: "eye") }
                    .disabled(d.id == "awi23.drawProgress" && !vectorPaths)
            }
            Button { toggleFavorite(d.id) } label: {
                Label(favorites.contains(d.id) ? "Unfavorite" : "Favorite", systemImage: favorites.contains(d.id) ? "star.slash" : "star")
            }
            Text(d.summary)
        }
    }

    private func featuredRow(_ title: String, _ defs: [EffectDefinition]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title.uppercased()).font(.system(size: 11, weight: .bold)).foregroundStyle(Theme.textDim)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 10) {
                    ForEach(defs) { d in
                        tile(d).frame(width: 92)
                    }
                }
            }
        }
    }

    private func toggleFavorite(_ id: String) {
        var f = favorites
        if let i = f.firstIndex(of: id) { f.remove(at: i) } else { f.insert(id, at: 0) }
        favRaw = f.joined(separator: ",")
    }

    private func remember(_ id: String) {
        var r = recents.filter { $0 != id }
        r.insert(id, at: 0)
        recentRaw = r.prefix(24).joined(separator: ",")
    }

    private func chip(_ title: String, _ t: Tab) -> some View {
        Button { tab = t } label: {
            Text(title).font(.system(size: 13, weight: .semibold))
                .padding(.horizontal, 12).padding(.vertical, 7)
                .background(Capsule().fill(tab == t ? Theme.accent : Theme.raised))
                .foregroundStyle(tab == t ? .white : Theme.text)
                .frame(minHeight: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

struct EffectAuditionContext {
    let project: Project
    let layerID: UUID
    let time: Double
    let store: ProjectStore
    let root: UUID
    let applyPreview: (EffectDefinition, EffectInstance) -> Void
}

/// A short, frame-aligned window within the selected layer. At the tail of a
/// shot the window backs up, keeping the exclusive out point out of the loop.
struct EffectAuditionRange {
    let fps: Double
    let start: Int
    let count: Int
    init?(startTime:Double, endTime:Double, playhead:Double, fps:Double) {
        guard fps.isFinite, fps >= 1, fps <= 1000, startTime.isFinite, endTime.isFinite, playhead.isFinite,
              let first = Int(exactly:(max(0,startTime)*fps-1e-7).rounded(.up)),
              let end = Int(exactly:(endTime*fps-1e-7).rounded(.up)), end > first,
              let requested = Int(exactly:(playhead*fps).rounded()) else { return nil }
        self.fps = fps
        count = min(end-first,Int((fps*2).rounded()))
        start = max(first,min(end-count,requested))
    }
    func time(_ offset:Double) -> Double {
        let local = max(0,offset).truncatingRemainder(dividingBy:Double(count)/fps)
        return Double(start+min(count-1,Int((local*fps+1e-7).rounded(.down))))/fps
    }
}

private struct EffectAuditionPanel: View {
    let context: EffectAuditionContext
    let definition: EffectDefinition
    let apply: (EffectInstance) -> Void
    @State private var mode = 2
    @State private var divider: CGFloat = 0.5
    @State private var draft: EffectInstance
    @State private var picked = ""
    @State private var rendered: EffectInstance?
    @State private var frames: (before: CGImage, after: CGImage)?
    @State private var queue = ScopeRenderQueueOf<(CGImage?, CGImage?)>()
    @Environment(\.scenePhase) private var scenePhase
    @State private var loopStart: Double?
    @State private var shownTime: Double?
    @State private var baselineTime: Double?
    private var window: EffectAuditionRange? {
        guard let l = context.project.layers.first(where: { $0.id == context.layerID }) else { return nil }
        return EffectAuditionRange(startTime:l.inPoint,endTime:min(context.project.duration,l.outPoint),
                                   playhead:context.time,fps:context.project.fps)
    }
    @State private var unavailable = false

    init(context: EffectAuditionContext, definition: EffectDefinition, apply: @escaping (EffectInstance) -> Void) {
        self.context = context
        self.definition = definition
        self.apply = apply
        _draft = State(initialValue: definition.makeInstance())
    }

    private var controls: [ParamDef] {
        definition.params.filter { param in
            if definition.id == "awi.ignition", param.id == "protectSource" { return draft.choice("fuel") == 0 }
            if definition.id == "awi.edgeCurrent", (param.id == "spill" || param.id == "halo") { return draft.bool("filament") }
            if definition.id == "awi.impactGlass", !EffectRegistry.glassControlVisible(param.id, in: draft) { return false }
            guard ReferenceFragmentControls.isVisible(param.id,effect:draft,time:context.time) else { return false }
            switch param.kind {
            case .number(let min, let max, _, _): return min < max
            case .angle, .toggle, .color: return true
            case .choice(let names): return !names.isEmpty
            case .point:
                return (definition.id == "awi.impactGlass" && param.id == "origin") ||
                    (param.id == "center" && ["awi.volumetricBacklight","awi.edgeCurrent","awi.projectedLight"].contains(definition.id))
            }
        }
    }

    private func compare(_ before: CGImage, _ after: CGImage) -> some View {
        Image(decorative: mode == 0 ? before : after, scale: 1)
            .resizable().scaledToFit()
            .overlay {
                if mode == 1 {
                    GeometryReader { geo in
                        let width = geo.size.width
                        let x = width * divider
                        ZStack(alignment: .leading) {
                            Image(decorative: before, scale: 1)
                                .resizable()
                                .frame(width: width, height: geo.size.height)
                                .mask(alignment: .leading) { Rectangle().frame(width: x) }
                            Rectangle().fill(.white).frame(width: 1).offset(x: x)
                            Image(systemName: "arrow.left.and.right")
                                .font(.caption.bold()).foregroundStyle(.white)
                                .frame(width: 28,height: 28).background(.black.opacity(0.72),in: Circle())
                                .offset(x: x-14)
                        }
                        .contentShape(Rectangle())
                        .gesture(DragGesture(minimumDistance: 0).onChanged { value in
                            divider = max(0,min(1,value.location.x/max(1,width)))
                        })
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("Comparison divider")
                        .accessibilityValue("\(Int(divider*100)) percent original")
                        .accessibilityAdjustableAction { direction in
                            divider = max(0,min(1,divider + (direction == .increment ? 0.05 : -0.05)))
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: 360)
            .background(Theme.stage, in: RoundedRectangle(cornerRadius: 10))
    }

    private func edit(_ param: ParamDef, _ value: ParamValue) {
        draft.params[param.id] = value
        if mode == 0 { mode = 2 }
    }

    @ViewBuilder private func control(_ param: ParamDef) -> some View {
        switch param.kind {
        case .number(let low, let high, let step, let unit):
            ValueScrubber(value: draft.number(param.id,0), range: low...high, step: step, unit: unit,
                          onChange: { edit(param,.number(Animated($0))) }, precisionTravel: param.scrubTravel, controlHeight: 42)
        case .angle:
            ValueScrubber(value: draft.number(param.id,0), range: -360...360, step: 0.1, unit: "°",
                          onChange: { edit(param,.number(Animated($0))) }, allowBeyond: true, controlHeight: 42)
        case .toggle:
            Toggle(param.name,isOn: Binding(get: { draft.bool(param.id) }, set: { edit(param,.toggle($0)) }))
        case .point:
            let point = draft.point(param.id,0)
            HStack {
                Text("X")
                ValueScrubber(value: point.x*100,range: 0...100,step: 0.1,unit:"%",
                              onChange: { edit(param,.point(Animated(Vec2($0/100,point.y)))) },controlHeight:42)
                Text("Y")
                ValueScrubber(value: point.y*100,range: 0...100,step: 0.1,unit:"%",
                              onChange: { edit(param,.point(Animated(Vec2(point.x,$0/100)))) },controlHeight:42)
            }
        case .color:
            AWIColorWell(param.name, selection: Binding(get: { Color(draft.color(param.id,0)) },
                set: { edit(param,.color(Animated($0.rgba))) }),supportsOpacity:false)
        case .choice(let names):
            Picker(param.name,selection:Binding(get:{ draft.choice(param.id) },set:{ edit(param,.choice($0)) })) {
                ForEach(names.indices,id: \.self) { i in Text(names[i]).tag(i) }
            }.pickerStyle(.menu).frame(minHeight:44)
        }
    }

    private var transport: some View {
        HStack(spacing:6) {
            Button {
                if loopStart == nil {
                    loopStart = ProcessInfo.processInfo.systemUptime
                } else { loopStart = nil }
                render()
            } label: {
                Image(systemName:loopStart == nil ? "play.fill" : "pause.fill")
                    .frame(width:44,height:44).contentShape(Rectangle())
            }
            .disabled((window?.count ?? 0)<2)
            .accessibilityLabel(loopStart == nil ? "Loop preview" : "Pause preview")
            TSSegmented(options: [(0,"Before"),(1,"Split"),(2,"After")], selection: mode) { mode = $0 }
            Button {
                loopStart = nil
                shownTime = nil
                render()
            } label: {
                Image(systemName:"scope").frame(width:44,height:44).contentShape(Rectangle())
            }
            .accessibilityLabel("Return to editor playhead")
        }
    }

    var body: some View {
        VStack(spacing: 10) {
            if let frames {
                compare(frames.before,frames.after)
                transport
            } else if !unavailable {
                ProgressView("Rendering preview").frame(maxHeight: .infinity)
            }
            if unavailable {
                Button("Retry Preview") { render() }
                    .frame(minHeight: 44)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    if let selected = controls.first(where: { $0.id == picked }) ?? controls.first {
                        HStack {
                            Menu {
                                ForEach(controls) { c in
                                    Button { picked = c.id } label: {
                                        if c.id == selected.id { Label(c.name,systemImage:"checkmark") }
                                        else { Text(c.name) }
                                    }
                                }
                            } label: {
                                HStack { Text(selected.name); Image(systemName:"chevron.down") }
                                    .font(.subheadline.weight(.semibold)).frame(minHeight:44)
                            }
                            Spacer()
                            if rendered != draft && !unavailable { ProgressView().controlSize(.small) }
                            Button("Reset") { edit(selected,selected.defaultValue) }.frame(minHeight:44)
                        }
                        control(selected).id(selected.id)
                    }
                    Text(definition.summary).font(.footnote).foregroundStyle(Theme.textDim)
                }
            }
            .frame(maxHeight: 164)
            Button("Apply Effect") { apply(draft) }.buttonStyle(PrimaryButtonStyle())
                .disabled(rendered != draft || unavailable)
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.shell)
        .navigationTitle(definition.name)
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { render() }
        .onChange(of: draft) { _, _ in render() }
        .onChange(of:mode) { _,_ in render() }
        .onChange(of:scenePhase) { _, phase in
            if phase != .active { loopStart = nil; queue.invalidate() }
            else { render() }
        }
        .onDisappear { loopStart = nil; queue.invalidate() }
    }

    private func render() {
        let source = context, effect = draft
        let stamp = ProcessInfo.processInfo.systemUptime
        let playback = loopStart
        let sample = playback.flatMap { origin in window?.time(stamp-origin) } ?? shownTime ?? source.time
        let running = playback != nil
        let needsOriginal = !running || mode != 2
        let baseline = (!running && baselineTime == sample) ? frames?.before : nil
        let resolution:Double = running ? 360 : 540
        let token = UUID().uuidString
        unavailable = false
        queue.submit(token:token) {
            guard let renderer = Renderer.shared,
                  let index = source.project.layers.firstIndex(where: { $0.id == source.layerID }) else { return (nil,nil) }
            var after = source.project
            after.layers[index].effects.append(effect)
            let media: (String) -> URL = { source.store.mediaURL($0, projectID: source.root) }
            let modified = renderer.renderInspectorImage(project:after,time:sample,maxDimension:resolution,mediaURL:media)?.cgImage
            if !needsOriginal { return (modified,modified) }
            let original = baseline ?? renderer.renderInspectorImage(project:source.project,time:sample,
                                                                    maxDimension:resolution,mediaURL:media)?.cgImage
            return (original,modified)
        } apply: { result in
            guard let before = result.0, let after = result.1 else {
                loopStart = nil
                unavailable = true
                return
            }
            frames = (before,after)
            baselineTime = running ? nil : sample
            rendered = effect
            shownTime = sample
            guard running else { return }
            // Schedule only once the previous render has returned. A slow comp
            // samples the clock at the next frame instead of queuing old work.
            let interval = 1.0/min(60,max(1,source.project.fps))
            let wait = max(0,interval-(ProcessInfo.processInfo.systemUptime-stamp))
            DispatchQueue.main.asyncAfter(deadline:.now()+wait) {
                guard queue.latestToken == token, loopStart == playback, scenePhase == .active else { return }
                render()
            }
        }
    }
}

struct EffectTile: View {
    let def: EffectDefinition
    @State private var image: UIImage?
    /// Looping preview frames: the tile plays the effect (shakes shake, glitches glitch).
    @State private var frames: [UIImage] = []
    @State private var frameIndex = 0
    @State private var request: UUID?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 6) {
            ZStack {
                RoundedRectangle(cornerRadius: 12).fill(Theme.raised)
                if !frames.isEmpty {
                    Image(uiImage: frames[frameIndex % frames.count]).resizable().scaledToFill()
                } else if let image {
                    Image(uiImage: image).resizable().scaledToFill()
                } else if def.isTransformEffect {
                    Image(systemName: def.category.symbol).font(.system(size: 28)).foregroundStyle(Theme.accentGlow)
                } else {
                    ProgressView().tint(Theme.accent)
                }
            }
            .aspectRatio(1, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .overlay(alignment: .topLeading) {
                if EffectRegistry.layerRefIDs.contains(def.id) {
                    Image(systemName: "link")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.white).padding(5)
                        .background(.black.opacity(0.72), in: Circle())
                        .padding(4)
                        .accessibilityLabel("Link " + EffectPlates.referenceTitle(def.id))
                }
            }
            Text(def.name).font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.text)
                .lineLimit(2).multilineTextAlignment(.center).frame(height: 28)
        }
        .task(id: frames.count) {
            guard frames.count > 1 else { return }
            while !Task.isCancelled {
                do { try await Task.sleep(nanoseconds: 83_333_333) } catch { return }
                frameIndex = (frameIndex + 1) % max(1,frames.count)
            }
        }
        .onAppear {
            let previews = EffectThumbnails.shared
            if let request { previews.cancel(request) }
            frames = []
            frameIndex = 0
            let token = previews.begin()
            request = token
            previews.thumbnail(for: def, token: token) { image = $0 }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                guard request == token, frames.isEmpty, !isUITesting, !reduceMotion else { return }
                previews.frames(for: def, token: token) { frames = $0 }
            }
        }
        .onDisappear {
            if let request { EffectThumbnails.shared.cancel(request) }
            request = nil
            frames = []
            frameIndex = 0
            image = nil
        }
    }
}

/// Settings sheet for app-wide options (preview image).
struct SettingsSheet: View {
    private enum Tab: String, CaseIterable {
        case projects = "Projects", appearance = "Appearance", connections = "Connections"
    }

    @State private var tab: Tab = .projects
    @State private var item: PhotosPickerItem?
    @State private var preview: UIImage?
    @State private var previewError = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                TSSegmented(options: Tab.allCases.map { ($0, $0.rawValue) },
                            selection: tab, label: "Settings") { tab = $0 }
                    .padding(.horizontal, 16)
                    .padding(.bottom, 4)
                List {
                    switch tab {
                    case .projects:
                        ProjectSettingsSections()
                    case .appearance:
                        appearanceSettings
                    case .connections:
                        AILinkRelaySettings()
                        AILinkSettings()
                    }
                }
                .id(tab)
                .scrollContentBackground(.hidden)
            }
            .background(Theme.shell)
            .navigationTitle("Settings")
            .toolbarBackground(Theme.background, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .onAppear(perform: load)
        .task(id: item) {
            guard let selected = item else { return }
            do {
                guard let data = try await selected.loadTransferable(type: Data.self) else { throw CocoaError(.fileReadCorruptFile) }
                try Task.checkCancellation()
                let bytes = await Task.detached(priority: .userInitiated) {
                    autoreleasepool { PreviewImage.squareJPEG(data) }
                }.value
                guard selected == item, !Task.isCancelled else { return }
                guard let bytes else { throw CocoaError(.fileReadCorruptFile) }
                try PreviewImage.saveSquare(bytes)
                load()
                item = nil
            } catch {
                guard selected == item, !Task.isCancelled else { return }
                item = nil
                previewError = true
            }
        }
        .alert("Couldn’t save this preview", isPresented: $previewError) {
            Button("OK") {}
        } message: { Text("Your previous preview is unchanged. Try a different photo or check available storage.") }
    }

    private var appearanceSettings: some View {
        Group {
            Section {
                HStack(spacing: 14) {
                    Image(uiImage: preview ?? UIImage()).resizable().scaledToFill()
                        .frame(width: 72, height: 72).clipShape(RoundedRectangle(cornerRadius: 10))
                        .background(RoundedRectangle(cornerRadius: 10).fill(Theme.raised))
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            PhotosPicker("Choose Image", selection: $item, matching: .images)
                            if item != nil { ProgressView().controlSize(.small) }
                        }
                        Button("Use Built-in Test Image", role: .destructive) {
                            item = nil
                            PreviewImage.resetToBuiltin()
                            load()
                        }
                    }
                }
            } header: { Text("Effect preview image") } footer: {
                Text("Photo-based previews use a centered square crop. Tools that need a title, a matte or two shots can have their own preview.")
            }
            Section("About") {
                LabeledContent("Version", value: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?")
                LabeledContent("Effects", value: "\(EffectRegistry.all.count)")
            }
        }
    }

    private func load() { preview = UIImage(contentsOfFile: PreviewImage.url().path) }
}
