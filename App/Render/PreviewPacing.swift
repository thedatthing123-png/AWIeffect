import Foundation

/// Only the last playback, in memory. No project metadata, images or per-frame log.
/// Use Metal presentation timestamps rather than the changing playhead or command
/// buffer completion, which can both advance without showing the user a new frame.
struct PreviewPacing {
    let target: Double
    var work = FrameTiming()
    private(set) var count = 0
    private(set) var cached = 0
    private(set) var worstGap = 0.0
    private var first = 0.0
    private var last = 0.0
    private var frame: Int?
    private var milliseconds = [Int](repeating: 0, count: 502)

    init(target: Double) { self.target = target }
    var elapsed: Double { last - first }
    var rate: Double? { count > 1 && elapsed > 0 ? Double(count-1)/elapsed : nil }
    var p95: Int? {
        guard count > 1 else { return nil }
        var needed = Int((0.95 * Double(count-1)).rounded(.up))
        for (ms, n) in milliseconds.enumerated() {
            needed -= n
            if needed <= 0 { return ms }
        }
        return nil
    }

    mutating func record(frame index: Int, presented: Double, fromCache: Bool) {
        guard presented.isFinite, presented > last, frame != index else { return }
        if count == 0 { first = presented }
        else {
            let gap = presented-last
            worstGap = max(worstGap, gap)
            let bucket = Int(min(501, (gap*1000).rounded()))
            milliseconds[bucket] += 1
        }
        last = presented
        frame = index
        count += 1
        if fromCache { cached += 1 }
    }
}

final class PlaybackMeasurement: @unchecked Sendable {
    static let key = "awi.measurePlayback"
    static let shared = PlaybackMeasurement()
    private let lock = NSLock()
    private var session: UInt64 = 0
    private var sample: PreviewPacing?

    func start(fps: Double) -> UInt64 {
        lock.lock()
        defer { lock.unlock() }
        session &+= 1
        sample = PreviewPacing(target:fps)
        return session
    }

    func record(_ token: UInt64, frame: Int, time: Double, fromCache: Bool) {
        lock.lock()
        defer { lock.unlock() }
        guard token == session else { return }
        sample?.record(frame:frame,presented:time,fromCache:fromCache)
    }

    func recordWork(_ token: UInt64, frame: Int, preparation: Double, gpuTime: Double, waiting: Double) {
        lock.lock()
        defer { lock.unlock() }
        guard token == session else { return }
        sample?.work.record(frame: frame, preparation: preparation, gpuTime: gpuTime, waiting: waiting)
    }

    func snapshot() -> PreviewPacing? {
        lock.lock()
        defer { lock.unlock() }
        return sample
    }

    func clear() {
        lock.lock()
        defer { lock.unlock() }
        session &+= 1
        sample = nil
    }
}
