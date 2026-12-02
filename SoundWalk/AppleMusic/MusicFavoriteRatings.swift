import Foundation

/// 同じライブラリ状態の間は、曲ごとに評価と取得中のリクエストを共有する。
@MainActor
final class MusicFavoriteRatings {
    typealias Fetch = @MainActor (Set<String>) async throws -> Set<String>
    private typealias Request = Task<Set<String>, Error>

    private let countLimit: Int
    private var known: MusicDetailCache<String, Bool>
    private var requestForSong: [String: UUID] = [:]
    private var requests: [UUID: Request] = [:]
    private var generation: UInt64 = 0

    init(countLimit: Int = 2_048) {
        self.countLimit = countLimit
        known = MusicDetailCache(countLimit: countLimit)
    }

    func invalidate() {
        generation &+= 1
        for request in requests.values { request.cancel() }
        requests.removeAll()
        requestForSong.removeAll()
        known = MusicDetailCache(countLimit: countLimit)
    }

    func favorites(in ids: Set<String>, fetch: @escaping Fetch) async throws -> Set<String> {
        try Task.checkCancellation()
        let version = generation
        var favorites: Set<String> = []
        var missing: Set<String> = []
        var waiting: [UUID: Request] = [:]
        for id in ids {
            if let value = known.value(for: id) {
                if value { favorites.insert(id) }
            } else if let key = requestForSong[id], let request = requests[key] {
                waiting[key] = request
            } else {
                missing.insert(id)
            }
        }
        if !missing.isEmpty {
            let key = UUID()
            waiting[key] = startRequest(key, ids: missing, generation: version, fetch: fetch)
        }
        for request in waiting.values {
            favorites.formUnion(try await request.value)
            try Task.checkCancellation()
        }
        guard generation == version else { throw CancellationError() }
        return favorites.intersection(ids)
    }

    private func startRequest(_ key: UUID, ids: Set<String>, generation version: UInt64, fetch: @escaping Fetch) -> Request {
        let request = Task {
            defer {
                requests[key] = nil
                if generation == version {
                    for id in ids { requestForSong[id] = nil }
                }
            }
            let favorites = try await fetch(ids)
            try Task.checkCancellation()
            guard generation == version else { throw CancellationError() }
            for id in ids { known.insert(favorites.contains(id), for: id) }
            return favorites
        }
        requests[key] = request
        for id in ids { requestForSong[id] = key }
        return request
    }
}
