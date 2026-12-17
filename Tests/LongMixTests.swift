import AVFoundation
import Metal
import XCTest
@testable import AWIeffect

/// Decode an entire edit, including every frame and audio packet across
/// repeated soundtrack boundaries. No fixtures or movies survive the test.
final class LongMixTests: XCTestCase {
    @MainActor func testThreeMinuteMovieKeepsSingleFrameCutsOnTheScore() async throws {
        guard Renderer.shared != nil else { throw XCTSkip("Metal unavailable") }
        executionTimeAllowance = 540
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try EditScenarioFixtures.score(to: dir.appendingPathComponent("score.wav"))
        var p = Project.new(name: "Long mix", width: 320, height: 180, fps: 30, duration: 180, background: .black)
        var title = p.makeLayer(name: "Title", content: .text, size: Vec2(200, 40))
        title.text = TextData(string: "SIGNAL", fontSize: 36)
        title.transform.position.keyframes = [Keyframe(time: 0, value: Vec2(95, 90), interpolation: .linear),
                                             Keyframe(time: 180, value: Vec2(225, 90))]
        p.layers = [title]
        for i in 0..<12 {
            let start = Double(i * 15)
            var music = p.makeLayer(name: "Bar", content: .audio(fileName: "score.wav", duration: 16), size: Vec2(1, 1))
            music.inPoint = start
            music.outPoint = start + 15
            p.layers.append(music)
            var hit = p.makeLayer(name: "Hit", content: .solid, size: Vec2(320, 180))
            hit.fill = Animated(.white)
            // Half-frame margins isolate quantization at the exact sample time.
            hit.inPoint = start + 14 - 0.5 / p.fps
            hit.outPoint = start + 14 + 0.5 / p.fps
            p.layers.insert(hit, at: 0)
        }
        let start = Date()
        let result = try await Exporter().export(project: p, settings: ExportSettings(format: .mp4, bitrateMbps: 3),
                                                 mediaURL: { dir.appendingPathComponent($0) }) { _ in }
        defer { try? FileManager.default.removeItem(at: result) }
        print("Long mix encode seconds", Date().timeIntervalSince(start))
        let movie = AVURLAsset(url: result)
        let duration = try await movie.load(.duration)
        XCTAssertEqual(duration.seconds, 180, accuracy: 1.0 / p.fps)
        let flashes = try await EditScenarioMedia.whiteFrames(movie, fps: p.fps, frames: 5400)
        let beats = try await EditScenarioMedia.pulseTimes(movie)
        XCTAssertEqual(beats.count, 180)
        XCTAssertEqual(flashes.count, 12)
        for (i, t) in beats.enumerated() {
            XCTAssertEqual(t, Double(i), accuracy: 1.0 / p.fps)
        }
        for (i, t) in flashes.enumerated() {
            let cue = i * 15 + 14
            XCTAssertEqual(t, Double(cue), accuracy: 0.002)
            if beats.indices.contains(cue) { XCTAssertEqual(t, beats[cue], accuracy: 1.0 / p.fps) }
        }
    }
}
