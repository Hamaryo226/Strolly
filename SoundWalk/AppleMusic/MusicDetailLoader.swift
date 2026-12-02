/// 音楽の詳細データを、項目数と有効期間を制限して再利用する。
@MainActor
final class MusicDetailLoader<Key: Hashable & Sendable, Value: Sendable> {
    private struct Cached {
        let value: Value
        let expiresAt: ContinuousClock.Instant
    }

    private var cache: MusicDetailCache<Key, Cached>
    private let requests = SharedMusicRequests<Key, Value>()
    private let freshFor: Duration
    private let keepsExpiredValues: Bool
    private let cost: (Value) -> Int
    private var cacheGeneration: UInt64 = 0

    init(countLimit: Int, costLimit: Int, freshFor: Duration, keepsExpiredValues: Bool = false,
         cost: @escaping (Value) -> Int) {
        cache = MusicDetailCache(countLimit: countLimit, costLimit: costLimit)
        self.freshFor = freshFor
        self.keepsExpiredValues = keepsExpiredValues
        self.cost = cost
    }

    func cachedValue(for key: Key, includingExpired: Bool = false) -> Value? {
        guard let cached = cache.value(for: key) else { return nil }
        guard includingExpired || cached.expiresAt > .now else {
            if !keepsExpiredValues { cache.remove(key) }
            return nil
        }
        return cached.value
    }

    func discardCachedValues() {
        cacheGeneration &+= 1
        cache.removeAll()
    }

    func value(for key: Key, remainingFreshness: Duration? = nil,
               load: @escaping @MainActor () async throws -> Value) async throws -> Value {
        try Task.checkCancellation()
        if let cached = cachedValue(for: key) { return cached }
        return try await requests.value(for: key) { [self] in
            if let cached = cachedValue(for: key) { return cached }
            let generation = cacheGeneration
            let value = try await load()
            try Task.checkCancellation()
            if generation == cacheGeneration {
                let expiresAt = ContinuousClock.now.advanced(by: remainingFreshness ?? freshFor)
                cache.insert(Cached(value: value, expiresAt: expiresAt), for: key, cost: cost(value))
            }
            return value
        }
    }
}
