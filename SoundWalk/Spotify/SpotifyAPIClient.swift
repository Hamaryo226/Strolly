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
            return body.snapshot(observedAt: observedAt)
        default:
            throw SpotifyAPIError.http(status: response.statusCode)
        }
    }

    // MARK: - Internals

    private func authorizedGET(path: String, query: [URLQueryItem] = []) async throws -> (Data, HTTPURLResponse) {
        var components = URLComponents(url: SpotifyConfig.apiBaseURL.appendingPathComponent(path),
                                       resolvingAgainstBaseURL: false)!
        if !query.isEmpty { components.queryItems = query }

        var didRetryAfterRefresh = false
        while true {
            let token = try await validAccessToken()
            var request = URLRequest(url: components.url!)
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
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

        enum CodingKeys: String, CodingKey {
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
                             expiresAt: Date().addingTimeInterval(response.expiresIn))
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
                             expiresAt: Date().addingTimeInterval(response.expiresIn))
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

// MARK: - currently-playing のレスポンス

private struct CurrentlyPlayingResponse: Decodable {
    struct Artist: Decodable { let name: String }
    struct Image: Decodable { let url: URL }
    struct Album: Decodable {
        let name: String
        let images: [Image]?
    }
    struct Item: Decodable {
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
    }

    let isPlaying: Bool
    let progressMs: Int?
    let currentlyPlayingType: String?
    let item: Item?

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
        let track = TrackInfo(
            id: item.id ?? item.uri ?? item.name,  // ローカルファイルは id が null
            title: item.name,
            artist: item.artists?.map(\.name).joined(separator: ", ") ?? "",
            album: item.album?.name,
            durationMs: item.durationMs,
            artworkURL: item.album?.images?.first?.url,
            source: .spotify)
        return PlaybackSnapshot(observedAt: observedAt, content: .track(track),
                                progressMs: progress, isPlaying: isPlaying)
    }
}
