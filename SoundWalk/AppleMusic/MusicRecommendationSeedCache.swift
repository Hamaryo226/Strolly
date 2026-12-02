import Foundation

/// 同じおすすめ再生の中で、曲の候補を作るカタログ情報を共有する。
@MainActor
final class MusicRecommendationSeedCache<Value: Sendable> {
    typealias Load = @MainActor () async -> (value: Value, isComplete: Bool)?

    private let freshFor: Duration
    private let now: () -> ContinuousClock.Instant
    private var generation: UInt64 = 0
    private var saved: (value: Value, expires: ContinuousClock.Instant)?
    private var pending: Task<Value?, Never>?

    // 補充した10曲を自然に聴いた後も、同じ起点から取得した候補を使えるようにする。
    init(freshFor: Duration = .seconds(3_600), now: @escaping () -> ContinuousClock.Instant = { .now }) {
        self.freshFor = freshFor
        self.now = now
    }

    func value(load: @escaping Load) async -> Value? {
        guard !Task.isCancelled else { return nil }
        if let saved, now() < saved.expires { return saved.value }
        saved = nil
        let version = generation
        let task: Task<Value?, Never>
        if let pending {
            task = pending
        } else {
            task = Task(priority: .utility) { [weak self] in
                let result = await load()
                guard let self, generation == version, !Task.isCancelled else { return nil }
                pending = nil
                if let result, result.isComplete { saved = (result.value, now().advanced(by: freshFor)) }
                return result?.value
            }
            pending = task
        }
        let result = await task.value
        guard generation == version, !Task.isCancelled else { return nil }
        return result
    }

    func cancelPending() {
        generation &+= 1
        pending?.cancel()
        pending = nil
    }

    func reset() {
        cancelPending()
        saved = nil
    }
}
