import Foundation
import MusicKit
import SoundWalkCore
import SwiftData

/// Appleの個人向け候補に、端末内の短期・長期の傾向と発売日を重ねる。
/// 再生や評価の書き込みは行わない。取得できなかった情報を好みとして推測しない。
enum MusicPersonalRecommendations {
    private struct Profile: Sendable {
        var artists: [String: Double]
        var names: [String: String]
        var genres: [String: Double] = [:]
        var knownKeys: Set<String>
        var recentKeys: Set<String>
        var lastPlayed: [String: Date]
        var seeds: [String]

        init(history: MusicRecommendationHistory.Summary = .init()) {
            artists = history.artists
            names = history.names
            knownKeys = history.knownKeys
            recentKeys = history.recentKeys
            lastPlayed = history.lastPlayed
            seeds = history.seeds
        }

        @discardableResult
        mutating func artist(_ name: String, weight: Double) -> String {
            let key = MusicTextMatching.normalized(name)
            guard !key.isEmpty else { return key }
            names[key] = name
            artists[key, default: 0] += weight
            return key
        }
        mutating func ingest(_ songs: [Song], weight: Double, recent: Bool = false, known: Bool = true) {
            // 1つのソースの曲数だけで好みが支配されないよう、ソースごとに正規化する。
            let count = Double(max(songs.count, 1))
            let artistWeight = weight / sqrt(count)
            let genreWeight = weight / count
            for song in songs {
                let artistKey = artist(song.artistName, weight: artistWeight)
                for genre in song.genreNames.lazy.map(MusicTextMatching.normalized) where Self.isGenre(genre) {
                    genres[genre, default: 0] += genreWeight
                }
                let key = Self.key(song.title, normalizedArtist: artistKey)
                if known { knownKeys.insert(key) }
                if recent { recentKeys.insert(key) }
                if let date = song.lastPlayedDate { lastPlayed[key] = max(lastPlayed[key] ?? .distantPast, date) }
            }
        }
        static func isGenre(_ normalized: String) -> Bool {
            !normalized.isEmpty && normalized != "music" && normalized != "ミュージック"
        }
        static func key(_ song: Song) -> String {
            key(song.title, normalizedArtist: MusicTextMatching.normalized(song.artistName))
        }
        static func key(_ title: String, normalizedArtist: String) -> String {
            MusicRecommendationHistory.trackKey(title, normalizedArtist: normalizedArtist)
        }
    }
    private struct Pool: Sendable {
        var songs: [Song] = []
        var artists: [Artist] = []
        var relatedNames = Set<String>()
    }
    private struct LibraryCatalog: Sendable {
        var songs: [Song] = []
        var aliases: [String: String] = [:]
    }
    private struct Resources: Sendable {
        var songs: [Song] = []
        var albums: [Album] = []
        var artists: [Artist] = []
    }

    // MusicKitの履歴参照、JSONの解析、候補の採点は各タブや設定の描画と並行して行う。
    @concurrent
    static func sections(alongside base: [MusicHomeSection], recentPage: Task<[Song], Never>, now: Date = Date()) async throws -> [MusicHomeSection] {
        try Task.checkCancellation()
        async let recentFetch = recentSongs(startingWith: recentPage.value)
        async let savedFetch = librarySongs()
        async let libraryArtistsFetch = libraryArtists()
        async let libraryContextFetch = libraryContext()
        async let heavyFetch = history(path: "/v1/me/history/heavy-rotation", query: [URLQueryItem(name: "limit", value: "30")])
        async let replayFetch = history(path: "/v1/me/music-summaries", query: [
            URLQueryItem(name: "filter[year]", value: "latest"),
            URLQueryItem(name: "views", value: "top-songs,top-artists,top-albums")])
        async let personalFetch = personalCandidates(base)
        async let editorialFetch = editorialNewSongs()
        async let localHistory = loadLocalHistory(now: now)

        let localHistoryResult = await localHistory
        let (recent, saved, savedArtists, heavy, replay) = await (recentFetch, savedFetch, libraryArtistsFetch, heavyFetch, replayFetch)
        try Task.checkCancellation()
        let context = await libraryContextFetch
        async let libraryCatalogFetch = libraryCatalog(saved + recent + context.songs)
        let personal = await personalFetch
        try Task.checkCancellation()
        let recentAlbumArtists = base.first { $0.id == MusicRecentShelf.sectionID }?.items
            .filter { $0.kind == .album }.compactMap(\.subtitle) ?? []
        var profile = localHistoryResult.profile
        for artist in recentAlbumArtists { profile.artist(artist, weight: 1) }
        profile.ingest(context.songs, weight: 2)
        for album in context.albums {
            profile.artist(album.artistName, weight: 0.3)
            for genre in album.genreNames.map(MusicTextMatching.normalized) where Profile.isGenre(genre) {
                profile.genres[genre, default: 0] += 0.03
            }
        }
        profile.ingest(recent, weight: 7, recent: true)
        if let song = recent.first { profile.seeds.append(song.artistName) }
        profile.ingest(saved, weight: 3)
        profile.ingest(heavy.songs, weight: 5)
        profile.ingest(replay.songs, weight: 5)
        if let name = heavy.albums.first?.artistName ?? heavy.songs.first?.artistName { profile.seeds.append(name) }
        if let name = replay.artists.first?.name ?? replay.songs.first?.artistName ?? replay.albums.first?.artistName { profile.seeds.append(name) }
        for song in saved {
            guard let count = song.playCount, count > 0 else { continue }
            let artist = profile.artist(song.artistName, weight: min(log2(Double(count + 1)), 5) / 4)
            if let date = song.lastPlayedDate, now.timeIntervalSince(date) < 14 * 86400 {
                profile.recentKeys.insert(Profile.key(song.title, normalizedArtist: artist))
            }
        }
        for artist in savedArtists { profile.artist(artist.name, weight: 0.5) }
        for artist in replay.artists { profile.artist(artist.name, weight: 2) }
        for album in heavy.albums + replay.albums { profile.artist(album.artistName, weight: 1) }
        profile.ingest(personal, weight: 1, known: false)
        try Task.checkCancellation()

        // 各期間から先に種を確保しておくため、直近1人に偏らず、過去の好みにも到達する。
        let libraryCatalog = await libraryCatalogFetch
        let resolvedLibrary = libraryCatalog.songs
        let libraryByID = Dictionary(resolvedLibrary.map { ($0.id.rawValue, $0) }, uniquingKeysWith: { first, _ in first })
        let recentIDs = Set(recent.map(\.id))
        for original in saved + recent + context.songs {
            let id = libraryCatalog.aliases[original.id.rawValue] ?? original.id.rawValue
            guard let song = libraryByID[id] else { continue }
            let key = Profile.key(song)
            profile.knownKeys.insert(key)
            if let date = original.lastPlayedDate {
                profile.lastPlayed[key] = max(profile.lastPlayed[key] ?? .distantPast, date)
                if now.timeIntervalSince(date) < 14 * 86400 { profile.recentKeys.insert(key) }
            }
            if recentIDs.contains(original.id) { profile.recentKeys.insert(key) }
        }
        let libraryRatings = await songRatings(ids: resolvedLibrary.map { $0.id.rawValue })
        for song in resolvedLibrary where libraryRatings[song.id.rawValue] == 1 {
            profile.artist(song.artistName, weight: 2)
            if profile.seeds.count < 8 { profile.seeds.append(song.artistName) }
        }
        let seedNames = artistSeeds(profile)
        async let artistFetch = artistCandidates(names: seedNames, now: now)
        let catalog = await AppleMusicCatalog.shared
        let localIDs = localHistoryResult.trackIDs
        async let localFetch = catalog.songs(ids: localIDs)
        let pool = await artistFetch
        let local = (try? await localFetch) ?? [:]
        let editorial = await editorialFetch
        try Task.checkCancellation()

        let all = unique(recent + resolvedLibrary + heavy.songs + replay.songs + personal + pool.songs + editorial + Array(local.values))
        // 評価は一括で読む。明示的に低評価の曲は全ての推薦から外す。
        let additionalRatings = await songRatings(ids: all.map { $0.id.rawValue }.filter { libraryRatings[$0] == nil })
        let ratings = libraryRatings.merging(additionalRatings, uniquingKeysWith: { _, last in last })
        for song in all where ratings[song.id.rawValue] == 1 {
            let artist = profile.artist(song.artistName, weight: 1.5)
            profile.knownKeys.insert(Profile.key(song.title, normalizedArtist: artist))
        }
        let personalIDs = Set(personal.map(\.id))
        var candidates: [MusicRecommendationRanker.Candidate] = []
        candidates.reserveCapacity(all.count)
        var rediscoveryCandidates: [MusicRecommendationRanker.Candidate] = []
        for song in all {
            let artist = MusicTextMatching.normalized(song.artistName)
            let key = Profile.key(song.title, normalizedArtist: artist)
            let artistScore = profile.artists[artist].map { min($0, 8) + 2 } ?? 0
            let genreScore = song.genreNames.map(MusicTextMatching.normalized).filter(Profile.isGenre).map { profile.genres[$0, default: 0] }.max() ?? 0
            let related = pool.relatedNames.contains(artist) ? 4.0 : 0
            let apple = personalIDs.contains(song.id) ? 3.0 : 0
            let candidate = MusicRecommendationRanker.Candidate(
                id: song.id.rawValue, title: song.title, artist: song.artistName,
                genres: song.genreNames, releaseDate: song.releaseDate,
                affinity: artistScore + min(genreScore, 5) + related + apple + (ratings[song.id.rawValue] == 1 ? 3 : 0),
                known: profile.knownKeys.contains(key), recentlyPlayed: profile.recentKeys.contains(key),
                disliked: ratings[song.id.rawValue] == -1, playable: song.playParameters != nil,
                recordingID: song.isrc
            )
            candidates.append(candidate)
            // 「久しぶり」も同じ照合キーを使い、最終再生日を確認できた曲だけを集める。
            if let date = profile.lastPlayed[key], now.timeIntervalSince(date) >= 90 * 86400 {
                rediscoveryCandidates.append(candidate)
            }
        }
        let hasTaste = !profile.artists.isEmpty
        let relevant = candidates.filter { !hasTaste || $0.affinity >= 2.5 }
        let byID = Dictionary(all.map { ($0.id.rawValue, $0) }, uniquingKeysWith: { first, _ in first })
        let seed = UInt64(max(0, now.timeIntervalSince1970 / 86400))
        let relevantPool = MusicRecommendationRanker.CandidatePool(relevant, now: now, seed: seed)
        var used = Set<String>(), sections: [MusicHomeSection] = []
        func append(_ shelf: MusicHomeSection.Personal, _ mode: MusicRecommendationRanker.Mode) async {
            let picked = relevantPool.select(mode: mode, excluding: used)
            guard !picked.isEmpty else { return }
            used.formUnion(picked.map(\.identity))
            let items = await shelfItems(for: picked.compactMap { byID[$0.id] }, in: catalog)
            sections.append(shelf.section(items: items, style: .songs))
        }
        // 日付を検証できた新曲を先に確保し、ミックスに吸収されないようにする。
        await append(.newReleases, .newReleases)
        await append(.discovery, .discovery)
        try Task.checkCancellation()
        let albums = await albumSelections(candidates: relevantPool, artists: pool.artists, base: base, profile: profile, now: now, seed: seed)
        if !albums.isEmpty {
            sections.append(MusicHomeSection.Personal.albums.section(items: albums))
        }
        let rediscovered = MusicRecommendationRanker.select(rediscoveryCandidates, mode: .rediscovery, now: now, seed: seed, excluding: used)
        if !rediscovered.isEmpty {
            let items = await shelfItems(for: rediscovered.compactMap { byID[$0.id] }, in: catalog)
            sections.append(MusicHomeSection.Personal.rediscovery.section(items: items))
        }
        // 並びはセレクト、新曲、発見、再発見。
        sections.sort { order($0.id) < order($1.id) }
        if !pool.artists.isEmpty {
            let artists = pool.artists.prefix(12)
            let items = await MainActor.run { artists.map { catalog.remember($0) } }
            sections.append(MusicHomeSection.Personal.artists.section(items: items))
        }
        return sections
    }

    @MainActor
    private static func shelfItems(for songs: [Song], in catalog: AppleMusicCatalog) -> [MusicShelfItem] {
        songs.map { catalog.remember($0).withSimilarContinuation() }
    }

    /// 曲をそのままアルバム扱いにせず、実際のアルバム情報を取得してから順位を付ける。
    private static func albumSelections(candidates: MusicRecommendationRanker.CandidatePool, artists: [Artist],
                                        base: [MusicHomeSection], profile: Profile, now: Date, seed: UInt64) async -> [MusicShelfItem] {
        var albums = artists.flatMap { Array($0.albums ?? []) + [$0.latestRelease].compactMap { $0 } }
        let baseIDs = Array(Set(base.flatMap(\.items).filter { $0.kind == .album && MusicLinks.isCatalogID($0.id) }.prefix(20).map { MusicItemID($0.id) }))
        async let baseAlbums: [Album] = {
            guard !baseIDs.isEmpty, !Task.isCancelled else { return [] }
            return Array((try? await MusicCatalogResourceRequest<Album>(matching: \.id, memberOf: baseIDs).response())?.items ?? [])
        }()
        let seeds = candidates.select(mode: .mix, limit: 30)
        async let seedSongs: [Song] = {
            guard !seeds.isEmpty, !Task.isCancelled else { return [] }
            var request = MusicCatalogResourceRequest<Song>(matching: \.id, memberOf: seeds.map { MusicItemID($0.id) })
            request.properties = [.albums]
            return Array((try? await request.response())?.items ?? [])
        }()
        // 両方の取得を並行し、重複時にどの情報を残すかは従来の順番で決める。
        albums += await baseAlbums
        var affinity: [String: Double] = [:]
        let scores = Dictionary(seeds.map { ($0.id, $0.affinity) }, uniquingKeysWith: max)
        for song in await seedSongs {
            for album in song.albums ?? [] {
                albums.append(album)
                affinity[album.id.rawValue] = max(affinity[album.id.rawValue, default: 0], scores[song.id.rawValue, default: 0])
            }
        }
        var seen = Set<MusicItemID>()
        let eligible = albums.filter {
            MusicLinks.isCatalogID($0.id.rawValue) && $0.isSingle != true && $0.playParameters != nil
                && ($0.releaseDate.map { $0 <= now } ?? true) && seen.insert($0.id).inserted
        }
        let ranked = eligible.map { album -> MusicRecommendationRanker.Candidate in
            let artist = MusicTextMatching.normalized(album.artistName)
            let artistScore = profile.artists[artist].map { min($0, 8) + 2 } ?? 0
            let genreScore = album.genreNames.map(MusicTextMatching.normalized).filter(Profile.isGenre).map { profile.genres[$0, default: 0] }.max() ?? 0
            return .init(id: album.id.rawValue, title: album.title, artist: album.artistName,
                         genres: album.genreNames, releaseDate: album.releaseDate,
                         affinity: max(affinity[album.id.rawValue, default: 0], artistScore + min(genreScore, 5)))
        }
        let byID = Dictionary(eligible.map { ($0.id.rawValue, $0) }, uniquingKeysWith: { first, _ in first })
        let picked = MusicRecommendationRanker.select(ranked, mode: .mix, now: now, seed: seed).compactMap { byID[$0.id] }
        return await MainActor.run { picked.map { AppleMusicCatalog.shared.remember($0) } }
    }
    private static func order(_ id: String) -> Int {
        ["personal-mix", "personal-new", "personal-discovery", "personal-rediscovery"].firstIndex(of: id) ?? 9
    }
    private static func unique(_ songs: [Song]) -> [Song] {
        var ids = Set<String>()
        return songs.filter { MusicLinks.isCatalogID($0.id.rawValue) && ids.insert($0.id.rawValue).inserted }
    }

    private static func loadLocalHistory(now: Date) async -> (profile: Profile, trackIDs: [String]) {
        guard let container = await MainActor.run(body: { RecordStore.container }) else { return (Profile(), []) }
        let worker = Task.detached(priority: .utility) {
            let context = ModelContext(container)
            var history = MusicRecommendationHistory(now: now)
            do {
                try LocalMusicHistory.forEachRecommendationPlay(in: context) { history.record($0) }
                let summary = history.finish()
                return (profile: Profile(history: summary), trackIDs: summary.trackIDs)
            } catch {
                return (profile: Profile(), trackIDs: [])
            }
        }
        return await withTaskCancellationHandler(operation: { await worker.value }, onCancel: { worker.cancel() })
    }

    private static func artistSeeds(_ profile: Profile) -> [String] {
        let ranked = profile.artists.keys.sorted {
            profile.artists[$0, default: 0] == profile.artists[$1, default: 0] ? $0 < $1 : profile.artists[$0, default: 0] > profile.artists[$1, default: 0]
        }
        // 上位以外からも日替わりで採用する。
        let day = Int(Date().timeIntervalSince1970 / 86400)
        let tail = Array(ranked.dropFirst(5).prefix(20))
        let rotated = tail.isEmpty ? [] : Array(tail[(day % tail.count)...]) + Array(tail[..<(day % tail.count)])
        var seen = Set<String>()
        return (profile.seeds + (Array(ranked.prefix(5)) + Array(rotated.prefix(3))).compactMap { profile.names[$0] })
            .filter { seen.insert(MusicTextMatching.normalized($0)).inserted }.prefix(8).map { $0 }
    }
    static func recentSongPage(offset: Int = 0) async -> [Song] {
        var request = MusicRecentlyPlayedRequest<Song>()
        request.limit = 30
        request.offset = offset
        return Array((try? await request.response().items) ?? [])
    }

    private static func recentSongs(startingWith firstPage: [Song]) async -> [Song] {
        var songs = firstPage
        for offset in stride(from: 30, to: 150, by: 30) {
            guard songs.count == offset, !Task.isCancelled else { break }
            let page = await recentSongPage(offset: offset)
            songs += page
        }
        var seen = Set<MusicItemID>()
        return songs.filter { seen.insert($0.id).inserted }
    }
    private static func librarySongs() async -> [Song] {
        // 追加順だけでは古い好みが抜けるため、再生数・最終再生・追加日の3方向から読む。
        async let popular = songsInLibrary(sortedBy: \.playCount)
        async let recent = songsInLibrary(sortedBy: \.lastPlayedDate)
        async let added = songsInLibrary(sortedBy: \.libraryAddedDate)
        // ライブラリIDを保つと再生数・最終再生日を失わない。カタログIDへの解決は後でまとめて行う。
        let items = await popular + recent + added
        var seen = Set<MusicItemID>()
        return items.filter { seen.insert($0.id).inserted }
    }

    private static func songsInLibrary<Value>(sortedBy keyPath: KeyPath<Song.LibrarySortProperties, Value>) async -> [Song] {
        var request = MusicLibraryRequest<Song>()
        request.limit = 200
        request.sort(by: keyPath, ascending: false)
        return Array((try? await request.response())?.items ?? [])
    }
    private static func libraryCatalog(_ songs: [Song]) async -> LibraryCatalog {
        var result = LibraryCatalog()
        var ids: [String] = []
        var seen = Set<String>()
        // 追加済み・最近聴いた曲・プレイリストに同じ曲があっても、IDの照合は1度だけにする。
        for song in songs {
            let id = song.id.rawValue
            guard seen.insert(id).inserted else { continue }
            if MusicLinks.isCatalogID(id) { result.songs.append(song) }
            else { ids.append(id) }
        }
        for start in stride(from: 0, to: ids.count, by: 100) {
            guard !Task.isCancelled else { break }
            var components = URLComponents(string: "https://api.music.apple.com/v1/me/library/songs")!
            components.queryItems = [URLQueryItem(name: "ids", value: ids[start..<min(start + 100, ids.count)].joined(separator: ",")),
                                     URLQueryItem(name: "include", value: "catalog")]
            guard let url = components.url,
                  let data = try? await MusicDataRequest(urlRequest: URLRequest(url: url, timeoutInterval: 12)).response().data else { continue }
            let aliases = MusicHistoryResources.catalogSongAliases(in: data)
            result.aliases.merge(aliases, uniquingKeysWith: { _, last in last })
            let catalogIDs = Set(MusicHistoryResources.references(in: data).filter { $0.type == "songs" }.map(\.id)).union(aliases.values)
            if !catalogIDs.isEmpty, let found = try? await AppleMusicCatalog.shared.songs(ids: Array(catalogIDs)) { result.songs += found.values }
        }
        result.songs = unique(result.songs)
        return result
    }
    private static func libraryContext() async -> Resources {
        let albums: MusicLibraryRequest<Album> = {
            var request = MusicLibraryRequest<Album>()
            request.limit = 100
            request.sort(by: \.libraryAddedDate, ascending: false)
            return request
        }()
        let playlists: MusicLibraryRequest<Playlist> = {
            var request = MusicLibraryRequest<Playlist>()
            request.limit = 30
            return request
        }()
        async let albumFetch = try? albums.response()
        let saved = Array((try? await playlists.response())?.items ?? [])
        var result = Resources()
        if !saved.isEmpty {
            let offset = Int(max(0, Date().timeIntervalSince1970) / 86400) % saved.count
            // アルバム一覧の応答を待つ間にも、選んだプレイリストの曲を読み始める。
            for index in 0..<min(3, saved.count) {
                guard !Task.isCancelled else { break }
                let playlist = saved[(offset + index) % saved.count]
                result.songs += songItems((try? await playlist.with([.tracks]))?.tracks, limit: 50)
            }
        }
        result.albums = Array(await albumFetch?.items ?? [])
        return result
    }
    private static func libraryArtists() async -> [Artist] {
        var request = MusicLibraryRequest<Artist>(); request.limit = 100
        return Array((try? await request.response())?.items ?? [])
    }
    private static func history(path: String, query: [URLQueryItem]) async -> Resources {
        var components = URLComponents(string: "https://api.music.apple.com" + path)!
        components.queryItems = query
        guard let url = components.url,
              let data = try? await MusicDataRequest(urlRequest: URLRequest(url: url, timeoutInterval: 12)).response().data else { return Resources() }
        let refs = MusicHistoryResources.references(in: data)
        var result = Resources()
        let songIDs = refs.filter { $0.type == "songs" }.prefix(75).map { MusicItemID($0.id) }
        let albumIDs = refs.filter { $0.type == "albums" }.prefix(20).map { MusicItemID($0.id) }
        let artistIDs = refs.filter { $0.type == "artists" }.prefix(20).map { MusicItemID($0.id) }
        if !songIDs.isEmpty { result.songs = Array((try? await MusicCatalogResourceRequest<Song>(matching: \.id, memberOf: songIDs).response())?.items ?? []) }
        if !albumIDs.isEmpty { result.albums = Array((try? await MusicCatalogResourceRequest<Album>(matching: \.id, memberOf: albumIDs).response())?.items ?? []) }
        if !artistIDs.isEmpty { result.artists = Array((try? await MusicCatalogResourceRequest<Artist>(matching: \.id, memberOf: artistIDs).response())?.items ?? []) }
        return result
    }
    private static func personalCandidates(_ sections: [MusicHomeSection]) async -> [Song] {
        guard !Task.isCancelled else { return [] }
        let shelves = sections.compactMap { section -> [MusicShelfItem]? in
            guard section.id != MusicRecentShelf.sectionID, section.id != "library-playlists", !section.id.contains("city") else { return nil }
            return Array(section.items.lazy.filter { $0.kind == .playlist || $0.kind == .album }.prefix(5))
        }
        var items: [MusicShelfItem] = []
        var seen: [MusicShelfItem.Kind: Set<String>] = [:]
        // 最初のおすすめ棚だけで候補が埋まらないよう、各棚から順に読む。
        selection: for index in 0..<5 {
            for shelf in shelves where shelf.indices.contains(index) {
                let item = shelf[index]
                if seen[item.kind, default: []].insert(item.id).inserted {
                    items.append(item)
                    if items.count == 6 { break selection }
                }
            }
        }
        // 待機は最大2件。最初に選んだ棚・項目の順序で曲をまとめる。
        let responses = await MusicRecommendationRequests.loadInOrder(items, limit: 2) {
            await candidateSongs(for: $0)
        }
        return unique(responses.flatMap { $0 })
    }

    private static func candidateSongs(for item: MusicShelfItem) async -> [Song] {
        guard !Task.isCancelled else { return [] }
        if item.kind == .playlist {
            var request = MusicCatalogResourceRequest<Playlist>(matching: \.id, equalTo: MusicItemID(item.id))
            request.properties = [.tracks]
            return songItems((try? await request.response())?.items.first?.tracks, limit: 50)
        }
        var request = MusicCatalogResourceRequest<Album>(matching: \.id, equalTo: MusicItemID(item.id))
        request.properties = [.tracks]
        return songItems((try? await request.response())?.items.first?.tracks, limit: 25)
    }

    private static func songItems(_ tracks: MusicItemCollection<Track>?, limit: Int) -> [Song] {
        guard limit > 0, let tracks else { return [] }
        var songs: [Song] = []
        songs.reserveCapacity(min(limit, tracks.count))
        for track in tracks {
            if case .song(let song) = track { songs.append(song) }
            if songs.count == limit { break }
        }
        return songs
    }
    private static func editorialNewSongs() async -> [Song] {
        var request = MusicCatalogSearchRequest(term: "New Music Daily", types: [Playlist.self]); request.limit = 8
        guard let playlists = try? await request.response().playlists,
              let playlist = playlists.first(where: { $0.curatorName?.hasPrefix("Apple Music") == true && ["new music daily", "ニューミュージック・デイリー"].contains($0.name.lowercased()) }) else { return [] }
        return songItems((try? await playlist.with([.tracks]))?.tracks, limit: 100)
    }
    private static func artistCandidates(names: [String], now: Date) async -> Pool {
        var result = Pool(), seen = Set<MusicItemID>()
        let pools = await MusicRecommendationRequests.loadInOrder(names, limit: 3) {
            await artistPool(name: $0, now: now)
        }
        for pool in pools {
            result.songs += pool.songs
            result.relatedNames.formUnion(pool.relatedNames)
            result.artists += pool.artists.filter { seen.insert($0.id).inserted }
        }
        return result
    }
    private static func artistPool(name: String, now: Date) async -> Pool {
        var search = MusicCatalogSearchRequest(term: name, types: [Artist.self]); search.limit = 5
        let artistKey = MusicTextMatching.normalized(name)
        guard let artist = try? await search.response().artists.first(where: { MusicTextMatching.normalized($0.name) == artistKey }),
              let expanded = try? await artist.with([.topSongs, .latestRelease, .albums, .singles, .similarArtists]) else { return Pool() }
        var pool = Pool(songs: Array((expanded.topSongs ?? []).prefix(16)), artists: [expanded])
        let neighbors = Array((expanded.similarArtists ?? []).prefix(1))
        for neighbor in neighbors {
            guard let related = try? await neighbor.with([.topSongs, .latestRelease]) else { continue }
            pool.artists.append(related); pool.relatedNames.insert(MusicTextMatching.normalized(related.name))
            pool.songs += Array((related.topSongs ?? []).prefix(10))
            if let album = related.latestRelease, let date = album.releaseDate, date <= now, now.timeIntervalSince(date) <= 90 * 86400 {
                pool.songs += songItems((try? await album.with([.tracks]))?.tracks, limit: 10)
            }
        }
        let releases = [expanded.latestRelease].compactMap { $0 } + Array(expanded.albums ?? []) + Array(expanded.singles ?? [])
        var releaseIDs = Set<MusicItemID>()
        for album in releases.filter({ album in
            guard let date = album.releaseDate else { return false }
            return date <= now && now.timeIntervalSince(date) <= 90 * 86400 && releaseIDs.insert(album.id).inserted
        }).sorted(by: { ($0.releaseDate ?? .distantPast) > ($1.releaseDate ?? .distantPast) }).prefix(2) {
            pool.songs += songItems((try? await album.with([.tracks]))?.tracks, limit: 12)
        }
        return pool
    }
    static func songRatings(ids: [String]) async -> [String: Int] {
        var result: [String: Int] = [:]
        for start in stride(from: 0, to: ids.count, by: 100) {
            guard !Task.isCancelled else { break }
            var components = URLComponents(string: "https://api.music.apple.com/v1/me/ratings/songs")!
            components.queryItems = [URLQueryItem(name: "ids", value: ids[start..<min(start + 100, ids.count)].joined(separator: ","))]
            guard let url = components.url, let data = try? await MusicDataRequest(urlRequest: URLRequest(url: url, timeoutInterval: 12)).response().data,
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let resources = json["data"] as? [[String: Any]] else { continue }
            for item in resources {
                if let id = item["id"] as? String, let attributes = item["attributes"] as? [String: Any], let value = attributes["value"] as? Int { result[id] = value }
            }
        }
        return result
    }
}
