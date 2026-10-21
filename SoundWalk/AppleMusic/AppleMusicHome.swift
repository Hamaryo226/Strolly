import Foundation
import MusicKit
import SoundWalkCore

/// ミュージックのタブ（ホーム・検索・プレイリスト）に並べる1つの項目
struct MusicShelfItem: Identifiable, Hashable {
    enum Kind: Hashable {
        case album, playlist, station, artist, song
    }

    let id: String
    let kind: Kind
    let title: String
    let subtitle: String?
    /// ライブラリの項目の画像は musicKit:// の URL なので、MusicKit の `ArtworkImage` で描く
    let artwork: MusicKit.Artwork?
}

/// ホームの1段（「最近再生した項目」・おすすめの1つ・プレイリスト）
struct MusicHomeSection: Identifiable {
    let id: String
    let title: String
    let items: [MusicShelfItem]
}

/// 検索の結果
struct MusicSearchResults {
    var songs: [MusicShelfItem] = []
    var artists: [MusicShelfItem] = []
    var albums: [MusicShelfItem] = []
    var playlists: [MusicShelfItem] = []

    var isEmpty: Bool { songs.isEmpty && artists.isEmpty && albums.isEmpty && playlists.isEmpty }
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
}

/// ミュージックのタブの中身を MusicKit から読む（Apple Music のホームと同じもの）
extension AppleMusicCatalog {
    /// ホーム: 最近再生した項目・あなたへのおすすめ・ライブラリのプレイリスト（読めたものだけ）
    func homeSections() async throws -> [MusicHomeSection] {
        guard Self.isAuthorized else { throw AppleMusicError.notAuthorized }
        async let recent = try? MusicRecentlyPlayedContainerRequest().response()
        async let recommended = try? MusicPersonalRecommendationsRequest().response()
        var libraryRequest = MusicLibraryRequest<Playlist>()
        libraryRequest.limit = 30
        async let library = try? libraryRequest.response()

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
            sections.append(MusicHomeSection(id: recommendation.id.rawValue, title: recommendation.title ?? "おすすめ",
                                             items: shelf))
        }
        if let playlists = await library?.items, !playlists.isEmpty {
            sections.append(MusicHomeSection(id: "library-playlists", title: "ライブラリのプレイリスト",
                                             items: playlists.map { remember($0) }))
        }
        return sections
    }

    /// Apple Music のカタログを探す（曲・アーティスト・アルバム・プレイリスト）
    func search(_ term: String) async throws -> MusicSearchResults {
        guard Self.isAuthorized else { throw AppleMusicError.notAuthorized }
        var request = MusicCatalogSearchRequest(term: term, types: [Song.self, Artist.self, Album.self, Playlist.self])
        request.limit = 15
        let response = try await request.response()
        return MusicSearchResults(songs: response.songs.map { remember($0) },
                                  artists: response.artists.map {
                                      MusicShelfItem(id: $0.id.rawValue, kind: .artist, title: $0.name, subtitle: "アーティスト",
                                                     artwork: $0.artwork)
                                  },
                                  albums: response.albums.map { remember($0) },
                                  playlists: response.playlists.map { remember($0) })
    }

    /// プレイリストのページの中身（ライブラリのプレイリストも、カタログのプレイリストも）
    func playlistPage(id: String) async throws -> MusicPlaylistPage {
        guard Self.isAuthorized else { throw AppleMusicError.notAuthorized }
        let playlist = try await loadedPlaylist(id: id)
        let tracks = playlistTracks[id] ?? []
        return MusicPlaylistPage(id: id, name: playlist.name, curator: playlist.curatorName, artwork: playlist.artwork,
                                 tracks: tracks.map(Self.shelfItem),
                                 durationMs: tracks.reduce(0) { $0 + Int(($1.duration ?? 0) * 1000) })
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
        guard let station = stations[id] else { throw AppleMusicError.notInCatalog }
        try await playInApp(ApplicationMusicPlayer.Queue(for: [station]), shuffle: nil)
    }

    // MARK: - 読んだものを覚えておく

    private func remember(_ album: Album) -> MusicShelfItem {
        MusicShelfItem(id: album.id.rawValue, kind: .album, title: album.title, subtitle: album.artistName,
                       artwork: album.artwork)
    }

    private func remember(_ playlist: Playlist) -> MusicShelfItem {
        playlists[playlist.id.rawValue] = playlist
        return MusicShelfItem(id: playlist.id.rawValue, kind: .playlist, title: playlist.name,
                              subtitle: playlist.curatorName ?? "プレイリスト", artwork: playlist.artwork)
    }

    private func remember(_ station: Station) -> MusicShelfItem {
        stations[station.id.rawValue] = station
        return MusicShelfItem(id: station.id.rawValue, kind: .station, title: station.name, subtitle: "ステーション",
                              artwork: station.artwork)
    }

    private func remember(_ song: Song) -> MusicShelfItem {
        rememberSong(song)
        return MusicShelfItem(id: song.id.rawValue, kind: .song, title: song.title,
                              subtitle: [song.artistName, song.albumTitle].compactMap { $0 }.joined(separator: " · "),
                              artwork: song.artwork)
    }

    private static func shelfItem(_ track: Track) -> MusicShelfItem {
        MusicShelfItem(id: track.id.rawValue, kind: .song, title: track.title, subtitle: track.artistName,
                       artwork: track.artwork)
    }

    /// 曲まで読んだプレイリスト（曲は長くても続きを読む。多すぎる分は読まない）
    private func loadedPlaylist(id: String) async throws -> Playlist {
        if playlistTracks[id] != nil, let known = playlists[id] { return known }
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
