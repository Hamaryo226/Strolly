import Combine
import Foundation
import MusicKit
import SoundWalkCore
import SwiftData

/// 自動再生。アプリの中のプレイヤーで、並びの最後の曲になった（次に流れる曲がない）ときに、おすすめの曲を並びの後ろに足す。
/// おすすめは、今の曲と最近聴いた曲から選ぶ（公式の MusicKit だけを使う）:
/// - 今の曲のアーティストに似たアーティストの人気の曲
/// - 今の曲のアーティストの、ほかの人気の曲
/// - 最近よく聴いているアーティストの人気の曲
/// 今の曲のジャンルと同じ曲を先に選び、最近聴いた曲・並びにある曲は入れない
@MainActor
final class AutoPlay {
    static let shared = AutoPlay()
    /// 設定のキー（入っていなければオン）
    static let key = "autoPlayRecommendations"

    static var isEnabled: Bool {
        UserDefaults.standard.object(forKey: key) as? Bool ?? true
    }

    /// 一度に足す曲の数
    private static let batch = 10

    private var player: ApplicationMusicPlayer { .shared }
    private var queueObserver: AnyCancellable?
    /// 最後の曲かどうかを見た、今の曲（並びの中の位置）
    private var checkedEntryID: String?
    private var task: Task<Void, Never>?
    private var pendingCheck: Task<Void, Never>?

    /// 起動したときに呼ぶ。並びが変わるたびに、最後の曲になっていないか見る
    func start() {
        guard queueObserver == nil else { return }
        queueObserver = player.queue.objectWillChange.sink { [weak self] _ in
            // 変わる直前に呼ばれるので、変わり終えてから見る（続けて変わったときは1回にまとめる）
            Task { @MainActor in self?.scheduleCheck() }
        }
    }

    private func scheduleCheck() {
        pendingCheck?.cancel()
        pendingCheck = Task {
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled else { return }
            check()
        }
    }

    /// 今の曲が並びの最後なら、おすすめを足す（同じ曲では1回だけ）
    private func check() {
        guard Self.isEnabled, AppleMusicCatalog.isAuthorized,
              let current = player.queue.currentEntry, current.id != checkedEntryID,
              case .song(let song)? = current.item else { return }
        checkedEntryID = current.id
        // くり返し再生にしているときは、続きを足さない
        if let mode = player.state.repeatMode, mode != .none { return }
        let entries = Array(player.queue.entries)
        guard entries.last?.id == current.id else { return }
        let inQueue = Set(entries.compactMap { entry -> String? in
            if case .song(let s)? = entry.item { return s.id.rawValue }
            return nil
        })
        task?.cancel()
        task = Task {
            let songs = await Recommender.songs(after: song, count: Self.batch, excluding: inQueue)
            // 選んでいる間に曲が変わった・並びが足されたなら、やめる
            guard !Task.isCancelled, !songs.isEmpty, player.queue.currentEntry?.id == current.id,
                  Array(player.queue.entries).last?.id == current.id else { return }
            do {
                try await player.queue.insert(songs, position: .tail)
                AppEventLog.record("autoPlay", "added=\(songs.count)")
            } catch {
                AppEventLog.record("autoPlay", "failed")
            }
        }
    }
}

/// おすすめの曲を選ぶ
@MainActor
enum Recommender {
    static func songs(after seed: Song, count: Int, excluding inQueue: Set<String>) async -> [Song] {
        let recent = recentPlays(limit: 80)
        var excluded = inQueue.union(recent.map(\.trackID))
        excluded.insert(seed.id.rawValue)
        let seedGenres = Set(seed.genreNames.filter { $0 != "ミュージック" && $0 != "Music" })

        // 今の曲のアーティスト（カタログの曲なら、曲からたどる。ライブラリだけの曲は名前で探す）
        let seedArtist = await artist(of: seed)
        var groups: [[Song]] = []

        if let seedArtist {
            // 似たアーティスト（4人まで）の人気の曲
            let similar = Array((seedArtist.similarArtists ?? []).prefix(4))
            let similarSongs = await withTaskGroup(of: [Song].self) { group in
                for artist in similar {
                    group.addTask { await topSongs(of: artist) }
                }
                var all: [[Song]] = []
                for await songs in group { all.append(songs) }
                return all
            }
            for songs in similarSongs { groups.append(pick(songs, 3, excluded: excluded, genres: seedGenres)) }
            // 同じアーティストの、ほかの人気の曲
            groups.append(pick(Array(seedArtist.topSongs ?? []), 2, excluded: excluded, genres: []))
        }

        // 最近よく聴いているアーティスト（今の曲のアーティストのほかに2人）の人気の曲
        let seedName = seedArtist?.name ?? seed.artistName
        // 名前で探すと別の人に当たることがあるので、記録した曲（カタログの曲）からアーティストをたどる
        let favorites = Dictionary(grouping: recent.filter { MusicLinks.isCatalogID($0.trackID) }, by: \.artist)
            .filter { !$0.key.isEmpty && !MusicTextMatching.matches($0.key, seedName) }
            .sorted { $0.value.count > $1.value.count }
            .prefix(2).compactMap { $0.value.first?.trackID }
        for trackID in favorites {
            guard let artist = await artist(ofTrack: trackID) else { continue }
            // 好きなアーティストでも、今の曲とジャンルが違う曲は入れない（曲調が急に変わらないように）
            let songs = await topSongs(of: artist).filter { seedGenres.isEmpty || !seedGenres.isDisjoint(with: $0.genreNames) }
            groups.append(pick(songs, 2, excluded: excluded, genres: seedGenres))
        }

        // それぞれから順に1曲ずつ取り、同じ曲（別の版を含む）を除く
        var result: [Song] = []
        var seenTitles = Set<String>()
        var queues = groups.map { $0[...] }
        while result.count < count, queues.contains(where: { !$0.isEmpty }) {
            for i in queues.indices where result.count < count {
                guard let song = queues[i].popFirst() else { continue }
                let key = MusicTextMatching.normalized(song.title) + "|" + MusicTextMatching.normalized(song.artistName)
                guard !excluded.contains(song.id.rawValue), seenTitles.insert(key).inserted else { continue }
                excluded.insert(song.id.rawValue)
                result.append(song)
            }
        }
        return result
    }

    /// 曲の中から n 曲を選ぶ（ジャンルが同じ曲を先に、その中は混ぜて）
    private static func pick(_ songs: [Song], _ n: Int, excluded: Set<String>, genres: Set<String>) -> [Song] {
        let fresh = songs.filter { !excluded.contains($0.id.rawValue) }.shuffled()
        guard !genres.isEmpty else { return Array(fresh.prefix(n)) }
        let same = fresh.filter { !genres.isDisjoint(with: $0.genreNames) }
        let other = fresh.filter { genres.isDisjoint(with: $0.genreNames) }
        return Array((same + other).prefix(n))
    }

    private static func artist(of song: Song) async -> Artist? {
        if MusicLinks.isCatalogID(song.id.rawValue),
           let detailed = try? await song.with([.artists]), let first = detailed.artists?.first {
            return try? await first.with([.similarArtists, .topSongs])
        }
        return await searchArtist(song.artistName)
    }

    /// カタログの曲からアーティストをたどる
    private static func artist(ofTrack trackID: String) async -> Artist? {
        let request = MusicCatalogResourceRequest<Song>(matching: \.id, equalTo: MusicItemID(trackID))
        guard let song = try? await request.response().items.first,
              let first = (try? await song.with([.artists]))?.artists?.first else { return nil }
        return try? await first.with([.topSongs])
    }

    private static func searchArtist(_ name: String) async -> Artist? {
        var request = MusicCatalogSearchRequest(term: name, types: [Artist.self])
        request.limit = 3
        guard let found = try? await request.response().artists,
              let artist = found.first(where: { MusicTextMatching.matches($0.name, name) }) ?? found.first else { return nil }
        return try? await artist.with([.similarArtists, .topSongs])
    }

    private nonisolated static func topSongs(of artist: Artist) async -> [Song] {
        if let songs = artist.topSongs { return Array(songs) }
        return Array((try? await artist.with([.topSongs]))?.topSongs ?? [])
    }

    /// 最近記録した曲（新しい順）
    private static func recentPlays(limit: Int) -> [(trackID: String, artist: String)] {
        guard let container = RecordStore.container else { return [] }
        let processed = TrackPlayStatus.processed.rawValue
        var descriptor = FetchDescriptor<TrackPlayRecord>(predicate: #Predicate { $0.statusRaw == processed },
                                                          sortBy: [SortDescriptor(\.observedAt, order: .reverse)])
        descriptor.fetchLimit = limit
        return ((try? container.mainContext.fetch(descriptor)) ?? []).map { ($0.trackID, $0.artist) }
    }
}
