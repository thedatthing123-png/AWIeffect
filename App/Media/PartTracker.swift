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

    static func agrees(_ candidate: IndexSet, with prior: IndexSet, seed: IndexSet) -> Bool {
        guard candidate.count >= 3, prior.count >= 3, seed.count >= 3 else { return false }
        func overlap(_ reference: IndexSet) -> Double {
            let common = reference.intersection(candidate).count
            return Double(common)/Double(reference.count+candidate.count-common)
        }
        return overlap(prior) >= 0.42 && overlap(seed) >= 0.23
    }

    func run(progress: (Double) -> Void) throws -> PartTrackResult {
        guard start != end, start >= 0, end >= 0, rate.isFinite, rate > 0, rate <= 60,
              abs(start-end) <= 120, seed.partSelection == true,
              let initial = Self.transported(seed, to: seed.box) else { throw MobileSubjectPredictor.Failure.invalid }
        let sequence = VNSequenceRequestHandler()
        let first = Self.silhouette(anchor, in: initial.box)
        guard first.count >= 3 else { throw MobileSubjectPredictor.Failure.conflict }
        var last = first
        var observation = VNDetectedObjectObservation(boundingBox:
            CGRect(x: initial.box.minX, y: 1-initial.box.maxY, width: initial.box.width, height: initial.box.height))
        let engine = MobileSubjectPredictor(retainEncoder: true)
        return try trackFrames(progress: progress) { frame in
            guard let image = VideoSources.shared.cgImage(url: source, time: (Double(frame)+0.5)/rate,
                                                          maxSize: 1024) else { return nil }
            let tracker = VNTrackObjectRequest(detectedObjectObservation: observation)
            tracker.trackingLevel = .accurate
            guard (try? sequence.perform([tracker], on: image)) != nil,
                  let next = tracker.results?.first as? VNDetectedObjectObservation,
                  next.confidence >= 0.45 else { return nil }
            observation = next
            if frame == start { return anchor }
            let b = next.boundingBox
            let box = CGRect(x: b.minX, y: 1-b.maxY, width: b.width, height: b.height)
                .intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
            guard let moved = Self.transported(initial, to: box) else { return nil }
            var mask: MatteFrame
            do { mask = try engine.predict(image, guide: moved) }
            catch MobileSubjectPredictor.Failure.conflict { return nil }
            if edges != .original {
                mask.bytes = IllustrationEdgeModel.refine(mask.bytes, image: image, width: mask.width,
                                                           height: mask.height, preserveSoft: edges == .soft)
            }
            guard moved.applyBounds(to: &mask) else { return nil }
            let current = Self.silhouette(mask, in: box)
            guard Self.agrees(current, with: last, seed: first) else { return nil }
            last = current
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
