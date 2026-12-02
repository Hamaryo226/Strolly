import Foundation
import MusicKit
import SoundWalkCore

/// 検索の結果
struct MusicSearchResults {
    /// トップ検索結果（種類が混ざる）
    var top: [MusicShelfItem] = []
    var songs: [MusicShelfItem] = []
    var artists: [MusicShelfItem] = []
    var albums: [MusicShelfItem] = []
    var playlists: [MusicShelfItem] = []
    var stations: [MusicShelfItem] = []

    var isEmpty: Bool { top.isEmpty && songs.isEmpty && artists.isEmpty && albums.isEmpty && playlists.isEmpty && stations.isEmpty }
}

/// 打っている途中に出す検索語の候補
struct MusicSearchSuggestions {
    struct Term: Identifiable, Hashable, Sendable {
        var id: String { searchTerm }
        let displayTerm: String
        let searchTerm: String
    }

    var terms: [Term] = []
}

/// 検索の「カテゴリーを探す」の1つ（ジャンル）
struct MusicGenreTile: Identifiable, Hashable {
    let id: String
    let name: String
}

/// プレイリストのページの中身
struct MusicPlaylistPage: Sendable {
    let id: String
    let name: String
    let curator: String?
    let artwork: MusicKit.Artwork?
    let tracks: [MusicShelfItem]
    let trackIDs: [String]
    /// 曲の長さの合計（ミリ秒）
    let durationMs: Int
    /// 説明（Apple Music が書いたもの。なければ nil）
    var description: String?
    /// 最後に更新した日
    var updatedAt: Date?
    /// ライブラリに足せるか（カタログのプレイリストで、まだライブラリにないもの）
    var canAddToLibrary = false
    var isFromLibrary = false
    let playbackTracks: [Track]?
    var artistsVersion = UUID()

    init(id: String, name: String, curator: String?, artwork: MusicKit.Artwork?, tracks: [MusicShelfItem],
         durationMs: Int, description: String? = nil, updatedAt: Date? = nil, canAddToLibrary: Bool = false,
         isFromLibrary: Bool = false, playbackTracks: [Track]? = nil) {
        self.id = id
        self.name = name
        self.curator = curator
        self.artwork = artwork
        self.tracks = tracks
        trackIDs = tracks.map(\.id)
        self.durationMs = durationMs
        self.description = description
        self.updatedAt = updatedAt
        self.canAddToLibrary = canAddToLibrary
        self.isFromLibrary = isFromLibrary
        self.playbackTracks = playbackTracks
    }

    func playbackQueue(from index: Int) -> ApplicationMusicPlayer.Queue? {
        guard let playbackTracks, playbackTracks.indices.contains(index) else { return nil }
        let entries = playbackTracks.map { MusicPlayer.Queue.Entry($0) }
        return ApplicationMusicPlayer.Queue(entries, startingAt: entries[index])
    }
}

private extension MusicLibraryShelf {
    func section(_ items: [MusicShelfItem]) -> MusicHomeSection {
        let title = switch self {
        case .recent: "最近追加した項目"
        case .playlists: "プレイリスト"
        case .artists: "アーティスト"
        case .songs: "最近追加した曲"
        }
        return MusicHomeSection(id: rawValue, title: title, items: items, style: self == .songs ? .chart : .shelf)
    }
}

/// ミュージックのタブの中身を MusicKit から読む（Apple Music のホームと同じもの）
extension AppleMusicCatalog {
    private enum HomeBatch {
        case playlists([MusicShelfItem])
        case libraryPlaylists([MusicShelfItem])
        case base([MusicHomeSection])
        case city(MusicHomeSection?)
        case recent([MusicShelfItem])
        case personalized([MusicHomeSection])
    }

    /// 待ち時間の長い街のチャート・選曲と並行して、読めた棚を順に表示する。
    func homeSections(onAvailable: (_ sections: [MusicHomeSection], _ recommendationsReady: Bool) -> Void) async throws -> [MusicHomeSection] {
        guard Self.isAuthorized else { throw AppleMusicError.notAuthorized }
        let recentPage = Task { await MusicPersonalRecommendations.recentSongPage() }
        defer { recentPage.cancel() }
        return try await withThrowingTaskGroup(of: HomeBatch.self) { group in
            group.addTask { .playlists(await self.homeEditorialPlaylists()) }
            group.addTask { .libraryPlaylists(await self.homeLibraryPlaylists()) }
            group.addTask { .base(await self.appleHomeSections()) }
            group.addTask { .city(await self.cityChartSection()) }
            group.addTask { .recent(await self.recentAlbums(for: recentPage.value)) }

            var playlists: [MusicShelfItem] = []
            var libraryPlaylists: [MusicShelfItem] = []
            var base: [MusicHomeSection] = []
            var city: MusicHomeSection?
            var recent: [MusicRecentShelf.Item] = []
            var personalized: [MusicHomeSection]?
            var sections: [MusicHomeSection] = []
            for try await batch in group {
                try Task.checkCancellation()
                switch batch {
                case .playlists(let items): playlists = items
                case .libraryPlaylists(let items): libraryPlaylists = items
                case .base(let shelves):
                    base = shelves
                    group.addTask { .personalized(try await MusicPersonalRecommendations.sections(alongside: shelves, recentPage: recentPage)) }
                case .city(let shelf): city = shelf
                case .recent(let items): recent = items.map(MusicRecentShelf.Item.init)
                case .personalized(let shelves): personalized = shelves
                }
                var appleSections = base
                if let city { appleSections.insert(city, at: appleSections.first?.style == .large ? 1 : 0) }
                if !libraryPlaylists.isEmpty {
                    appleSections.append(MusicHomeSection(id: "library-playlists", title: "ライブラリのプレイリスト",
                                                          items: libraryPlaylists))
                }
                let withPlaylists = MusicHomeSection.addingApplePlaylists(to: (personalized ?? []) + appleSections, catalogItems: playlists)
                sections = MusicRecentShelf(withPlaylists).merging(recent)
                if !sections.isEmpty { onAvailable(sections, personalized != nil) }
            }
            return sections
        }
    }

    private func homeEditorialPlaylists() async -> [MusicShelfItem] {
        let playlists = await editorialPlaylists(term: "New Music")
        return playlists.map { remember($0) }
    }

    private func homeLibraryPlaylists() async -> [MusicShelfItem] {
        // ライブラリの棚は選曲に使わないため、推薦の開始と独立して取得する。
        _ = try? await MusicLibrarySync.shared.playlists()
        return MusicLibrarySync.shared.playlistItems ?? []
    }

    private func appleHomeSections() async -> [MusicHomeSection] {
        async let recent = try? MusicRecentlyPlayedContainerRequest().response()
        async let recommended = try? MusicPersonalRecommendationsRequest().response()

        var sections: [MusicHomeSection] = []
        if let items = await recent?.items, !items.isEmpty {
            let shelf = items.compactMap { item -> MusicShelfItem? in
                switch item {
                case .album(let album): return recentAlbumItem(album, inLibrary: !MusicLinks.isCatalogID(album.id.rawValue))
                case .playlist(let playlist): return remember(playlist)
                case .station(let station): return remember(station)
                @unknown default: return nil
                }
            }
            sections.append(MusicHomeSection(id: MusicRecentShelf.sectionID, title: "最近聴いた項目", items: shelf))
        }
        for recommendation in await recommended?.recommendations ?? [] {
            let shelf = recommendation.items.compactMap { item -> MusicShelfItem? in
                switch item {
                case .album(let album): return remember(album)
                case .playlist(let playlist): return remember(playlist)
                case .station(let station): return remember(station)
                @unknown default: return nil
                }
            }
            guard !shelf.isEmpty else { continue }
            // おすすめにも「最近再生した項目」があり、上の段と重なる。中身の半分以上が上の段と同じなら出さない
            let recentIDs = Set(sections.first { $0.id == MusicRecentShelf.sectionID }?.items.map(\.id) ?? [])
            if !recentIDs.isEmpty, shelf.filter({ recentIDs.contains($0.id) }).count * 2 >= shelf.count { continue }
            // おすすめの最初の段（「トップピック」）は、ミュージックアプリと同じくいちばん上に大きなカードで
            let isFirst = !sections.contains { $0.style == .large }
            // ミュージックアプリでは、いちばん上の段の見出しは「あなたへのピックアップ」
            let title = isFirst ? "あなたへのピックアップ" : (recommendation.title ?? "おすすめ")
            let section = MusicHomeSection(id: recommendation.id.rawValue, title: title,
                                           items: shelf, style: isFirst ? .large : .shelf)
            if isFirst { sections.insert(section, at: 0) } else { sections.append(section) }
        }
        return sections
    }

    /// 新着。並びはミュージックアプリの「新着」に合わせる:
    /// いちばん上の横長のカード・ベストニューソング・最新リリース・空間オーディオ・注目ソング・都市のトップ25・人気のアルバム・プレイリスト。
    /// Apple Music API に公開の「新着」の窓口はないので、Apple Music が作ったプレイリスト
    /// （「ベストニューソング」「New Music Daily」など）とチャートから作る。インタビュー・エピソード・ミュージックビデオなど、
    /// 公開の窓口で読めないもの・アプリの中で再生できないものは出さない
    func newMusicSections(onPreview: ([MusicHomeSection]) -> Void) async throws -> [MusicHomeSection] {
        guard Self.isAuthorized else { throw AppleMusicError.notAuthorized }
        var charts = MusicCatalogChartsRequest(kinds: [.dailyGlobalTop, .mostPlayed],
                                               types: [Song.self, Album.self, Playlist.self])
        charts.limit = 30
        async let chartResponse = try? charts.response()
        async let newPlaylists = editorialPlaylists(term: "New Music")
        async let bestNewSongs = bestNewSongItems()
        async let newMusicDaily = newReleaseAlbums()
        async let spatial = editorialPlaylists(term: "空間オーディオ")
        async let cityCharts = cityChartSection()

        let response = await chartResponse
        try Task.checkCancellation()
        var chartSections: [MusicHomeSection] = []
        if let songs = response?.songCharts.first, !songs.items.isEmpty {
            chartSections.append(MusicHomeSection(id: "new-songs", title: "注目ソング",
                                                   items: songs.items.map { remember($0) }, style: .songs))
        }
        if let albums = response?.albumCharts.first, !albums.items.isEmpty {
            chartSections.append(MusicHomeSection(id: "new-albums", title: "人気のアルバム", items: albums.items.map { remember($0) }))
        }
        for chart in response?.playlistCharts ?? [] where !chart.items.isEmpty {
            chartSections.append(MusicHomeSection(id: "new-playlists-\(chart.id)", title: chart.title,
                                                   items: chart.items.map { remember($0) }))
        }
        onPreview(withContinuation(chartSections))

        var sections: [MusicHomeSection] = []
        let editorial = await newPlaylists
        let spatialPlaylists = await spatial
        let newAlbums = await newMusicDaily
        try Task.checkCancellation()
        // いちばん上の横長のカード: 新しいシングル・アルバムと、最近更新した Apple Music のプレイリストを交互に
        var updated: [Playlist] = []
        var seenPlaylists = Set<MusicItemID>()
        for playlist in editorial + spatialPlaylists + (response?.playlistCharts.flatMap { Array($0.items) } ?? [])
        where playlist.curatorName?.hasPrefix("Apple Music") == true && seenPlaylists.insert(playlist.id).inserted {
            updated.append(playlist)
        }
        updated.sort { ($0.lastModifiedDate ?? .distantPast) > ($1.lastModifiedDate ?? .distantPast) }
        let hero = await heroItems(albums: Array(newAlbums.prefix(6)), playlists: Array(updated.prefix(6)))
        if !hero.isEmpty {
            sections.append(MusicHomeSection(id: "new-hero", title: "新着おすすめ", items: hero, style: .hero))
        }
        let bestSongs = await bestNewSongs
        try Task.checkCancellation()
        if !bestSongs.isEmpty {
            sections.append(MusicHomeSection(id: "new-best-songs", title: "ベストニューソング", items: bestSongs, style: .songs))
        }
        if !newAlbums.isEmpty {
            sections.append(MusicHomeSection(id: "new-releases", title: "最新リリース",
                                             items: newAlbums.map { remember($0) }, style: .grid))
        }
        if !spatialPlaylists.isEmpty {
            sections.append(MusicHomeSection(id: "new-spatial", title: "空間オーディオ",
                                             items: spatialPlaylists.map { remember($0) }))
        }
        sections += chartSections.prefix { $0.id == "new-songs" }
        if let city = await cityCharts { sections.append(city) }
        sections += chartSections.drop { $0.id == "new-songs" }
        return withContinuation(sections)
    }

    private func withContinuation(_ sections: [MusicHomeSection]) -> [MusicHomeSection] {
        sections.map {
            MusicHomeSection(id: $0.id, title: $0.title, items: $0.items.map { $0.withSimilarContinuation() }, style: $0.style)
        }
    }

    private func bestNewSongItems() async -> [MusicShelfItem] {
        guard let playlist = await editorialPlaylist(term: "ベストニューソング", names: ["ベストニューソング", "Best New Songs"]) else { return [] }
        return await playlistSongs(playlist, limit: 40)
    }

    private func newReleaseAlbums() async -> [Album] {
        guard let playlist = await editorialPlaylist(term: "New Music Daily", names: ["New Music Daily", "ニューミュージック・デイリー"]) else { return [] }
        return await albumsOfSongs(in: playlist, limit: 30)
    }

    /// 新着のいちばん上の横長のカード（アルバムとプレイリストを交互に）。
    /// 横長の特集の絵・空間オーディオの有無は、Apple Music API（公開のもの）でまとめて読む。読めなければジャケットを使う
    private func heroItems(albums: [Album], playlists: [Playlist]) async -> [MusicShelfItem] {
        async let albumExtras = heroExtras(type: "albums", ids: albums.map(\.id.rawValue),
                                           extend: "editorialArtwork,audioVariants")
        async let playlistExtras = heroExtras(type: "playlists", ids: playlists.map(\.id.rawValue), extend: "editorialArtwork")
        let albumInfo = await albumExtras, playlistInfo = await playlistExtras
        guard !Task.isCancelled else { return [] }

        let albumItems = albums.map { album in
            var item = remember(album)
            item.heroLabel = album.isSingle == true ? "ニューシングル" : "ニューアルバム"
            item.note = (album.editorialNotes?.short ?? album.editorialNotes?.standard).flatMap(Self.plainNote)
            item.wideArtworkURL = albumInfo[album.id.rawValue]?.wideArtwork
            item.isSpatial = albumInfo[album.id.rawValue]?.isSpatial == true
            return item
        }
        let playlistItems = playlists.map { playlist in
            var item = remember(playlist)
            item.heroLabel = "更新プレイリスト"
            item.note = (playlist.shortDescription ?? playlist.standardDescription).flatMap(Self.plainNote)
            item.wideArtworkURL = playlistInfo[playlist.id.rawValue]?.wideArtwork
            return item
        }
        var items: [MusicShelfItem] = []
        for index in 0..<max(albumItems.count, playlistItems.count) {
            if albumItems.indices.contains(index) { items.append(albumItems[index]) }
            if playlistItems.indices.contains(index) { items.append(playlistItems[index]) }
        }
        return items
    }

    private struct HeroExtra {
        var wideArtwork: URL?
        var isSpatial = false
    }

    /// 横長の特集の絵（editorialArtwork のうち横長のもの）と、空間オーディオの有無（audioVariants）
    private func heroExtras(type: String, ids: [String], extend: String) async -> [String: HeroExtra] {
        guard !ids.isEmpty, !Task.isCancelled, let storefront = try? await MusicDataRequest.currentCountryCode,
              !Task.isCancelled,
              let url = URL(string: "https://api.music.apple.com/v1/catalog/\(storefront)/\(type)?ids=\(ids.joined(separator: ","))&extend=\(extend)"),
              let data = try? await MusicDataRequest(urlRequest: URLRequest(url: url)).response().data,
              !Task.isCancelled, let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let resources = json["data"] as? [[String: Any]] else { return [:] }
        var result: [String: HeroExtra] = [:]
        for resource in resources {
            guard let id = resource["id"] as? String, let attributes = resource["attributes"] as? [String: Any] else { continue }
            var extra = HeroExtra()
            let variants = attributes["audioVariants"] as? [String] ?? []
            extra.isSpatial = variants.contains("dolby-atmos")
            if let artworks = attributes["editorialArtwork"] as? [String: [String: Any]] {
                // 横長（幅が高さの1.3〜2倍）で、1.5倍にいちばん近いもの
                let wide = artworks.values.compactMap { art -> (template: String, ratio: Double)? in
                    guard let template = art["url"] as? String,
                          let width = (art["width"] as? NSNumber)?.doubleValue,
                          let height = (art["height"] as? NSNumber)?.doubleValue, height > 0 else { return nil }
                    let ratio = width / height
                    return (1.3...2.0).contains(ratio) ? (template, ratio) : nil
                }
                .min { abs($0.ratio - 1.5) < abs($1.ratio - 1.5) }
                if let wide {
                    let height = Int(1200 / wide.ratio)
                    let filled = wide.template
                        .replacingOccurrences(of: "{w}", with: "1200")
                        .replacingOccurrences(of: "{h}", with: "\(height)")
                        .replacingOccurrences(of: "{c}", with: "sr")
                        .replacingOccurrences(of: "{f}", with: "jpg")
                    extra.wideArtwork = URL(string: filled)
                }
            }
            result[id] = extra
        }
        return result
    }

    /// 紹介文の HTML の飾りを取る（空なら nil）
    private static func plainNote(_ text: String) -> String? {
        let plain = text.replacingOccurrences(of: #"<[^>]+>"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return plain.isEmpty ? nil : plain
    }

    /// Apple Music が作ったプレイリストを探す
    private func editorialPlaylists(term: String) async -> [Playlist] {
        var request = MusicCatalogSearchRequest(term: term, types: [Playlist.self])
        request.limit = 25
        let found = (try? await request.response().playlists) ?? []
        return found.filter { $0.curatorName?.hasPrefix("Apple Music") == true }
    }

    /// Apple Music が作った、名前の決まったプレイリスト（「ベストニューソング」など）。見つからなければ nil
    private func editorialPlaylist(term: String, names: [String]) async -> Playlist? {
        await editorialPlaylists(term: term).first { playlist in
            names.contains { playlist.name.localizedCaseInsensitiveContains($0) }
        }
    }

    /// プレイリストの曲（初めの limit 曲）
    private func playlistSongs(_ playlist: Playlist, limit: Int) async -> [MusicShelfItem] {
        await playlistPreviewTracks(playlist, limit: limit).map(Self.shelfItem)
    }

    /// プレイリストの曲の入っているアルバム（曲の順に、同じアルバムは1回だけ。limit 枚まで）
    private func albumsOfSongs(in playlist: Playlist, limit: Int) async -> [Album] {
        let tracks = await playlistPreviewTracks(playlist, limit: 100) { MusicLinks.isCatalogID($0.id.rawValue) }
        let ids = tracks.map(\.id)
        guard !Task.isCancelled, !ids.isEmpty else { return [] }
        var request = MusicCatalogResourceRequest<Song>(matching: \.id, memberOf: ids)
        request.properties = [.albums]
        guard let songs = try? await request.response().items else { return [] }
        let albumOf = Dictionary(songs.map { ($0.id, $0.albums?.first) }, uniquingKeysWith: { first, _ in first })
        var seen = Set<MusicItemID>()
        var albums: [Album] = []
        for songID in ids {
            guard let album = albumOf[songID] ?? nil, seen.insert(album.id).inserted else { continue }
            albums.append(album)
            if albums.count >= limit { break }
        }
        return albums
    }

    /// 新着の棚に使う曲数に達したら、残りのページは詳細を開くまで読まない。
    private func playlistPreviewTracks(_ playlist: Playlist, limit: Int, matching include: @escaping (Track) -> Bool = { _ in true }) async -> [Track] {
        guard !Task.isCancelled else { return [] }
        let snapshot = remember(playlist)
        let key = PlaylistKey(id: snapshot.id, inLibrary: snapshot.isFromLibrary == true)
        let version = MusicLibrarySync.shared.revision
        if let cached = playlistDetails.value(for: key), cached.libraryRevision == nil || cached.libraryRevision == version,
           let tracks = cached.page.playbackTracks {
            return Array(tracks.lazy.filter(include).prefix(limit))
        }
        do {
            var next = playlist.tracks
            if next == nil { next = try await playlist.with([.tracks], preferredSource: key.inLibrary ? .library : .catalog).tracks }
            var result: [Track] = []
            var scanned = 0
            while let batch = next {
                try Task.checkCancellation()
                result.append(contentsOf: batch.lazy.filter(include).prefix(limit - result.count))
                scanned += batch.count
                if result.count == limit || scanned >= 500 { break }
                next = try await batch.nextBatch()
            }
            if key.inLibrary { try checkLibraryRevision(version) }
            return result
        } catch {
            return []
        }
    }

    /// ラジオ: Apple Music のライブラジオ（Apple Music 1 など）・自分のステーション・ステーション
    func radioSections(onPreview: ([MusicHomeSection]) -> Void) async throws -> [MusicHomeSection] {
        guard Self.isAuthorized else { throw AppleMusicError.notAuthorized }
        let storefront = Task {
            try? await MusicRequestDeadline.run(after: MusicLibrarySync.requestDeadline) {
                try await MusicDataRequest.currentCountryCode
            }
        }
        return try await withTaskCancellationHandler {
            try await withThrowingTaskGroup(of: (Int, MusicHomeSection?).self) { group in
                group.addTask {
                    guard let country = await storefront.value, !Task.isCancelled else { return (0, nil) }
                    let items = try? await self.stations(path: "catalog/\(country)/stations?filter[featured]=apple-music-live-radio")
                    return (0, await self.radioShelf("radio-live", "ライブラジオ", items ?? [], style: .large))
                }
                group.addTask {
                    guard let country = await storefront.value, !Task.isCancelled else { return (1, nil) }
                    let items = try? await self.stations(path: "catalog/\(country)/stations?filter[identity]=personal")
                    return (1, await self.radioShelf("radio-personal", "あなたのステーション", items ?? []))
                }
                group.addTask {
                    var search = MusicCatalogSearchRequest(term: "ステーション", types: [Station.self])
                    search.limit = 25
                    let items = (try? await search.response().stations).map(Array.init) ?? []
                    return (2, await self.radioShelf("radio-stations", "ステーション", items))
                }
                var sections: [Int: MusicHomeSection] = [:]
                for try await (index, section) in group {
                    try Task.checkCancellation()
                    guard let section else { continue }
                    sections[index] = section
                    if sections.count == 1 { onPreview([section]) }
                }
                return (0...2).compactMap { sections[$0] }
            }
        } onCancel: {
            storefront.cancel()
        }
    }

    private func radioShelf(_ id: String, _ title: String, _ items: [Station], style: MusicHomeSection.Style = .shelf) -> MusicHomeSection? {
        guard !Task.isCancelled, !items.isEmpty else { return nil }
        return MusicHomeSection(id: id, title: title, items: items.map { remember($0) }, style: style)
    }

    /// 未着の棚には前回の結果を使い、読み終えた棚から差し替える。
    func librarySections(_ requested: [MusicLibraryShelf], previous: [MusicHomeSection], version: UInt64,
                         onShelf: (MusicLibraryShelf, [MusicHomeSection]) -> Void) async throws -> [MusicHomeSection] {
        #if DEBUG
        let usesFixture = MusicWorkspaceDemo.usesLibraryShelfRequests
        #else
        let usesFixture = false
        #endif
        guard usesFixture || Self.isAuthorized else { throw AppleMusicError.notAuthorized }
        return try await withThrowingTaskGroup(of: (MusicLibraryShelf, Result<[MusicShelfItem], Error>).self) { group in
            for shelf in requested {
                group.addTask { @MainActor in
                    do { return (shelf, .success(try await self.libraryItems(for: shelf, version: version))) }
                    catch { return (shelf, .failure(error)) }
                }
            }
            var shelves = Dictionary(previous.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            var available = previous
            var hasResponse = false
            var lastError: Error?
            for try await (shelf, result) in group {
                try checkLibraryRevision(version)
                switch result {
                case .success(let items):
                    hasResponse = true
                    shelves[shelf.rawValue] = items.isEmpty ? nil : shelf.section(items)
                    available = MusicLibraryShelf.allCases.compactMap { shelves[$0.rawValue] }
                    onShelf(shelf, available)
                case .failure(let error):
                    if lastError == nil || !AppleMusicError.isCancellation(error) { lastError = error }
                }
            }
            if !hasResponse, let lastError {
                // 画面や世代の取り消しはループで処理済み。サービス側だけの取り消しは再試行できるようにする。
                if AppleMusicError.isCancellation(lastError) { throw LibraryLoadInterrupted() }
                throw lastError
            }
            return available
        }
    }

    private struct LibraryLoadInterrupted: LocalizedError {
        var errorDescription: String? { "ライブラリの読み込みが中断されました。" }
    }

    private func libraryItems(for shelf: MusicLibraryShelf, version: UInt64) async throws -> [MusicShelfItem] {
        try checkLibraryRevision(version)
        #if DEBUG
        if MusicWorkspaceDemo.usesLibraryShelfRequests {
            let items = try await MusicRequestDeadline.run(after: MusicWorkspaceDemo.libraryShelfDeadline) {
                try await MusicWorkspaceDemo.loadLibraryShelf(shelf)
            }
            try checkLibraryRevision(version)
            return items
        }
        #endif
        switch shelf {
        case .recent:
            var request = MusicLibraryRequest<Album>()
            request.sort(by: \.libraryAddedDate, ascending: false)
            request.limit = 30
            let response = try await MusicRequestDeadline.run(after: MusicLibrarySync.requestDeadline) {
                try await request.response()
            }
            try checkLibraryRevision(version)
            return response.items.map(rememberLibraryAlbum)
        case .playlists:
            _ = try await MusicLibrarySync.shared.playlists()
            try checkLibraryRevision(version)
            return MusicLibrarySync.shared.playlistItems ?? []
        case .artists:
            var request = MusicLibraryRequest<Artist>()
            request.limit = 50
            let response = try await MusicRequestDeadline.run(after: MusicLibrarySync.requestDeadline) {
                try await request.response()
            }
            try checkLibraryRevision(version)
            return response.items.map { remember($0) }
        case .songs:
            var request = MusicLibraryRequest<Song>()
            request.sort(by: \.libraryAddedDate, ascending: false)
            request.limit = 50
            let response = try await MusicRequestDeadline.run(after: MusicLibrarySync.requestDeadline) {
                try await request.response()
            }
            try checkLibraryRevision(version)
            return response.items.map(rememberLibrarySong)
        }
    }

    private func checkLibraryRevision(_ version: UInt64) throws {
        try Task.checkCancellation()
        guard version == MusicLibrarySync.shared.revision else { throw CancellationError() }
    }

    /// ライブラリの中を探す（検索の「ライブラリ」）
    func searchLibrary(_ term: String) async throws -> MusicSearchResults {
        guard Self.isAuthorized else { throw AppleMusicError.notAuthorized }
        let version = MusicLibrarySync.shared.revision
        var request = MusicLibrarySearchRequest(term: term, types: [Song.self, Artist.self, Album.self, Playlist.self])
        request.limit = 25
        let response = try await request.response()
        try checkLibraryRevision(version)
        let songs = response.songs.map(rememberLibrarySong)
        let artists = response.artists.map { remember($0) }
        let albums = response.albums.map(rememberLibraryAlbum)
        let playlists = response.playlists.map { remember($0, inLibrary: true) }
        return MusicSearchResults(top: Array((artists.prefix(2) + albums.prefix(3) + songs.prefix(5) + playlists.prefix(2))),
                                  songs: songs, artists: artists, albums: albums, playlists: playlists)
    }

    /// 1曲を再生する（カタログの曲も、ライブラリの曲も）
    func playSong(id: String, inLibrary: Bool = false) async throws {
        try await playbackRequests.run { [self] request in
            if inLibrary || !MusicLinks.isCatalogID(id) {
                guard Self.isAuthorized else { throw AppleMusicError.notAuthorized }
                let track = try await libraryTrack(id: id)
                try playbackRequests.check(request)
                try await playInApp(ApplicationMusicPlayer.Queue(for: [track]), request: request, shuffle: nil,
                                    requiresSubscription: false, libraryTrackIDs: [id])
            } else {
                try await playTracks([id], from: 0, shuffle: nil, inLibrary: false, request: request)
            }
        }
    }

    /// Apple Music API のステーションの一覧を読む
    private func stations(path: String) async throws -> [Station] {
        guard let url = URL(string: "https://api.music.apple.com/v1/\(path)") else { return [] }
        let response = try await MusicDataRequest(urlRequest: URLRequest(url: url)).response()
        try Task.checkCancellation()
        return Array(try JSONDecoder().decode(MusicItemCollection<Station>.self, from: response.data))
    }

    /// Apple Music のカタログを探す（トップ検索結果・曲・アーティスト・アルバム・プレイリスト・ステーション）
    func search(_ term: String) async throws -> MusicSearchResults {
        guard Self.isAuthorized else { throw AppleMusicError.notAuthorized }
        var request = MusicCatalogSearchRequest(term: term,
                                                types: [Song.self, Artist.self, Album.self, Playlist.self, Station.self])
        request.limit = 25
        request.includeTopResults = true
        let response = try await request.response()
        try Task.checkCancellation()
        return MusicSearchResults(top: response.topResults.compactMap { remember($0) },
                                  songs: response.songs.map { remember($0) },
                                  artists: response.artists.map { remember($0) },
                                  albums: response.albums.map { remember($0) },
                                  playlists: response.playlists.map { remember($0) },
                                  stations: response.stations.map { remember($0) })
    }

    /// 打っている途中の検索語の候補
    func searchSuggestions(_ term: String) async throws -> MusicSearchSuggestions {
        guard Self.isAuthorized else { throw AppleMusicError.notAuthorized }
        var request = MusicCatalogSearchSuggestionsRequest(term: term)
        request.limit = 10
        let response = try await request.response()
        try Task.checkCancellation()
        return MusicSearchSuggestions(terms: response.suggestions.map { .init(displayTerm: $0.displayTerm, searchTerm: $0.searchTerm) })
    }

    /// 読んであるジャンル（まだなら nil）
    var cachedGenreTiles: [MusicGenreTile]? {
        genres.isEmpty ? nil : genres.map { MusicGenreTile(id: $0.id.rawValue, name: $0.name) }
    }

    /// 検索の「カテゴリーを探す」に並べるジャンル（いちばん上の「ミュージック」は除く）
    func genreTiles() async throws -> [MusicGenreTile] {
        guard Self.isAuthorized else { throw AppleMusicError.notAuthorized }
        if !genres.isEmpty { return genres.map { MusicGenreTile(id: $0.id.rawValue, name: $0.name) } }
        let storefront = try await MusicDataRequest.currentCountryCode
        try Task.checkCancellation()
        guard let url = URL(string: "https://api.music.apple.com/v1/catalog/\(storefront)/genres?limit=50") else { return [] }
        let response = try await MusicDataRequest(urlRequest: URLRequest(url: url)).response()
        try Task.checkCancellation()
        let found = try JSONDecoder().decode(MusicItemCollection<Genre>.self, from: response.data)
            .filter { $0.id.rawValue != "34" }
        genres = Array(found)
        return found.map { MusicGenreTile(id: $0.id.rawValue, name: $0.name) }
    }

    /// ジャンルのページ: そのジャンルの人気の曲・アルバム・プレイリスト（Apple Music のチャート）
    func genreSections(id: String) async throws -> [MusicHomeSection] {
        guard Self.isAuthorized else { throw AppleMusicError.notAuthorized }
        if genres.isEmpty { _ = try await genreTiles() }
        guard let genre = genres.first(where: { $0.id.rawValue == id }) else { throw AppleMusicError.notInCatalog }
        var request = MusicCatalogChartsRequest(genre: genre, kinds: [.mostPlayed],
                                                types: [Song.self, Album.self, Playlist.self])
        request.limit = 30
        let response = try await request.response()
        try Task.checkCancellation()
        var sections: [MusicHomeSection] = []
        if let songs = response.songCharts.first, !songs.items.isEmpty {
            sections.append(MusicHomeSection(id: "genre-\(id)-songs", title: "トップソング",
                                             items: songs.items.map { remember($0) }, style: .chart))
        }
        if let albums = response.albumCharts.first, !albums.items.isEmpty {
            sections.append(MusicHomeSection(id: "genre-\(id)-albums", title: "人気のアルバム",
                                             items: albums.items.map { remember($0) }))
        }
        if let playlists = response.playlistCharts.first, !playlists.items.isEmpty {
            sections.append(MusicHomeSection(id: "genre-\(id)-playlists", title: "人気のプレイリスト",
                                             items: playlists.items.map { remember($0) }))
        }
        return sections
    }

    /// プレイリストのページの中身（ライブラリのプレイリストも、カタログのプレイリストも）
    func playlistPage(id: String, inLibrary: Bool = false) async throws -> MusicPlaylistPage {
        guard Self.isAuthorized else { throw AppleMusicError.notAuthorized }
        return try await loadedPlaylist(playlistKey(id: id, inLibrary: inLibrary)).page
    }

    /// 曲まで読んであるプレイリストのページ（読んでいなければ nil。開いたとき、読み込み中を出さずにすぐ出す）
    func cachedPlaylistPage(id: String, inLibrary: Bool = false) -> MusicPlaylistPage? {
        Self.isAuthorized ? playlistDetails.value(for: playlistKey(id: id, inLibrary: inLibrary))?.page : nil
    }

    /// プレイリストを曲まで先に読んでおく（タップしたとき、すぐ出せるように）。全部で6つまで
    func prefetchPlaylists(_ ids: [String]) {
        guard Self.isAuthorized else { return }
        for id in ids.prefix(6) {
            let key = playlistKey(id: id, inLibrary: false)
            if playlistDetails.contains(key) { continue }
            Task(priority: .utility) { _ = try? await loadedPlaylist(key) }
        }
    }

    private func makePlaylistPage(_ playlist: Playlist, id: String, tracks: [Track], inLibrary: Bool) -> MusicPlaylistPage {
        let description = (playlist.standardDescription ?? playlist.shortDescription)?
            .replacingOccurrences(of: #"<[^>]+>"#, with: "", options: .regularExpression)
        return MusicPlaylistPage(id: id, name: playlist.name, curator: playlist.curatorName, artwork: playlist.artwork,
                                 tracks: tracks.map(Self.shelfItem),
                                 durationMs: tracks.reduce(0) { $0 + Int(($1.duration ?? 0) * 1000) },
                                 description: description?.isEmpty == false ? description : nil,
                                 updatedAt: playlist.lastModifiedDate,
                                 canAddToLibrary: !inLibrary, isFromLibrary: inLibrary, playbackTracks: tracks)
    }

    /// 読んであるプレイリストのアーティスト（読んでいなければ nil）
    func cachedPlaylistArtists(for page: MusicPlaylistPage) -> [MusicShelfItem]? {
        playlistArtistsCache.value(for: page.artistsVersion)
    }

    /// プレイリストに入っている曲のアーティスト（多く入っている順に、12人まで）。
    /// カタログの曲は、曲のアーティスト（写真付き。「A & B」の曲は1人ずつに分かれる）から集める。
    /// ライブラリだけの曲はアーティスト名しか分からないので、名前を「&」「,」などで分けて数え、カタログで同じ名前の人を探す
    /// （見つからない人は出さない）
    func playlistArtists(for page: MusicPlaylistPage) async -> [MusicShelfItem] {
        if let known = cachedPlaylistArtists(for: page) { return known }
        return (try? await playlistArtistRequests.value(for: page.artistsVersion) { [self] in
            if let known = cachedPlaylistArtists(for: page) { return known }
            #if DEBUG
            if MusicWorkspaceDemo.isEnabled {
                let items = try await MusicWorkspaceDemo.playlistArtists(for: page)
                try Task.checkCancellation()
                playlistArtistsCache.insert(items, for: page.artistsVersion)
                return items
            }
            #endif
            guard Self.isAuthorized, let tracks = page.playbackTracks, !tracks.isEmpty else { return [] }
            return try await fetchPlaylistArtists(tracks, version: page.artistsVersion)
        }) ?? []
    }

    private func fetchPlaylistArtists(_ tracks: [Track], version: UUID) async throws -> [MusicShelfItem] {
        var artistsOfSong: [MusicItemID: MusicItemCollection<Artist>] = [:]
        var canCache = true
        var queried = Set<MusicItemID>()
        let uniqueIDs = tracks.compactMap { track in
            MusicLinks.isCatalogID(track.id.rawValue) && queried.insert(track.id).inserted ? track.id : nil
        }
        for start in stride(from: 0, to: uniqueIDs.count, by: 100) {
            try Task.checkCancellation()
            var request = MusicCatalogResourceRequest<Song>(matching: \.id,
                                                            memberOf: Array(uniqueIDs[start..<min(start + 100, uniqueIDs.count)]))
            request.properties = [.artists]
            guard let songs = try? await request.response().items else {
                canCache = false
                continue
            }
            for song in songs {
                if let artists = song.artists, !artists.isEmpty { artistsOfSong[song.id] = artists }
            }
        }
        try Task.checkCancellation()

        // 名前（比べるための形）ごとに、入っている曲の数と、最初に出てきた順
        var counts: [String: Int] = [:]
        var order: [String] = []
        var names: [String: String] = [:]
        var found: [String: MusicShelfItem] = [:]
        var normalizedNames: [String: String] = [:]
        var separatedNames: [String: [String]] = [:]
        func tally(_ name: String) -> String? {
            let key: String
            if let known = normalizedNames[name] { key = known }
            else {
                key = MusicTextMatching.normalized(name)
                normalizedNames[name] = key
            }
            guard !key.isEmpty else { return nil }
            if counts[key] == nil { order.append(key); names[key] = name }
            counts[key, default: 0] += 1
            return key
        }
        for track in tracks {
            if let artists = artistsOfSong[track.id] {
                for artist in artists {
                    if let key = tally(artist.name), found[key] == nil { found[key] = remember(artist) }
                }
            } else {
                let artist = track.artistName
                let names: [String]
                if let known = separatedNames[artist] { names = known }
                else {
                    names = Self.splitArtistNames(artist)
                    separatedNames[artist] = names
                }
                for name in names { _ = tally(name) }
            }
        }
        let top = order.enumerated()
            .sorted { (counts[$0.element] ?? 0, -$0.offset) > (counts[$1.element] ?? 0, -$1.offset) }
            .prefix(12)
            .map(\.element)

        // 写真の分からない人は、カタログで名前の同じ人を探す
        let missing = top.filter { found[$0] == nil }.compactMap { key in names[key].map { (key, $0) } }
        let matches = await MusicRecommendationRequests.loadInOrder(missing, limit: 4) { input in
            let (key, name) = input
            var request = MusicCatalogSearchRequest(term: name, types: [Artist.self])
            request.limit = 5
            guard let artists = try? await request.response().artists else { return (key, nil as Artist?, false) }
            let match = artists.first { MusicTextMatching.normalized($0.name) == key }
                ?? artists.first { MusicTextMatching.matches($0.name, name) }
            return (key, match, true)
        }
        try Task.checkCancellation()
        for (key, artist, succeeded) in matches {
            if let artist { found[key] = remember(artist) }
            if !succeeded { canCache = false }
        }
        // 同じ人が2回出ないように（ライブラリの名前とカタログの名前が少し違うとき）
        var seen = Set<String>()
        let result = top.compactMap { found[$0] }.filter { seen.insert($0.id).inserted }
        if canCache { playlistArtistsCache.insert(result, for: version) }
        return result
    }

    /// 「A & B」「A, B & C」「A feat. B」のようなアーティスト名を1人ずつに分ける
    private static func splitArtistNames(_ name: String) -> [String] {
        let separators = [" & ", ", ", "、", " feat. ", " Feat. ", " ft. ", " featuring ", " x ", " × "]
        var parts = [name]
        for separator in separators {
            parts = parts.flatMap { $0.components(separatedBy: separator) }
        }
        return parts.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    /// カタログのプレイリストをライブラリに足す
    func addPlaylistToLibrary(id: String) async throws {
        guard Self.isAuthorized else { throw AppleMusicError.notAuthorized }
        let playlist = try await loadedPlaylist(playlistKey(id: id, inLibrary: false))
        try await MusicLibrary.shared.add(playlist.resource)
        MusicLibrarySync.shared.libraryDidChange()
    }

    /// 読んだプレイリストの中の曲（ライブラリだけの曲は、カタログの ID で読めないので、ここから探す）
    func loadedPlaylistTrack(id: String, libraryOnly: Bool = false) -> Track? {
        playlistDetails.firstMatch { details in
            if libraryOnly && details.libraryRevision == nil { return nil }
            return details.track(id: id)
        }
    }

    /// プレイリストを、その曲から（シャッフルならばらばらに）アプリの中で再生する
    func playPlaylist(_ page: MusicPlaylistPage, from index: Int, shuffle: Bool) async throws {
        try await playbackRequests.run { [self] request in
            guard let queue = page.playbackQueue(from: index) else { throw AppleMusicError.notInCatalog }
            try await playInApp(queue, request: request, shuffle: shuffle, requiresSubscription: !page.isFromLibrary,
                                libraryTrackIDs: page.isFromLibrary ? Set(page.trackIDs) : nil)
        }
    }

    /// ラジオ（ステーション）を再生する
    func playStation(id: String) async throws {
        try await playbackRequests.run { [self] request in
            try await playStation(id: id, request: request)
        }
    }

    private func playStation(id: String, request: PlaybackRequests.Request) async throws {
        guard Self.isAuthorized else { throw AppleMusicError.notAuthorized }
        var station = stationResources.value(for: id)
        if station == nil {
            station = try? await MusicCatalogResourceRequest<Station>(matching: \.id, equalTo: MusicItemID(id))
                .response().items.first
        }
        try playbackRequests.check(request)
        if station == nil, !MusicLinks.isCatalogID(id), !id.hasPrefix("ra."),
           let country = try? await MusicDataRequest.currentCountryCode {
            try playbackRequests.check(request)
            station = try? await stations(path: "catalog/\(country)/stations?filter[identity]=personal")
                .first { $0.id.rawValue == id }
        }
        try playbackRequests.check(request)
        guard let station else { throw AppleMusicError.notInCatalog }
        stationResources.insert(station, for: id)
        try await playInApp(ApplicationMusicPlayer.Queue(for: [station]), request: request, shuffle: nil)
    }

    // MARK: - 読んだものを覚えておく

    func remember(_ album: Album) -> MusicShelfItem {
        MusicShelfItem(id: album.id.rawValue, kind: .album, title: album.title, subtitle: album.artistName,
                       artwork: album.artwork)
    }

    func recentAlbumItem(_ album: Album, inLibrary: Bool) -> MusicShelfItem {
        inLibrary ? rememberLibraryAlbum(album) : remember(album)
    }

    private func rememberLibraryAlbum(_ album: Album) -> MusicShelfItem {
        rememberLibraryAlbumResource(album)
        var item = remember(album)
        item.isFromLibrary = true
        return item
    }

    func rememberLibraryAlbumResource(_ album: Album) {
        libraryAlbumResources.insert(album, for: album.id.rawValue, cost: max(1, album.tracks?.count ?? 0))
    }

    private func rememberLibrarySong(_ song: Song) -> MusicShelfItem {
        libraryTrackResources.insert(.song(song), for: song.id.rawValue)
        var item = Self.songShelfItem(song)
        item.isFromLibrary = true
        return item
    }

    func remember(_ playlist: Playlist, inLibrary: Bool = false) -> MusicShelfItem {
        let id = playlist.id.rawValue
        let key = PlaylistKey(id: id, inLibrary: inLibrary || id.hasPrefix("p.") || playlist.libraryAddedDate != nil)
        playlists.insert(playlist, for: key, cost: max(1, playlist.tracks?.count ?? 0))
        var item = MusicShelfItem(id: id, kind: .playlist, title: playlist.name,
                                  subtitle: playlist.curatorName ?? "プレイリスト", artwork: playlist.artwork)
        item.isFromLibrary = key.inLibrary ? true : nil
        // あなた向けのミックスでは、入っているアーティストの名前（「A、B、C、およびその他」）が入る
        item.note = (playlist.shortDescription ?? playlist.standardDescription).flatMap(Self.plainNote)
        return item
    }

    private func remember(_ station: Station) -> MusicShelfItem {
        stationResources.insert(station, for: station.id.rawValue)
        return MusicShelfItem(id: station.id.rawValue, kind: .station, title: station.name, subtitle: "ステーション",
                              artwork: station.artwork)
    }

    func remember(_ song: Song) -> MusicShelfItem {
        rememberSong(song)
        return Self.songShelfItem(song)
    }

    private static func songShelfItem(_ song: Song) -> MusicShelfItem {
        MusicShelfItem(id: song.id.rawValue, kind: .song, title: song.title, subtitle: song.artistName,
                       artwork: song.artwork, albumTitle: song.albumTitle)
    }

    func remember(_ artist: Artist) -> MusicShelfItem {
        MusicShelfItem(id: artist.id.rawValue, kind: .artist, title: artist.name, subtitle: nil, artwork: artist.artwork)
    }

    /// トップ検索結果の1つ（開けない種類は除く）
    private func remember(_ result: MusicCatalogSearchResponse.TopResult) -> MusicShelfItem? {
        switch result {
        case .song(let song): return remember(song)
        case .album(let album): return remember(album)
        case .artist(let artist): return remember(artist)
        case .playlist(let playlist): return remember(playlist)
        case .station(let station): return remember(station)
        default: return nil
        }
    }

    private static func shelfItem(_ track: Track) -> MusicShelfItem {
        MusicShelfItem(id: track.id.rawValue, kind: .song, title: track.title, subtitle: track.artistName,
                       artwork: track.artwork)
    }

    /// 曲まで読んだプレイリスト（曲は長くても続きを読む。多すぎる分は読まない）
    private func playlistKey(id: String, inLibrary: Bool) -> PlaylistKey {
        PlaylistKey(id: id, inLibrary: inLibrary || id.hasPrefix("p."))
    }

    private func loadedPlaylist(_ key: PlaylistKey) async throws -> PlaylistDetails {
        try Task.checkCancellation()
        let version = key.inLibrary ? MusicLibrarySync.shared.revision : nil
        if let known = playlistDetails.value(for: key), known.libraryRevision == version { return known }
        let request = PlaylistRequest(key: key, libraryRevision: version)
        return try await playlistRequests.value(for: request) {
            try await self.fetchPlaylist(request)
        }
    }

    private func fetchPlaylist(_ lookup: PlaylistRequest) async throws -> PlaylistDetails {
        let id = lookup.key.id
        let libraryRevision = lookup.libraryRevision ?? MusicLibrarySync.shared.revision
        if !lookup.key.inLibrary {
            if let playlist = playlists.value(for: lookup.key) {
                return try await loadPlaylistTracks(playlist, key: lookup.key, libraryRevision: nil)
            }
            do {
                let playlist = try await MusicRequestDeadline.run(after: MusicLibrarySync.requestDeadline) {
                    try await MusicCatalogResourceRequest<Playlist>(matching: \.id, equalTo: MusicItemID(id))
                        .response().items.first
                }
                if let playlist {
                    return try await loadPlaylistTracks(playlist, key: lookup.key, libraryRevision: nil)
                }
            } catch let error as MusicDataRequest.Error where error.status == 404 {
                // ライブラリ出所を持たない旧ルートからも、ライブラリ項目を開ける。
            }
        }
        try checkLibraryRevision(libraryRevision)
        let found = try await MusicRequestDeadline.run(after: MusicLibrarySync.requestDeadline) {
            var request = MusicLibraryRequest<Playlist>()
            request.filter(matching: \.id, equalTo: MusicItemID(id))
            return try await request.response().items.first
        }
        guard let playlist = found else { throw AppleMusicError.notInCatalog }
        return try await loadPlaylistTracks(playlist, key: PlaylistKey(id: id, inLibrary: true), libraryRevision: libraryRevision)
    }

    private func loadPlaylistTracks(_ found: Playlist, key: PlaylistKey, libraryRevision: UInt64?) async throws -> PlaylistDetails {
        if let libraryRevision { try checkLibraryRevision(libraryRevision) }
        let detailed = try await MusicRequestDeadline.run(after: MusicLibrarySync.requestDeadline) {
            try await found.with([.tracks], preferredSource: libraryRevision == nil ? .catalog : .library)
        }
        let all = try await MusicPlaylistTrackPages.collect(detailed.tracks) {
            if let libraryRevision { try checkLibraryRevision(libraryRevision) }
        } nextPage: { batch in
            guard batch.hasNextBatch else { return nil }
            return try await MusicRequestDeadline.run(after: MusicLibrarySync.requestDeadline) {
                try await batch.nextBatch()
            }
        }
        var page = makePlaylistPage(detailed, id: key.id, tracks: all, inLibrary: key.inLibrary)
        if let previous = playlistDetails.value(for: key)?.page,
           previous.trackIDs == page.trackIDs,
           previous.playbackTracks?.elementsEqual(all, by: { $0.artistName == $1.artistName }) == true {
            page.artistsVersion = previous.artistsVersion
        }
        let indices = Dictionary(page.trackIDs.enumerated().lazy.map { ($0.element, $0.offset) },
                                 uniquingKeysWith: { first, _ in first })
        let details = PlaylistDetails(resource: found, page: page, libraryRevision: libraryRevision, trackIndices: indices)
        if !key.inLibrary { playlists.insert(found, for: key, cost: max(1, found.tracks?.count ?? 0)) }
        playlistDetails.insert(details, for: key, cost: all.count)
        return details
    }
}
