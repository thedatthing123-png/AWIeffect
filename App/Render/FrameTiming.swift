import Foundation

/// Bounded counters. No media, project names, identifiers or per-frame lists are retained.
struct FrameTiming {
    struct Stage {
        private var buckets = [Int](repeating: 0, count: 502)
        private(set) var count = 0
        private(set) var slowest = 0.0
        private(set) var slowestFrame = 0
        mutating func add(_ seconds: Double, at frame: Int) {
            guard seconds.isFinite, seconds >= 0 else { return }
            buckets[Int(min(501, (seconds * 1000).rounded()))] += 1
            if count == 0 || seconds > slowest { slowest = seconds; slowestFrame = frame }
            count += 1
        }
        var p95: Int? {
            guard count > 0 else { return nil }
            var remaining = Int((Double(count) * 0.95).rounded(.up))
            for (ms, n) in buckets.enumerated() {
                remaining -= n
                if remaining <= 0 { return ms }
            }
            return nil
        }
    }
    private(set) var cpu = Stage()
    private(set) var gpu = Stage()
    private(set) var queue = Stage()

    mutating func record(frame: Int, preparation: Double, gpuTime: Double, waiting: Double) {
        cpu.add(preparation, at: frame)
        if gpuTime > 0 { gpu.add(gpuTime, at: frame) }
        queue.add(waiting, at: frame)
    }
}

final class MovieMeasurement: @unchecked Sendable {
    static let shared = MovieMeasurement()
    private let lock = NSLock()
    private var token: UInt64 = 0
    private var sample: FrameTiming?
    func start() -> UInt64 {
        lock.lock()
        defer { lock.unlock() }
        token &+= 1
        sample = FrameTiming()
        return token
    }
    func record(_ id: UInt64, frame: Int, preparation: Double, gpuTime: Double, waiting: Double) {
        lock.lock()
        defer { lock.unlock() }
        guard id == token else { return }
        sample?.record(frame: frame, preparation: preparation, gpuTime: gpuTime, waiting: waiting)
    }
    func snapshot() -> FrameTiming? {
        lock.lock()
        defer { lock.unlock() }
        return sample
    }
    func clear() {
        lock.lock()
        defer { lock.unlock() }
        token &+= 1
        sample = nil
    }
}
