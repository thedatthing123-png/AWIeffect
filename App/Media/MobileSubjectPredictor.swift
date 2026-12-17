import CoreML
import CoreGraphics
import Foundation

/// One instance per Guided Box session. The editor passes only its small,
/// orientation-corrected still frame. Playback and export read the saved matte.
final class MobileSubjectPredictor {
    enum Failure: Error { case missing, invalid, conflict, busy }
    private static let gate = NSLock()
    private var recent: (CGImage, MLMultiArray)?
    private var decoder: MLModel?
    private var videoEncoder: MLModel?
    private let retainEncoder: Bool

    init(retainEncoder: Bool = false) { self.retainEncoder = retainEncoder }
    private var weights: Weights?
    private static var folder: URL? {
        Bundle.main.resourceURL?.appendingPathComponent("MobileSubject", isDirectory: true)
    }

    struct Weights: Decodable {
        let gaussian_matrix: [[Float]]
        let point_embeddings: [[Float]]
        let no_mask_embed: [Float]
    }

    /// SAM uses an origin-aligned rectangle inside a 1024 square. Never stretch
    /// a portrait to fill that square. Both mask reconstruction and prompts use
    /// the exact integer resize, including odd dimensions.
    struct Fit {
        let w: Int
        let h: Int
        init(width: Int, height: Int) {
            let factor = 1024.0 / Double(max(1, max(width, height)))
            w = max(1, Int((Double(width) * factor).rounded()))
            h = max(1, Int((Double(height) * factor).rounded()))
        }
    }

    func predict(_ image: CGImage, guide: CutoutGuide) throws -> MatteFrame {
        let (logits, scores) = try decode(image, guide: guide)
        return try Self.select(logits: logits, scores: scores, guide: guide, width: image.width, height: image.height)
    }

    /// The benchmark compares all three predictions from a single inference.
    /// Core ML owns the buffers until the returned multi-array is released.
    func decode(_ image: CGImage, guide: CutoutGuide) throws -> (MLMultiArray, [Float]) {
        try Task.checkCancellation()
        guard image.width > 0, image.height > 0, max(image.width, image.height) <= 2048,
              guide.box.width > 0, guide.box.height > 0,
              CGRect(x: 0, y: 0, width: 1, height: 1).contains(guide.box),
              guide.marks.count <= 8, guide.marks.contains(where: { !$0.exclude }),
              guide.marks.allSatisfy({ $0.x.isFinite && $0.y.isFinite && (0...1).contains($0.x) && (0...1).contains($0.y) })
        else { throw Failure.invalid }
        // A cancelled, in-flight Core ML request can be completing when a new
        // workspace opens. Don't overlap two image encoders.
        guard Self.gate.try() else { throw Failure.busy }
        defer { Self.gate.unlock() }
        guard let folder = Self.folder else { throw Failure.missing }
        let fit = Fit(width: image.width, height: image.height)
        let cfg = MLModelConfiguration()
        cfg.computeUnits = .all
        if weights == nil {
            let url = folder.appendingPathComponent("mobile_sam_prompt_encoder_weights.json")
            let value = try JSONDecoder().decode(Weights.self, from: Data(contentsOf: url))
            guard value.gaussian_matrix.count == 2, value.gaussian_matrix.allSatisfy({ $0.count == 128 }),
                  value.point_embeddings.count == 4, value.point_embeddings.allSatisfy({ $0.count == 256 }),
                  value.no_mask_embed.count == 256 else { throw Failure.invalid }
            weights = value
        }
        guard let weights else { throw Failure.missing }
        if recent?.0 !== image {
            recent = nil
            if !retainEncoder { decoder = nil }
            let embedding = try autoreleasepool {
                let encoder = try videoEncoder ?? MLModel(contentsOf: folder.appendingPathComponent("mobile_sam_encoder.mlmodelc"),
                                                          configuration: cfg)
                if retainEncoder { videoEncoder = encoder }
                let input = try Self.rgb(image, fit: fit)
                try Task.checkCancellation()
                let features = try MLDictionaryFeatureProvider(dictionary: ["image": input])
                let response = try encoder.prediction(from: features)
                guard let array = response.featureValue(for: "image_embeddings")?.multiArrayValue,
                      array.shape.map({ $0.intValue }) == [1, 256, 64, 64] else { throw Failure.invalid }
                return array
            }
            try Task.checkCancellation()
            recent = (image, embedding)
        }
        guard let embedding = recent?.1 else { throw Failure.invalid }
        if decoder == nil {
            decoder = try MLModel(contentsOf: folder.appendingPathComponent("mobile_sam_decoder.mlmodelc"),
                                  configuration: cfg)
        }
        guard let decoder else { throw Failure.missing }
        let (sparse, dense) = try Self.prompts(guide, fit: fit, weights: weights)
        let features = try MLDictionaryFeatureProvider(dictionary: ["image_embeddings": embedding,
            "sparse_embeddings": sparse, "dense_embeddings": dense])
        try Task.checkCancellation()
        let output = try decoder.prediction(from: features)
        try Task.checkCancellation()
        guard let logits = output.featureValue(for: "masks")?.multiArrayValue,
              let scores = output.featureValue(for: "iou_predictions")?.multiArrayValue,
              logits.shape.map({ $0.intValue }) == [1, 3, 256, 256],
              scores.shape.map({ $0.intValue }) == [1, 3],
              logits.dataType == .float32 else { throw Failure.invalid }
        return (logits, (0..<3).map { scores[$0].floatValue })
    }

    private static func rgb(_ image: CGImage, fit: Fit) throws -> MLMultiArray {
        let array = try MLMultiArray(shape: [1,3,1024,1024], dataType: .float32)
        guard array.strides.map({ $0.intValue }).suffix(3) == [1048576,1024,1] else { throw Failure.invalid }
        let pixels = array.dataPointer.assumingMemoryBound(to: Float.self)
        pixels.update(repeating: 0, count: array.count)
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: fit.w, height: fit.h, bitsPerComponent: 8,
                                  bytesPerRow: fit.w * 4, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue),
              let data = ctx.data else { throw Failure.invalid }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: fit.w, height: fit.h))
        let src = data.assumingMemoryBound(to: UInt8.self)
        withExtendedLifetime(ctx) {
            for y in 0..<fit.h {
                for x in 0..<fit.w {
                    let i = y*1024+x, j = (y*fit.w+x)*4
                    pixels[i] = (Float(src[j])-123.675)/58.395
                    pixels[i+1048576] = (Float(src[j+1])-116.28)/57.12
                    pixels[i+2097152] = (Float(src[j+2])-103.53)/57.375
                }
            }
        }
        return array
    }

    private static func prompts(_ guide: CutoutGuide, fit: Fit, weights: Weights) throws -> (MLMultiArray, MLMultiArray) {
        var tokens = guide.marks.map { (Float($0.x), Float($0.y), $0.exclude ? 0 : 1) }
        tokens.append((Float(guide.box.minX), Float(guide.box.minY), 2))
        tokens.append((Float(guide.box.maxX), Float(guide.box.maxY), 3))
        let sparse = try MLMultiArray(shape: [1, NSNumber(value: tokens.count), 256], dataType: .float32)
        let dense = try MLMultiArray(shape: [1, 256, 64, 64], dataType: .float32)
        guard sparse.strides[2].intValue == 1, sparse.strides[1].intValue == 256,
              dense.strides.map({ $0.intValue }).suffix(3) == [4096,64,1] else { throw Failure.invalid }
        let points = sparse.dataPointer.assumingMemoryBound(to: Float.self)
        for (i, token) in tokens.enumerated() {
            let a = ((token.0 * Float(fit.w) + 0.5)/512 - 1) * 2 * Float.pi
            let b = ((token.1 * Float(fit.h) + 0.5)/512 - 1) * 2 * Float.pi
            let bias = weights.point_embeddings[token.2]
            for k in 0..<128 {
                let phase = a * weights.gaussian_matrix[0][k] + b * weights.gaussian_matrix[1][k]
                points[i*256+k] = sin(phase) + bias[k]
                points[i*256+k+128] = cos(phase) + bias[k+128]
            }
        }
        let prior = dense.dataPointer.assumingMemoryBound(to: Float.self)
        for c in 0..<256 {
            (prior + c*4096).update(repeating: weights.no_mask_embed[c], count: 4096)
        }
        return (sparse, dense)
    }

    /// Hold one decoder result only while the editor compares alternatives.
    /// The frame tracker and ordinary prediction avoid the comparison pass.
    struct Choices {
        let logits: MLMultiArray
        let scores: [Float]
        let guide: CutoutGuide
        let width, height: Int
        private(set) var order: [Int] = []

        init(logits: MLMultiArray, scores: [Float], guide: CutoutGuide, width: Int, height: Int) throws {
            guard scores.count == 3, logits.dataType == .float32,
                  logits.shape.map({ $0.intValue }) == [1,3,256,256],
                  width > 0, height > 0, width <= 2048, height <= 2048,
                  guide.marks.allSatisfy({ (0...1).contains($0.x) && (0...1).contains($0.y) })
            else { throw Failure.invalid }
            self.logits = logits
            self.scores = scores
            self.guide = guide
            self.width = width
            self.height = height
            order = try withSampler { sample in
                let valid = scores.indices.filter { k in
                    scores[k].isFinite && guide.marks.allSatisfy { mark in
                        let value = sample(k, Float(mark.x), Float(mark.y))
                        return value.isFinite && (mark.exclude ? value < 0 : value > 0)
                    }
                }
                guard !valid.isEmpty else { throw Failure.conflict }
                return valid.sorted { scores[$0] == scores[$1] ? $0 < $1 : scores[$0] > scores[$1] }
            }
        }

        private func withSampler<T>(_ body: ((Int, Float, Float) -> Float) throws -> T) rethrows -> T {
            let size = Fit(width: width, height: height)
            let strides = logits.strides.map { $0.intValue }
            let raw = logits.dataPointer.assumingMemoryBound(to: Float.self)
            defer { withExtendedLifetime(logits) {} }
            let scaleX = Float(size.w) * 0.25, scaleY = Float(size.h) * 0.25
            func sample(_ k: Int, _ x: Float, _ y: Float) -> Float {
                let px = min(255, max(0, x * scaleX - 0.5)), py = min(255, max(0, y * scaleY - 0.5))
                let ix = Int(px), iy = Int(py)
                let u = px - Float(ix), v = py - Float(iy)
                let a = k*strides[1] + iy*strides[2] + ix*strides[3]
                let dx = ix < 255 ? strides[3] : 0, dy = iy < 255 ? strides[2] : 0
                let top = raw[a] + u * (raw[a+dx] - raw[a])
                let bottom = raw[a+dy] + u * (raw[a+dy+dx] - raw[a+dy])
                return top + v * (bottom-top)
            }
            return try body(sample)
        }

        /// Collapse nearly identical silhouettes after clipping. Keep the
        /// original winner first, even for details thinner than the grid.
        func distinct() throws -> Self {
            if order.count < 2 { return self }
            var result = self
            let gridW = max(1, min(192, width))
            let gridH = max(1, min(192, height))
            try withSampler { sample in
                var masks: [[UInt8]] = []
                var kept: [Int] = []
                for k in order {
                    try Task.checkCancellation()
                    var small = MatteFrame.filled(gridW, gridH, 0)
                    for y in 0..<gridH {
                        let v = (Float(y)+0.5) / Float(gridH)
                        for x in 0..<gridW {
                            let u = (Float(x)+0.5) / Float(gridW)
                            if sample(k, u, v) > 0 { small.bytes[y*gridW+x] = 255 }
                        }
                    }
                    let valid = guide.applyBounds(to: &small)
                    guard kept.isEmpty || valid else { continue }
                    let duplicate = masks.contains { mask in
                        var difference = 0, union = 0
                        for i in mask.indices {
                            if mask[i] != small.bytes[i] { difference += 1 }
                            if mask[i] != 0 || small.bytes[i] != 0 { union += 1 }
                        }
                        return difference * 100 <= union
                    }
                    if !duplicate { kept.append(k); masks.append(small.bytes) }
                }
                result.order = kept
            }
            return result
        }

        /// Match PartTracker's pixel centers without materializing three full-size mattes.
        func silhouette(at index: Int) throws -> IndexSet {
            guard order.indices.contains(index) else { throw Failure.invalid }
            let box = guide.box
            return try withSampler { sample in
                try Task.checkCancellation()
                var result = IndexSet()
                for y in 0..<48 {
                    let v = box.minY + (CGFloat(y) + 0.5) * box.height/48
                    let py = min(height-1, max(0, Int(v * CGFloat(height))))
                    let sy = (Float(py)+0.5) / Float(height)
                    for x in 0..<48 {
                        let u = box.minX + (CGFloat(x) + 0.5) * box.width/48
                        let px = min(width-1, max(0, Int(u * CGFloat(width))))
                        let sx = (Float(px)+0.5) / Float(width)
                        if sample(order[index], sx, sy) >= 0 { result.insert(y*48+x) }
                    }
                }
                return result
            }
        }

        func matte(at index: Int) throws -> MatteFrame {
            guard order.indices.contains(index) else { throw Failure.invalid }
            let best = order[index]
            return try withSampler { sample in
                var matte = MatteFrame.filled(width, height, 0)
                for y in 0..<height {
                    if y % 32 == 0 { try Task.checkCancellation() }
                    let v = (Float(y) + 0.5) / Float(height)
                    for x in 0..<width {
                        let value = sample(best, (Float(x) + 0.5) / Float(width), v)
                        guard value.isFinite else { throw Failure.invalid }
                        let coverage = min(1, max(0, 0.5 + value * 0.4))
                        matte.bytes[y*width+x] = UInt8((coverage * 255).rounded())
                    }
                }
                guard matte.containsSubject(in: guide.box) else { throw Failure.conflict }
                return matte
            }
        }
    }

    static func select(logits: MLMultiArray, scores: [Float], guide: CutoutGuide,
                       width: Int, height: Int) throws -> MatteFrame {
        try Choices(logits: logits, scores: scores, guide: guide, width: width, height: height).matte(at: 0)
    }
}
