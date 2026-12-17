import Foundation

/// One request at a time. A late Photos result must not finish the next
/// request, even when retrying the same asset after a cancellation.
struct MediaImportQueue<Item> {
    struct Request {
        let id = UUID()
        let item: Item
    }

    private(set) var current: Request?
    private var pending = ArraySlice<Item>()
    private(set) var total = 0
    private(set) var failed = 0
    private(set) var stopped = false

    var busy: Bool { current != nil }
    var position: Int { total - pending.count }

    mutating func begin(_ items: [Item]) {
        guard !busy, !items.isEmpty else { return }
        total = items.count
        failed = 0
        stopped = false
        pending = items[...]
        current = Request(item: pending.removeFirst())
    }

    mutating func finish(_ id: UUID, success: Bool) {
        guard current?.id == id else { return }
        if !success { failed += 1 }
        current = pending.popFirst().map { Request(item: $0) }
    }

    /// A library write that has already started must settle before retry,
    /// otherwise the same item could be saved twice.
    mutating func stop(finishingWrite: Bool = false) {
        guard busy else { return }
        stopped = true
        total = position
        pending = []
        if !finishingWrite { current = nil }
    }
}
