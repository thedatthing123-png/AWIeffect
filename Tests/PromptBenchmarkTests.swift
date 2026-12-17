import CoreGraphics
import Foundation
import ImageIO
import XCTest
@testable import AWIeffect

/// Exercises the bundled Core ML encoder, prompt embeddings, decoder and matte selection.
final class PromptBenchmarkTests: XCTestCase {
    private struct Manifest: Decodable {
        let version: Int
        let cases, calibration: [Sample]
    }

    private struct Sample: Decodable {
        let id, category: String
        let photoSize, maskSize, bounds, deep, hard: [Int]
        let negative: [Int]?
        let split: String?

        func guide(for group: String) -> CutoutGuide {
            let w = Double(maskSize[0]), h = Double(maskSize[1])
            func mark(_ p: [Int], exclude: Bool = false) -> BoxedSubject.Mark {
                .init(x: (Double(p[0]) + 0.5) / w, y: (Double(p[1]) + 0.5) / h, exclude: exclude)
            }
            let wide = group != "standard"
            let padding = wide ? 0.20 : 0.05
            let dx = Double(bounds[2] - bounds[0]) * padding
            let dy = Double(bounds[3] - bounds[1]) * padding
            var x0 = (Double(bounds[0]) - dx) / w, y0 = (Double(bounds[1]) - dy) / h
            var x1 = (Double(bounds[2]) + dx) / w, y1 = (Double(bounds[3]) + dy) / h
            var marks = [mark(wide ? hard : deep)]
            if wide, let negative {
                // Keep exactly the same hard box and foreground tap before and after correction.
                let other = mark(negative, exclude: true)
                x0 = min(x0, other.x - 0.03)
                y0 = min(y0, other.y - 0.03)
                x1 = max(x1, other.x + 0.03)
                y1 = max(y1, other.y + 0.03)
                if group == "corrected" { marks.append(other) }
            }
            let left = max(0, x0), top = max(0, y0)
            let box = CGRect(x: left, y: top, width: min(1, x1) - left, height: min(1, y1) - top)
            return CutoutGuide(box: box, marks: marks, partSelection: true)
        }
    }

    // Only these geometric and confidence features are available at prediction
    // time. Annotations are read separately for scoring, never for ranking.
    private func features(_ matte: MatteFrame, _ box: CGRect, _ score: Float) -> [Double] {
        let w = matte.width, h = matte.height
        var area = 0, inside = 0, edge = 0, solid = 0, loose = 0
        var l = w, t = h, r = 0, b = 0
        let roi = CGRect(x: box.minX * CGFloat(w), y: box.minY * CGFloat(h),
                         width: box.width * CGFloat(w), height: box.height * CGFloat(h))
        for y in 0..<h {
            for x in 0..<w {
                let i = y*w+x, alpha = matte.bytes[i]
                if alpha >= 230 { solid += 1 }
                if alpha >= 26 { loose += 1 }
                if alpha < 128 { continue }
                area += 1
                if roi.contains(CGPoint(x: Double(x)+0.5, y: Double(y)+0.5)) { inside += 1 }
                if x == 0 || y == 0 || x+1 == w || y+1 == h ||
                    matte.bytes[i-1] < 128 || matte.bytes[i+1] < 128 ||
                    matte.bytes[i-w] < 128 || matte.bytes[i+w] < 128 { edge += 1 }
                l = min(l,x); t = min(t,y); r = max(r,x+1); b = max(b,y+1)
            }
        }
        let bounds = CGRect(x: l, y: t, width: r-l, height: b-t)
        let common = bounds.intersection(roi)
        let joint = common.isNull ? 0.0 : Double(common.width * common.height)
        let target = Double(roi.width * roi.height)
        let extent = Double(bounds.width * bounds.height)
        return [Double(score), Double(solid)/Double(max(1,loose)), Double(inside)/Double(max(1,area)),
                joint/max(1,target+extent-joint), Double(inside)/max(1,target),
                Double(area)/max(1,extent), Double(edge)/Double(max(1,area))]
    }

    private struct Choice: Encodable {
        let id, split, group: String
        let index: Int
        let values: [Double]
        let iou: Double
    }

    func testCandidateSelectionOnDisjointPhotos() throws {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "benchmark", withExtension: "json",
                                                          subdirectory: "PromptBenchmark"))
        let manifest = try JSONDecoder().decode(Manifest.self, from: Data(contentsOf: url))
        let all = manifest.calibration + manifest.cases
        XCTAssertEqual(Set(all.map(\.id)).count, 92)
        XCTAssertEqual(all.filter { $0.split == "train" }.count, 60)
        XCTAssertEqual(all.filter { $0.split == "holdout" }.count, 24)
        let predictor = MobileSubjectPredictor(retainEncoder: true)
        let dir = url.deletingLastPathComponent()
        var rows = [Choice]()
        for sample in all {
            try autoreleasepool {
                let photo = try load(dir.appendingPathComponent(sample.id + ".jpg"))
                let mask = try load(dir.appendingPathComponent(sample.id + ".png"))
                let fit = MobileSubjectPredictor.Fit(width: photo.width, height: photo.height)
                let w = max(1, (fit.w+2)/4), h = max(1, (fit.h+2)/4)
                let truth = try raster(mask, width: w, height: h)
                for group in ["standard", "hard", "corrected"] {
                    if group == "corrected" && sample.negative == nil { continue }
                    let guide = sample.guide(for: group)
                    let (logits, scores) = try predictor.decode(photo, guide: guide)
                    let before = rows.count
                    for k in 0..<3 {
                        var forced = [Float](repeating: .nan, count: 3)
                        forced[k] = scores[k]
                        do {
                            let matte = try MobileSubjectPredictor.select(logits: logits, scores: forced,
                                                                          guide: guide, width: w, height: h)
                            var hit = 0, union = 0
                            for i in truth.indices {
                                if matte.bytes[i] >= 128 && truth[i] >= 128 { hit += 1 }
                                if matte.bytes[i] >= 128 || truth[i] >= 128 { union += 1 }
                            }
                            rows.append(Choice(id: sample.id, split: sample.split ?? "audit", group: group, index: k,
                                               values: features(matte, guide.box, scores[k]),
                                               iou: Double(hit)/Double(max(1,union))))
                        } catch MobileSubjectPredictor.Failure.conflict { continue }
                    }
                    if rows.count == before {
                        rows.append(Choice(id: sample.id, split: sample.split ?? "audit", group: group,
                                           index: -1, values: [], iou: 0))
                    }
                }
            }
        }
        XCTAssertEqual(Set(rows.map(\.id)).count, all.count)
        #if targetEnvironment(simulator)
        let out = URL(fileURLWithPath: "/tmp/awi-authoring/prompt-benchmark", isDirectory: true)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        try JSONEncoder().encode(rows).write(to: out.appendingPathComponent("candidates.json"), options: .atomic)
        #endif
    }

    private struct Trial: Encodable {
        let id, category, group: String
        let milliseconds: Double
        let conflict: Bool
        let iou, boxIoU, precision, recall: Double
        let correctionDelta: Double?
    }

    private struct Summary: Encodable {
        let count, conflicts, atLeastHalf: Int
        let meanIoU, meanBoxIoU, meanMilliseconds: Double
        let meanCorrectionDelta: Double?

        init(_ trials: [Trial]) {
            count = trials.count
            conflicts = trials.filter(\.conflict).count
            atLeastHalf = trials.filter { $0.iou >= 0.5 }.count
            meanIoU = trials.map(\.iou).reduce(0, +) / Double(count)
            meanBoxIoU = trials.map(\.boxIoU).reduce(0, +) / Double(count)
            meanMilliseconds = trials.map(\.milliseconds).reduce(0, +) / Double(count)
            let deltas = trials.compactMap(\.correctionDelta)
            meanCorrectionDelta = deltas.isEmpty ? nil : deltas.reduce(0, +) / Double(deltas.count)
        }
    }

    private struct Report: Encodable {
        let version: Int
        let groups: [String: Summary]
        let trials: [Trial]
    }

    func testGuidedBoxOnHeldOutPhotos() throws {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "benchmark", withExtension: "json",
                                                          subdirectory: "PromptBenchmark"),
                                "Run python3 scripts/prepare_prompt_benchmark.py before xcodegen")
        let manifest = try JSONDecoder().decode(Manifest.self, from: Data(contentsOf: url))
        let cases = manifest.cases
        XCTAssertEqual(manifest.version, 1)
        XCTAssertEqual(cases.count, 8)
        XCTAssertEqual(Set(cases.map(\.id)).count, 8)
        XCTAssertEqual(cases.compactMap(\.negative).count, 3)

        let predictor = MobileSubjectPredictor()
        var results: [Trial] = []
        for sample in cases {
            try autoreleasepool {
                let folder = url.deletingLastPathComponent()
                let photo = try load(folder.appendingPathComponent(sample.id + ".jpg"))
                let mask = try load(folder.appendingPathComponent(sample.id + ".png"))
                XCTAssertEqual([photo.width, photo.height], sample.photoSize)
                XCTAssertEqual([mask.width, mask.height], sample.maskSize)
                let truth = try raster(mask, width: photo.width, height: photo.height)
                var hardIoU: Double?
                let groups = sample.negative == nil ? ["standard", "hard"] : ["standard", "hard", "corrected"]
                for group in groups {
                    let guide = sample.guide(for: group)
                    for mark in guide.marks {
                        let x = Int(mark.x * Double(photo.width)), y = Int(mark.y * Double(photo.height))
                        XCTAssertEqual(truth[y * photo.width + x] >= 128, !mark.exclude, sample.category)
                    }
                    let start = ProcessInfo.processInfo.systemUptime
                    let prediction: MatteFrame?
                    do {
                        prediction = try predictor.predict(photo, guide: guide)
                    } catch MobileSubjectPredictor.Failure.conflict {
                        // Abstention is a real outcome. Count it as zero, including on hard examples.
                        prediction = nil
                    }
                    let elapsed = (ProcessInfo.processInfo.systemUptime - start) * 1000
                    if let prediction {
                        guard prediction.width == photo.width, prediction.height == photo.height,
                              prediction.bytes.count == truth.count else {
                            return XCTFail("Invalid output dimensions for \(sample.id) \(group)")
                        }
                    }
                    let trial = score(sample, group, guide.box, truth, prediction, elapsed, hardIoU)
                    if group == "hard" { hardIoU = trial.iou }
                    results.append(trial)
                }
            }
        }
        let summaries = Dictionary(grouping: results, by: \.group).mapValues(Summary.init)
        let report = Report(version: manifest.version, groups: summaries, trials: results)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(report)
        print("PROMPT_BENCHMARK \(String(decoding: data, as: UTF8.self))")
        #if targetEnvironment(simulator)
        let out = URL(fileURLWithPath: "/tmp/awi-authoring/prompt-benchmark", isDirectory: true)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        try data.write(to: out.appendingPathComponent("metrics.json"), options: .atomic)
        #endif

        let standard = try XCTUnwrap(summaries["standard"])
        let hard = try XCTUnwrap(summaries["hard"])
        let corrected = try XCTUnwrap(summaries["corrected"])
        XCTAssertEqual(standard.count, 8)
        XCTAssertEqual(hard.count, 8)
        XCTAssertEqual(corrected.count, 3)
        XCTAssertGreaterThanOrEqual(standard.meanIoU, standard.meanBoxIoU + 0.05)
        XCTAssertGreaterThanOrEqual(standard.atLeastHalf, 4)
        XCTAssertGreaterThanOrEqual(hard.meanIoU, 0.30)
        XCTAssertGreaterThanOrEqual(corrected.meanIoU, 0.20)
    }

    private func load(_ url: URL) throws -> CGImage {
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil), url.lastPathComponent)
        return try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil), url.lastPathComponent)
    }

    private func raster(_ image: CGImage, width: Int, height: Int) throws -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: width * height)
        try bytes.withUnsafeMutableBytes { buffer in
            let context = try XCTUnwrap(CGContext(data: buffer.baseAddress, width: width, height: height,
                                                  bitsPerComponent: 8, bytesPerRow: width,
                                                  space: CGColorSpaceCreateDeviceGray(),
                                                  bitmapInfo: CGImageAlphaInfo.none.rawValue))
            context.interpolationQuality = .none
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        return bytes
    }

    private func score(_ sample: Sample, _ group: String, _ box: CGRect, _ truth: [UInt8],
                       _ prediction: MatteFrame?, _ elapsed: Double, _ prior: Double?) -> Trial {
        let width = sample.photoSize[0], height = sample.photoSize[1]
        let x0 = Int(ceil(box.minX * Double(width) - 0.5)), x1 = Int(ceil(box.maxX * Double(width) - 0.5))
        let y0 = Int(ceil(box.minY * Double(height) - 0.5)), y1 = Int(ceil(box.maxY * Double(height) - 0.5))
        let boxArea = (x1 - x0) * (y1 - y0)
        let bytes = prediction?.bytes ?? []
        var expected = 0, selected = 0, hits = 0, boxHits = 0
        for i in truth.indices {
            let positive = !bytes.isEmpty && bytes[i] >= 128
            if positive { selected += 1 }
            if truth[i] >= 128 {
                expected += 1
                if positive { hits += 1 }
                if (x0..<x1).contains(i % width) && (y0..<y1).contains(i / width) { boxHits += 1 }
            }
        }
        let iou = Double(hits) / Double(max(1, expected + selected - hits))
        return Trial(id: sample.id, category: sample.category, group: group,
                     milliseconds: elapsed, conflict: prediction == nil, iou: iou,
                     boxIoU: Double(boxHits) / Double(max(1, expected + boxArea - boxHits)),
                     precision: Double(hits) / Double(max(1, selected)),
                     recall: Double(hits) / Double(max(1, expected)),
                     correctionDelta: prior.map { iou - $0 })
    }
}
