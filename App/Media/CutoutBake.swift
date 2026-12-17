import Foundation
import Vision
import CoreImage
import UIKit

/// A frame-accurate matte: one small file per video frame in the project's media folder.
/// Frames made here are final: editing one never touches another, and the live AI is not run for them.
struct MatteFrame: Equatable {
    var width: Int
    var height: Int
    var bytes: [UInt8]

    static func filled(_ w: Int, _ h: Int, _ v: UInt8) -> MatteFrame { MatteFrame(width: w, height: h, bytes: [UInt8](repeating: v, count: w * h)) }

    /// Binary coverage matches the subject threshold used by the edge refiner.
    /// A failed segmentation can return a valid buffer filled with background.
    func containsSubject(inverted: Bool = false) -> Bool {
        inverted ? bytes.contains(where: { $0 < 128 }) : bytes.contains(where: { $0 >= 128 })
    }

    /// Keep = the selection joins the cutout, cut = it leaves.
    mutating func apply(selection: [UInt8], keep: Bool) {
        guard selection.count == bytes.count else { return }
        for i in bytes.indices {
            bytes[i] = keep ? max(bytes[i], selection[i]) : min(bytes[i], 255 - selection[i])
        }
    }

    /// Keep and Cut describe what the artist sees. Invert acts after the
    /// stored matte, so the operation on its bytes is reversed in that mode.
    /// Return nil for a destructive Smart Cut, including during the preview.
    func corrected(_ stroke: CutoutStroke, source: [UInt8]?, inverted: Bool, protectSubject: Bool) -> MatteFrame? {
        var candidate = self
        // The brush has different reach for Keep and Cut. Work in display
        // coverage so both the direction and radius remain identical.
        if inverted { for i in candidate.bytes.indices { candidate.bytes[i] = 255 - candidate.bytes[i] } }
        CutoutEngine.applyCorrections([stroke], source: source, into: &candidate.bytes, w: width, h: height)
        if inverted { for i in candidate.bytes.indices { candidate.bytes[i] = 255 - candidate.bytes[i] } }
        if protectSubject, stroke.subtract, !candidate.containsSubject(inverted: inverted),
           containsSubject(inverted: inverted) { return nil }
        return candidate
    }

    /// Alpha image for showing a matte or selection over the frame.
    func image(color: (UInt8, UInt8, UInt8) = (255, 255, 255)) -> UIImage? {
        var rgba = [UInt8](repeating: 0, count: width * height * 4)
        for i in bytes.indices {
            let a = Int(bytes[i])
            rgba[i * 4] = UInt8(Int(color.0) * a / 255); rgba[i * 4 + 1] = UInt8(Int(color.1) * a / 255)
            rgba[i * 4 + 2] = UInt8(Int(color.2) * a / 255); rgba[i * 4 + 3] = UInt8(a)
        }
        guard let provider = CGDataProvider(data: Data(rgba) as CFData),
              let cg = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                               space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                               provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent) else { return nil }
        return UIImage(cgImage: cg)
    }
}

extension MatteFrame {
    /// Keep the isolation margin for fine detail, but a subject entirely
    /// outside the drawn rectangle cannot seed a track.
    func containsSubject(in box: CGRect) -> Bool {
        guard width > 0, height > 0, height <= bytes.count / width,
              !box.isEmpty, CGRect(x: 0, y: 0, width: 1, height: 1).contains(box) else { return false }
        let left = Int(floor(box.minX * CGFloat(width))), right = Int(ceil(box.maxX * CGFloat(width)))
        let top = Int(floor(box.minY * CGFloat(height))), bottom = Int(ceil(box.maxY * CGFloat(height)))
        for y in top..<bottom {
            for x in left..<right where bytes[y*width+x] >= 128 { return true }
        }
        return false
    }
}

extension CutoutGuide {
    /// The detector has already chosen one instance. Target changes only
    /// its extent, never the instance labels or the saved frame.
    func applyBounds(to matte: inout MatteFrame) -> Bool {
        guard matte.containsSubject(in: box) else { return false }
        switch target ?? .margin {
        case .whole:
            return true
        case .margin:
            CutoutBake.isolate(&matte, box: box.insetBy(dx: -box.width * 0.2, dy: -box.height * 0.2),
                               singleInstance: true)
        case .inside:
            // Keep pixels whose centers are inside the exact drawn box.
            // The high edge is exclusive, including on integer boundaries.
            let w = matte.width, h = matte.height
            let left = Int(ceil(box.minX * CGFloat(w) - 0.5))
            let right = Int(ceil(box.maxX * CGFloat(w) - 0.5))
            let top = Int(ceil(box.minY * CGFloat(h) - 0.5))
            let bottom = Int(ceil(box.maxY * CGFloat(h) - 0.5))
            for y in 0..<h {
                for x in 0..<w where x < left || x >= right || y < top || y >= bottom {
                    matte.bytes[y*w+x] = 0
                }
            }
        }
        return matte.containsSubject(in: box)
    }
}

/// One immutable brush sample travels with the preview project. Queued
/// frames keep their own pixels until encoding finishes, without temp files.
final class CutoutDraft: Equatable {
    let frame: Int
    let matte: MatteFrame

    init(frame: Int, matte: MatteFrame) { self.frame = frame; self.matte = matte }
    static func == (lhs: CutoutDraft, rhs: CutoutDraft) -> Bool { lhs === rhs }
}

enum CutoutBake {
    static func fileName(_ id: String, frame: Int) -> String { "matte-\(id)-\(frame).awimatte" }

    // Validate dimensions before conversion, decompression, or multiplying
    // untrusted project header fields. Allow up to a 4K square paint mask.
    private static func valid(_ w: Int, _ h: Int) -> Bool {
        (1...16384).contains(w) && (1...16384).contains(h) && w * h <= 4096 * 4096
    }

    /// Header (width, height as UInt32) + zlib-compressed bytes. Mattes compress to a few KB.
    static func save(_ m: MatteFrame, to url: URL) throws {
        guard valid(m.width, m.height), m.bytes.count == m.width * m.height else {
            throw CocoaError(.fileWriteUnknown)
        }
        var header = [UInt32(m.width), UInt32(m.height)]
        var data = Data(bytes: &header, count: 8)
        data.append(try (Data(m.bytes) as NSData).compressed(using: .zlib) as Data)
        try data.write(to: url, options: .atomic)
    }

    static func load(_ url: URL) -> MatteFrame? {
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe), data.count > 8, data.count <= 17 * 1024 * 1024 else { return nil }
        let w = data.withUnsafeBytes { Int($0.loadUnaligned(fromByteOffset: 0, as: UInt32.self)) }
        let h = data.withUnsafeBytes { Int($0.loadUnaligned(fromByteOffset: 4, as: UInt32.self)) }
        guard valid(w, h), let raw = try? (data.dropFirst(8) as NSData).decompressed(using: .zlib) as Data, raw.count == w * h else { return nil }
        return MatteFrame(width: w, height: h, bytes: [UInt8](raw))
    }

    /// RGBA pixels of a frame at the matte's size (for edge snapping).
    static func pixels(of cg: CGImage, width w: Int, height h: Int) -> [UInt8] {
        var px = [UInt8](repeating: 0, count: w * h * 4)
        px.withUnsafeMutableBytes { buf in
            let ctx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            ctx?.interpolationQuality = .medium
            ctx?.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        }
        return px
    }

    /// Anime holds frames for 2 or 3 video frames. A held frame reuses its matte, which removes most edge flicker.
    static func isHeldFrame(_ a: [UInt8], _ b: [UInt8]) -> Bool {
        guard a.count == b.count, !a.isEmpty else { return false }
        var sum = 0
        for i in a.indices {
            let delta = abs(Int(a[i]) - Int(b[i]))
            if delta >= 48 { return false }
            sum += delta
        }
        guard Double(sum) / Double(a.count) < 1.2 else { return false }
        // A small movement on a large static background can disappear in
        // the global average. Look for a local change on the 64x64 proxy.
        if a.count == 64 * 64 {
            for row in stride(from: 0, to: 64, by: 4) {
                for col in stride(from: 0, to: 64, by: 4) {
                    var local = 0
                    for y in row..<(row+4) {
                        for x in col..<(col+4) {
                            let i = y*64+x
                            local += abs(Int(a[i])-Int(b[i]))
                        }
                    }
                    if local > 128 { return false }
                }
            }
        }
        return true
    }

    /// A tiny grayscale copy of a frame, for comparing frames.
    static func thumbnail(_ cg: CGImage) -> [UInt8] {
        var px = [UInt8](repeating: 0, count: 64 * 64)
        px.withUnsafeMutableBytes { buf in
            let ctx = CGContext(data: buf.baseAddress, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 64,
                                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
            ctx?.interpolationQuality = .low
            ctx?.draw(cg, in: CGRect(x: 0, y: 0, width: 64, height: 64))
        }
        return px
    }

    /// Removes everything outside `box` (UV, top-left) and every island that doesn't touch the tracked subject.
    /// This is what clears the leftover bits of background.
    static func isolate(_ m: inout MatteFrame, box: CGRect, singleInstance: Bool = false) {
        let w = m.width, h = m.height
        let x0 = max(0, Int(box.minX * CGFloat(w))), x1 = min(w - 1, Int(box.maxX * CGFloat(w)))
        let y0 = max(0, Int(box.minY * CGFloat(h))), y1 = min(h - 1, Int(box.maxY * CGFloat(h)))
        guard x1 >= x0, y1 >= y0 else { return }
        for y in 0..<h { for x in 0..<w where x < x0 || x > x1 || y < y0 || y > y1 { m.bytes[y * w + x] = 0 } }
        // Vision has already separated this person's disconnected hands, hair
        // and soft edges from other objects. Flood fill would discard them.
        if singleInstance { return }
        // The island with the most area inside the box's middle is the subject.
        var label = [Int32](repeating: 0, count: w * h)
        var next: Int32 = 0, best: Int32 = 0, bestScore = -1
        let cx0 = x0 + (x1 - x0) / 4, cx1 = x1 - (x1 - x0) / 4, cy0 = y0 + (y1 - y0) / 4, cy1 = y1 - (y1 - y0) / 4
        for start in m.bytes.indices where m.bytes[start] > 40 && label[start] == 0 {
            next += 1
            var stack = [start], score = 0
            label[start] = next
            while let i = stack.popLast() {
                let x = i % w, y = i / w
                score += x >= cx0 && x <= cx1 && y >= cy0 && y <= cy1 ? 8 : 1
                func visit(_ n: Int) {
                    if m.bytes[n] > 40 && label[n] == 0 { label[n] = next; stack.append(n) }
                }
                if x > 0 { visit(i - 1) }
                if x + 1 < w { visit(i + 1) }
                if y > 0 { visit(i - w) }
                if y + 1 < h { visit(i + w) }
            }
            if score > bestScore { bestScore = score; best = next }
        }
        guard best > 0 else { return }
        for i in m.bytes.indices where label[i] != best { m.bytes[i] = 0 }
    }

    /// Static errors get a temporal median. A moving hair, finger or narrow
    /// gap may occupy a pixel for just one frame. Keep coherent changes on
    /// the current frame instead of voting them out with two stale samples.
    static func median(_ a: MatteFrame, _ b: MatteFrame, _ c: MatteFrame) -> MatteFrame {
        guard a.width == b.width, b.width == c.width, a.height == b.height, b.height == c.height,
              a.bytes.count == b.bytes.count, b.bytes.count == c.bytes.count else { return b }
        let width = b.width, height = b.height
        guard width > 0, height > 0, b.bytes.count / width == height,
              b.bytes.count % width == 0 else { return b }
        var out = b
        for i in out.bytes.indices {
            let x = a.bytes[i], y = b.bytes[i], z = c.bytes[i]
            let value = max(min(x, y), min(max(x, y), z))
            if value == y { continue }
            let difference = Int(y) - Int(value)
            if abs(difference) >= 32 {
                let column = i % width, row = i / width
                let sign = difference > 0 ? 1 : -1
                let threshold = max(16, abs(difference) / 4)
                // On a narrow moving part the trailing edge can support one
                // transition and the leading edge the other. Requiring the
                // exact same neighbours in both can cut the part in half.
                var incoming = 0, outgoing = 0
                neighbors: for v in max(0, row-1)...min(height-1, row+1) {
                    for u in max(0, column-1)...min(width-1, column+1) {
                        let j = v*width+u
                        if j == i { continue }
                        let current = Int(b.bytes[j])
                        if sign*(current-Int(a.bytes[j])) >= threshold { incoming += 1 }
                        if sign*(current-Int(c.bytes[j])) >= threshold { outgoing += 1 }
                        if incoming >= 2 && outgoing >= 2 { break neighbors }
                    }
                }
                if incoming >= 2 && outgoing >= 2 { continue }
            }
            out.bytes[i] = value
        }
        return out
    }

    /// Emit both endpoints once. Never blend across a missing sample or a new pass.
    struct MatteWindow {
        private var previous: (Int, MatteFrame)?
        private var middle: (Int, MatteFrame)?

        mutating func push(_ frame: Int, _ matte: MatteFrame, emit: (Int, MatteFrame) -> Void) {
            if let middle {
                if let previous, abs(middle.0 - previous.0) == 1, middle.0 - previous.0 == frame - middle.0 {
                    emit(middle.0, CutoutBake.median(previous.1, middle.1, matte))
                } else { emit(middle.0, middle.1) }
            }
            previous = middle
            middle = (frame, matte)
        }

        mutating func finish(emit: (Int, MatteFrame) -> Void) {
            if let middle { emit(middle.0, middle.1) }
            middle = nil
            previous = nil
        }
    }

    struct AutoJob {
        var url: URL
        var bakeID: String
        var folder: (String) -> URL
        var box: CGRect
        var startFrame: Int
        var lastFrame: Int
        var rate: Double
        var mode: CutoutMode
        /// Frames edited by hand are never overwritten.
        var locked: Set<Int>
        var edgeMode: CutoutEdgeMode = .original
        var existing: Set<Int> = []
        var didWrite: ((Int, Bool) -> Void)? = nil

        func canWrite(_ frame: Int, tentative: Bool) -> Bool {
            !locked.contains(frame) && !(tentative && existing.contains(frame))
        }
    }

    struct AutoResult {
        let written: Set<Int>
        let review: CutoutReview?
    }

    // Each Vision sequence must see the exact frame the editor drew on.
    // The second pass uses it to establish a track only, never to write twice.
    struct TrackingPass {
        let frames: StrideThrough<Int>
        let seedOnly: Int?
    }

    /// Recovery is anchored to a confirmed detection. A speculative match
    /// cannot extend its own lifetime or become the next subject's identity.
    struct TrackReference {
        let frame: Int
        let matte: MatteFrame

        func prior(at index: Int) -> BoxedSubject.Prior? {
            guard index >= 0, frame >= 0, abs(index-frame) <= 7 else { return nil }
            return .init(width: matte.width, height: matte.height, alpha: matte.bytes)
        }
    }

    static func trackingPasses(start: Int, last: Int) -> [TrackingPass] {
        guard start >= 0, start <= last, last < Int.max else { return [] }
        var passes = [TrackingPass(frames: stride(from: start, through: last, by: 1), seedOnly: nil)]
        if start > 0 {
            passes.append(TrackingPass(frames: stride(from: start, through: 0, by: -1), seedOnly: start))
        }
        return passes
    }

    /// nil means no valid seed. Never turn a failed first selection into a
    /// clip-wide search for anything that eventually crosses the rectangle.
    static func runAuto(_ job: AutoJob, progress: @escaping (Double) -> Void) -> AutoResult? {
        guard job.rate.isFinite, job.rate > 0, job.box.width > 0, job.box.height > 0,
              CGRect(x: 0, y: 0, width: 1, height: 1).contains(job.box) else { return nil }
        var written = Set<Int>(), tentative = Set<Int>()
        var seed: TrackReference?
        let total = Double(job.lastFrame) + 1
        var done = 0.0
        for plan in trackingPasses(start: job.startFrame, last: job.lastFrame) {
            if Task.isCancelled { break }
            let result = pass(job, plan: plan, seed: seed) { done += 1; progress(done / total) }
            guard let valid = result.seed else { return nil }
            seed = valid
            written.formUnion(result.written)
            tentative.formUnion(result.tentative)
        }
        guard seed != nil, !Task.isCancelled else { return nil }
        let review = CutoutReview.completed(last: job.lastFrame, locked: job.locked,
                                           written: written, tentative: tentative)
        return AutoResult(written: written, review: review)
    }

    private static func pass(_ job: AutoJob, plan: TrackingPass, seed: TrackReference?,
                             step: () -> Void) -> (written: Set<Int>, tentative: Set<Int>, seed: TrackReference?) {
        let seq = VNSequenceRequestHandler()
        var start = seed, reference = seed
        var decodedSeed = false, lastWasConfirmed = false
        var box = job.box
        var observation = VNDetectedObjectObservation(boundingBox: CGRect(x: box.minX, y: 1 - box.maxY, width: box.width, height: box.height))
        var lastThumb: [UInt8] = [], lastMatte: MatteFrame?
        var window = MatteWindow()
        let context = CIContext(options: [.cacheIntermediates: false])
        var written = Set<Int>(), tentative = Set<Int>()

        func emit(_ index: Int, _ m: MatteFrame) {
            let uncertain = tentative.contains(index)
            guard !Task.isCancelled, job.canWrite(index, tentative: uncertain), m.containsSubject() else { return }
            if (try? save(m, to: job.folder(fileName(job.bakeID, frame: index)))) != nil {
                written.insert(index)
                job.didWrite?(index, uncertain)
            }
        }

        func process(_ f: Int, seedOnly: Bool) {
            guard let cg = VideoSources.shared.cgImage(url: job.url, time: (Double(f) + 0.5) / job.rate, maxSize: 768) else {
                lastThumb = []
                lastMatte = nil
                return
            }
            if f == job.startFrame { decodedSeed = true }
            let thumb = seedOnly ? [] : thumbnail(cg)
            var matte: MatteFrame?
            if let lastMatte, isHeldFrame(thumb, lastThumb),
               lastWasConfirmed || reference?.prior(at: f) != nil {
                matte = lastMatte
            } else {
                let request = VNTrackObjectRequest(detectedObjectObservation: observation)
                request.trackingLevel = .accurate
                // At the seed, use exactly the artist's box. Establish both
                // sequence handlers on that same decoded source frame.
                var confirmed = f == job.startFrame
                if (try? seq.perform([request], on: cg)) != nil, let res = request.results?.first as? VNDetectedObjectObservation,
                   res.confidence > 0.2 {
                    let b = res.boundingBox.intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
                    if !b.isNull, !b.isEmpty {
                        observation = res
                        if !confirmed {
                            confirmed = true
                            box = CGRect(x: b.minX, y: 1 - b.maxY, width: b.width, height: b.height)
                        }
                    }
                }
                guard !seedOnly, !Task.isCancelled else { return }
                // A low-confidence track previously reused a stale box alone.
                // Compare the last reliable mask with this frame's instances.
                // People mode has no individual labels to compare.
                let prior = confirmed ? nil : reference?.prior(at: f)
                if (confirmed || (prior != nil && job.mode != .realistic)),
                   let pb = CutoutEngine.mask(cg, mode: job.mode, box: box, prior: prior) {
                    let w = CVPixelBufferGetWidth(pb), h = CVPixelBufferGetHeight(pb)
                    var bytes = [UInt8](repeating: 0, count: w * h)
                    context.render(CIImage(cvPixelBuffer: pb), toBitmap: &bytes, rowBytes: w, bounds: CGRect(x: 0, y: 0, width: w, height: h),
                                       format: .L8, colorSpace: CGColorSpaceCreateDeviceGray())
                    if job.edgeMode != .original { bytes = IllustrationEdgeModel.refine(bytes, image: cg, width: w, height: h, preserveSoft: job.edgeMode == .soft) }
                    var m = MatteFrame(width: w, height: h, bytes: bytes)
                    isolate(&m, box: box.insetBy(dx: -box.width * 0.2, dy: -box.height * 0.2), singleInstance: job.mode != .realistic)
                    // A miss must break the temporal window. Never reuse it as
                    // a held frame or let it vote on adjacent good samples.
                    if m.containsSubject(), f != job.startFrame || m.containsSubject(in: job.box) {
                        lastThumb = thumb
                        lastWasConfirmed = confirmed
                        matte = m
                        if confirmed { reference = TrackReference(frame: f, matte: m) }
                        if f == job.startFrame { start = reference }
                    }
                }
            }
            guard let matte else { lastThumb = []; lastMatte = nil; return }
            // Compare future frames to the image that produced this matte.
            // Comparing each held frame to its immediate neighbour can freeze
            // a slow pan indefinitely when every small step passes the test.
            lastMatte = matte
            if !lastWasConfirmed { tentative.insert(f) }
            window.push(f, matte, emit: emit)
        }
        for f in plan.frames {
            if Task.isCancelled { break }
            let seedOnly = plan.seedOnly == f
            autoreleasepool { process(f, seedOnly: seedOnly) }
            if !decodedSeed || start == nil { break }
            if !seedOnly { step() }
        }
        if !Task.isCancelled { window.finish(emit: emit) }
        return (written, tentative, start)
    }
}
