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
    }

    /// お気に入りの曲（ids のうち）。Apple Music API の評価（1 がお気に入り。iOS 17.1 からはお気に入りの星と同じ）
    func favoriteSongs(ids: [String]) async -> Set<String> {
        let catalogIDs = ids.filter { MusicLinks.isCatalogID($0) }
        guard Self.isAuthorized, !catalogIDs.isEmpty,
              let url = URL(string: "https://api.music.apple.com/v1/me/ratings/songs?ids=\(catalogIDs.joined(separator: ","))"),
              let response = try? await MusicDataRequest(urlRequest: URLRequest(url: url)).response(),
              let json = try? JSONSerialization.jsonObject(with: response.data) as? [String: Any],
              let data = json["data"] as? [[String: Any]] else { return [] }
        return Set(data.compactMap { item in
            let value = (item["attributes"] as? [String: Any])?["value"] as? Int
            return value == 1 ? item["id"] as? String : nil
        })
    }

    /// 曲をお気に入りにする・外す
    func setFavorite(songID: String, _ favorite: Bool) async throws {
        guard Self.isAuthorized else { throw AppleMusicError.notAuthorized }
        guard MusicLinks.isCatalogID(songID),
              let url = URL(string: "https://api.music.apple.com/v1/me/ratings/songs/\(songID)") else {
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
    }

    /// 曲を足せるライブラリのプレイリスト（自分で作ったもの）
    func editableLibraryPlaylists() async -> [LibraryPlaylistRef] {
        guard Self.isAuthorized else { return [] }
        var request = MusicLibraryRequest<Playlist>()
        request.limit = 100
        guard let items = try? await request.response().items else { return [] }
        return items.filter { $0.curatorName == nil || $0.kind == .userShared }
            .map { LibraryPlaylistRef(id: $0.id.rawValue, name: $0.name) }
    }

    /// 曲をライブラリのプレイリストに足す
    func addSong(id: String, toPlaylist playlistID: String) async throws {
        var request = MusicLibraryRequest<Playlist>()
        request.filter(matching: \.id, equalTo: MusicItemID(playlistID))
        guard let playlist = try await request.response().items.first else { throw AppleMusicError.notInCatalog }
        _ = try await MusicLibrary.shared.add(song(id: id), to: playlist)
    }

    /// 曲を「次に再生」（next）か「あとに再生」に入れる（何も鳴っていなければ、その曲を鳴らす）
    func enqueue(songID: String, next: Bool) async throws {
        // ライブラリだけの曲（プレイリストの中）は、読んだプレイリストの曲を使う
        if !MusicLinks.isCatalogID(songID), let track = loadedPlaylistTrack(id: songID) {
            try await enqueue([track], ids: [songID], next: next)
            return
        }
        try await enqueue([song(id: songID)], ids: [songID], next: next)
    }

    /// チャットで指定された曲を順番に追加する。停止中のプレイヤーはキューだけ作る。
    func enqueueSongs(ids: [String], next: Bool) async throws {
        guard Self.isAuthorized else { throw AppleMusicError.notAuthorized }
        let found = try await songs(ids: ids)
        let items = ids.compactMap { found[$0] }
        guard !items.isEmpty, items.count == ids.count else { throw AppleMusicError.notInCatalog }
        try await enqueue(items, ids: ids, next: next, startIfIdle: false)
    }

    /// アルバムの全部の曲を、アルバムの順に「次に再生」か「あとに再生」に入れる
    func enqueueAlbum(id: String, next: Bool) async throws {
        guard Self.isAuthorized else { throw AppleMusicError.notAuthorized }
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
    private func enqueue<Item: PlayableMusicItem>(_ items: [Item], ids: [String], next: Bool, startIfIdle: Bool = true) async throws {
        let player = ApplicationMusicPlayer.shared
        if player.queue.currentEntry == nil {
            if startIfIdle {
                try await playInApp(ApplicationMusicPlayer.Queue(for: items), shuffle: nil)
            } else if player.queue.entries.isEmpty {
                replacePlaybackQueue(ApplicationMusicPlayer.Queue(for: items))
                PlayNextOrder.ids = next ? Set(ids) : []
            } else if next {
                let entries = player.queue.entries
                let waiting = entries.prefix {
                    PlayNextOrder.itemID($0).map { PlayNextOrder.ids.contains($0) } ?? false
                }.count
                let position = entries.index(entries.startIndex, offsetBy: waiting)
                player.queue.entries.insert(contentsOf: items.map { MusicPlayer.Queue.Entry($0) }, at: position)
                PlayNextOrder.ids.formUnion(ids)
            } else {
                try await player.queue.insert(items, position: .tail)
            }
            return
        }
        guard next else {
            try await player.queue.insert(items, position: .tail)
            return
        }
        // 今の曲のあとに続いている、前に「次に再生」に入れた曲の数
        let entries = player.queue.entries
        let list = Array(entries)
        var waiting = 0
        if let current = player.queue.currentEntry, let index = list.firstIndex(where: { $0.id == current.id }) {
            for entry in list[(index + 1)...] {
                guard let id = PlayNextOrder.itemID(entry), PlayNextOrder.ids.contains(id) else { break }
                waiting += 1
            }
            if waiting > 0 {
                let at = entries.index(entries.startIndex, offsetBy: index + 1 + waiting)
                player.queue.entries.insert(contentsOf: items.map { MusicPlayer.Queue.Entry($0) }, at: at)
                PlayNextOrder.ids.formUnion(ids)
                return
            }
        }
        // 待っている曲がなければ、今の曲のすぐあと（ここから新しく覚え直す）
        try await player.queue.insert(items, position: .afterCurrentEntry)
        PlayNextOrder.ids = Set(ids)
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
        return playlist.url
    }

    /// 曲から作ったステーションを鳴らす
    func playStation(forSong songID: String) async throws {
        guard let station = try await song(id: songID).with([.station]).station else {
            throw AppleMusicError.notInCatalog
        }
        try await playInApp(ApplicationMusicPlayer.Queue(for: [station]), shuffle: nil)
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
