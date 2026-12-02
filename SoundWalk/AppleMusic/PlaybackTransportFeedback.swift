import Observation

/// 操作直後の表示を、プレイヤーで確認した状態へ引き継ぐ。
@MainActor
@Observable
final class PlaybackTransportFeedback {
    struct Request: Equatable {
        fileprivate let generation: UInt64
    }

    private(set) var observed: Bool?
    private(set) var optimistic: Bool?
    @ObservationIgnored private var generation: UInt64 = 0
    @ObservationIgnored private var pending: Request?
    @ObservationIgnored private var finished = false
    @ObservationIgnored private var timeout: Task<Void, Never>?
    private let waitForConfirmation: Duration

    init(observed: Bool? = nil, waitForConfirmation: Duration = .seconds(2)) {
        self.observed = observed
        self.waitForConfirmation = waitForConfirmation
    }

    func begin(playing: Bool) -> Request {
        generation &+= 1
        let request = Request(generation: generation)
        pending = request
        optimistic = playing
        finished = false
        timeout?.cancel()
        timeout = Task { [weak self, waitForConfirmation] in
            do { try await Task.sleep(for: waitForConfirmation) }
            catch { return }
            guard let self, pending == request else { return }
            clear()
        }
        return request
    }

    func observe(playing: Bool?) {
        if observed != playing { observed = playing }
        settleIfConfirmed()
    }

    func complete(_ request: Request, succeeded: Bool) {
        guard pending == request else { return }
        if succeeded {
            finished = true
            settleIfConfirmed()
        } else {
            clear()
        }
    }

    private func settleIfConfirmed() {
        // 前の操作で同じ状態になっていても、最後の操作を送るまでは表示を維持する。
        if finished, let optimistic, observed == optimistic { clear() }
    }

    private func clear() {
        pending = nil
        optimistic = nil
        finished = false
        timeout?.cancel()
        timeout = nil
    }
}
