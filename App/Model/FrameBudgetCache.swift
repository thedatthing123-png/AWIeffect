/// Caller holds the engine lock. Both limits matter for mixed-resolution projects.
struct FrameBudgetCache<Key: Hashable, Value> {
    private let budget: Int
    private let limit: Int
    private var values: [Key: (value: Value, bytes: Int)] = [:]
    private var order: [Key] = []
    private(set) var used = 0

    init(bytes: Int, entries: Int) {
        budget = max(0, bytes)
        limit = max(0, entries)
    }

    mutating func lookup(_ key: Key) -> Value? {
        guard let hit = values[key] else { return nil }
        if order.last != key {
            order.removeAll { $0 == key }
            order.append(key)
        }
        return hit.value
    }

    mutating func store(_ value: Value, key: Key, cost: Int) {
        if let previous = values.removeValue(forKey: key) {
            used -= previous.bytes
            order.removeAll { $0 == key }
        }
        guard limit > 0, cost >= 0, cost <= budget else { return }
        while used > budget - cost || order.count >= limit {
            let oldest = order.removeFirst()
            used -= values.removeValue(forKey: oldest)?.bytes ?? 0
        }
        values[key] = (value, cost)
        order.append(key)
        used += cost
    }

    mutating func removeAll() {
        values.removeAll()
        order.removeAll()
        used = 0
    }
}
