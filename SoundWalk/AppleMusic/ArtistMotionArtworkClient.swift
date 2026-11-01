import Foundation
import SoundWalkCore

/// アーティストの動画は公開Webクライアント経由で読む。個人の歌詞用認証やCookieを使わない。
@MainActor
final class ArtistMotionArtworkClient {
    static let shared = ArtistMotionArtworkClient()

    struct Artwork: Sendable {
        let name: String?
        let imageURL: URL?
        let videoURL: URL?
        let logo: AppleMusicPayload.ArtistLogo?
    }
    private struct Cached { let artwork: Artwork; let expires: Date }
    private var cache: [String: Cached] = [:]
    private var pending: [String: Task<Artwork?, Never>] = [:]
    private var retryAfter: [String: Date] = [:]
    private var token: AppleMusicWebBootstrap.Token?
    private var bootstrap: Task<AppleMusicWebBootstrap.Token, Error>?
    private let redirects = ArtistArtworkRedirects()
    private lazy var session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForRequest = 12
        config.timeoutIntervalForResource = 25
        return URLSession(configuration: config, delegate: redirects, delegateQueue: nil)
    }()

    func artwork(id: String, storefront: String) async -> Artwork? {
        guard let url = AppleMusicPayload.url(storefront: storefront, kind: "artists", id: id) else { return nil }
        let key = "\(storefront):\(id)"
        if let cached = cache[key], cached.expires > .now { return cached.artwork }
        if let task = pending[key] { return await task.value }
        guard retryAfter[key, default: .distantPast] <= .now else { return nil }
        let task = Task { await self.fetch(url, id: id, key: key) }
        pending[key] = task
        defer { pending[key] = nil }
        return await task.value
    }

    private func fetch(_ url: URL, id: String, key: String) async -> Artwork? {
        do {
            var request = URLRequest(url: url)
            request.setValue("Bearer \(try await publicToken())", forHTTPHeaderField: "Authorization")
            request.setValue("https://music.apple.com", forHTTPHeaderField: "Origin")
            request.setValue("https://music.apple.com/", forHTTPHeaderField: "Referer")
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
                if let http = response as? HTTPURLResponse, [401, 403].contains(http.statusCode) { token = nil }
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
                if cache.count >= 64 { cache = [:] }
                cache[key] = Cached(artwork: result, expires: .now.addingTimeInterval(video == nil && result.logo == nil ? 300 : 21600))
            }
            return result
        } catch {
            if retryAfter.count >= 64 { retryAfter = [:] }
            retryAfter[key] = .now.addingTimeInterval(60)
            return nil
        }
    }

    private func publicToken() async throws -> String {
        if let token, token.expires.timeIntervalSinceNow > 300 { return token.value }
        if let bootstrap { return try await bootstrap.value.value }
        let task = Task { () throws -> AppleMusicWebBootstrap.Token in
            let (html, response) = try await session.data(from: URL(string: "https://music.apple.com/us/browse")!)
            guard (response as? HTTPURLResponse)?.statusCode == 200,
                  let text = String(data: html, encoding: .utf8),
                  let bundle = AppleMusicWebBootstrap.bundleURL(in: text) else { throw URLError(.cannotParseResponse) }
            let (javascript, scriptResponse) = try await session.data(from: bundle)
            guard (scriptResponse as? HTTPURLResponse)?.statusCode == 200,
                  let script = String(data: javascript, encoding: .utf8),
                  let token = AppleMusicWebBootstrap.token(in: script) else { throw URLError(.cannotParseResponse) }
            return token
        }
        bootstrap = task
        defer { bootstrap = nil }
        let loaded = try await task.value
        token = loaded
        return loaded.value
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
