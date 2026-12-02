/// Keeps recently used details within both an entry limit and a budget for nested items.
struct MusicDetailCache<Key: Hashable, Value> {
    private struct Entry {
        let value: Value
        let cost: Int
        var previous: Key?
        var next: Key?
    }

    private let countLimit: Int
    private let costLimit: Int
    private var entries: [Key: Entry] = [:]
    private var totalCost = 0
    private var leastRecent: Key?
    private var mostRecent: Key?

    init(countLimit: Int, costLimit: Int = .max) {
        precondition(countLimit > 0 && costLimit > 0)
        self.countLimit = countLimit
        self.costLimit = costLimit
    }

    func contains(_ key: Key) -> Bool { entries[key] != nil }
    func peek(_ key: Key) -> Value? { entries[key]?.value }

    func firstMatch<Result>(_ match: (Value) -> Result?) -> Result? {
        for entry in entries.values {
            if let result = match(entry.value) { return result }
        }
        return nil
    }

    mutating func value(for key: Key) -> Value? {
        guard let entry = entries[key] else { return nil }
        if mostRecent != key {
            remove(key)
            append(entry.value, for: key, cost: entry.cost)
        }
        return entry.value
    }

    mutating func insert(_ value: Value, for key: Key, cost: Int = 1) {
        precondition(cost >= 0)
        remove(key)
        guard cost <= costLimit else { return }
        while let oldest = leastRecent, entries.count >= countLimit || totalCost > costLimit - cost {
            remove(oldest)
        }
        append(value, for: key, cost: cost)
    }

    mutating func remove(_ key: Key) {
        guard let entry = entries.removeValue(forKey: key) else { return }
        if let previous = entry.previous { entries[previous]?.next = entry.next }
        else { leastRecent = entry.next }
        if let next = entry.next { entries[next]?.previous = entry.previous }
        else { mostRecent = entry.previous }
        totalCost -= entry.cost
    }

    mutating func removeAll() {
        entries.removeAll()
        totalCost = 0
        leastRecent = nil
        mostRecent = nil
    }

    private mutating func append(_ value: Value, for key: Key, cost: Int) {
        entries[key] = Entry(value: value, cost: cost, previous: mostRecent, next: nil)
        if let mostRecent { entries[mostRecent]?.next = key }
        else { leastRecent = key }
        mostRecent = key
        totalCost += cost
    }
}
