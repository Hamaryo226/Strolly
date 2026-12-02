import Foundation
import MusicKit
import SoundWalkCore

/// 曲のクレジット（「クレジットを表示」）
struct SongCredits: Identifiable {
    let id: String
    let title: String
    let artist: String
    let album: String?
    let composer: String?
    let work: String?
    let genres: [String]
    let releaseDate: Date?
    let isrc: String?
    let durationMs: Int?
}

/// ライブラリのプレイリスト（「プレイリストに追加」の行き先）
struct LibraryPlaylistRef: Identifiable, Hashable {
    let id: String
    let name: String
}

/// 曲の「…」のメニューの操作（ミュージックアプリと同じ: 追加・お気に入り・共有・プレイリストに追加・次に再生・あとに再生・
/// ステーションを作成・クレジットを表示）
extension AppleMusicCatalog {
    /// 曲をライブラリに追加する
    func addSongToLibrary(id: String) async throws {
        try await MusicLibrary.shared.add(song(id: id))
        MusicLibrarySync.shared.libraryDidChange()
    }

    /// Apple Music の「お気に入りの曲」に追加する。
    func addSongToFavorites(id: String) async throws {
        guard Self.isAuthorized else { throw AppleMusicError.notAuthorized }
        var endpoint = URLComponents()
        endpoint.scheme = "https"
        endpoint.host = "api.music.apple.com"
        let catalogID: String
        if MusicLinks.isCatalogID(id) {
            catalogID = id
        } else {
            endpoint.path = "/v1/me/library/songs"
            endpoint.queryItems = [URLQueryItem(name: "ids", value: id), URLQueryItem(name: "include", value: "catalog")]
            guard let url = endpoint.url else { throw AppleMusicError.notInCatalog }
            let data = try await MusicDataRequest(urlRequest: URLRequest(url: url)).response().data
            guard let match = MusicHistoryResources.catalogSongAliases(in: data)[id],
                  MusicLinks.isCatalogID(match) else { throw AppleMusicError.notInCatalog }
            catalogID = match
        }
        endpoint.path = "/v1/me/favorites"
        endpoint.queryItems = [URLQueryItem(name: "ids[songs]", value: catalogID)]
        guard let url = endpoint.url else { throw AppleMusicError.notInCatalog }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        _ = try await MusicDataRequest(urlRequest: request).response()
        MusicLibrarySync.shared.libraryDidChange()
    }

    /// お気に入りの曲（ids のうち）。Apple Music API の評価（1 がお気に入り。iOS 17.1 からはお気に入りの星と同じ）
    func favoriteSongs(ids: [String]) async throws -> Set<String> {
        #if DEBUG
        if MusicWorkspaceDemo.loadsVisibleRatings {
            return try await MusicLibrarySync.shared.favoriteRatings.favorites(in: Set(ids), fetch: MusicWorkspaceDemo.visibleRatings)
        }
        if let demo = MusicWorkspaceDemo.syncedFavorites(ids: ids) {
            return try await MusicLibrarySync.shared.favoriteRatings.favorites(in: Set(ids)) { demo.intersection($0) }
        }
        #endif
        guard Self.isAuthorized else { throw AppleMusicError.notAuthorized }
        let supported = Set(ids.filter { MusicLinks.isCatalogID($0) || $0.hasPrefix("i.") })
        return try await MusicLibrarySync.shared.favoriteRatings.favorites(in: supported, fetch: Self.fetchFavoriteSongs)
    }

    private static func fetchFavoriteSongs(_ ids: Set<String>) async throws -> Set<String> {
        let libraryIDs = ids.filter { $0.hasPrefix("i.") }.sorted()
        let catalogIDs = ids.subtracting(libraryIDs).sorted()
        return try await withThrowingTaskGroup(of: Set<String>.self) { group in
            for (type, songIDs) in [("songs", catalogIDs), ("library-songs", libraryIDs)] {
                for start in stride(from: 0, to: songIDs.count, by: 100) {
                    let batch = songIDs[start..<min(start + 100, songIDs.count)]
                    group.addTask {
                        var endpoint = URLComponents(string: "https://api.music.apple.com/v1/me/ratings/\(type)")!
                        endpoint.queryItems = [URLQueryItem(name: "ids", value: batch.joined(separator: ","))]
                        let response = try await MusicDataRequest(urlRequest: URLRequest(url: endpoint.url!, timeoutInterval: 12)).response()
                        let payload = try JSONDecoder().decode(SongRatings.self, from: response.data)
                        return Set(payload.data.filter { $0.attributes?.value == 1 }.map(\.id))
                    }
                }
            }
            var favorites = Set<String>()
            for try await batch in group { favorites.formUnion(batch) }
            return favorites
        }
    }

    private struct SongRatings: Decodable {
        struct Rating: Decodable {
            struct Attributes: Decodable { let value: Int }
            let id: String
            let attributes: Attributes?
        }
        let data: [Rating]
    }

    /// 曲をお気に入りにする・外す
    func setFavorite(songID: String, _ favorite: Bool) async throws {
        guard Self.isAuthorized else { throw AppleMusicError.notAuthorized }
        let type = songID.hasPrefix("i.") ? "library-songs" : "songs"
        guard type == "library-songs" || MusicLinks.isCatalogID(songID),
              let url = URL(string: "https://api.music.apple.com/v1/me/ratings/\(type)/\(songID)") else {
            throw AppleMusicError.notInCatalog
        }
        var request = URLRequest(url: url)
        if favorite {
            request.httpMethod = "PUT"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: ["type": "rating", "attributes": ["value": 1]])
        } else {
            request.httpMethod = "DELETE"
        }
        _ = try await MusicDataRequest(urlRequest: request).response()
        MusicLibrarySync.shared.libraryDidChange()
    }

    /// 曲を足せるライブラリのプレイリスト（自分で作ったもの）
    func editableLibraryPlaylists() async throws -> [LibraryPlaylistRef] {
        let items = try await MusicLibrarySync.shared.playlists()
        return items.filter { $0.curatorName == nil || $0.kind == .userShared }
            .map { LibraryPlaylistRef(id: $0.id.rawValue, name: $0.name) }
    }

    /// 曲をライブラリのプレイリストに足す
    func addSong(id: String, toPlaylist playlistID: String) async throws {
        var request = MusicLibraryRequest<Playlist>()
        request.filter(matching: \.id, equalTo: MusicItemID(playlistID))
        guard let playlist = try await request.response().items.first else { throw AppleMusicError.notInCatalog }
        _ = try await MusicLibrary.shared.add(song(id: id), to: playlist)
        MusicLibrarySync.shared.libraryDidChange()
    }

    /// 曲を「次に再生」（next）か「あとに再生」に入れる（何も鳴っていなければ、その曲を鳴らす）
    func enqueue(songID: String, next: Bool, libraryTrack displayedTrack: Track? = nil) async throws {
        if let displayedTrack {
            try await enqueue([displayedTrack], ids: [songID], next: next, requiresSubscription: false)
            return
        }
        if !MusicLinks.isCatalogID(songID) {
            guard Self.isAuthorized else { throw AppleMusicError.notAuthorized }
            let track = try await libraryTrack(id: songID)
            try await enqueue([track], ids: [songID], next: next, requiresSubscription: false)
            return
        }
        try await enqueue([song(id: songID)], ids: [songID], next: next)
    }

    /// アルバムの全部の曲を、アルバムの順に「次に再生」か「あとに再生」に入れる
    func enqueueAlbum(id: String, inLibrary: Bool, next: Bool) async throws {
        guard Self.isAuthorized else { throw AppleMusicError.notAuthorized }
        if inLibrary || !MusicLinks.isCatalogID(id) {
            let tracks = try await playableLibraryAlbumTracks(id: id)
            guard !tracks.isEmpty else { throw AppleMusicError.notInCatalog }
            try await enqueue(tracks, ids: tracks.map(\.id.rawValue), next: next, requiresSubscription: false)
            return
        }
        var request = MusicCatalogResourceRequest<Album>(matching: \.id, equalTo: MusicItemID(id))
        request.properties = [.tracks]
        guard let tracks = try await request.response().items.first?.tracks, !tracks.isEmpty else {
            throw AppleMusicError.notInCatalog
        }
        let items = Array(tracks)
        try await enqueue(items, ids: items.map(\.id.rawValue), next: next)
    }

    /// 曲を並びに入れる。「次に再生」は、先に「次に再生」に入れた曲のあとに入れる（先に入れた順に鳴る）。
    /// MusicKit の「次に」（afterCurrentEntry）は今の曲のすぐあとに入れるので、そのままだとあとに入れた曲から鳴ってしまう
    private func enqueue<Item: PlayableMusicItem>(_ items: [Item], ids: [String], next: Bool,
                                                   requiresSubscription: Bool = true) async throws {
        let player = AppleMusicPlayback.shared
        let libraryIDs = requiresSubscription ? [] : Set(ids)
        await player.endPreview()
        if player.queue.currentEntry == nil {
            try await playInApp(ApplicationMusicPlayer.Queue(for: items), shuffle: nil, requiresSubscription: requiresSubscription,
                                libraryTrackIDs: libraryIDs)
            return
        }
        try await player.enqueue(items.map { MusicPlayer.Queue.Entry($0) }, ids: ids, next: next, libraryIDs: libraryIDs)
    }

    /// 曲を並べたプレイリストをライブラリに作る（歩いた日の曲など）。作ったプレイリストを開くリンクを返す
    func createPlaylist(name: String, description: String?, songIDs: [String]) async throws -> URL? {
        guard Self.isAuthorized else { throw AppleMusicError.notAuthorized }
        var seen = Set<String>()
        let ids = songIDs.filter { MusicLinks.isCatalogID($0) && seen.insert($0).inserted }
        let found = try await songs(ids: ids)
        let items = ids.compactMap { found[$0] }
        guard !items.isEmpty else { throw AppleMusicError.notInCatalog }
        let playlist = try await MusicLibrary.shared.createPlaylist(name: name, description: description, items: items)
        MusicLibrarySync.shared.libraryDidChange()
        return playlist.url
    }

    /// 曲から作ったステーションを鳴らす
    func playStation(forSong songID: String) async throws {
        try await playbackRequests.run { [self] request in
            let seed = try await song(id: songID)
            try playbackRequests.check(request)
            guard let station = try await seed.with([.station]).station else {
                throw AppleMusicError.notInCatalog
            }
            try playbackRequests.check(request)
            try await playInApp(ApplicationMusicPlayer.Queue(for: [station]), request: request, shuffle: nil)
        }
    }

    /// 曲のクレジット
    func credits(songID: String) async throws -> SongCredits {
        let song = try await song(id: songID)
        return SongCredits(id: songID, title: song.title, artist: song.artistName, album: song.albumTitle,
                           composer: song.composerName, work: song.workName, genres: song.genreNames.filter { $0 != "ミュージック" },
                           releaseDate: song.releaseDate, isrc: song.isrc,
                           durationMs: song.duration.map { Int($0 * 1000) })
    }
}

/// 「次に再生」に入れた曲（先に入れた順に鳴らすため、次に入れる場所を探すのに使う）
@MainActor
enum PlayNextOrder {
    /// 入れた曲の ID（並びを入れ替えて鳴らし始めたら空にする）
    static var ids: Set<String> = []

    /// 並びの1曲の ID（入れたばかりでまだ読み終えていない曲は、入れたものの ID）
    static func itemID(_ entry: MusicPlayer.Queue.Entry) -> String? {
        if let item = entry.item { return item.id.rawValue }
        if let song = entry.transientItem as? Song { return song.id.rawValue }
        if let track = entry.transientItem as? Track { return track.id.rawValue }
        return nil
    }
}
