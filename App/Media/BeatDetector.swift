import Foundation
import Accelerate

/// On-device spectral onsets, tempo estimation, and a tempo-consistent dynamic-programming beat path.
enum BeatDetector {
    /// Change the source origin, keeping clip edges, animation and other cues fixed.
    static func slipOrigin(_ layer: Layer, attack: Double, to target: Double, duration: Double) -> Double? {
        guard layer.hasAudio, !layer.isLocked, layer.timeRemap == nil, layer.timeFX?.freezeAt == nil,
              layer.speed.isFinite, layer.speed != 0, duration.isFinite, duration > 0,
              attack >= layer.inPoint, attack < layer.outPoint, target >= layer.inPoint, target < layer.outPoint else { return nil }
        let origin = layer.sourceStart + (attack - target) * layer.speed
        let tail = origin + (layer.outPoint - layer.inPoint) * layer.speed
        guard min(origin, tail) >= -1e-8, max(origin, tail) <= duration + 1e-8 else { return nil }
        return min(duration, max(0, origin))
    }

    enum Band: String, CaseIterable, Identifiable {
        case full = "Full"
        case low = "Bass"
        case mid = "Mid"
        case high = "High"
        var id: String { rawValue }
        var description: String {
            switch self {
            case .full: return "All frequencies"
            case .low: return "Below 180 Hz"
            case .mid: return "180 Hz to 3 kHz"
            case .high: return "Above 3 kHz"
            }
        }

        func contains(_ hz: Double) -> Bool {
            switch self {
            case .full: return true
            case .low: return hz < 180
            case .mid: return hz >= 180 && hz < 3000
            case .high: return hz >= 3000
            }
        }
    }
    /// Returns beat times in seconds for mono `samples` at `sampleRate`.
    static func beats(samples: [Float], sampleRate: Double, sensitivity: Double = 0.5) -> [Double] {
        analyze(samples: samples, sampleRate: sampleRate, sensitivity: sensitivity).times
    }

    struct Analysis { var times: [Double]; var bpm: Double? }

    static func analyze(samples: [Float], sampleRate: Double, sensitivity: Double = 0.5, bpm: Double? = nil,
                        band: Band = .full, attacks: Bool = false) -> Analysis {
        guard let signal = spectralFlux(samples: samples, sampleRate: sampleRate, band: band) else { return Analysis(times: [], bpm: nil) }
        if attacks {
            let times = transientTimes(flux: signal.values, hop: signal.hop, offset: signal.offset, sensitivity: sensitivity)
            return Analysis(times: times, bpm: nil)
        }
        return track(flux: signal.values, hopSeconds: signal.hop, offset: signal.offset, sensitivity: sensitivity, bpm: bpm)
    }

    /// Unquantized acoustic attacks for SFX, cuts, and other non-periodic cues.
    static func onsets(samples: [Float], sampleRate: Double) -> [Double] {
        guard let signal = spectralFlux(samples: samples, sampleRate: sampleRate) else { return [] }
        return transientTimes(flux: signal.values, hop: signal.hop, offset: signal.offset)
    }

    static func transientTimes(flux: [Double], hop: Double, offset: Double, sensitivity: Double = 0.5) -> [Double] {
        guard flux.count >= 3, hop.isFinite, hop > 0, let maximum = flux.max(), maximum > 1e-8 else { return [] }
        var peaks: [Int] = []
        let minimumGap = 0.065
        let level = min(1, max(0, sensitivity))
        let relativeFloor = maximum * (0.14 - 0.12 * level)
        let contrast = 2.4 - 1.2 * level
        for i in 1..<(flux.count - 1) {
            let peak = flux[i]
            guard peak >= flux[i - 1], peak > flux[i + 1], peak >= relativeFloor else { continue }
            let lead = flux[max(0, i - 8)..<i]
            guard peak >= lead.reduce(0, +) / Double(lead.count) * contrast else { continue }
            if let last = peaks.last, Double(i - last) * hop < minimumGap {
                if peak > flux[last] { peaks[peaks.count - 1] = i }
            } else {
                peaks.append(i)
            }
        }
        return peaks.map { Double($0) * hop + offset }
    }

    private static func spectralFlux(samples: [Float], sampleRate: Double, band: Band = .full) -> (values: [Double], hop: Double, offset: Double)? {
        guard sampleRate.isFinite, sampleRate >= 1000, samples.allSatisfy(\.isFinite) else { return nil }
        let n = 1024, hop = 512
        guard samples.count > n * 2 else { return nil }
        let log2n = vDSP_Length(log2(Double(n)))
        guard let setup = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2)) else { return nil }
        defer { vDSP_destroy_fftsetup(setup) }
        var window = [Float](repeating: 0, count: n)
        vDSP_hann_window(&window, vDSP_Length(n), Int32(vDSP_HANN_NORM))
        var prev = [Float](repeating: 0, count: n / 2)
        var flux: [Float] = []
        var real = [Float](repeating: 0, count: n / 2), imag = [Float](repeating: 0, count: n / 2)
        var frame = [Float](repeating: 0, count: n)
        var mags = [Float](repeating: 0, count: n / 2)
        let bins = (1..<(n / 2)).filter { band.contains(Double($0) * sampleRate / Double(n)) }
        guard !bins.isEmpty else { return nil }
        flux.reserveCapacity(samples.count / hop)
        var i = 0
        while i + n <= samples.count {
            if Task.isCancelled { return nil }
            samples.withUnsafeBufferPointer { input in
                vDSP_vmul(input.baseAddress!.advanced(by: i), 1, window, 1, &frame, 1, vDSP_Length(n))
            }
            real.withUnsafeMutableBufferPointer { rp in
                imag.withUnsafeMutableBufferPointer { ip in
                    var split = DSPSplitComplex(realp: rp.baseAddress!, imagp: ip.baseAddress!)
                    frame.withUnsafeBufferPointer { fp in
                        fp.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: n / 2) { vDSP_ctoz($0, 2, &split, 1, vDSP_Length(n / 2)) }
                    }
                    vDSP_fft_zrip(setup, &split, 1, log2n, FFTDirection(FFT_FORWARD))
                    vDSP_zvabs(&split, 1, &mags, 1, vDSP_Length(n / 2))
                }
            }
            // Log-compressed half-wave-rectified spectral difference, weighted toward lows (kicks/snares).
            var f: Float = 0
            for k in bins {
                let m = log1p(mags[k] * 10)
                let d = m - prev[k]
                if d > 0 { f += d * (k < 64 ? 1.6 : 1) }
                prev[k] = m
            }
            flux.append(f)
            i += hop
        }
        return (flux.map(Double.init), Double(hop) / sampleRate, Double(n) / 2 / sampleRate)
    }

    /// Independently implemented from the onset/tempo/sequence method described by Ellis (2007).
    /// A transient is evidence for a beat, not automatically a beat itself.
    static func track(flux: [Double], hopSeconds: Double, offset: Double = 0, sensitivity: Double = 0.5, bpm manualBPM: Double? = nil) -> Analysis {
        guard flux.count >= 4, hopSeconds.isFinite, hopSeconds > 0 else { return Analysis(times: [], bpm: nil) }
        let sensitivity = sensitivity.isFinite ? min(1, max(0, sensitivity)) : 0.5
        let maximum = flux.max() ?? 0
        guard maximum.isFinite, maximum > 1e-8 else { return Analysis(times: [], bpm: nil) }
        let normalized = flux.map { max(0, $0 / maximum) }
        let minimumLag = max(2, Int((60 / 240 / hopSeconds).rounded(.up)))
        let maximumLag = min(flux.count / 2, Int((60 / 45 / hopSeconds).rounded(.down)))
        guard maximumLag >= minimumLag else { return Analysis(times: [], bpm: nil) }
        var period: Double
        if let bpm = manualBPM, bpm.isFinite, (30...300).contains(bpm) {
            period = 60 / bpm / hopSeconds
        } else {
            var best = -Double.infinity, lag = minimumLag
            for candidate in minimumLag...maximumLag {
                var cross = 0.0, left = 0.0, right = 0.0
                for i in candidate..<normalized.count {
                    let a = normalized[i], b = normalized[i - candidate]
                    cross += a * b; left += a * a; right += b * b
                }
                let correlation = cross / max(1e-12, sqrt(left * right))
                let tempo = 60 / Double(candidate) / hopSeconds
                let prior = exp(-0.5 * pow(log2(tempo / 120) / 1.1, 2))
                let score = correlation * prior
                if score > best { best = score; lag = candidate }
            }
            guard best > 0.015 else { return Analysis(times: [], bpm: nil) }
            period = Double(lag)
        }
        let minStep = max(1, Int((period * 0.5).rounded(.down)))
        let maxStep = max(minStep, Int((period * 2).rounded(.up)))
        var scores = [Double](repeating: 0, count: normalized.count)
        var previous = [Int](repeating: -1, count: normalized.count)
        let threshold = 0.025 + (1 - sensitivity) * 0.12
        for i in normalized.indices {
            var best = 0.0, predecessor = -1
            if i >= minStep {
                for step in minStep...min(maxStep, i) {
                    let candidate = scores[i - step] - 2.5 * pow(log(Double(step) / period), 2)
                    if candidate > best { best = candidate; predecessor = i - step }
                }
            }
            scores[i] = best + max(0, normalized[i] - threshold)
            previous[i] = predecessor
        }
        guard var end = scores.indices.max(by: { scores[$0] < scores[$1] }), scores[end] > 0 else { return Analysis(times: [], bpm: nil) }
        var path: [Int] = []
        while end >= 0 {
            if normalized[end] > threshold { path.append(end) }
            end = previous[end]
        }
        let times = path.reversed().map { Double($0) * hopSeconds + offset }
        return Analysis(times: times, bpm: 60 / period / hopSeconds)
    }

    static func beats(url: URL, sensitivity: Double = 0.5) -> [Double] {
        let sr = 22050.0
        return beats(samples: AudioAnalysis.samples(url: url, sampleRate: sr), sampleRate: sr, sensitivity: sensitivity)
    }
}
