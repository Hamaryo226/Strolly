import Foundation

/// 履歴に仮表示した収録アルバムの照会をまとめる。
@MainActor
final class MusicRecentAlbumRequests {
    struct Key: Hashable {
        let trackID: String
        let isFromLibrary: Bool
    }

    private struct Request {
        let key: Key
        let load: @MainActor () async -> Void
    }

    private var pending: [Request] = []
    private var running: Set<Key> = []
    private let concurrencyLimit = 2

    func enqueue(_ key: Key, load: @escaping @MainActor () async -> Void) {
        guard !running.contains(key) else { return }
        // 同じ曲を再度聴いた場合も、履歴の先頭に近いものから調べる。
        pending.removeAll { $0.key == key }
        pending.append(Request(key: key, load: load))
        startAvailableRequests()
    }

    func discardPending(where shouldDiscard: (Key) -> Bool) {
        pending.removeAll { shouldDiscard($0.key) }
    }

    private func startAvailableRequests() {
        while running.count < concurrencyLimit, let request = pending.popLast() {
            running.insert(request.key)
            Task(priority: .utility) {
                await request.load()
                running.remove(request.key)
                startAvailableRequests()
            }
        }
    }
}
