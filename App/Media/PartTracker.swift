import CoreGraphics
import Foundation
import Vision

/// Tracks from a confirmed part matte. All saved files belong to one new
/// namespace. Until the editor adopts the result, dropping it rolls back the
/// writes, including when a finishing task loses its editor or its layer.
final class PartTrackResult {
    let directory: URL
    let id = UUID().uuidString
    private(set) var written = Set<Int>()
    var skipped = Set<Int>()
    var storageFailed = false
    private var adopted = false

    init(directory: URL) { self.directory = directory }
    func save(_ frame: Int, _ matte: MatteFrame) throws {
        try CutoutBake.save(matte, to: directory.appendingPathComponent(CutoutBake.fileName(id, frame: frame)))
        written.insert(frame)
    }
    func adopt() { adopted = true }
    deinit {
        guard !adopted, !written.isEmpty else { return }
        let frames = written, path = directory, key = id
        DispatchQueue.global(qos: .utility).async {
            for f in frames {
                try? FileManager.default.removeItem(at: path.appendingPathComponent(CutoutBake.fileName(key, frame: f)))
            }
        }
    }
}

struct PartTracker {
    let source: URL
    let destination: URL
    let seed: CutoutGuide
    let anchor: MatteFrame
    let rate: Double
    let start: Int
    let end: Int
    let edges: CutoutEdgeMode
    let locked: Set<Int>

    /// A distorted or clipped tracking box should never carry the last
    /// known silhouette to a different object across a cut.
    static func transported(_ guide: CutoutGuide, to box: CGRect) -> CutoutGuide? {
        let old = guide.box
        guard old.width > 0, old.height > 0, box.width > 0.01, box.height > 0.01,
              CGRect(x: 0, y: 0, width: 1, height: 1).contains(box),
              (0.5...2.0).contains(box.width/old.width), (0.5...2.0).contains(box.height/old.height)
        else { return nil }
        var moved = guide
        moved.box = box
        moved.marks = guide.marks.map { tap in
            let u = (tap.x-Double(old.minX))/Double(old.width)
            let v = (tap.y-Double(old.minY))/Double(old.height)
            return .init(x: Double(box.minX) + u*Double(box.width),
                         y: Double(box.minY) + v*Double(box.height), exclude: tap.exclude)
        }
        return moved
    }

    /// Compare in tracked, box-relative space, independent of translation,
    /// scale, input resolution and the current playback direction.
    static func silhouette(_ matte: MatteFrame, in box: CGRect) -> IndexSet {
        var result = IndexSet()
        guard matte.width > 0, matte.height > 0, matte.bytes.count == matte.width * matte.height else { return result }
        for y in 0..<48 {
            let v = box.minY + (CGFloat(y) + 0.5) * box.height/48
            let row = min(matte.height-1, max(0, Int(v*CGFloat(matte.height)))) * matte.width
            for x in 0..<48 {
                let u = box.minX + (CGFloat(x) + 0.5) * box.width/48
                let index = row + min(matte.width-1, max(0, Int(u*CGFloat(matte.width))))
                if matte.bytes[index] >= 128 { result.insert(y*48+x) }
            }
        }
        return result
    }

    /// The user may have preferred another mask over the top-scored subject.
    /// Follow the silhouette, never a token index, which can swap between frames.
    static func matchingChoice(_ choices: MobileSubjectPredictor.Choices,
                               last: IndexSet, seed: IndexSet) throws -> Int {
        guard choices.order.count > 1 else { return 0 }
        var winner = 0
        var best = -1.0
        for index in choices.order.indices {
            let shape = try choices.silhouette(at: index)
            guard agrees(shape, with: last, seed: seed) else { continue }
            func overlap(_ other: IndexSet) -> Double {
                let common = shape.intersection(other).count
                return Double(common) / Double(max(1, shape.count + other.count - common))
            }
            let affinity = 0.65 * overlap(last) + 0.35 * overlap(seed)
            // Ignore small differences to avoid changing masks on boundary noise.
            if affinity > best + 0.08 { best = affinity; winner = index }
        }
        // The refined full-resolution output must still pass both overlap checks.
        return winner
    }

    static func shot(_ image: CGImage) -> Shot? {
        let width = 32, height = 24
        var rgba = [UInt8](repeating: 0, count: width * height * 4)
        let drew = rgba.withUnsafeMutableBytes { buffer -> Bool in
            guard let space = CGColorSpace(name: CGColorSpace.sRGB),
                  let bitmap = CGContext(data: buffer.baseAddress, width: width, height: height,
                                         bitsPerComponent: 8, bytesPerRow: width * 4, space: space,
                                         bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue |
                                             CGBitmapInfo.byteOrder32Big.rawValue) else { return false }
            bitmap.interpolationQuality = .high
            bitmap.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        return drew ? Shot(rgba: rgba) : nil
    }

    /// Compare only the box-relative selected interior. Same-size subjects
    /// crossing a shot often pass the global palette and overlap checks.
    static func appearance(_ image: CGImage, box: CGRect, shape: IndexSet) -> PartAppearance? {
        let bounds = box.applying(CGAffineTransform(scaleX: CGFloat(image.width), y: CGFloat(image.height))).integral
        guard bounds.width >= 8, bounds.height >= 8, let crop = image.cropping(to: bounds),
              let sample = shot(crop) else { return nil }
        return PartAppearance(rgba: sample.rgba) { x, y in
            let u = (2*x+1)*48/64
            let v = 2*y+1
            let i = v*48+u
            guard u > 0, u < 47, v < 47 else { return false }
            return shape.contains(i) && shape.contains(i-1) && shape.contains(i+1)
                && shape.contains(i-48) && shape.contains(i+48)
        }
    }

    static func agrees(_ candidate: IndexSet, with prior: IndexSet, seed: IndexSet) -> Bool {
        guard candidate.count >= 3, prior.count >= 3, seed.count >= 3 else { return false }
        func overlap(_ reference: IndexSet) -> Double {
            let common = reference.intersection(candidate).count
            return Double(common)/Double(reference.count+candidate.count-common)
        }
        return overlap(prior) >= 0.42 && overlap(seed) >= 0.23
    }

    /// Box-relative overlap alone can match a different person after an edit.
    /// Require both a large spatial change and a substantially different palette
    /// before declining a frame. Panning alone may change nearly every pixel.
    struct Shot {
        fileprivate let rgba: [UInt8]
        private let palette: [Int]

        init(rgba: [UInt8]) {
            self.rgba = rgba
            var counts = [Int](repeating: 0, count: 64)
            for i in stride(from: 0, to: rgba.count - 2, by: 4) {
                let color = Int(rgba[i] >> 6) * 16 + Int(rgba[i+1] >> 6) * 4 + Int(rgba[i+2] >> 6)
                counts[color] += 1
            }
            palette = counts
        }

        func isCut(from previous: Shot) -> Bool {
            guard rgba.count == previous.rgba.count, !rgba.isEmpty else { return true }
            let overlap = palette.indices.reduce(0) { $0 + min(palette[$1], previous.palette[$1]) }
            let pixels = rgba.count / 4
            guard overlap * 2 < pixels else { return false }
            var difference = 0
            for i in stride(from: 0, to: rgba.count - 2, by: 4) {
                for j in i...i+2 { difference += abs(Int(rgba[j]) - Int(previous.rgba[j])) }
            }
            return difference > pixels * 3 * 48
        }
    }

    func run(progress: (Double) -> Void) throws -> PartTrackResult {
        guard start != end, start >= 0, end >= 0, rate.isFinite, rate > 0, rate <= 60,
              abs(start-end) <= 120, seed.partSelection == true,
              let initial = Self.transported(seed, to: seed.box) else { throw MobileSubjectPredictor.Failure.invalid }
        let sequence = VNSequenceRequestHandler()
        let first = Self.silhouette(anchor, in: initial.box)
        guard first.count >= 3 else { throw MobileSubjectPredictor.Failure.conflict }
        var last = first
        var anchorLook: PartAppearance?
        var lastLook: PartAppearance?
        var observation = VNDetectedObjectObservation(boundingBox:
            CGRect(x: initial.box.minX, y: 1-initial.box.maxY, width: initial.box.width, height: initial.box.height))
        let engine = MobileSubjectPredictor(retainEncoder: true)
        return try trackScenes(progress: progress, image: { frame in
            VideoSources.shared.cgImage(url: source, time: (Double(frame)+0.5)/rate, maxSize: 1024)
        }) { frame, image in
            let tracker = VNTrackObjectRequest(detectedObjectObservation: observation)
            tracker.trackingLevel = .accurate
            guard (try? sequence.perform([tracker], on: image)) != nil,
                  let next = tracker.results?.first as? VNDetectedObjectObservation,
                  next.confidence >= 0.45 else { return nil }
            if frame == start {
                observation = next
                anchorLook = Self.appearance(image, box: initial.box, shape: first)
                lastLook = anchorLook
                return anchor
            }
            let b = next.boundingBox
            let box = CGRect(x: b.minX, y: 1-b.maxY, width: b.width, height: b.height)
                .intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
            guard let moved = Self.transported(initial, to: box) else { return nil }
            var mask: MatteFrame
            do {
                let (logits, scores) = try engine.decode(image, guide: moved)
                let choices = try MobileSubjectPredictor.Choices(logits: logits, scores: scores, guide: moved,
                                                                 width: image.width, height: image.height)
                mask = try choices.matte(at: Self.matchingChoice(choices, last: last, seed: first))
            } catch MobileSubjectPredictor.Failure.conflict { return nil }
            if edges != .original {
                mask.bytes = IllustrationEdgeModel.refine(mask.bytes, image: image, width: mask.width,
                                                           height: mask.height, preserveSoft: edges == .soft)
            }
            guard moved.applyBounds(to: &mask) else { return nil }
            let current = Self.silhouette(mask, in: box)
            guard Self.agrees(current, with: last, seed: first) else { return nil }
            let look = Self.appearance(image, box: box, shape: current)
            guard look?.conflicts(last: lastLook, anchor: anchorLook) != true else { return nil }
            // Only an accepted frame can seed the next request.
            if let look { lastLook = look }
            observation = next
            last = current
            return mask
        }
    }

    func trackScenes(progress: (Double) -> Void, image: (Int) -> CGImage?,
                     predict: (Int, CGImage) throws -> MatteFrame?) throws -> PartTrackResult {
        var lastShot: Shot?
        return try trackFrames(progress: progress) { frame in
            guard let source = image(frame), let currentShot = Self.shot(source) else { return nil }
            // A one-frame flash can recover. Two rejected frames in a new shot
            // must never confirm each other or advance the Vision sequence.
            if let lastShot, currentShot.isCut(from: lastShot) { return nil }
            guard let mask = try predict(frame, source) else { return nil }
            lastShot = currentShot
            return mask
        }
    }

    func trackFrames(progress: (Double) -> Void, predict: (Int) throws -> MatteFrame?) throws -> PartTrackResult {
        guard start >= 0, end >= 0, start != end, abs(start-end) <= 120 else {
            throw MobileSubjectPredictor.Failure.invalid
        }
        let output = PartTrackResult(directory: destination)
        let direction = start < end ? 1 : -1
        var lost = 0
        var window = CutoutBake.MatteWindow()
        func emit(_ frame: Int, _ matte: MatteFrame) {
            guard frame != start, !locked.contains(frame), !Task.isCancelled, !output.storageFailed else { return }
            do { try output.save(frame, matte) }
            catch { output.storageFailed = true }
        }
        for frame in stride(from: start, through: end, by: direction) {
            try Task.checkCancellation()
            if output.storageFailed { break }
            // Stop at a separately corrected key. The user can start another
            // pass there without losing the intervening hand edit.
            if frame != start && locked.contains(frame) { break }
            let candidate = try autoreleasepool { try predict(frame) }
            if let candidate {
                lost = 0
                window.push(frame, candidate, emit: emit)
            } else {
                guard frame != start else { throw MobileSubjectPredictor.Failure.conflict }
                window.finish(emit: emit)
                output.skipped.insert(frame)
                lost += 1
                if lost >= 2 { break }
            }
            progress(Double(abs(frame-start))/Double(abs(end-start)))
        }
        try Task.checkCancellation()
        window.finish(emit: emit)
        return output
    }
}
