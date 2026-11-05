import Foundation
import MusicKit
import SoundWalkCore

/// 条件のないおすすめは、聴取履歴とアカウントの傾向に、普段と違う曲を混ぜて選ぶ。
@MainActor
enum TenkunRecommendations {
    struct Mix {
        let songs: [Song]
        let recordArtists: [String]
        let accountSources: [String]
    }

    static func mix(avoiding proposals: [TrackInfo]) async -> Mix {
        let now = Date()
        let month = Calendar.current.date(byAdding: .day, value: -30, to: now) ?? now
        let halfYear = Calendar.current.date(byAdding: .day, value: -180, to: now) ?? month
        let history = [
            TenkunRecords.plays(from: month, to: .distantFuture, limit: 300),
            TenkunRecords.plays(from: halfYear, to: month, limit: 400),
            TenkunRecords.plays(from: .distantPast, to: halfYear, limit: 500)
        ]

        async let recentlyPlayed = recentSongs()
        async let library = librarySongs()
        async let personal = personalSongs()
        async let discovery = discoverySongs()

        var seedKeys = Set<String>()
        let recordArtists = history.compactMap { period in
            sampleArtist(in: period.map(\.artist), excluding: &seedKeys)
        }
        async let recordCandidates = songs(around: recordArtists)

        let (recent, saved) = await (recentlyPlayed, library)
        let accountArtists = [recent, saved].compactMap { collection in
            sampleArtist(in: collection.map(\.artistName), excluding: &seedKeys)
        }
        async let accountCandidates = songs(around: accountArtists)
        let (fromHistory, fromAccount, recommendations, exploration) = await (recordCandidates, accountCandidates, personal, discovery)
        let recentIDs = Set(history[0].prefix(80).map(\.trackID)).union(recent.prefix(40).map { $0.id.rawValue })
        let recentKeys = Set(history[0].prefix(80).map { songKey($0.title, artist: $0.artist) })
            .union(recent.prefix(40).map { songKey($0.title, artist: $0.artistName) })
        let proposedKeys = Set(proposals.map { songKey($0.title, artist: $0.artist) })
        let picked = pick(
            pools: [fromHistory, fromAccount, recommendations, exploration],
            excludingIDs: recentIDs, excludingKeys: recentKeys, previouslyProposed: proposedKeys
        )

        var accountSources: [String] = []
        if !recent.isEmpty { accountSources.append("最近の再生") }
        if !saved.isEmpty { accountSources.append("ライブラリ") }
        if !recommendations.isEmpty { accountSources.append("あなたへのおすすめ") }
        return Mix(songs: picked, recordArtists: recordArtists, accountSources: accountSources)
    }

    /// 再生数の多い人も候補にしつつ、上位の同じ人ばかりを毎回選ばない。
    private static func sampleArtist(in names: [String], excluding used: inout Set<String>) -> String? {
        let groups = Dictionary(grouping: names, by: MusicTextMatching.normalized)
        let ranked = groups.filter { !$0.key.isEmpty && !used.contains($0.key) }
            .sorted { left, right in
                left.value.count == right.value.count ? left.key < right.key : left.value.count > right.value.count
            }
        guard let seed = ranked.prefix(12).randomElement(), let name = seed.value.first else { return nil }
        used.insert(seed.key)
        return name
    }

    private static func songs(around names: [String]) async -> [Song] {
        await withTaskGroup(of: [Song].self) { group in
            for name in names {
                group.addTask {
                    guard let artist = await TenkunCatalog.artist(named: name),
                          MusicTextMatching.normalized(artist.name) == MusicTextMatching.normalized(name) else { return [] }
                    let own = Array(artist.topSongs ?? []).shuffled().prefix(6)
                    guard let neighbor = (artist.similarArtists ?? []).prefix(8).randomElement() else { return Array(own) }
                    let related = if let songs = neighbor.topSongs { songs } else { (try? await neighbor.with([.topSongs]))?.topSongs }
                    return Array(own) + Array((related ?? []).shuffled().prefix(8))
                }
            }
            var songs: [Song] = []
            for await result in group { songs.append(contentsOf: result) }
            return songs
        }
    }

    private static func recentSongs() async -> [Song] {
        var request = MusicRecentlyPlayedRequest<Song>()
        request.limit = 50
        return Array((try? await request.response())?.items ?? [])
    }

    private static func librarySongs() async -> [Song] {
        var request = MusicLibraryRequest<Song>()
        request.limit = 100
        return Array((try? await request.response())?.items ?? [])
    }

    private static func personalSongs() async -> [Song] {
        var request = MusicPersonalRecommendationsRequest()
        request.limit = 8
        guard let response = try? await request.response() else { return [] }
        let playlists = response.recommendations.flatMap { $0.playlists }.shuffled().prefix(3)
        let albums = response.recommendations.flatMap { $0.albums }.shuffled().prefix(2)
        return await withTaskGroup(of: [Song].self) { group in
            for playlist in playlists {
                group.addTask { songItems((try? await playlist.with([.tracks]))?.tracks) }
            }
            for album in albums {
                group.addTask { songItems((try? await album.with([.tracks]))?.tracks) }
            }
            var songs: [Song] = []
            for await result in group { songs.append(contentsOf: result) }
            return songs
        }
    }

    private nonisolated static func songItems(_ tracks: MusicItemCollection<Track>?) -> [Song] {
        (tracks ?? []).compactMap { if case .song(let song) = $0 { song } else { nil } }
    }

    private static func discoverySongs() async -> [Song] {
        let genres = ["インディーポップ", "ジャズ", "ロック", "ソウル", "エレクトロニック", "ヒップホップ",
                      "ラテン", "J-Pop", "K-Pop", "クラシック"]
        let choices = Array(genres.shuffled().prefix(2))
        return await withTaskGroup(of: [Song].self) { group in
            for genre in choices {
                group.addTask { await TenkunCatalog.songs(forMood: genre).songs }
            }
            group.addTask {
                var request = MusicCatalogChartsRequest(kinds: [.mostPlayed], types: [Song.self])
                request.limit = 40
                return Array((try? await request.response())?.songCharts.first?.items ?? [])
            }
            var songs: [Song] = []
            for await result in group { songs.append(contentsOf: result) }
            return songs
        }
    }

    private struct Candidate {
        let song: Song
        let key: String
        let artist: String
        let genre: String?

        init(_ song: Song) {
            self.song = song
            key = songKey(song.title, artist: song.artistName)
            artist = MusicTextMatching.normalized(song.artistName)
            genre = song.genreNames.lazy.map(MusicTextMatching.normalized)
                .first { !$0.isEmpty && $0 != "music" && $0 != "ミュージック" }
        }
    }

    /// 各候補群から交互に抽選し、すでに選んだジャンルは後回しにする。
    static func pick(pools: [[Song]], excludingIDs: Set<String>, excludingKeys: Set<String>,
                     previouslyProposed: Set<String>) -> [Song] {
        let pools = pools.map { pool in
            pool.filter {
                $0.playParameters != nil && MusicLinks.isCatalogID($0.id.rawValue)
                    && !excludingIDs.contains($0.id.rawValue)
            }.map(Candidate.init).filter { !excludingKeys.contains($0.key) }.shuffled()
        }.shuffled()

        var selected: [Song] = []
        var seen = Set<String>()
        var perArtist: [String: Int] = [:]
        var perGenre: [String: Int] = [:]

        // 候補に余裕がある間は前に提案した曲を後回しにする。
        for allowRepeats in [false, true] {
            var queues = pools
            for genreLimit in 1...4 {
                var added = true
                while selected.count < 12, added {
                    added = false
                    for index in queues.indices where selected.count < 12 {
                        guard let next = queues[index].firstIndex(where: { candidate in
                            !seen.contains(candidate.key)
                                && (allowRepeats || !previouslyProposed.contains(candidate.key))
                                && perArtist[candidate.artist, default: 0] < 2
                                && (candidate.genre.map { perGenre[$0, default: 0] < genreLimit } ?? true)
                        }) else { continue }
                        let candidate = queues[index].remove(at: next)
                        selected.append(candidate.song)
                        seen.insert(candidate.key)
                        perArtist[candidate.artist, default: 0] += 1
                        if let genre = candidate.genre { perGenre[genre, default: 0] += 1 }
                        added = true
                    }
                }
            }
        }
        return selected
    }

    private nonisolated static func songKey(_ title: String, artist: String) -> String {
        MusicTextMatching.normalized(title) + "|" + MusicTextMatching.normalized(artist)
    }
}
