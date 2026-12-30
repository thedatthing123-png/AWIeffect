import Foundation

/// Document mutations are deferred only while the contact could still be a tap,
/// a color hold or the first finger of a navigation gesture.
struct DrawContact {
    enum Phase { case pending, sampling, drawing }
    private(set) var phase: Phase
    let start: CGPoint
    private(set) var canHold: Bool

    init(at location: CGPoint, picker: Bool, hold: Bool, pencil: Bool) {
        start = location
        canHold = hold && !pencil && !picker
        phase = picker ? .sampling : (pencil ? .drawing : .pending)
    }

    /// True on the one transition that starts the real stroke.
    mutating func move(to location: CGPoint) -> Bool {
        guard phase == .pending else { return false }
        let distance = hypot(location.x - start.x, location.y - start.y)
        guard distance >= (canHold ? 8 : 4) else { return false }
        phase = .drawing
        canHold = false
        return true
    }

    mutating func hold() -> Bool {
        guard phase == .pending, canHold else { return false }
        phase = .sampling
        canHold = false
        return true
    }
}

/// Only the final lift may resolve a history shortcut. An excursion invalidates
/// the entire sequence, even if the fingers move back to their original points.
struct DrawFingerSequence<Key: Hashable> {
    enum Action { case undo, redo }
    private var starts: [Key: CGPoint] = [:]
    private var firstDown: TimeInterval = 0
    private var eligible = true
    private var lifting = false
    private(set) var ids: [Key] = []

    mutating func add(_ id: Key, at p: CGPoint, time: TimeInterval) {
        if ids.isEmpty { self = Self(); firstDown = time }
        guard starts[id] == nil else { return }
        starts[id] = p
        ids.append(id)
        if lifting || ids.count > 3 || time - firstDown > 0.12 { eligible = false }
    }

    mutating func update(_ id: Key, at p: CGPoint) {
        guard let origin = starts[id] else { return }
        if hypot(p.x - origin.x, p.y - origin.y) > 1.5 { eligible = false }
    }

    mutating func disallowHistory() { eligible = false }

    mutating func lift(_ id: Key, at p: CGPoint, time: TimeInterval) -> Action? {
        guard ids.contains(id) else { return nil }
        update(id, at: p)
        lifting = true
        ids.removeAll { $0 == id }
        guard ids.isEmpty, eligible, time - firstDown <= 0.26 else { return nil }
        switch starts.count {
        case 2: return .undo
        case 3: return .redo
        default: return nil
        }
    }
}

/// A sample is associated with the exact contact and the document state that
/// requested it. A stale completion cannot restore an old tool or color.
struct DrawSampleTicket {
    private(set) var generation: UInt64 = 0
    mutating func invalidate() { generation &+= 1 }
    func accepts(_ ticket: UInt64) -> Bool { generation == ticket }

    static func straightRGB(_ r: UInt8, _ g: UInt8, _ b: UInt8, _ a: UInt8) -> SIMD3<Double>? {
        guard a != 0 else { return nil }
        return SIMD3(Double(min(r, a)), Double(min(g, a)), Double(min(b, a))) / Double(a)
    }
}
