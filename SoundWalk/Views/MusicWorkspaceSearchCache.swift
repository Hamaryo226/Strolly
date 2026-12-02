import Foundation

/// 音楽タブが持つ、直近の検索結果。検索を閉じたり範囲を切り替えたりしても、短時間だけ使い回す。
@MainActor
final class MusicWorkspaceSearchCache {
    struct Input: Hashable, Sendable {
        let term: String
        let scope: MusicSearchScope
    }

    struct Query: Hashable, Sendable {
        let input: Input
        let libraryRevision: UInt64?
    }

    private var results = Responses<MusicWorkspaceSearchResults>()
    private var suggestions = Responses<[MusicSearchSuggestions.Term]>()
    private let requests = SharedMusicRequests<Query, MusicWorkspaceSearchResults>(idleDelay: .milliseconds(650))
    private let suggestionRequests = SharedMusicRequests<Query, [MusicSearchSuggestions.Term]>(idleDelay: .milliseconds(650))
    private var latestQuery: Query?
    private var latestSuggestionQuery: Query?

    func result(for query: Query) -> MusicWorkspaceSearchResults? { results.value(for: query) }
    func terms(for query: Query) -> [MusicSearchSuggestions.Term]? { suggestions.value(for: query) }

    func isLoading(_ query: Query) -> Bool { requests.isRunning(query) }
    func isLoadingTerms(_ query: Query) -> Bool { suggestionRequests.isRunning(query) }

    func loadResult(for query: Query, load: @escaping @MainActor () async throws -> MusicWorkspaceSearchResults) async throws
        -> MusicWorkspaceSearchResults {
        try Task.checkCancellation()
        if let cached = result(for: query) { return cached }
        // 打ち直しで戻れるよう、現在と直前の問い合わせを最長で待機期限まで残す。
        // ライブラリが同期された場合は、以前の世代の問い合わせをすぐに止める。
        let previous = latestQuery
        latestQuery = query
        requests.cancel { running in
            guard running != query else { return false }
            let outdated = running.input.scope == query.input.scope && running.libraryRevision != query.libraryRevision
            return running != previous || outdated
        }
        return try await requests.value(for: query) { [weak self] in
            let result = try await load()
            try Task.checkCancellation()
            self?.results.store(result, for: query)
            return result
        }
    }

    func discardResult(for query: Query) {
        requests.cancel { $0 == query }
        results.entries[query] = nil
    }

    func loadTerms(for query: Query, load: @escaping @MainActor () async throws -> [MusicSearchSuggestions.Term]) async throws
        -> [MusicSearchSuggestions.Term] {
        try Task.checkCancellation()
        if let cached = terms(for: query) { return cached }
        let previous = latestSuggestionQuery
        latestSuggestionQuery = query
        suggestionRequests.cancel { $0 != query && $0 != previous }
        return try await suggestionRequests.value(for: query) { [weak self] in
            let terms = try await load()
            try Task.checkCancellation()
            self?.suggestions.store(terms, for: query)
            return terms
        }
    }

    func cancelPendingSuggestions() {
        latestSuggestionQuery = nil
        suggestionRequests.cancel { _ in true }
    }

    func cancelPendingSearches() {
        latestQuery = nil
        requests.cancel { _ in true }
        cancelPendingSuggestions()
    }

    func clear() {
        cancelPendingSearches()
        results.entries.removeAll()
        suggestions.entries.removeAll()
    }

    private struct Responses<Value> {
        var entries: [Query: (value: Value, validUntil: ContinuousClock.Instant)] = [:]

        func value(for query: Query) -> Value? {
            guard let entry = entries[query], entry.validUntil > .now else { return nil }
            return entry.value
        }

        mutating func store(_ value: Value, for query: Query) {
            let now = ContinuousClock.now
            entries = entries.filter { key, entry in
                guard entry.validUntil > now else { return false }
                return query.input.scope != .library || key.input.scope != .library || key.libraryRevision == query.libraryRevision
            }
            entries[query] = (value, now.advanced(by: .seconds(60)))
            if entries.count > 8, let oldest = entries.min(by: { $0.value.validUntil < $1.value.validUntil })?.key {
                entries[oldest] = nil
            }
        }
    }
}

/// 応答ごとに分類と重複除去を済ませる。入力欄や検索条件が描画されるたびに同じ配列を作り直さない。
struct MusicWorkspaceSearchResults: Sendable {
    struct Group: Sendable {
        let items: [MusicShelfItem]
        let preview: [MusicShelfItem]
    }

    let featured: MusicShelfItem?
    let featuredTitles: Set<String>
    let categories: [SearchCategory]
    let groups: [SearchCategory: Group]
    var isEmpty: Bool { featured == nil && categories.isEmpty }

    init(_ results: MusicSearchResults, normalize: (String) -> String) {
        let featured = results.top.first
        self.featured = featured
        featuredTitles = Set(results.top.map { normalize($0.title) })
        let order: [(SearchCategory, MusicShelfItem.Kind)] = [
            (.songs, .song), (.artists, .artist), (.albums, .album), (.playlists, .playlist), (.stations, .station)
        ]
        var groups: [SearchCategory: Group] = [:]
        for (category, kind) in order {
            var seen = Set<String>()
            let items = (results.items(in: category) + results.top.filter { $0.kind == kind })
                .filter { seen.insert($0.id).inserted }
            guard !items.isEmpty else { continue }
            let preview = items.lazy.filter { $0.id != featured?.id || $0.kind != featured?.kind }.prefix(3)
            groups[category] = Group(items: items, preview: Array(preview))
        }
        self.groups = groups
        categories = order.map(\.0).filter { groups[$0] != nil }
    }
}
