import Foundation
import Vision
import CoreImage
import Metal
import MetalKit
import AVFoundation

/// AI background cutout modes (all on-device, Apple Vision).
enum CutoutMode: String, Codable, CaseIterable, Identifiable {
    case realistic   // people (VNGeneratePersonSegmentationRequest)
    case object      // any salient subject (VNGenerateForegroundInstanceMaskRequest)
    case drawn       // anime / manga / illustrations: subject lift tuned for flat art
    var id: String { rawValue }
    var title: String {
        switch self {
        case .realistic: return "Realistic (People)"
        case .object: return "Object / Figure"
        case .drawn: return "Anime / Drawn"
        }
    }
}

struct CutoutGuide: Codable, Equatable {
    enum Target: String, Codable { case whole, margin, inside }
    var box: CGRect
    var marks: [BoxedSubject.Mark] = []
    /// Missing in older projects, which always included a 20% margin.
    var target: Target? = nil
    /// Stored with a confirmed matte. Older guides use Vision by default.
    var partSelection: Bool? = nil

    func reframed(to replacement: CGRect) -> Self {
        var result = self
        result.box = replacement
        result.marks = marks.filter { replacement.contains(CGPoint(x: $0.x, y: $0.y)) }
        return result
    }
}

/// One refine-brush stroke on a cutout (AE Roto Brush style): points in source UV (0-1, top-left), radius in UV
/// units of the longer side. A stroke with `time` fixes that moment of a video (plus/minus `span` s); nil = every frame.
struct CutoutStroke: Codable, Equatable, Hashable {
    var points: [Vec2]
    var radius: Double
    var subtract: Bool
    var time: Double?
    var span: Double = 0.5
    /// Smart: the stroke grows to the edges of what it was painted on (eye, arm, sword) instead of a plain brush.
    var smart: Bool? = nil
    /// Existing saved strokes retain their historical flood extent. New strokes
    /// grow only in a band that follows the brush, even on large flat regions.
    var localReach: Bool? = nil
}

enum CutoutEdgeMode: String, Codable, Hashable {
    case original, soft, ink
}

struct CutoutSettings: Codable, Equatable {
    var draft: CutoutDraft? = nil
    private enum CodingKeys: String, CodingKey {
        case mode, refineIllustrationEdges, preserveSoftEdges, choke, feather, invert, stabilityStore, edgeContrastStore
        case strokesStore, pick, bakeID, bakeOverrides, manualOnly, bakeRate, bakeRevision, manualFramesStore, guides, review
    }
    var mode: CutoutMode = .realistic
    var refineIllustrationEdges: Bool? = nil
    private(set) var preserveSoftEdges: Bool? = nil
    var edgeMode: CutoutEdgeMode {
        get {
            if preserveSoftEdges == true { return .soft }
            return refineIllustrationEdges == true ? .ink : .original
        }
        set {
            preserveSoftEdges = newValue == .soft ? true : nil
            refineIllustrationEdges = newValue == .ink ? true : nil
        }
    }
    /// Grows (+) or shrinks (−) the matte edge, px.
    var choke = 0.0
    /// Softens the matte edge, px.
    var feather = 1.0
    var invert = false
    /// Video: blends each matte with its neighbouring frames so edges don't flicker (0-100).
    var stabilityStore: Double? = nil
    var stability: Double { get { stabilityStore ?? 50 } set { stabilityStore = newValue } }
    /// Sharpens (+) a soft matte edge into a clean cut; 0 keeps the AI's natural softness (hair).
    var edgeContrastStore: Double? = nil
    var edgeContrast: Double { get { edgeContrastStore ?? 0 } set { edgeContrastStore = newValue } }
    /// Refine-brush strokes (add / remove), applied on top of the AI matte.
    var strokesStore: [CutoutStroke]? = nil
    var strokes: [CutoutStroke] { get { strokesStore ?? [] } set { strokesStore = newValue.isEmpty ? nil : newValue } }
    /// Tap-picked subject (source UV): only the subject under this point is kept (Object / Drawn modes).
    var pick: Vec2? = nil
    /// Cutout Studio: this layer's per-frame mattes, the rate they're stored at, and which frames were fixed by hand.
    var bakeID: String? = nil
    /// Immutable per-action matte namespaces. Empty value means use live auto for that frame.
    /// Nil preserves the original single bake namespace used by older projects.
    var bakeOverrides: [String: String]? = nil
    /// Editable per-frame prompts. Rendering always reads the saved pixels.
    var guides: [String: CutoutGuide]? = nil
    /// Editor-only metadata. The compositor always uses the same saved matte.
    var review: CutoutReview? = nil
    mutating func setReview(_ issue: CutoutReview.Issue?, at frame: Int) {
        if issue != nil, review == nil { review = CutoutReview() }
        review?.frames[frame] = issue
        if review?.frames.isEmpty == true { review = nil }
    }
    var manualOnly: Bool? = nil
    var bakeRate: Double? = nil
    var bakeRevision: Int? = nil
    var manualFramesStore: [Int]? = nil
    var manualFrames: [Int] { get { manualFramesStore ?? [] } set { manualFramesStore = newValue.isEmpty ? nil : newValue } }

    /// A reset is local even when the rest of the clip was painted by hand.
    func usesLiveMask(at frame: Int) -> Bool {
        manualOnly != true || bakeOverrides?[String(frame)] == ""
    }
}

extension VideoSources {
    /// CPU frame for analysis (Vision), at `time` seconds of the source.
    func cgImage(url: URL, time: Double, maxSize: CGFloat = 768) -> CGImage? {
        let asset = AVURLAsset(url: url)
        let g = AVAssetImageGenerator(asset: asset)
        g.appliesPreferredTrackTransform = true
        g.requestedTimeToleranceBefore = .zero
        g.requestedTimeToleranceAfter = .zero
        g.maximumSize = CGSize(width: maxSize, height: maxSize)
        return try? g.copyCGImage(at: CMTime(seconds: max(0, time), preferredTimescale: 60000), actualTime: nil)
    }
}

typealias MatteCache<Value> = FrameBudgetCache<String, Value>

/// Generates and caches cutout mattes as r8 textures (keyed by source file + frame + mode).
final class CutoutEngine {
    static let shared = CutoutEngine()
    private let lock = NSLock()
    private let context = CIContext(options: [.cacheIntermediates: false])
    private var cache = MatteCache<MTLTexture>(bytes: 48 << 20, entries: 48)
    private var raw = MatteCache<(w: Int, h: Int, bytes: [UInt8])>(bytes: 32 << 20, entries: 96)
    private var srcCache = MatteCache<[UInt8]>(bytes: 16 << 20, entries: 24)

    private func sourceKey(_ file: String, mediaURL: (String) -> URL) -> String {
        let url = mediaURL(file)
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        return "\(url.path)|\(attributes?[.size] ?? 0)|\(attributes?[.modificationDate] ?? "")"
    }

    private func timing(_ layer: Layer, url: URL) -> MatteTiming? {
        guard case .video = layer.content else { return nil }
        let video = VideoSources.shared
        return MatteTiming(fps: video.fps(url), duration: video.duration(url))
    }

    /// One frame's matte as bytes (computed once, cached).
    private func rawMatte(_ layer: Layer, file: String, frame: Int, timing: MatteTiming?, mode: CutoutMode, pick: Vec2? = nil, mediaURL: (String) -> URL) -> (w: Int, h: Int, bytes: [UInt8])? {
        let edges = layer.cutout?.edgeMode ?? .original
        let key = "\(edges.rawValue)|\(sourceKey(file, mediaURL: mediaURL))|\(frame)|\(mode.rawValue)|\(pick.map { "\($0.x.bitPattern),\($0.y.bitPattern)" } ?? "-")"
        lock.lock()
        if let r = raw.lookup(key) { lock.unlock(); return r }
        lock.unlock()
        let url = mediaURL(file)
        let cg: CGImage?
        switch layer.content {
        case .video: cg = VideoSources.shared.cgImage(url: url, time: timing?.sample(frame) ?? 0)
        case .image: cg = CIImage(contentsOf: url).flatMap { ci in
            let scale = min(1, 1024 / max(ci.extent.width, ci.extent.height))
            return self.context.createCGImage(ci.transformed(by: CGAffineTransform(scaleX: scale, y: scale)),
                                             from: ci.extent.applying(CGAffineTransform(scaleX: scale, y: scale)))
        }
        default: cg = nil
        }
        guard let cg, let pb = Self.mask(cg, mode: mode, pick: pick.map { CGPoint(x: $0.x, y: $0.y) }) else { return nil }
        let w = CVPixelBufferGetWidth(pb), h = CVPixelBufferGetHeight(pb)
        var bytes = [UInt8](repeating: 0, count: w * h)
        context.render(CIImage(cvPixelBuffer: pb), toBitmap: &bytes, rowBytes: w, bounds: CGRect(x: 0, y: 0, width: w, height: h),
                           format: .L8, colorSpace: CGColorSpaceCreateDeviceGray())
        if edges != .original { bytes = IllustrationEdgeModel.refine(bytes, image: cg, width: w, height: h, preserveSoft: edges == .soft) }
        let r = (w: w, h: h, bytes: bytes)
        lock.lock()
        raw.store(r, key: key, cost: bytes.count)
        lock.unlock()
        return r
    }

    func matte(for layer: Layer, sourceTime: Double, mediaURL: (String) -> URL, device: MTLDevice) -> MTLTexture? {
        guard let s = layer.cutout, let file = layer.mediaFile else { return nil }
        if let baked = bakedMatte(s, layer: layer, sourceTime: sourceTime, mediaURL: mediaURL, device: device) { return baked }
        if s.manualOnly == true {
            let index = MatteTiming.index(sourceTime, fps: s.bakeRate ?? 30)
            guard s.usesLiveMask(at: index) else { return nil }
        }
        let clock = timing(layer, url: mediaURL(file))
        let frameKey = clock?.frame(at: sourceTime) ?? 0
        let stab = clock == nil ? 0 : min(100, max(0, s.stability)) / 100
        let frameTime = Double(frameKey) / (clock?.fps ?? 1)
        let active = s.strokes.filter { st in st.time.map { abs($0 - frameTime) <= st.span } ?? true }
        let key = "\(s.edgeMode.rawValue)|\(sourceKey(file, mediaURL: mediaURL))|\(frameKey)|\(s.mode.rawValue)|\(stab)|\(s.pick.map { "\($0.x),\($0.y)" } ?? "-")|\(active.hashValue)"
        lock.lock()
        if let t = cache.lookup(key) { lock.unlock(); return t }
        lock.unlock()
        guard var cur = rawMatte(layer, file: file, frame: frameKey, timing: clock, mode: s.mode, pick: s.pick, mediaURL: mediaURL) else { return nil }
        if let clock, stab > 0.001 {
            let reach = stab > 0.66 ? 3 : (stab > 0.33 ? 2 : 1)
            var filter = MatteStabilizer(cur.bytes)
            for d in 1...reach {
                let weight = stab * (1 - Double(d - 1) / Double(reach + 1)) * 0.7
                for f in [frameKey - d, frameKey + d] where f >= 0 && f <= clock.last {
                    guard let n = rawMatte(layer, file: file, frame: f, timing: clock, mode: s.mode,
                                           pick: s.pick, mediaURL: mediaURL),
                          n.w == cur.w, n.h == cur.h else { continue }
                    filter.add(n.bytes, weight: weight)
                }
            }
            cur.bytes = filter.resolve()
        }
        if !active.isEmpty {
            let src = active.contains(where: { $0.smart == true })
                ? sourcePixels(layer, file: file, frame: frameKey, timing: clock, w: cur.w, h: cur.h, mediaURL: mediaURL) : nil
            Self.applyCorrections(active, source: src, into: &cur.bytes, w: cur.w, h: cur.h)
        }
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r8Unorm, width: cur.w, height: cur.h, mipmapped: false)
        d.usage = [.shaderRead]
        guard let tex = device.makeTexture(descriptor: d) else { return nil }
        tex.replace(region: MTLRegionMake2D(0, 0, cur.w, cur.h), mipmapLevel: 0, withBytes: cur.bytes, bytesPerRow: cur.w)
        lock.lock()
        cache.store(tex, key: key, cost: max(tex.allocatedSize, tex.width * tex.height))
        lock.unlock()
        return tex
    }

    /// A Cutout Studio frame, when this frame has one.
    private func bakedMatte(_ s: CutoutSettings, layer: Layer, sourceTime: Double, mediaURL: (String) -> URL, device: MTLDevice) -> MTLTexture? {
        var frame = 0
        if case .video = layer.content { frame = MatteTiming.index(sourceTime, fps: s.bakeRate ?? 30) }
        if let draft = s.draft, draft.frame == frame {
            return Self.uploadMatte(draft.matte, device: device)
        }
        guard let id = s.bakeID else { return nil }
        let namespace = s.bakeOverrides?[String(frame)] ?? id
        guard !namespace.isEmpty else { return nil }
        let url = mediaURL(CutoutBake.fileName(namespace, frame: frame))
        let key = "baked|\(url.path)|\(s.bakeRevision ?? 0)"
        lock.lock()
        if let t = cache.lookup(key) { lock.unlock(); return t }
        lock.unlock()
        guard let m = CutoutBake.load(url), let tex = Self.uploadMatte(m, device: device) else { return nil }
        lock.lock()
        cache.store(tex, key: key, cost: max(tex.allocatedSize, tex.width * tex.height))
        lock.unlock()
        return tex
    }

    private static func uploadMatte(_ m: MatteFrame, device: MTLDevice) -> MTLTexture? {
        guard m.width > 0, m.height > 0, m.width <= 16384, m.height <= 16384,
              m.bytes.count == m.width * m.height else { return nil }
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r8Unorm, width: m.width, height: m.height, mipmapped: false)
        d.usage = [.shaderRead]
        guard let tex = device.makeTexture(descriptor: d) else { return nil }
        tex.replace(region: MTLRegionMake2D(0, 0, m.width, m.height), mipmapLevel: 0, withBytes: m.bytes, bytesPerRow: m.width)
        return tex
    }

    /// Previous single-frame path (kept for callers that want the raw AI matte only).
    func rawMatteTexture(for layer: Layer, sourceTime: Double, mediaURL: (String) -> URL, device: MTLDevice) -> MTLTexture? {
        guard let s = layer.cutout, let file = layer.mediaFile else { return nil }
        let clock = timing(layer, url: mediaURL(file))
        let frameKey = clock?.frame(at: sourceTime) ?? 0
        let key = "\(sourceKey(file, mediaURL: mediaURL))|\(frameKey)|\(s.mode.rawValue)"
        lock.lock()
        if let t = cache.lookup(key) { lock.unlock(); return t }
        lock.unlock()
        let url = mediaURL(file)
        let cg: CGImage?
        switch layer.content {
        case .video: cg = VideoSources.shared.cgImage(url: url, time: clock?.sample(frameKey) ?? 0)
        case .image: cg = CIImage(contentsOf: url).flatMap { ci in
            let scale = min(1, 1024 / max(ci.extent.width, ci.extent.height))
            return self.context.createCGImage(ci.transformed(by: CGAffineTransform(scaleX: scale, y: scale)),
                                             from: ci.extent.applying(CGAffineTransform(scaleX: scale, y: scale)))
        }
        default: cg = nil
        }
        guard let cg, let buffer = Self.mask(cg, mode: s.mode) else { return nil }
        guard let tex = Self.texture(from: buffer, device: device) else { return nil }
        lock.lock()
        cache.store(tex, key: key, cost: max(tex.allocatedSize, tex.width * tex.height))
        lock.unlock()
        return tex
    }


    /// The frame's pixels at the matte's size (for edge-aware refine strokes).
    private func sourcePixels(_ layer: Layer, file: String, frame: Int, timing: MatteTiming?, w: Int, h: Int, mediaURL: (String) -> URL) -> [UInt8]? {
        let key = "\(sourceKey(file, mediaURL: mediaURL))|\(frame)|\(w)x\(h)"
        lock.lock(); if let c = srcCache.lookup(key) { lock.unlock(); return c }; lock.unlock()
        let url = mediaURL(file)
        let cg: CGImage?
        switch layer.content {
        case .video: cg = VideoSources.shared.cgImage(url: url, time: timing?.sample(frame) ?? 0)
        case .image: cg = CIImage(contentsOf: url).flatMap { self.context.createCGImage($0, from: $0.extent) }
        default: cg = nil
        }
        guard let cg else { return nil }
        var px = [UInt8](repeating: 0, count: w * h * 4)
        px.withUnsafeMutableBytes { buf in
            let ctx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            ctx?.interpolationQuality = .medium
            ctx?.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        }
        lock.lock()
        srcCache.store(px, key: key, cost: px.count)
        lock.unlock()
        return px
    }

    /// Smart refine (Photoshop Quick Select style): from every point of the stroke the selection floods outward
    /// through similar colors and stops at lines / color edges, within reach of the stroke. Remove strokes cut it.
    static func applyCorrections(_ strokes: [CutoutStroke], source: [UInt8]?, into bytes: inout [UInt8], w: Int, h: Int) {
        guard w > 0, h > 0, w <= 16384, h <= 16384, bytes.count == w*h else { return }
        // A late Smart Remove must win over an earlier manual Keep, and vice versa.
        for st in strokes {
            if st.smart == true, let source, source.count == w*h*4 {
                smartPaint([st], source: source, into: &bytes, w: w, h: h)
            } else {
                paint([st], into: &bytes, w: w, h: h)
            }
        }
    }

    static func smartPaint(_ strokes: [CutoutStroke], source px: [UInt8], into bytes: inout [UInt8], w: Int, h: Int) {
        guard w > 0, h > 0, w <= 16384, h <= 16384, bytes.count == w*h, px.count == w*h*4 else { return }
        let side = Double(max(w, h))
        for st in strokes {
            guard st.radius.isFinite, st.radius > 0, st.radius <= 4,
                  st.points.allSatisfy({ abs($0.x) <= 8 && abs($0.y) <= 8 }) else { continue }
            let r = max(1.5, st.radius * side)
            let samples = st.points.map { p in
                (p.x == 1 ? w-1 : Int((p.x * Double(w)).rounded(.down)),
                 p.y == 1 ? h-1 : Int((p.y * Double(h)).rounded(.down)))
            }
            let pts = samples.filter { $0.0 >= 0 && $0.1 >= 0 && $0.0 < w && $0.1 < h }
            guard !pts.isEmpty else {
                paint([st], into: &bytes, w: w, h: h)
                continue
            }
            // Reach: the stroke's box grown by a few brush sizes (so one stroke on an eye fills the eye, not the face).
            let local = st.localReach == true
            let extent = local ? (st.subtract ? 1.35 : 1.75) : 4.0
            let reach = Int((r * extent).rounded(local ? .up : .down))
            let x0 = max(0, (pts.map(\.0).min() ?? 0) - reach), x1 = min(w - 1, (pts.map(\.0).max() ?? 0) + reach)
            let y0 = max(0, (pts.map(\.1).min() ?? 0) - reach), y1 = min(h - 1, (pts.map(\.1).max() ?? 0) + reach)
            // Average color under the stroke = what we're selecting; tolerance relative to it.
            var sr = 0, sg = 0, sb = 0
            for (x, y) in pts { let o = (y * w + x) * 4; sr += Int(px[o]); sg += Int(px[o + 1]); sb += Int(px[o + 2]) }
            let n = pts.count
            let tr = sr / n, tg = sg / n, tb = sb / n
            // Spread of colors under the stroke widens the tolerance (striped / shaded parts).
            var spread = 0
            for (x, y) in pts { let o = (y * w + x) * 4; spread = max(spread, abs(Int(px[o]) - tr) + abs(Int(px[o + 1]) - tg) + abs(Int(px[o + 2]) - tb)) }
            let tol = 60 + min(120, spread)
            // The padded border represents untouched pixels just outside the flood window.
            // A stroke can end at UV 1 or cross the canvas boundary. Its painted
            // footprint still counts even when the last point cannot seed a flood.
            let left = max(0, min(x0, (samples.map(\.0).min() ?? 0) - reach))
            let top = max(0, min(y0, (samples.map(\.1).min() ?? 0) - reach))
            let right = min(w - 1, max(x1, (samples.map(\.0).max() ?? 0) + reach))
            let bottom = min(h - 1, max(y1, (samples.map(\.1).max() ?? 0) + reach))
            let stride = right - left + 3
            var mask = [UInt8](repeating: 0, count: stride * (bottom - top + 3))
            var envelope = [UInt8]()
            if local {
                envelope = [UInt8](repeating: 0, count: mask.count)
                let band = CutoutStroke(points: st.points, radius: r * extent / side, subtract: false)
                paintWindow([band], into: &envelope, w: w, h: h, left: left - 1, top: top - 1, stride: stride)
            }
            var stack = [Int]()
            func enqueue(_ x: Int, _ y: Int) {
                guard x >= x0, x <= x1, y >= y0, y <= y1 else { return }
                let local = (y - top + 1) * stride + x - left + 1
                guard mask[local] == 0, envelope.isEmpty || envelope[local] > 0 else { return }
                mask[local] = 1
                let i = y * w + x, o = i * 4
                let d = abs(Int(px[o]) - tr) + abs(Int(px[o + 1]) - tg) + abs(Int(px[o + 2]) - tb)
                if d <= tol {
                    mask[local] = 255
                    stack.append(i)
                }
            }
            for (x, y) in pts { enqueue(x, y) }
            while let i = stack.popLast() {
                let x = i % w, y = i / w
                enqueue(x + 1, y); enqueue(x - 1, y)
                enqueue(x, y + 1); enqueue(x, y - 1)
            }
            for i in mask.indices where mask[i] == 1 { mask[i] = 0 }
            paintWindow([CutoutStroke(points: st.points, radius: st.radius, subtract: false)],
                        into: &mask, w: w, h: h, left: left - 1, top: top - 1, stride: stride)
            for y in top...bottom { for x in left...right {
                let j = (y - top + 1) * stride + x - left + 1
                var alpha = mask[j]
                if x >= x0 && x <= x1 && y >= y0 && y <= y1 && x > 0 && x < w - 1 && y > 0 && y < h - 1 {
                    let sides = Int(mask[j - 1]) + Int(mask[j + 1]) + Int(mask[j - stride]) + Int(mask[j + stride])
                    alpha = UInt8((Int(alpha) * 4 + sides) / 8)
                }
                if !envelope.isEmpty { alpha = min(alpha, envelope[j]) }
                if alpha == 0 { continue }
                let i = y * w + x
                bytes[i] = st.subtract ? min(bytes[i], 255 - alpha) : max(bytes[i], alpha)
            } }
        }
    }

    /// Refine-brush strokes rasterized onto a matte (soft round brush; add = max, remove = min).
    static func paint(_ strokes: [CutoutStroke], into bytes: inout [UInt8], w: Int, h: Int) {
        paintWindow(strokes, into: &bytes, w: w, h: h, left: 0, top: 0, stride: w)
    }

    private static func paintWindow(_ strokes: [CutoutStroke], into bytes: inout [UInt8],
                                    w: Int, h: Int, left: Int, top: Int, stride: Int) {
        guard stride > 0, h > 0 else { return }
        let right = min(w - 1, left + stride - 1), bottom = min(h - 1, top + bytes.count / stride - 1)
        let side = Double(max(w, h))
        for st in strokes {
            guard st.radius.isFinite, st.radius > 0, st.radius <= 16,
                  st.points.allSatisfy({ abs($0.x) <= 8 && abs($0.y) <= 8 }) else { continue }
            let r = max(1.5, st.radius * side), r2 = r * r
            var pts: [Vec2] = []
            // Fill in between samples so fast strokes stay continuous.
            for (k, p) in st.points.enumerated() {
                let q = Vec2(p.x * Double(w), p.y * Double(h))
                if k > 0, let last = pts.last {
                    let d = hypot(q.x - last.x, q.y - last.y), n = Int(d / max(1, r * 0.3))
                    if n > 0 { for j in 1...n { let t = Double(j) / Double(n + 1); pts.append(Vec2(last.x + (q.x - last.x) * t, last.y + (q.y - last.y) * t)) } }
                }
                pts.append(q)
            }
            for c in pts {
                let x0 = max(0, left, Int(c.x - r)), x1 = min(right, Int(c.x + r))
                let y0 = max(0, top, Int(c.y - r)), y1 = min(bottom, Int(c.y + r))
                guard x1 >= x0, y1 >= y0 else { continue }
                for y in y0...y1 { for x in x0...x1 {
                    let dx = Double(x) + 0.5 - c.x, dy = Double(y) + 0.5 - c.y, dd = dx * dx + dy * dy
                    guard dd <= r2 else { continue }
                    let a = UInt8(255 * min(1, (r - dd.squareRoot()) / max(1.5, r * 0.25)))
                    let i = (y - top) * stride + x - left
                    bytes[i] = st.subtract ? min(bytes[i], 255 - a) : max(bytes[i], a)
                } }
            }
        }
    }

    /// One-channel matte (0-1) for the image, at the image's resolution or the model's.
    /// `pick` (UV, top-left) keeps only the subject under that point (Object / Drawn modes).
    static func mask(_ image: CGImage, mode: CutoutMode, pick: CGPoint? = nil, box: CGRect? = nil,
                     marks: [BoxedSubject.Mark] = [], prior: BoxedSubject.Prior? = nil) -> CVPixelBuffer? {
        guard (marks.isEmpty && prior == nil) || (mode != .realistic && box != nil) else { return nil }
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        switch mode {
        case .realistic:
            let r = VNGeneratePersonSegmentationRequest()
            r.qualityLevel = .accurate
            r.outputPixelFormat = kCVPixelFormatType_OneComponent8
            try? handler.perform([r])
            return r.results?.first?.pixelBuffer
        case .object, .drawn:
            if mode == .drawn,
               let paper = PaperMatte.buffer(image, pick: pick, box: box, marks: marks, prior: prior, inkScan: true) {
                return paper
            }
            let r = VNGenerateForegroundInstanceMaskRequest()
            try? handler.perform([r])
            guard let obs = r.results?.first, !obs.allInstances.isEmpty else {
                return PaperMatte.buffer(image, pick: pick, box: box, marks: marks, prior: prior)
            }
            var instances = obs.allInstances
            if let box {
                // A box can have an empty center, or a different subject at its center.
                // Only ask for the chosen instance so separated limbs keep their alpha.
                guard let id = boxedInstance(obs.instanceMask, box: box, marks: marks, prior: prior), instances.contains(id) else { return nil }
                instances = IndexSet(integer: id)
            } else if let pick {
                // A missed point must never turn into the explicit All Subjects command.
                let labels = obs.instanceMask
                guard (0...1).contains(pick.x), (0...1).contains(pick.y),
                      CVPixelBufferGetPixelFormatType(labels) == kCVPixelFormatType_OneComponent8,
                      CVPixelBufferLockBaseAddress(labels, .readOnly) == kCVReturnSuccess else { return nil }
                defer { CVPixelBufferUnlockBaseAddress(labels, .readOnly) }
                let lw = CVPixelBufferGetWidth(labels), lh = CVPixelBufferGetHeight(labels), row = CVPixelBufferGetBytesPerRow(labels)
                guard lw > 0, lh > 0, row >= lw,
                      let base = CVPixelBufferGetBaseAddress(labels)?.assumingMemoryBound(to: UInt8.self) else { return nil }
                let x = min(lw - 1, Int(pick.x * CGFloat(lw)))
                let y = min(lh - 1, Int(pick.y * CGFloat(lh)))
                let id = Int(base[y * row + x])
                guard id > 0, instances.contains(id) else { return nil }
                instances = IndexSet(integer: id)
            }
            return (try? obs.generateScaledMaskForImage(forInstances: instances, from: handler))
                ?? PaperMatte.buffer(image, pick: pick, box: box, marks: marks, prior: prior)
        }
    }

    private static func boxedInstance(_ labels: CVPixelBuffer, box: CGRect, marks: [BoxedSubject.Mark],
                                      prior: BoxedSubject.Prior?) -> Int? {
        guard CVPixelBufferGetPixelFormatType(labels) == kCVPixelFormatType_OneComponent8,
              box.minX.isFinite, box.minY.isFinite, box.maxX.isFinite, box.maxY.isFinite,
              CVPixelBufferLockBaseAddress(labels, .readOnly) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(labels, .readOnly) }
        let w = CVPixelBufferGetWidth(labels), h = CVPixelBufferGetHeight(labels)
        let stride = CVPixelBufferGetBytesPerRow(labels)
        guard let base = CVPixelBufferGetBaseAddress(labels)?.assumingMemoryBound(to: UInt8.self) else { return nil }
        guard h > 0, stride >= w, stride <= Int.max / h else { return nil }
        let bytes = UnsafeBufferPointer(start: base, count: stride * h)
        let l = Int(floor(max(0, min(1, box.minX)) * CGFloat(w)))
        let t = Int(floor(max(0, min(1, box.minY)) * CGFloat(h)))
        let r = Int(ceil(max(0, min(1, box.maxX)) * CGFloat(w)))
        let b = Int(ceil(max(0, min(1, box.maxY)) * CGFloat(h)))
        return BoxedSubject.select(bytes, width: w, height: h, stride: stride, left: l, top: t, right: r, bottom: b,
                                   marks: marks, prior: prior)
    }

    static func texture(from pb: CVPixelBuffer, device: MTLDevice) -> MTLTexture? {
        let ci = CIImage(cvPixelBuffer: pb)
        let w = CVPixelBufferGetWidth(pb), h = CVPixelBufferGetHeight(pb)
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r8Unorm, width: w, height: h, mipmapped: false)
        d.usage = [.shaderRead, .shaderWrite]
        guard let tex = device.makeTexture(descriptor: d) else { return nil }
        let ctx = CIContext(mtlDevice: device)
        // Masks may come as OneComponent32Float (instance masks) or 8-bit; render to gray8 either way.
        var bytes = [UInt8](repeating: 0, count: w * h)
        ctx.render(ci, toBitmap: &bytes, rowBytes: w, bounds: CGRect(x: 0, y: 0, width: w, height: h), format: .L8,
                   colorSpace: CGColorSpaceCreateDeviceGray())
        tex.replace(region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0, withBytes: bytes, bytesPerRow: w)
        return tex
    }

    func clear() { lock.lock(); cache.removeAll(); raw.removeAll(); srcCache.removeAll(); lock.unlock() }
}

// MARK: - Motion tracking

enum MotionTracker {
    /// Symmetric triangular smoothing avoids the lag of a causal low-pass filter.
    /// Preserve the first anchor so applying a smoothed track never jumps on frame one.
    static func smoothed(_ samples: [(Double, CGPoint)], radius: Int) -> [(Double, CGPoint)] {
        let r = min(15, max(0, radius))
        guard r > 0, samples.count > 2 else { return samples }
        return samples.indices.map { i in
            guard i > 0, i < samples.count - 1 else { return samples[i] }
            let span = min(r, min(i, samples.count - 1 - i))
            var x = 0.0, y = 0.0, total = 0.0
            for j in (i - span)...(i + span) {
                let weight = Double(span + 1 - abs(i - j))
                x += Double(samples[j].1.x) * weight
                y += Double(samples[j].1.y) * weight
                total += weight
            }
            return (samples[i].0, CGPoint(x: x / total, y: y / total))
        }
    }

    /// Tracks a source-image box in a caller-defined clock. sourceTime maps each sample to footage time,
    /// so reversed and remapped clips return composition times without an invalid inverse-speed formula.
    static func track(url: URL, box: CGRect, start: Double, end: Double, fps: Double,
                      sourceTime: (Double) -> Double = { $0 }, progress: (Double) -> Void) -> [(Double, CGPoint)] {
        guard start.isFinite, end.isFinite, fps.isFinite, end >= start else { return [] }
        let clipped = box.intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
        guard !clipped.isNull, clipped.width > 0, clipped.height > 0 else { return [] }
        let seq = VNSequenceRequestHandler()
        var observation = VNDetectedObjectObservation(boundingBox: CGRect(x: clipped.minX, y: 1 - clipped.maxY, width: clipped.width, height: clipped.height))
        var out: [(Double, CGPoint)] = []
        let step = 1 / min(120, max(fps, 1))
        var t = start
        while t <= end + step * 0.01 {
            if Task.isCancelled { return [] }
            let seconds = sourceTime(t)
            guard seconds.isFinite, let cg = VideoSources.shared.cgImage(url: url, time: seconds, maxSize: 640) else { break }
            let req = VNTrackObjectRequest(detectedObjectObservation: observation)
            req.trackingLevel = .accurate
            do { try seq.perform([req], on: cg) } catch { break }
            guard let res = req.results?.first as? VNDetectedObjectObservation, res.confidence > 0.2 else { break }
            observation = res
            let b = res.boundingBox
            out.append((t, CGPoint(x: b.midX, y: 1 - b.midY)))
            progress(min(1, (t - start) / max(end - start, 1e-6)))
            t += step
        }
        return out
    }
}
