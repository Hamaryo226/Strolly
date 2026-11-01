import Foundation
import MusicKit
import SoundWalkCore

/// ミュージックのタブ（ホーム・検索・プレイリスト）に並べる1つの項目
struct MusicShelfItem: Identifiable, Hashable, Codable {
    enum Kind: Hashable, Codable {
        case album, playlist, station, artist, song
    }

    let id: String
    let kind: Kind
    let title: String
    let subtitle: String?
    /// ライブラリの項目の画像は musicKit:// の URL なので、MusicKit の `ArtworkImage` で描く
    let artwork: MusicKit.Artwork?
    /// 新着のいちばん上の横長のカードにだけ使う: 種類の代わりの見出し（「ニューシングル」「更新プレイリスト」）
    var heroLabel: String?
    /// 絵の上に重ねる短い紹介文（Apple Music が書いたもの）
    var note: String?
    /// 横長の特集の絵（Apple Music が用意していれば。なければジャケットを横長に切り抜く）
    var wideArtworkURL: URL?
    /// ドルビーアトモスの空間オーディオがあるか（前に覚えたホームにはない項目なので、省けるよう nil も許す）
    var isSpatial: Bool?

    /// 種類の名前（検索の結果で「曲 · アーティスト名」のように出す）
    var kindLabel: String {
        switch kind {
        case .album: return "アルバム"
        case .playlist: return "プレイリスト"
        case .station: return "ステーション"
        case .artist: return "アーティスト"
        case .song: return "曲"
        }
    }

    /// 検索の結果の2行目（ミュージックアプリと同じく、種類 · 作った人）
    var searchSubtitle: String {
        guard let subtitle, !subtitle.isEmpty, subtitle != kindLabel else { return kindLabel }
        return "\(kindLabel) · \(subtitle)"
    }
}

/// ホームの1段（「トップピック」・「最近再生した項目」・おすすめの1つ・プレイリスト）
struct MusicHomeSection: Identifiable, Hashable, Codable {
    enum Style: Hashable, Codable {
        /// 横に送れる正方形のジャケットの並び
        case shelf
        /// 大きなカード（ジャケットの下に、ジャケットの色の帯で名前を出す。ホームのいちばん上の「トップピック」）
        case large
        /// 順位付きの曲の一覧（ジャンルのページの人気の曲）
        case chart
        /// 画面の幅いっぱいの横長のカードを横に送る（ミュージックアプリの「新着」のいちばん上。
        /// 上に種類・名前・作った人、その下に大きな絵）
        case hero
        /// 順位なしの曲の一覧（4曲ずつの列を横に送る。新着の「ベストニューソング」「注目ソング」）
        case songs
        /// ジャケットを2段に並べて横に送る（新着の「最新リリース」）
        case grid
    }

    let id: String
    let title: String
    let items: [MusicShelfItem]
    var style: Style = .shelf

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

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

/// 打っている途中に出す候補（検索語の候補と、合いそうな項目）
struct MusicSearchSuggestions {
    struct Term: Identifiable, Hashable {
        var id: String { searchTerm }
        let displayTerm: String
        let searchTerm: String
    }

    var terms: [Term] = []
    var top: [MusicShelfItem] = []
}

/// 検索の「カテゴリーを探す」の1つ（ジャンル）
struct MusicGenreTile: Identifiable, Hashable {
    let id: String
    let name: String
}

/// プレイリストのページの中身
struct MusicPlaylistPage {
    let id: String
    let name: String
    let curator: String?
    let artwork: MusicKit.Artwork?
    let tracks: [MusicShelfItem]
    /// 曲の長さの合計（ミリ秒）
    let durationMs: Int
    /// 説明（Apple Music が書いたもの。なければ nil）
    var description: String?
    /// 最後に更新した日
    var updatedAt: Date?
    /// ライブラリに足せるか（カタログのプレイリストで、まだライブラリにないもの）
    var canAddToLibrary = false
}

/// ミュージックのタブの中身を MusicKit から読む（Apple Music のホームと同じもの）
extension AppleMusicCatalog {
    /// ホーム: トップピック（おすすめの最初の段を大きなカードで）・最近再生した項目・あなたへのおすすめ・
    /// ライブラリのプレイリスト（読めたものだけ。並びはミュージックアプリのホームに合わせる）
    func homeSections() async throws -> [MusicHomeSection] {
        guard Self.isAuthorized else { throw AppleMusicError.notAuthorized }
        async let recent = try? MusicRecentlyPlayedContainerRequest().response()
        async let recommended = try? MusicPersonalRecommendationsRequest().response()
        var libraryRequest = MusicLibraryRequest<Playlist>()
        libraryRequest.limit = 30
        async let library = try? libraryRequest.response()
        async let cityCharts = cityChartSection()

        var sections: [MusicHomeSection] = []
        if let items = await recent?.items, !items.isEmpty {
            let shelf = items.compactMap { item -> MusicShelfItem? in
                switch item {
                case .album(let album): return remember(album)
                case .playlist(let playlist): return remember(playlist)
                case .station(let station): return remember(station)
                @unknown default: return nil
                }
            }
            sections.append(MusicHomeSection(id: "recent", title: "最近再生した項目", items: shelf))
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
            let recentIDs = Set(sections.first { $0.id == "recent" }?.items.map(\.id) ?? [])
            if !recentIDs.isEmpty, shelf.filter({ recentIDs.contains($0.id) }).count * 2 >= shelf.count { continue }
            // おすすめの最初の段（「トップピック」）は、ミュージックアプリと同じくいちばん上に大きなカードで
            let isFirst = !sections.contains { $0.style == .large }
            // ミュージックアプリでは、いちばん上の段の見出しは「あなたへのピックアップ」
            let title = isFirst ? "あなたへのピックアップ" : (recommendation.title ?? "おすすめ")
            let section = MusicHomeSection(id: recommendation.id.rawValue, title: title,
                                           items: shelf, style: isFirst ? .large : .shelf)
            if isFirst { sections.insert(section, at: 0) } else { sections.append(section) }
        }
        // 街のチャート（Apple Music だけのもの）。いちばん上の大きなカードのすぐ下に
        if let city = await cityCharts {
            let index = sections.first?.style == .large ? 1 : 0
            sections.insert(city, at: min(index, sections.count))
        }
        if let playlists = await library?.items, !playlists.isEmpty {
            sections.append(MusicHomeSection(id: "library-playlists", title: "ライブラリのプレイリスト",
                                             items: playlists.map { remember($0) }))
        }
        return sections
    }

    /// 新着。並びはミュージックアプリの「新着」に合わせる:
    /// いちばん上の横長のカード・ベストニューソング・最新リリース・空間オーディオ・注目ソング・都市のトップ25・人気のアルバム・プレイリスト。
    /// Apple Music API に公開の「新着」の窓口はないので、Apple Music が作ったプレイリスト
    /// （「ベストニューソング」「New Music Daily」など）とチャートから作る。インタビュー・エピソード・ミュージックビデオなど、
    /// 公開の窓口で読めないもの・アプリの中で再生できないものは出さない
    func newMusicSections() async throws -> [MusicHomeSection] {
        guard Self.isAuthorized else { throw AppleMusicError.notAuthorized }
        var charts = MusicCatalogChartsRequest(kinds: [.dailyGlobalTop, .mostPlayed],
                                               types: [Song.self, Album.self, Playlist.self])
        charts.limit = 30
        async let chartResponse = try? charts.response()
        async let newPlaylists = editorialPlaylists(term: "New Music")
        async let bestNewSongs = editorialPlaylist(term: "ベストニューソング", names: ["ベストニューソング", "Best New Songs"])
        async let newMusicDaily = editorialPlaylist(term: "New Music Daily", names: ["New Music Daily", "ニューミュージック・デイリー"])
        async let spatial = editorialPlaylists(term: "空間オーディオ")
        async let cityCharts = cityChartSection()

        var sections: [MusicHomeSection] = []
        let editorial = await newPlaylists
        let spatialPlaylists = await spatial
        let dailyPlaylist = await newMusicDaily
        let newAlbums = dailyPlaylist == nil ? [] : await albumsOfSongs(in: dailyPlaylist!, limit: 30)
        let response = await chartResponse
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
        if let playlist = await bestNewSongs {
            let songs = await playlistSongs(playlist, limit: 40)
            if !songs.isEmpty {
                sections.append(MusicHomeSection(id: "new-best-songs", title: "ベストニューソング", items: songs, style: .songs))
            }
        }
        if !newAlbums.isEmpty {
            sections.append(MusicHomeSection(id: "new-releases", title: "最新リリース",
                                             items: newAlbums.map { remember($0) }, style: .grid))
        }
        if !spatialPlaylists.isEmpty {
            sections.append(MusicHomeSection(id: "new-spatial", title: "空間オーディオ",
                                             items: spatialPlaylists.map { remember($0) }))
        }
        if let songs = response?.songCharts.first, !songs.items.isEmpty {
            sections.append(MusicHomeSection(id: "new-songs", title: "注目ソング",
                                             items: songs.items.map { remember($0) }, style: .songs))
        }
        if let city = await cityCharts { sections.append(city) }
        if let albums = response?.albumCharts.first, !albums.items.isEmpty {
            sections.append(MusicHomeSection(id: "new-albums", title: "人気のアルバム", items: albums.items.map { remember($0) }))
        }
        for chart in response?.playlistCharts ?? [] where !chart.items.isEmpty {
            sections.append(MusicHomeSection(id: "new-playlists-\(chart.id)", title: chart.title,
                                             items: chart.items.map { remember($0) }))
        }
        return sections
    }

    /// 新着のいちばん上の横長のカード（アルバムとプレイリストを交互に）。
    /// 横長の特集の絵・空間オーディオの有無は、Apple Music API（公開のもの）でまとめて読む。読めなければジャケットを使う
    private func heroItems(albums: [Album], playlists: [Playlist]) async -> [MusicShelfItem] {
        async let albumExtras = heroExtras(type: "albums", ids: albums.map(\.id.rawValue),
                                           extend: "editorialArtwork,audioVariants")
        async let playlistExtras = heroExtras(type: "playlists", ids: playlists.map(\.id.rawValue), extend: "editorialArtwork")
        let albumInfo = await albumExtras, playlistInfo = await playlistExtras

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
        guard !ids.isEmpty, let storefront = try? await MusicDataRequest.currentCountryCode,
              let url = URL(string: "https://api.music.apple.com/v1/catalog/\(storefront)/\(type)?ids=\(ids.joined(separator: ","))&extend=\(extend)"),
              let data = try? await MusicDataRequest(urlRequest: URLRequest(url: url)).response().data,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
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
        let id = remember(playlist).id
        guard (try? await loadedPlaylist(id: id)) != nil else { return [] }
        return (playlistTracks[id] ?? []).prefix(limit).map(Self.shelfItem)
    }

    /// プレイリストの曲の入っているアルバム（曲の順に、同じアルバムは1回だけ。limit 枚まで）
    private func albumsOfSongs(in playlist: Playlist, limit: Int) async -> [Album] {
        let id = remember(playlist).id
        guard (try? await loadedPlaylist(id: id)) != nil else { return [] }
        let ids = (playlistTracks[id] ?? []).map(\.id).filter { MusicLinks.isCatalogID($0.rawValue) }.prefix(100)
        guard !ids.isEmpty else { return [] }
        var request = MusicCatalogResourceRequest<Song>(matching: \.id, memberOf: Array(ids))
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

    /// ラジオ: Apple Music のライブラジオ（Apple Music 1 など）・自分のステーション・ステーション
    func radioSections() async throws -> [MusicHomeSection] {
        guard Self.isAuthorized else { throw AppleMusicError.notAuthorized }
        let storefront = try await MusicDataRequest.currentCountryCode
        async let live = try? stations(path: "catalog/\(storefront)/stations?filter[featured]=apple-music-live-radio")
        async let personal = try? stations(path: "catalog/\(storefront)/stations?filter[identity]=personal")
        var search = MusicCatalogSearchRequest(term: "ステーション", types: [Station.self])
        search.limit = 25
        async let found = try? search.response()

        var sections: [MusicHomeSection] = []
        if let live = await live, !live.isEmpty {
            sections.append(MusicHomeSection(id: "radio-live", title: "ライブラジオ", items: live.map { remember($0) },
                                             style: .large))
        }
        if let personal = await personal, !personal.isEmpty {
            sections.append(MusicHomeSection(id: "radio-personal", title: "あなたのステーション",
                                             items: personal.map { remember($0) }))
        }
        if let stations = await found?.stations, !stations.isEmpty {
            sections.append(MusicHomeSection(id: "radio-stations", title: "ステーション", items: stations.map { remember($0) }))
        }
        return sections
    }

    /// ライブラリ: 最近追加した項目・プレイリスト・アルバム・アーティスト・曲
    func librarySections() async throws -> [MusicHomeSection] {
        guard Self.isAuthorized else { throw AppleMusicError.notAuthorized }
        var recentAlbums = MusicLibraryRequest<Album>()
        recentAlbums.sort(by: \.libraryAddedDate, ascending: false)
        recentAlbums.limit = 30
        async let recent = try? recentAlbums.response()
        var playlistRequest = MusicLibraryRequest<Playlist>()
        playlistRequest.limit = 50
        async let playlists = try? playlistRequest.response()
        var artistRequest = MusicLibraryRequest<Artist>()
        artistRequest.limit = 50
        async let artists = try? artistRequest.response()
        var songRequest = MusicLibraryRequest<Song>()
        songRequest.sort(by: \.libraryAddedDate, ascending: false)
        songRequest.limit = 50
        async let songs = try? songRequest.response()

        var sections: [MusicHomeSection] = []
        if let items = await recent?.items, !items.isEmpty {
            sections.append(MusicHomeSection(id: "library-recent", title: "最近追加した項目", items: items.map { remember($0) }))
        }
        if let items = await playlists?.items, !items.isEmpty {
            sections.append(MusicHomeSection(id: "library-playlists", title: "プレイリスト", items: items.map { remember($0) }))
        }
        if let items = await artists?.items, !items.isEmpty {
            sections.append(MusicHomeSection(id: "library-artists", title: "アーティスト", items: items.map { remember($0) }))
        }
        if let items = await songs?.items, !items.isEmpty {
            sections.append(MusicHomeSection(id: "library-songs", title: "最近追加した曲", items: items.map { remember($0) },
                                             style: .chart))
        }
        return sections
    }

    /// ライブラリの中を探す（検索の「ライブラリ」）
    func searchLibrary(_ term: String) async throws -> MusicSearchResults {
        guard Self.isAuthorized else { throw AppleMusicError.notAuthorized }
        var request = MusicLibrarySearchRequest(term: term, types: [Song.self, Artist.self, Album.self, Playlist.self])
        request.limit = 25
        let response = try await request.response()
        let songs = response.songs.map { remember($0) }
        let artists = response.artists.map { remember($0) }
        let albums = response.albums.map { remember($0) }
        let playlists = response.playlists.map { remember($0) }
        return MusicSearchResults(top: Array((artists.prefix(2) + albums.prefix(3) + songs.prefix(5) + playlists.prefix(2))),
                                  songs: songs, artists: artists, albums: albums, playlists: playlists)
    }

    /// ライブラリのアルバム・アーティスト（ID がカタログの形でない）を、カタログで同じものを探して置き換える
    /// （アルバム・アーティストのページはカタログから読むため）。見つからなければ nil
    func catalogItem(for item: MusicShelfItem) async -> MusicShelfItem? {
        if MusicLinks.isCatalogID(item.id) { return item }
        switch item.kind {
        case .album:
            var request = MusicCatalogSearchRequest(term: "\(item.title) \(item.subtitle ?? "")", types: [Album.self])
            request.limit = 5
            guard let albums = try? await request.response().albums else { return nil }
            let match = albums.first { MusicTextMatching.matches($0.title, item.title) } ?? albums.first
            return match.map { remember($0) }
        case .artist:
            var request = MusicCatalogSearchRequest(term: item.title, types: [Artist.self])
            request.limit = 5
            guard let artists = try? await request.response().artists else { return nil }
            let match = artists.first { MusicTextMatching.matches($0.name, item.title) } ?? artists.first
            return match.map { remember($0) }
        default:
            return item
        }
    }

    /// 1曲を再生する（カタログの曲も、ライブラリの曲も）
    func playSong(id: String) async throws {
        if !MusicLinks.isCatalogID(id), let song = songs[id] {
            try await playInApp(ApplicationMusicPlayer.Queue(for: [song]), shuffle: nil)
        } else {
            try await play(trackIDs: [id], from: 0)
        }
    }

    /// Apple Music API のステーションの一覧を読む
    private func stations(path: String) async throws -> [Station] {
        guard let url = URL(string: "https://api.music.apple.com/v1/\(path)") else { return [] }
        let response = try await MusicDataRequest(urlRequest: URLRequest(url: url)).response()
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
        return MusicSearchResults(top: response.topResults.compactMap { remember($0) },
                                  songs: response.songs.map { remember($0) },
                                  artists: response.artists.map { remember($0) },
                                  albums: response.albums.map { remember($0) },
                                  playlists: response.playlists.map { remember($0) },
                                  stations: response.stations.map { remember($0) })
    }

    /// 打っている途中の候補（検索語の候補と、合いそうな項目）
    func searchSuggestions(_ term: String) async throws -> MusicSearchSuggestions {
        guard Self.isAuthorized else { throw AppleMusicError.notAuthorized }
        var request = MusicCatalogSearchSuggestionsRequest(term: term,
                                                           includingTopResultsOfTypes: [Song.self, Artist.self, Album.self,
                                                                                        Playlist.self, Station.self])
        request.limit = 10
        let response = try await request.response()
        return MusicSearchSuggestions(terms: response.suggestions.map { .init(displayTerm: $0.displayTerm, searchTerm: $0.searchTerm) },
                                      top: response.topResults.compactMap { remember($0) })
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
        guard let url = URL(string: "https://api.music.apple.com/v1/catalog/\(storefront)/genres?limit=50") else { return [] }
        let response = try await MusicDataRequest(urlRequest: URLRequest(url: url)).response()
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
    func playlistPage(id: String) async throws -> MusicPlaylistPage {
        guard Self.isAuthorized else { throw AppleMusicError.notAuthorized }
        let playlist = try await loadedPlaylist(id: id)
        return makePlaylistPage(playlist, id: id)
    }

    /// 曲まで読んであるプレイリストのページ（読んでいなければ nil。開いたとき、読み込み中を出さずにすぐ出す）
    func cachedPlaylistPage(id: String) -> MusicPlaylistPage? {
        guard Self.isAuthorized, playlistTracks[id] != nil, let playlist = playlists[id] else { return nil }
        return makePlaylistPage(playlist, id: id)
    }

    /// プレイリストを曲まで先に読んでおく（タップしたとき、すぐ出せるように）。全部で6つまで
    func prefetchPlaylists(_ ids: [String]) {
        guard Self.isAuthorized else { return }
        for id in ids.prefix(6) where playlistTracks[id] == nil && playlistTasks[id] == nil {
            Task(priority: .utility) { _ = try? await loadedPlaylist(id: id) }
        }
    }

    private func makePlaylistPage(_ playlist: Playlist, id: String) -> MusicPlaylistPage {
        let tracks = playlistTracks[id] ?? []
        let description = (playlist.standardDescription ?? playlist.shortDescription)?
            .replacingOccurrences(of: #"<[^>]+>"#, with: "", options: .regularExpression)
        return MusicPlaylistPage(id: id, name: playlist.name, curator: playlist.curatorName, artwork: playlist.artwork,
                                 tracks: tracks.map(Self.shelfItem),
                                 durationMs: tracks.reduce(0) { $0 + Int(($1.duration ?? 0) * 1000) },
                                 description: description?.isEmpty == false ? description : nil,
                                 updatedAt: playlist.lastModifiedDate,
                                 canAddToLibrary: !id.hasPrefix("p.") && playlist.libraryAddedDate == nil)
    }

    /// 読んであるプレイリストのアーティスト（読んでいなければ nil）
    func cachedPlaylistArtists(id: String) -> [MusicShelfItem]? {
        playlistArtistsCache[id]
    }

    /// プレイリストに入っている曲のアーティスト（多く入っている順に、12人まで）。
    /// カタログの曲は、曲のアーティスト（写真付き。「A & B」の曲は1人ずつに分かれる）から集める。
    /// ライブラリだけの曲はアーティスト名しか分からないので、名前を「&」「,」などで分けて数え、カタログで同じ名前の人を探す
    /// （見つからない人は出さない）
    func playlistArtists(id: String) async -> [MusicShelfItem] {
        if let known = playlistArtistsCache[id] { return known }
        guard Self.isAuthorized, let tracks = playlistTracks[id], !tracks.isEmpty else { return [] }

        var artistsOfSong: [MusicItemID: [Artist]] = [:]
        let catalogIDs = tracks.map(\.id).filter { MusicLinks.isCatalogID($0.rawValue) }
        for start in stride(from: 0, to: catalogIDs.count, by: 100) {
            var request = MusicCatalogResourceRequest<Song>(matching: \.id,
                                                            memberOf: Array(catalogIDs[start..<min(start + 100, catalogIDs.count)]))
            request.properties = [.artists]
            guard let songs = try? await request.response().items else { continue }
            for song in songs { artistsOfSong[song.id] = Array(song.artists ?? []) }
        }

        // 名前（比べるための形）ごとに、入っている曲の数と、最初に出てきた順
        var counts: [String: Int] = [:]
        var order: [String] = []
        var names: [String: String] = [:]
        var found: [String: MusicShelfItem] = [:]
        func tally(_ name: String) -> String? {
            let key = MusicTextMatching.normalized(name)
            guard !key.isEmpty else { return nil }
            if counts[key] == nil { order.append(key); names[key] = name }
            counts[key, default: 0] += 1
            return key
        }
        for track in tracks {
            if let artists = artistsOfSong[track.id], !artists.isEmpty {
                for artist in artists {
                    if let key = tally(artist.name), found[key] == nil { found[key] = remember(artist) }
                }
            } else {
                for name in Self.splitArtistNames(track.artistName) { _ = tally(name) }
            }
        }
        let top = order.enumerated()
            .sorted { (counts[$0.element] ?? 0, -$0.offset) > (counts[$1.element] ?? 0, -$1.offset) }
            .prefix(12)
            .map(\.element)

        // 写真の分からない人は、カタログで名前の同じ人を探す
        let missing = top.filter { found[$0] == nil }.compactMap { key in names[key].map { (key, $0) } }
        await withTaskGroup(of: (String, Artist?).self) { group in
            for (key, name) in missing {
                group.addTask {
                    var request = MusicCatalogSearchRequest(term: name, types: [Artist.self])
                    request.limit = 5
                    let artists = (try? await request.response().artists) ?? []
                    let match = artists.first { MusicTextMatching.normalized($0.name) == key }
                        ?? artists.first { MusicTextMatching.matches($0.name, name) }
                    return (key, match)
                }
            }
            for await (key, artist) in group {
                if let artist { found[key] = remember(artist) }
            }
        }
        // 同じ人が2回出ないように（ライブラリの名前とカタログの名前が少し違うとき）
        var seen = Set<String>()
        let result = top.compactMap { found[$0] }.filter { seen.insert($0.id).inserted }
        playlistArtistsCache[id] = result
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
        let playlist = try await loadedPlaylist(id: id)
        try await MusicLibrary.shared.add(playlist)
    }

    /// 読んだプレイリストの中の曲（ライブラリだけの曲は、カタログの ID で読めないので、ここから探す）
    func loadedPlaylistTrack(id: String) -> Track? {
        for tracks in playlistTracks.values {
            if let track = tracks.first(where: { $0.id.rawValue == id }) { return track }
        }
        return nil
    }

    /// プレイリストを、その曲から（シャッフルならばらばらに）アプリの中で再生する
    func playPlaylist(id: String, from index: Int, shuffle: Bool) async throws {
        _ = try await loadedPlaylist(id: id)
        let tracks = playlistTracks[id] ?? []
        guard !tracks.isEmpty else { throw AppleMusicError.notInCatalog }
        let start = tracks.indices.contains(index) ? tracks[index] : tracks[0]
        try await playInApp(ApplicationMusicPlayer.Queue(for: tracks, startingAt: start), shuffle: shuffle)
    }

    /// ラジオ（ステーション）を再生する
    func playStation(id: String) async throws {
        // 前に起動したときに残したホームから開くと、まだ読んでいない。カタログから読む
        if stations[id] == nil, MusicLinks.isCatalogID(id) || id.hasPrefix("ra.") {
            stations[id] = try? await MusicCatalogResourceRequest<Station>(matching: \.id, equalTo: MusicItemID(id))
                .response().items.first
        }
        guard let station = stations[id] else { throw AppleMusicError.notInCatalog }
        try await playInApp(ApplicationMusicPlayer.Queue(for: [station]), shuffle: nil)
    }

    // MARK: - 読んだものを覚えておく

    func remember(_ album: Album) -> MusicShelfItem {
        MusicShelfItem(id: album.id.rawValue, kind: .album, title: album.title, subtitle: album.artistName,
                       artwork: album.artwork)
    }

    func remember(_ playlist: Playlist) -> MusicShelfItem {
        playlists[playlist.id.rawValue] = playlist
        var item = MusicShelfItem(id: playlist.id.rawValue, kind: .playlist, title: playlist.name,
                                  subtitle: playlist.curatorName ?? "プレイリスト", artwork: playlist.artwork)
        // あなた向けのミックスでは、入っているアーティストの名前（「A、B、C、およびその他」）が入る
        item.note = (playlist.shortDescription ?? playlist.standardDescription).flatMap(Self.plainNote)
        return item
    }

    private func remember(_ station: Station) -> MusicShelfItem {
        stations[station.id.rawValue] = station
        return MusicShelfItem(id: station.id.rawValue, kind: .station, title: station.name, subtitle: "ステーション",
                              artwork: station.artwork)
    }

    private func remember(_ song: Song) -> MusicShelfItem {
        rememberSong(song)
        return MusicShelfItem(id: song.id.rawValue, kind: .song, title: song.title, subtitle: song.artistName,
                              artwork: song.artwork)
    }

    private func remember(_ artist: Artist) -> MusicShelfItem {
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
    private func loadedPlaylist(id: String) async throws -> Playlist {
        if playlistTracks[id] != nil, let known = playlists[id] { return known }
        if let running = playlistTasks[id] { return try await running.value }
        let task = Task { @MainActor in try await fetchPlaylist(id: id) }
        playlistTasks[id] = task
        defer { playlistTasks[id] = nil }
        return try await task.value
    }

    private func fetchPlaylist(id: String) async throws -> Playlist {
        var playlist = playlists[id]
        if playlist == nil, !id.hasPrefix("p.") {
            playlist = try await MusicCatalogResourceRequest<Playlist>(matching: \.id, equalTo: MusicItemID(id))
                .response().items.first
        }
        if playlist == nil {
            var request = MusicLibraryRequest<Playlist>()
            request.filter(matching: \.id, equalTo: MusicItemID(id))
            playlist = try await request.response().items.first
        }
        guard let found = playlist else { throw AppleMusicError.notInCatalog }
        let detailed = try await found.with([.tracks])
        var tracks = detailed.tracks
        var all = Array(tracks ?? [])
        while all.count < 500, let next = try await tracks?.nextBatch() {
            all += next
            tracks = next
        }
        playlists[id] = detailed
        playlistTracks[id] = all
        return detailed
    }
}
