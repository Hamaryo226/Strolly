import Foundation

/// 同じ項目を待っている画面で、実行中の問い合わせを共有する。
@MainActor
final class SharedMusicRequests<Key: Hashable & Sendable, Value: Sendable> {
    private typealias Listener = CheckedContinuation<Value, Error>

    private final class Flight {
        let id = UUID()
        var listeners: [UUID: Listener] = [:]
        var load: Task<Void, Never>?
        var expiry: Task<Void, Never>?
    }

    private var flights: [Key: Flight] = [:]
    private let idleDelay: Duration

    init(idleDelay: Duration = .zero) { self.idleDelay = idleDelay }

    func isRunning(_ key: Key) -> Bool { flights[key] != nil }

    func value(for key: Key, load: @escaping @MainActor () async throws -> Value) async throws -> Value {
        let listenerID = UUID()
        let value = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (listener: Listener) in
                guard !Task.isCancelled else {
                    listener.resume(throwing: CancellationError())
                    return
                }
                if let flight = flights[key] {
                    flight.expiry?.cancel()
                    flight.expiry = nil
                    flight.listeners[listenerID] = listener
                    return
                }

                let flight = Flight()
                flight.listeners[listenerID] = listener
                flights[key] = flight
                let id = flight.id
                flight.load = Task { [weak self] in
                    let result: Result<Value, Error>
                    do {
                        try Task.checkCancellation()
                        result = .success(try await load())
                    } catch {
                        result = .failure(error)
                    }
                    self?.finish(key, id: id, result: result)
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.remove(listenerID, from: key) }
        }
        try Task.checkCancellation()
        return value
    }

    func cancel(where matches: (Key) -> Bool) {
        for key in flights.keys.filter(matches) { cancel(key) }
    }

    private func remove(_ listenerID: UUID, from key: Key) {
        guard let flight = flights[key], let listener = flight.listeners.removeValue(forKey: listenerID) else { return }
        listener.resume(throwing: CancellationError())
        guard flight.listeners.isEmpty else { return }

        guard idleDelay > .zero else {
            cancel(key)
            return
        }
        // 検索は、文字を打ち直して同じ入力に戻る間だけ通信を残せる。
        let id = flight.id
        let delay = idleDelay
        flight.expiry = Task { [weak self] in
            do { try await Task.sleep(for: delay) }
            catch { return }
            guard let self, let flight = self.flights[key], flight.id == id, flight.listeners.isEmpty else { return }
            self.cancel(key)
        }
    }

    private func finish(_ key: Key, id: UUID, result: Result<Value, Error>) {
        guard let flight = flights[key], flight.id == id else { return }
        flights[key] = nil
        flight.expiry?.cancel()
        for listener in flight.listeners.values { listener.resume(with: result) }
    }

    private func cancel(_ key: Key) {
        guard let flight = flights.removeValue(forKey: key) else { return }
        flight.expiry?.cancel()
        flight.load?.cancel()
        for listener in flight.listeners.values { listener.resume(throwing: CancellationError()) }
    }
}
