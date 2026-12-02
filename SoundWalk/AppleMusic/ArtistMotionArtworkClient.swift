import Foundation
import SoundWalkCore

/// アーティストの動画は公開Webクライアント経由で読む。個人の歌詞用認証やCookieを使わない。
@MainActor
final class ArtistMotionArtworkClient {
    static let shared = ArtistMotionArtworkClient()
    typealias LoadData = @MainActor @Sendable (URLRequest) async throws -> (Data, URLResponse)

    struct Artwork: Sendable {
        let name: String?
        let imageURL: URL?
        let videoURL: URL?
        let logo: AppleMusicPayload.ArtistLogo?
    }
    private struct Cached { let artwork: Artwork; let expires: Date }
    private var cache = MusicDetailCache<String, Cached>(countLimit: 64)
    private var retryAfter = MusicDetailCache<String, Date>(countLimit: 64)
    private let requests = SharedMusicRequests<String, Artwork?>()
    private enum TokenRequest: Hashable, Sendable { case bootstrap }
    private let tokenRequests = SharedMusicRequests<TokenRequest, AppleMusicWebBootstrap.Token>()
    private var token: AppleMusicWebBootstrap.Token?
    private let loadData: LoadData
    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForRequest = 12
        config.timeoutIntervalForResource = 25
        return URLSession(configuration: config, delegate: ArtistArtworkRedirects(), delegateQueue: nil)
    }()

    init(loadData: @escaping LoadData = { try await ArtistMotionArtworkClient.session.data(for: $0) }) {
        self.loadData = loadData
    }

    func artwork(id: String, storefront: String) async -> Artwork? {
        guard !Task.isCancelled,
              let url = AppleMusicPayload.url(storefront: storefront, kind: "artists", id: id) else { return nil }
        let key = "\(storefront):\(id)"
        if let cached = cachedArtwork(for: key) { return cached }
        return try? await requests.value(for: key) { [self] in
            if let cached = cachedArtwork(for: key) { return cached }
            if let retry = retryAfter.value(for: key) {
                guard retry <= .now else { return nil }
                retryAfter.remove(key)
            }
            return try await fetch(url, id: id, key: key)
        }
    }

    private func cachedArtwork(for key: String) -> Artwork? {
        guard let cached = cache.value(for: key) else { return nil }
        if cached.expires > .now { return cached.artwork }
        cache.remove(key)
        return nil
    }

    private func fetch(_ url: URL, id: String, key: String) async throws -> Artwork? {
        do {
            let bearer = try await publicToken()
            try Task.checkCancellation()
            var request = URLRequest(url: url)
            request.setValue("Bearer \(bearer)", forHTTPHeaderField: "Authorization")
            request.setValue("https://music.apple.com", forHTTPHeaderField: "Origin")
            request.setValue("https://music.apple.com/", forHTTPHeaderField: "Referer")
            let (data, response) = try await loadData(request)
            try Task.checkCancellation()
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
                if let http = response as? HTTPURLResponse, [401, 403].contains(http.statusCode), token?.value == bearer {
                    token = nil
                }
                throw URLError(.badServerResponse)
            }
            let payload = try JSONDecoder().decode(AppleMusicPayload.self, from: data)
            guard payload.errors?.isEmpty != false,
                  let artist = payload.data.first(where: { $0.id == id && $0.type == "artists" }) else { return nil }
            let state = payload.artistMotionInspection(resourceID: id)
            let video: URL? = if case .available(let url) = state { url } else { nil }
            let rawImage = artist.attributes?.artwork?.url?
                .replacingOccurrences(of: "{w}", with: "900")
                .replacingOccurrences(of: "{h}", with: "900")
                .replacingOccurrences(of: "{f}", with: "jpg")
            let image = rawImage.flatMap(URL.init(string:)).flatMap { url -> URL? in
                url.scheme == "https" && url.host != nil && url.user == nil && url.password == nil ? url : nil
            }
            let result = Artwork(name: artist.attributes?.name, imageURL: image, videoURL: video,
                                 logo: payload.artistLogo(resourceID: id))
            // 項目省略・未知のvariantは「動画なし」として長期保存しない。
            if video != nil || result.logo != nil || state == .emptyVideoField {
                let lifetime: TimeInterval = video == nil && result.logo == nil ? 300 : 21600
                cache.insert(Cached(artwork: result, expires: .now.addingTimeInterval(lifetime)), for: key)
            }
            return result
        } catch {
            try Task.checkCancellation()
            if !(error is CancellationError), (error as? URLError)?.code != .cancelled {
                retryAfter.insert(.now.addingTimeInterval(60), for: key)
            }
            throw error
        }
    }

    private func publicToken() async throws -> String {
        if let token, token.expires.timeIntervalSinceNow > 300 { return token.value }
        let loaded = try await tokenRequests.value(for: .bootstrap) { [self] in
            if let token, token.expires.timeIntervalSinceNow > 300 { return token }
            let token = try await Self.fetchPublicToken(loadData: loadData)
            try Task.checkCancellation()
            self.token = token
            return token
        }
        return loaded.value
    }

    // HTMLとJavaScriptの走査は画面の描画と並行して行う。
    @concurrent
    private nonisolated static func fetchPublicToken(loadData: LoadData) async throws -> AppleMusicWebBootstrap.Token {
        try Task.checkCancellation()
        let landing = URL(string: "https://music.apple.com/us/browse")!
        let (html, response) = try await loadData(URLRequest(url: landing))
        try Task.checkCancellation()
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              let text = String(data: html, encoding: .utf8),
              let bundle = AppleMusicWebBootstrap.bundleURL(in: text) else { throw URLError(.cannotParseResponse) }
        try Task.checkCancellation()
        let (javascript, scriptResponse) = try await loadData(URLRequest(url: bundle))
        try Task.checkCancellation()
        guard (scriptResponse as? HTTPURLResponse)?.statusCode == 200,
              let script = String(data: javascript, encoding: .utf8),
              let token = AppleMusicWebBootstrap.token(in: script) else { throw URLError(.cannotParseResponse) }
        return token
    }
}

/// 公開HTML/JSのApple Web内リダイレクトだけ許可し、API認証を他のURLへ転送しない。
private final class ArtistArtworkRedirects: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        let isPublicWeb = task.originalRequest?.url?.host == "music.apple.com"
        completionHandler(isPublicWeb && request.url?.scheme == "https" && request.url?.host == "music.apple.com" ? request : nil)
    }
}
