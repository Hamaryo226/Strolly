import Foundation
import SoundWalkCore

enum SpotifyAPIError: Error, LocalizedError {
    case notAuthorized
    /// 403。Development Mode で、開発者アプリに登録されていないアカウントのトークンを使った
    case forbidden
    case rateLimited(retryAfter: TimeInterval)
    case http(status: Int)
    case invalidResponse

    var errorDescription: String? {
        switch self {
        case .notAuthorized: return "Spotifyにログインしてください"
        case .forbidden:
            return "このSpotifyアカウントは、入力したClient IDの開発者アプリを使えません。開発者アプリを作ったのと同じアカウントでログインしてください"
        case .rateLimited(let s): return "Spotify APIの呼び出し制限中です（\(Int(s))秒後に再試行）"
        case .http(let status): return "Spotify APIエラー（\(status)）"
        case .invalidResponse: return "Spotifyからの応答を解釈できませんでした"
        }
    }
}

struct SpotifyUser: Decodable, Sendable {
    let id: String
    let displayName: String?
    /// "premium" / "free" / "open"。
    /// 2026年3月以降、Development Modeのアプリでは /me から削除され返ってこない
    let product: String?

    /// 判定できたときだけ true/false、フィールドがなければ nil（判定不能）
    var isPremium: Bool? { product.map { $0 == "premium" } }

    enum CodingKeys: String, CodingKey {
        case id, product
        case displayName = "display_name"
    }
}

/// トークン管理とWeb API呼び出し
actor SpotifyAPIClient {
    private let store: SpotifyTokenStore
    private let session: URLSession
    private var tokens: SpotifyTokens?
    private var refreshTask: Task<SpotifyTokens, Error>?

    init(store: SpotifyTokenStore = SpotifyTokenStore(), session: URLSession = .shared) {
        self.store = store
        self.session = session
        self.tokens = store.load()
    }

    var isLoggedIn: Bool { tokens != nil }

    /// 「最近再生した曲」を読めるか。スコープを足す前にログインしたトークンでは false（再ログインが必要）
    var canReadRecentlyPlayed: Bool { tokens?.grants("user-read-recently-played") ?? false }

    /// プレイヤー画面の操作（スキップ・お気に入り）ができるか。できなければ再ログインが必要
    var canControlPlayback: Bool {
        guard let tokens else { return false }
        return tokens.grants("user-modify-playback-state") && tokens.grants("user-library-modify")
            && tokens.grants("user-library-read")
    }

    func setTokens(_ tokens: SpotifyTokens) {
        self.tokens = tokens
        store.save(tokens)
    }

    func logout() {
        tokens = nil
        store.clear()
    }

    // MARK: - API

    func currentUser() async throws -> SpotifyUser {
        let (data, response) = try await authorizedGET(path: "me")
        guard response.statusCode == 200 else { throw SpotifyAPIError.http(status: response.statusCode) }
        return try JSONDecoder().decode(SpotifyUser.self, from: data)
    }

    /// 現在の再生状態。`observedAt` はリクエスト送信と応答受信の中間時刻（通信遅延の半分を補正）
    func currentlyPlaying() async throws -> PlaybackSnapshot {
        let sentAt = Date()
        let (data, response) = try await authorizedGET(
            path: "me/player/currently-playing",
            query: [URLQueryItem(name: "additional_types", value: "episode")])
        let receivedAt = Date()
        let observedAt = sentAt.addingTimeInterval(receivedAt.timeIntervalSince(sentAt) / 2)

        switch response.statusCode {
        case 204:
            return PlaybackSnapshot(observedAt: observedAt, content: nil)
        case 200:
            guard !data.isEmpty else { return PlaybackSnapshot(observedAt: observedAt, content: nil) }
            let body = try JSONDecoder().decode(CurrentlyPlayingResponse.self, from: data)
            var snapshot = body.snapshot(observedAt: observedAt)
            // 応答が遅いほど、状態を取った時刻が中間から外れている恐れが大きい（往復の半分まで）
            snapshot.uncertainty = receivedAt.timeIntervalSince(sentAt) / 2
            return snapshot
        default:
            throw SpotifyAPIError.http(status: response.statusCode)
        }
    }

    /// 最近再生した曲（新しい順、最大50件）。`after` より後に再生し終えたものだけ
    func recentlyPlayed(after: Date) async throws -> [RecentlyPlayedItem] {
        let afterMs = Int64(after.timeIntervalSince1970 * 1000)
        let (data, response) = try await authorizedGET(
            path: "me/player/recently-played",
            query: [URLQueryItem(name: "limit", value: "50"), URLQueryItem(name: "after", value: String(afterMs))])
        guard response.statusCode == 200 else { throw SpotifyAPIError.http(status: response.statusCode) }
        return try JSONDecoder().decode(RecentlyPlayedResponse.self, from: data).items.compactMap(\.item)
    }

    // MARK: - プレイヤーの操作（Premium が必要）

    enum PlayerCommand {
        case next, previous, play, pause
        /// 曲の中の位置（ミリ秒）へ移る
        case seek(ms: Int)

        var method: String {
            switch self {
            case .next, .previous: return "POST"
            case .play, .pause, .seek: return "PUT"
            }
        }

        var path: String {
            switch self {
            case .next: return "me/player/next"
            case .previous: return "me/player/previous"
            case .play: return "me/player/play"
            case .pause: return "me/player/pause"
            case .seek: return "me/player/seek"
            }
        }

        var query: [URLQueryItem] {
            switch self {
            case .seek(let ms): return [URLQueryItem(name: "position_ms", value: String(max(ms, 0)))]
            default: return []
            }
        }
    }

    func send(_ command: PlayerCommand) async throws {
        let (_, response) = try await authorized(method: command.method, path: command.path, query: command.query)
        guard (200..<300).contains(response.statusCode) else { throw SpotifyAPIError.http(status: response.statusCode) }
    }

    /// 次に再生する曲（Spotify のキュー。最大20件ほど）
    func queue() async throws -> [TrackInfo] {
        let (data, response) = try await authorizedGET(path: "me/player/queue")
        guard response.statusCode == 200 else { throw SpotifyAPIError.http(status: response.statusCode) }
        return try JSONDecoder().decode(QueueResponse.self, from: data).queue.compactMap(\.value?.trackInfo)
    }

    /// 今再生に使っている機器の名前（どの機器でも再生していなければ nil）
    func playbackDeviceName() async throws -> String? {
        let (data, response) = try await authorizedGET(path: "me/player")
        if response.statusCode == 204 || data.isEmpty { return nil }
        guard response.statusCode == 200 else { throw SpotifyAPIError.http(status: response.statusCode) }
        struct Player: Decodable {
            struct Device: Decodable { let name: String? }
            let device: Device?
        }
        return try JSONDecoder().decode(Player.self, from: data).device?.name
    }

    /// 曲の入っているアルバムの ID
    func albumID(trackID: String) async throws -> String? {
        try await trackLinks(trackID: trackID).albumID
    }

    /// 曲の入っているアルバムと、アーティスト（名前と ID。共演なら複数）
    func trackLinks(trackID: String) async throws -> (albumID: String?, artists: [(id: String, name: String)]) {
        let (data, response) = try await authorizedGET(path: "tracks/\(trackID)")
        guard response.statusCode == 200 else { throw SpotifyAPIError.http(status: response.statusCode) }
        struct Track: Decodable {
            struct Album: Decodable { let id: String? }
            struct Artist: Decodable { let id: String?; let name: String }
            let album: Album?
            let artists: [Artist]?
        }
        let track = try JSONDecoder().decode(Track.self, from: data)
        return (track.album?.id, (track.artists ?? []).compactMap { a in a.id.map { ($0, a.name) } })
    }

    /// アルバム（シングルも）の中身。曲は51曲以上あれば続けて読む
    func album(id: String) async throws -> SpotifyAlbum {
        let (data, response) = try await authorizedGET(path: "albums/\(id)")
        guard response.statusCode == 200 else { throw SpotifyAPIError.http(status: response.statusCode) }
        let decoded = try JSONDecoder().decode(AlbumResponse.self, from: data)
        var items = decoded.tracks.items
        var next = decoded.tracks.items.count
        while next < decoded.tracks.total && next < 500 {
            let (page, pageResponse) = try await authorizedGET(
                path: "albums/\(id)/tracks",
                query: [URLQueryItem(name: "limit", value: "50"), URLQueryItem(name: "offset", value: String(next))])
            guard pageResponse.statusCode == 200 else { break }
            let more = try JSONDecoder().decode(AlbumResponse.Page.self, from: page).items
            if more.isEmpty { break }
            items += more
            next += more.count
        }
        func refs(_ artists: [AlbumResponse.Artist]?) -> [SpotifyArtistRef] {
            (artists ?? []).compactMap { a in a.id.map { SpotifyArtistRef(id: $0, name: a.name) } }
        }
        return SpotifyAlbum(
            id: decoded.id, name: decoded.name,
            artist: decoded.artists.map(\.name).joined(separator: ", "),
            artists: refs(decoded.artists),
            kind: SpotifyAlbum.Kind(rawValue: decoded.albumType ?? "") ?? .album,
            releaseDate: decoded.releaseDate,
            artworkURL: decoded.images?.first?.url,
            tracks: items.compactMap { item in
                item.id.map { id in
                    SpotifyAlbum.Track(id: id, title: item.name,
                                       artist: (item.artists ?? []).map(\.name).joined(separator: ", "),
                                       artists: refs(item.artists),
                                       durationMs: item.durationMs, number: item.trackNumber, disc: item.discNumber)
                }
            })
    }

    /// アーティストの名前と写真
    func artist(id: String) async throws -> (name: String, imageURL: URL?) {
        let (data, response) = try await authorizedGET(path: "artists/\(id)")
        guard response.statusCode == 200 else { throw SpotifyAPIError.http(status: response.statusCode) }
        struct Artist: Decodable {
            struct Image: Decodable { let url: URL }
            let name: String
            let images: [Image]?
        }
        let artist = try JSONDecoder().decode(Artist.self, from: data)
        return (artist.name, artist.images?.first?.url)
    }

    /// アーティストの人気の曲（最大10曲）
    func artistTopTracks(id: String) async throws -> [SpotifyTopTrack] {
        let (data, response) = try await authorizedGET(path: "artists/\(id)/top-tracks",
                                                       query: [URLQueryItem(name: "market", value: "from_token")])
        guard response.statusCode == 200 else { throw SpotifyAPIError.http(status: response.statusCode) }
        struct Response: Decodable { let tracks: [SpotifyTrackItem] }
        return try JSONDecoder().decode(Response.self, from: data).tracks.map(SpotifyTopTrack.init)
    }

    /// アーティストの曲を検索で探す（人気の曲を読めないときの代わり。検索はおおむね人気の順に返る）。
    /// そのアーティストが参加している曲だけ残す
    func searchTracks(byArtist name: String) async throws -> [SpotifyTopTrack] {
        let (data, response) = try await authorizedGET(
            path: "search",
            query: [URLQueryItem(name: "q", value: "artist:\"\(name)\""), URLQueryItem(name: "type", value: "track"),
                    URLQueryItem(name: "market", value: "from_token"), URLQueryItem(name: "limit", value: "10")])
        guard response.statusCode == 200 else { throw SpotifyAPIError.http(status: response.statusCode) }
        struct Response: Decodable {
            struct Tracks: Decodable { let items: [SpotifyTrackItem] }
            let tracks: Tracks
        }
        let items = try JSONDecoder().decode(Response.self, from: data).tracks.items
        var seen = Set<String>()
        return items
            .filter { ($0.artists ?? []).contains { $0.name == name } }
            .map(SpotifyTopTrack.init)
            // 同じ曲の別の版（シングルとアルバムの両方に入っている等）は1つにする
            .filter { seen.insert($0.track.title.lowercased()).inserted }
    }

    /// アーティストのアルバム・シングル（新しい順。最大50件）。
    /// 開発者モードのアプリは1回に10件までしか読めないので、10件ずつ続けて読む
    func artistAlbums(id: String) async throws -> [SpotifyAlbumSummary] {
        var result: [SpotifyAlbumSummary] = []
        var offset = 0
        while offset < 50 {
            let (data, response) = try await authorizedGET(
                path: "artists/\(id)/albums",
                query: [URLQueryItem(name: "include_groups", value: "album,single,compilation"),
                        URLQueryItem(name: "market", value: "from_token"),
                        URLQueryItem(name: "limit", value: "10"),
                        URLQueryItem(name: "offset", value: String(offset))])
            guard response.statusCode == 200 else {
                if result.isEmpty { throw SpotifyAPIError.http(status: response.statusCode) }
                break
            }
            struct Page: Decodable {
                struct Item: Decodable {
                    struct Image: Decodable { let url: URL }
                    let id: String
                    let name: String
                    let albumType: String?
                    let releaseDate: String?
                    let images: [Image]?
                    let totalTracks: Int?
                    enum CodingKeys: String, CodingKey {
                        case id, name, images
                        case albumType = "album_type"
                        case releaseDate = "release_date"
                        case totalTracks = "total_tracks"
                    }
                }
                let items: [Item]
                let next: String?
            }
            let page = try JSONDecoder().decode(Page.self, from: data)
            result += page.items.map {
                SpotifyAlbumSummary(id: $0.id, name: $0.name,
                                    kind: SpotifyAlbum.Kind(rawValue: $0.albumType ?? "") ?? .album,
                                    releaseDate: $0.releaseDate, artworkURL: $0.images?.first?.url,
                                    totalTracks: $0.totalTracks)
            }
            guard page.next != nil, !page.items.isEmpty else { break }
            offset += page.items.count
        }
        // 同じ名前・同じ種類の作品（国ごとの別の版）は新しいものだけ残す
        var seen = Set<String>()
        return result
            .sorted { ($0.releaseDate ?? "") > ($1.releaseDate ?? "") }
            .filter { seen.insert("\($0.kind.rawValue)|\($0.name.lowercased())").inserted }
    }

    /// 曲を並べて、そのうちの1曲から再生する（人気の曲など、アルバムでない並び）
    func play(trackIDs: [String], from index: Int) async throws {
        let body: [String: Any] = ["uris": trackIDs.map { "spotify:track:\($0)" }, "offset": ["position": index]]
        let (_, response) = try await authorized(method: "PUT", path: "me/player/play",
                                                 body: try JSONSerialization.data(withJSONObject: body))
        guard (200..<300).contains(response.statusCode) else { throw SpotifyAPIError.http(status: response.statusCode) }
    }

    /// アルバムの、指定した曲から再生する（アルバムの続きの曲もそのまま流れる）
    func play(albumID: String, fromTrack trackID: String) async throws {
        let body: [String: Any] = ["context_uri": "spotify:album:\(albumID)",
                                   "offset": ["uri": "spotify:track:\(trackID)"]]
        let (_, response) = try await authorized(method: "PUT", path: "me/player/play",
                                                 body: try JSONSerialization.data(withJSONObject: body))
        guard (200..<300).contains(response.statusCode) else { throw SpotifyAPIError.http(status: response.statusCode) }
    }

    /// シャッフルのオン・オフ
    func setShuffle(_ on: Bool) async throws {
        let (_, response) = try await authorized(method: "PUT", path: "me/player/shuffle",
                                                 query: [URLQueryItem(name: "state", value: on ? "true" : "false")])
        guard (200..<300).contains(response.statusCode) else { throw SpotifyAPIError.http(status: response.statusCode) }
    }

    /// 「お気に入りの曲」に入っているか。
    /// 2026年2月に /me/tracks 系は廃止され、URI で指定する /me/library 系に置き換わった
    func isSaved(trackID: String) async throws -> Bool {
        let (data, response) = try await authorized(method: "GET", path: "me/library/contains",
                                                    query: [URLQueryItem(name: "uris", value: "spotify:track:\(trackID)")])
        guard response.statusCode == 200 else { throw SpotifyAPIError.http(status: response.statusCode) }
        return (try JSONDecoder().decode([Bool].self, from: data)).first ?? false
    }

    /// 「お気に入りの曲」に追加・削除する
    func setSaved(_ saved: Bool, trackID: String) async throws {
        let (_, response) = try await authorized(method: saved ? "PUT" : "DELETE", path: "me/library",
                                                 query: [URLQueryItem(name: "uris", value: "spotify:track:\(trackID)")])
        guard (200..<300).contains(response.statusCode) else { throw SpotifyAPIError.http(status: response.statusCode) }
    }

    // MARK: - Internals

    private func authorizedGET(path: String, query: [URLQueryItem] = []) async throws -> (Data, HTTPURLResponse) {
        try await authorized(method: "GET", path: path, query: query)
    }

    private func authorized(method: String, path: String, query: [URLQueryItem] = [],
                            body: Data? = nil) async throws -> (Data, HTTPURLResponse) {
        var components = URLComponents(url: SpotifyConfig.apiBaseURL.appendingPathComponent(path),
                                       resolvingAgainstBaseURL: false)!
        if !query.isEmpty { components.queryItems = query }

        var didRetryAfterRefresh = false
        while true {
            let token = try await validAccessToken()
            var request = URLRequest(url: components.url!)
            request.httpMethod = method
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            if let body {
                request.httpBody = body
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            }
            request.timeoutInterval = 10
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else { throw SpotifyAPIError.invalidResponse }

            switch http.statusCode {
            case 401 where !didRetryAfterRefresh:
                // 期限前に失効した場合は1回だけリフレッシュして再試行
                didRetryAfterRefresh = true
                _ = try await refresh(force: true)
                continue
            case 401:
                throw SpotifyAPIError.notAuthorized
            case 403:
                throw SpotifyAPIError.forbidden
            case 429:
                let retryAfter = http.value(forHTTPHeaderField: "Retry-After").flatMap { TimeInterval($0) } ?? 5
                throw SpotifyAPIError.rateLimited(retryAfter: retryAfter)
            default:
                return (data, http)
            }
        }
    }

    private func validAccessToken() async throws -> String {
        guard let tokens else { throw SpotifyAPIError.notAuthorized }
        if !tokens.isExpiring() { return tokens.accessToken }
        return try await refresh(force: false).accessToken
    }

    /// 同時に複数のリフレッシュが走らないようにまとめる
    private func refresh(force: Bool) async throws -> SpotifyTokens {
        if let refreshTask { return try await refreshTask.value }
        guard let current = tokens else { throw SpotifyAPIError.notAuthorized }
        if !force && !current.isExpiring() { return current }

        let task = Task { try await SpotifyTokenRequest.refresh(current, session: session) }
        refreshTask = task
        defer { refreshTask = nil }
        do {
            let renewed = try await task.value
            setTokens(renewed)
            return renewed
        } catch SpotifyAPIError.notAuthorized {
            logout()
            throw SpotifyAPIError.notAuthorized
        }
    }
}

// MARK: - Token endpoint

enum SpotifyTokenRequest {
    private struct Response: Decodable {
        let accessToken: String
        let expiresIn: TimeInterval
        let refreshToken: String?
        let scope: String?

        enum CodingKeys: String, CodingKey {
            case scope
            case accessToken = "access_token"
            case expiresIn = "expires_in"
            case refreshToken = "refresh_token"
        }
    }

    static func exchange(code: String, verifier: String, session: URLSession = .shared) async throws -> SpotifyTokens {
        let response = try await post([
            "grant_type": "authorization_code",
            "code": code,
            "redirect_uri": SpotifyConfig.redirectURI,
            "client_id": SpotifyConfig.clientID,
            "code_verifier": verifier,
        ], session: session)
        guard let refreshToken = response.refreshToken else { throw SpotifyAPIError.invalidResponse }
        return SpotifyTokens(accessToken: response.accessToken, refreshToken: refreshToken,
                             expiresAt: Date().addingTimeInterval(response.expiresIn), scope: response.scope)
    }

    static func refresh(_ tokens: SpotifyTokens, session: URLSession = .shared) async throws -> SpotifyTokens {
        let response = try await post([
            "grant_type": "refresh_token",
            "refresh_token": tokens.refreshToken,
            "client_id": SpotifyConfig.clientID,
        ], session: session)
        // リフレッシュ時は新しい refresh_token が返らないことがあるので古いものを使い続ける
        return SpotifyTokens(accessToken: response.accessToken,
                             refreshToken: response.refreshToken ?? tokens.refreshToken,
                             expiresAt: Date().addingTimeInterval(response.expiresIn),
                             scope: response.scope ?? tokens.scope)
    }

    private static func post(_ form: [String: String], session: URLSession) async throws -> Response {
        var request = URLRequest(url: SpotifyConfig.tokenURL)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        var components = URLComponents()
        components.queryItems = form.map { URLQueryItem(name: $0.key, value: $0.value) }
        request.httpBody = components.percentEncodedQuery?.data(using: .utf8)

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw SpotifyAPIError.invalidResponse }
        switch http.statusCode {
        case 200: return try JSONDecoder().decode(Response.self, from: data)
        case 400, 401: throw SpotifyAPIError.notAuthorized  // invalid_grant など
        default: throw SpotifyAPIError.http(status: http.statusCode)
        }
    }
}

// MARK: - レスポンス

/// currently-playing と recently-played で共通の曲情報
private struct SpotifyTrackItem: Decodable {
    struct Artist: Decodable { let name: String }
    struct Image: Decodable { let url: URL }
    struct Album: Decodable {
        let name: String
        let images: [Image]?
        let releaseDate: String?
        enum CodingKeys: String, CodingKey {
            case name, images
            case releaseDate = "release_date"
        }
    }

    let id: String?
    let uri: String?
    let name: String
    let durationMs: Int
    let artists: [Artist]?
    let album: Album?

    enum CodingKeys: String, CodingKey {
        case id, uri, name, artists, album
        case durationMs = "duration_ms"
    }

    var trackInfo: TrackInfo {
        TrackInfo(
            id: id ?? uri ?? name,  // ローカルファイルは id が null
            title: name,
            artist: artists?.map(\.name).joined(separator: ", ") ?? "",
            album: album?.name,
            durationMs: durationMs,
            artworkURL: album?.images?.first?.url,
            source: .spotify)
    }
}

/// アルバム（シングル・コンピレーションも）のページに出すもの（Spotify・Apple Music で共通の形）
struct SpotifyAlbum: Sendable, Equatable {
    enum Kind: String, Sendable { case album, single, compilation }

    struct Track: Sendable, Equatable, Identifiable {
        let id: String
        let title: String
        let artist: String
        /// 曲のアーティスト（名前と ID。アーティストのページへ移るのに使う）
        var artists: [SpotifyArtistRef] = []
        let durationMs: Int
        let number: Int
        let disc: Int
    }

    let id: String
    let name: String
    let artist: String
    /// アルバムのアーティスト（名前と ID）
    var artists: [SpotifyArtistRef] = []
    let kind: Kind
    /// "2024"・"2024-05"・"2024-05-01" のどれか
    let releaseDate: String?
    let artworkURL: URL?
    let tracks: [Track]
    /// そのサービスでアルバムを開くリンク（Apple Music。Spotify は曲を選んだ状態のリンクをその場で作る）
    var webURL: URL? = nil

    var year: String? { releaseDate.map { String($0.prefix(4)) } }
    var hasManyDiscs: Bool { Set(tracks.map(\.disc)).count > 1 }
}

/// アーティスト（名前と ID）
struct SpotifyArtistRef: Sendable, Equatable, Hashable, Identifiable {
    let id: String
    let name: String
}

/// アーティストのページの中身。人気の曲・作品は読めなければ nil
struct SpotifyArtistPage: Sendable, Equatable {
    let id: String
    let name: String
    let imageURL: URL?
    let topTracks: [SpotifyTopTrack]?
    let albums: [SpotifyAlbumSummary]?
}

/// アーティストのページに並べる作品（中身は開いたときに読む）
struct SpotifyAlbumSummary: Sendable, Equatable, Identifiable, Hashable {
    let id: String
    let name: String
    let kind: SpotifyAlbum.Kind
    let releaseDate: String?
    let artworkURL: URL?
    var totalTracks: Int?

    var year: String? { releaseDate.map { String($0.prefix(4)) } }
}

/// アーティストの人気の曲（曲と、入っている作品の発売年）
struct SpotifyTopTrack: Sendable, Equatable, Identifiable {
    let track: TrackInfo
    let year: String?
    var id: String { track.id }

    init(track: TrackInfo, year: String?) {
        self.track = track
        self.year = year
    }

    fileprivate init(_ item: SpotifyTrackItem) {
        track = item.trackInfo
        year = item.album?.releaseDate.map { String($0.prefix(4)) }
    }
}

private struct AlbumResponse: Decodable {
    struct Artist: Decodable { let id: String?; let name: String }
    struct Image: Decodable { let url: URL }
    struct Item: Decodable {
        let id: String?
        let name: String
        let artists: [Artist]?
        let durationMs: Int
        let trackNumber: Int
        let discNumber: Int

        enum CodingKeys: String, CodingKey {
            case id, name, artists
            case durationMs = "duration_ms"
            case trackNumber = "track_number"
            case discNumber = "disc_number"
        }
    }
    struct Page: Decodable {
        let items: [Item]
        let total: Int
    }

    let id: String
    let name: String
    let artists: [Artist]
    let albumType: String?
    let releaseDate: String?
    let images: [Image]?
    let tracks: Page

    enum CodingKeys: String, CodingKey {
        case id, name, artists, images, tracks
        case albumType = "album_type"
        case releaseDate = "release_date"
    }
}

private struct CurrentlyPlayingResponse: Decodable {
    let isPlaying: Bool
    let progressMs: Int?
    let currentlyPlayingType: String?
    let item: SpotifyTrackItem?

    enum CodingKeys: String, CodingKey {
        case item
        case isPlaying = "is_playing"
        case progressMs = "progress_ms"
        case currentlyPlayingType = "currently_playing_type"
    }

    func snapshot(observedAt: Date) -> PlaybackSnapshot {
        let progress = progressMs ?? 0
        guard currentlyPlayingType == "track", let item else {
            // エピソード・広告・不明なものは「曲以外」として扱う（曲の切り替わり判定に使う）
            if currentlyPlayingType == nil && item == nil {
                return PlaybackSnapshot(observedAt: observedAt, content: nil)
            }
            return PlaybackSnapshot(observedAt: observedAt, content: .other(id: item?.id ?? currentlyPlayingType),
                                    progressMs: progress, isPlaying: isPlaying)
        }
        return PlaybackSnapshot(observedAt: observedAt, content: .track(item.trackInfo),
                                progressMs: progress, isPlaying: isPlaying)
    }
}

/// 最近再生した曲の1件。`playedAt` はSpotifyがその曲の再生を記録した時刻（再生し終えた時刻）
struct RecentlyPlayedItem: Sendable {
    let track: TrackInfo
    let playedAt: Date
}

private struct RecentlyPlayedResponse: Decodable {
    struct Entry: Decodable {
        let track: SpotifyTrackItem
        let playedAt: String

        enum CodingKeys: String, CodingKey {
            case track
            case playedAt = "played_at"
        }

        var item: RecentlyPlayedItem? {
            guard let date = Self.parse(playedAt) else { return nil }
            return RecentlyPlayedItem(track: track.trackInfo, playedAt: date)
        }

        /// "2026-10-17T09:12:44.586Z" のようにミリ秒が付くときと付かないときがある
        private static func parse(_ value: String) -> Date? {
            let withFraction = ISO8601DateFormatter()
            withFraction.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            return withFraction.date(from: value) ?? ISO8601DateFormatter().date(from: value)
        }
    }

    let items: [Entry]
}

private struct QueueResponse: Decodable {
    /// エピソードなど読めないものは飛ばす
    struct Lenient: Decodable {
        let value: SpotifyTrackItem?
        init(from decoder: Decoder) throws {
            value = try? SpotifyTrackItem(from: decoder)
        }
    }

    let queue: [Lenient]
}
