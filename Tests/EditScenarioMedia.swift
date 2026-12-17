import AVFoundation
import CoreImage
import UIKit
import XCTest
@testable import AWIeffect

/// Independently decode pictures and PCM from a trimmed movie. Both measurements
/// use the first presentation timestamp on the output clock.
enum EditScenarioMedia {
    static func firstPulse(_ asset: AVAsset) async throws -> Double {
        let times = try await pulseTimes(asset)
        return try XCTUnwrap(times.first)
    }

    static func pulseTimes(_ asset: AVAsset) async throws -> [Double] {
        let tracks = try await asset.loadTracks(withMediaType: .audio)
        let track = try XCTUnwrap(tracks.first)
        let reader = try AVAssetReader(asset: asset)
        let audio = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false, AVSampleRateKey: 48000, AVNumberOfChannelsKey: 2
        ])
        guard reader.canAdd(audio) else { throw CocoaError(.fileReadCorruptFile) }
        reader.add(audio)
        XCTAssertTrue(reader.startReading())
        var onsets: [Double] = []
        while let sample = audio.copyNextSampleBuffer() {
            guard let block = CMSampleBufferGetDataBuffer(sample) else { continue }
            let length = CMBlockBufferGetDataLength(block)
            guard length > 0, length.isMultiple(of: 4) else { continue }
            var words = [Int16](repeating: 0, count: length / 2)
            let result = words.withUnsafeMutableBytes { bytes in
                CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: length, destination: bytes.baseAddress!)
            }
            XCTAssertEqual(result,kCMBlockBufferNoErr)
            if let index = words.firstIndex(where: { abs(Int($0)) > 2000 }) {
                let onset = CMSampleBufferGetPresentationTimeStamp(sample).seconds + Double(index / 2) / 48000
                // A 50 ms pulse can cross multiple audio packets.
                if onset - (onsets.last ?? -1) > 0.1 { onsets.append(onset) }
            }
        }
        XCTAssertEqual(reader.status, .completed)
        return onsets
    }

    static func whiteFrames(_ asset: AVAsset, fps: Double = 60, frames: Int = 30) async throws -> [Double] {
        let tracks = try await asset.loadTracks(withMediaType: .video)
        let track = try XCTUnwrap(tracks.first)
        let reader = try AVAssetReader(asset: asset)
        let video = AVAssetReaderTrackOutput(track: track, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
        ])
        guard reader.canAdd(video) else { throw CocoaError(.fileReadCorruptFile) }
        reader.add(video)
        XCTAssertTrue(reader.startReading())
        var times: [Double] = []
        var count = 0
        while let sample = video.copyNextSampleBuffer() {
            guard let image = CMSampleBufferGetImageBuffer(sample) else { continue }
            let t = CMSampleBufferGetPresentationTimeStamp(sample).seconds
            XCTAssertEqual(t, Double(count) / fps, accuracy: 0.002)
            count += 1
            CVPixelBufferLockBaseAddress(image, .readOnly)
            defer { CVPixelBufferUnlockBaseAddress(image, .readOnly) }
            let data = try XCTUnwrap(CVPixelBufferGetBaseAddress(image)).assumingMemoryBound(to: UInt8.self)
            let stride = CVPixelBufferGetBytesPerRow(image)
            let w = CVPixelBufferGetWidth(image), h = CVPixelBufferGetHeight(image)
            let samples = [(6,6), (w-7,6), (w-7,h-7), (6,h-7), (w/2,h/2)]
            let flashed = samples.allSatisfy { point in
                let b = point.1 * stride + point.0 * 4
                return data[b] > 225 && data[b+1] > 225 && data[b+2] > 225
            }
            if flashed { times.append(t) }
        }
        XCTAssertEqual(reader.status, .completed)
        XCTAssertEqual(count, frames)
        return times
    }

    static func makeClips(in folder: URL) async throws {
        for fps in [24,30] {
            let source = EditScenarioFixtures.animatedSource(fps: Double(fps), warm: fps == 24)
            let url = try await Exporter().export(project: source, settings: ExportSettings(format: .mp4),
                                                   mediaURL: { folder.appendingPathComponent($0) }) { _ in }
            defer { try? FileManager.default.removeItem(at: url) }
            let clip = folder.appendingPathComponent("cel\(fps).mp4")
            try FileManager.default.copyItem(at: url, to: clip)
            let tracks = try await AVURLAsset(url: clip).loadTracks(withMediaType: .video)
            let rate = try await XCTUnwrap(tracks.first).load(.nominalFrameRate)
            XCTAssertEqual(rate, Float(fps), accuracy: 0.1)
        }
    }

    static func restoreArtwork(in folder: URL) throws {
        let input = try XCTUnwrap(CIImage(contentsOf: folder.appendingPathComponent("day.png")))
        let restored = EnhanceSettings().restore(input)
        let image = try XCTUnwrap(CIContext().createCGImage(restored, from: input.extent))
        let data = try XCTUnwrap(UIImage(cgImage: image).pngData())
        try data.write(to: folder.appendingPathComponent("restored.png"))
    }
}
