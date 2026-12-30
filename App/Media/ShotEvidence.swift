import Foundation

/// Evidence from adjacent presentation frames. Keep flashes as intervals instead of
/// treating a bright attack and its immediate release as two unrelated edits.
struct ShotEvidence {
    struct Cue: Equatable, Identifiable {
        enum Kind: String { case cut = "Cut", accent = "Accent", flashCut = "Flash + cut" }
        var before: Double
        var time: Double
        var after: Double
        var strength: Double
        var kind: Kind
        var id: Double { time }
    }
    private var previous: (time: Double, sample: [Int])?
    private var pending: (cue: Cue, baseline: [Int])?
    // For a small icon or a type reveal the rest of the frame may be static.
    // Keep local peaks for sampling only, separate from editorial cut markers.
    private var localPeaks = [Cue]()
    private var rolling = 0.035
    private(set) var cues: [Cue] = []
    private(set) var scanned = 0

    private func distance(_ a: [Int], _ b: [Int]) -> Double {
        guard a.count == b.count, !a.isEmpty else { return 0 }
        var sum = 0
        var active = 0
        for i in a.indices {
            let d = abs(a[i] - b[i])
            sum += d
            if d > 54 { active += 1 }
        }
        return (Double(sum) / 255 + 0.14 * Double(active)) / Double(a.count)
    }

    mutating func append(_ sample: [Int], at t: Double) {
        guard !sample.isEmpty, t.isFinite, previous.map({ $0.time < t }) ?? true else { return }
        defer { previous = (t, sample); scanned += 1 }
        guard let old = previous else { return }
        let d = distance(old.sample, sample)
        if sample.count == 576, old.sample.count == 576, d < 0.14 {
            var peak = 0
            for y in stride(from:0,to:18,by:3) {
                for x in stride(from:0,to:32,by:4) {
                    var delta = 0
                    for row in y..<(y+3) {
                        for i in (row*32+x)..<(row*32+x+4) { delta += abs(sample[i]-old.sample[i]) }
                    }
                    peak = max(peak,delta)
                }
            }
            if peak > 12*48 {
                let cue = Cue(before:old.time,time:t,after:t,strength:Double(peak)/(12*255),kind:.accent)
                if let last = localPeaks.last, t - last.time < 0.3 {
                    if cue.strength > last.strength { localPeaks[localPeaks.count-1] = cue }
                } else { localPeaks.append(cue) }
            }
        }
        let threshold = max(0.14, min(0.65, rolling * 2.6 + 0.06))
        rolling += 0.12 * (min(d, 0.45) - rolling)
        if var p = pending {
            let dt = t - p.cue.time
            if dt <= 0.115, d > max(0.12, p.cue.strength * 0.35) {
                let back = distance(p.baseline, sample)
                p.cue.after = t
                p.cue.kind = back < max(0.08, p.cue.strength * 0.32) ? .accent : .flashCut
                cues.append(p.cue)
                pending = nil
                return
            }
            if p.cue.after == p.cue.time { p.cue.after = t; pending = p }
            if dt > 0.115 { cues.append(p.cue); pending = nil }
        }
        if pending == nil, d >= threshold {
            pending = (Cue(before: old.time, time: t, after: t, strength: d, kind: .cut), old.sample)
        }
    }
    mutating func finish() {
        if let p = pending { cues.append(p.cue); pending = nil }
    }

    /// Keep start, middle and end plus distributed peaks and their neighboring frames.
    /// Explicit intervals and exact frame requests never pass through this selector.
    func targets(in window: ClosedRange<Double>, count: Int) -> [Double] {
        guard count >= 2, window.lowerBound < window.upperBound else { return [window.lowerBound] }
        let length = window.upperBound - window.lowerBound
        var uniform = (0..<count).map { window.lowerBound + length * Double($0) / Double(count-1) }
        uniform[count-1] = window.upperBound
        guard count >= 6, !cues.isEmpty || !localPeaks.isEmpty else { return uniform }
        var chosen = Set([uniform[0], uniform[count-1], uniform[count/2]])
        let bins = max(1, (count-3)/3)
        var peaks = [Int: Cue]()
        for c in cues where window.contains(c.time) {
            let i = min(bins-1, Int((c.time - window.lowerBound) / length * Double(bins)))
            if let other = peaks[i], other.strength >= c.strength { continue }
            peaks[i] = c
        }
        var fallback = [Int:Cue]()
        for c in localPeaks where window.contains(c.time) {
            let i = min(bins-1, Int((c.time - window.lowerBound) / length * Double(bins)))
            guard peaks[i] == nil, c.strength > (fallback[i]?.strength ?? 0) else { continue }
            fallback[i] = c
        }
        peaks.merge(fallback) { first,_ in first }
        for i in peaks.keys.sorted() {
            guard let cue = peaks[i] else { continue }
            for t in [cue.time, cue.before, cue.after] where window.contains(t) && chosen.count < count {
                chosen.insert(t)
            }
        }
        while chosen.count < count {
            let rest = uniform.filter { !chosen.contains($0) }
            guard let t = rest.max(by: { a, b in
                (chosen.map { abs($0 - a) }.min() ?? 0) < (chosen.map { abs($0 - b) }.min() ?? 0)
            }) else { break }
            chosen.insert(t)
        }
        return chosen.sorted()
    }
}
