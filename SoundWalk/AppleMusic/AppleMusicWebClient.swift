import Foundation
import MusicKit
import Observation
import Security
import SoundWalkCore

/// Apple Music の歌詞・動画を取得する共通クライアント。認証情報は端末内の Keychain に保存する。
@MainActor @Observable
final class AppleMusicWebClient {
    static let shared = AppleMusicWebClient()
    private(set) var lyricsStatus = "まだ試していません"
    private(set) var motionStatus = "まだ試していません"
    private(set) var lyricsDiagnostics: [String] = []
    private(set) var motionDiagnostics: [String] = []
    private(set) var revision = AppleMusicWebSettings.revision
    private var denied: Set<String> = []
    private var retryAfter: [String: Date] = [:]
    private struct CachedMotion { let url: URL?; let status: String; let diagnostics: [String]; let expires: Date }
    private var motionCache: [String: CachedMotion] = [:]
    private var activeTraces: [String: UUID] = [:]
    @ObservationIgnored private var webToken: AppleMusicWebBootstrap.Token?
    @ObservationIgnored private var bootstrapTask: Task<AppleMusicWebBootstrap.Token, Error>?
    private let redirectGuard = AppleMusicRedirectGuard()
    @ObservationIgnored private lazy var session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 10
        config.timeoutIntervalForResource = 20
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.urlCache = nil
        return URLSession(configuration: config, delegate: redirectGuard, delegateQueue: nil)
    }()
    private let publicRedirectGuard = AppleMusicRedirectGuard(allowPublicWebRedirects: true)
    @ObservationIgnored private lazy var publicSession: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 25
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.urlCache = nil
        return URLSession(configuration: config, delegate: publicRedirectGuard, delegateQueue: nil)
    }()

    private static let motionAuthentication = "Web公開クライアント認証（自動）"

    func authenticationSummary() async -> String {
        let lyricsAuthentication: String
        do { lyricsAuthentication = Self.describeCredentials(try await AppleMusicCredentials.read()) }
        catch { lyricsAuthentication = "保存した認証情報を読み取れません" }
        return "歌詞：\(lyricsAuthentication)／動画：\(Self.motionAuthentication)"
    }

    private static func describeCredentials(_ credentials: AppleMusicCredentials?) -> String {
        if let credentials, !credentials.bearer.isEmpty {
            return !credentials.userToken.isEmpty ? "保存済みBearer＋ユーザートークン" : "保存済みBearer"
        }
        if let credentials, !credentials.userToken.isEmpty { return "Web公開クライアント認証＋ユーザートークン" }
        return "MusicKit（アプリの権限）"
    }

    func saveCredentials(bearer: String, userToken: String) async throws {
        let value = AppleMusicCredentials(bearer: bearer.trimmingCharacters(in: .whitespacesAndNewlines),
                                        userToken: userToken.trimmingCharacters(in: .whitespacesAndNewlines))
        guard !(value.bearer.isEmpty && value.userToken.isEmpty),
              !value.bearer.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains),
              !value.userToken.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else {
            throw Failure.message("Bearerまたはユーザートークンを入力してください。改行や制御文字は使えません。")
        }
        try await value.store()
        reset()
    }

    func deleteCredentials() async throws {
        try await AppleMusicCredentials.remove()
        reset()
    }

    func reset() {
        revision += 1
        UserDefaults.standard.set(revision, forKey: AppleMusicWebSettings.revisionKey)
        denied = []
        retryAfter = [:]
        motionCache = [:]
        bootstrapTask?.cancel()
        bootstrapTask = nil
        webToken = nil
        activeTraces = [:]
        lyricsDiagnostics = []
        motionDiagnostics = []
        lyricsStatus = "設定を更新しました"
        motionStatus = "設定を更新しました"
    }

    func lyrics(trackID: String) async -> String? {
        guard AppleMusicWebSettings.lyricsEnabled, AppleMusicPayload.isCatalogID(trackID) else { return nil }
        let generation = revision
        let traceID = beginTrace(scope: "lyrics", trackID: trackID)
        lyricsStatus = "取得しています…"
        var catalogHasLyrics: Bool?
        var failedStatuses: [Int] = []
        do {
            let credentials: AppleMusicCredentials?
            do { credentials = try await AppleMusicCredentials.read() }
            catch {
                record("認証：保存した認証情報を読み取れません", scope: "lyrics", traceID: traceID)
                throw error
            }
            try Task.checkCancellation()
            guard generation == revision else { return nil }
            record("認証：\(Self.describeCredentials(credentials))", scope: "lyrics", traceID: traceID)
            let storefront = try await storefront()
            if AppleMusicCatalog.isAuthorized, let song = try? await AppleMusicCatalog.shared.song(id: trackID) {
                if song.hasLyrics == true {
                    catalogHasLyrics = true
                    record("公開カタログ：歌詞あり", scope: "lyrics", traceID: traceID)
                } else if song.hasLyrics == false {
                    catalogHasLyrics = false
                    record("公開カタログ：歌詞なし", scope: "lyrics", traceID: traceID)
                }
            }
            for kind in ["syllable-lyrics", "lyrics"] {
                guard !Task.isCancelled, generation == revision else { return nil }
                guard let url = AppleMusicPayload.url(storefront: storefront, kind: "songs", id: trackID, lyrics: kind) else { return nil }
                var plain = URLComponents(url: url, resolvingAgainstBaseURL: false)!
                plain.queryItems = nil
                for candidate in [url, plain.url!] {
                    do {
                        let payload = try await request(candidate, scope: "lyrics", traceID: traceID, credentials: credentials)
                        guard generation == revision, AppleMusicWebSettings.lyricsEnabled else { return nil }
                        if let ttml = payload.ttml {
                            if activeTraces["lyrics"] == traceID { lyricsStatus = "\(kind)：TTML取得成功" }
                            return ttml
                        }
                        break
                    } catch Failure.badQuery { failedStatuses.append(400); continue }
                    catch Failure.notFound { failedStatuses.append(404); break }
                }
            }
            if generation == revision, activeTraces["lyrics"] == traceID {
                let catalog = catalogHasLyrics == true ? "カタログに歌詞あり・" : ""
                if !failedStatuses.isEmpty, failedStatuses.allSatisfy({ $0 == 400 }) {
                    lyricsStatus = catalog + "基本要求もHTTP 400で拒否（原因は通信診断で確認）"
                    record("追加指定なしでもHTTP 400。権限不足・未対応の経路・要求形式のどれかはHTTP状態だけでは判定できません。", scope: "lyrics", traceID: traceID)
                } else {
                    lyricsStatus = catalog + "TTML取得不可（現在の経路では歌詞の不在・権限制限を判別できません）"
                }
            }
        } catch {
            if generation == revision, activeTraces["lyrics"] == traceID, !Task.isCancelled { lyricsStatus = status(error) }
        }
        return nil
    }

    func motionArtwork(trackID: String) async -> URL? {
        guard AppleMusicWebSettings.motionEnabled, AppleMusicPayload.isCatalogID(trackID) else { return nil }
        let generation = revision
        let traceID = beginTrace(scope: "motion", trackID: trackID)
        motionStatus = "取得しています…"
        do {
            let storefront = try await storefront()
            let key = "\(generation):\(storefront):\(trackID)"
            if let cached = motionCache[key], cached.expires > .now {
                motionStatus = cached.status + "（キャッシュ）"
                motionDiagnostics += cached.diagnostics
                return cached.url
            }
            guard let url = AppleMusicPayload.url(storefront: storefront, kind: "songs", id: trackID) else { return nil }
            let song = try await request(url, scope: "motion", traceID: traceID)
            record("曲：\(motionSummary(song.motionInspection(resourceID: trackID)))", scope: "motion", traceID: traceID)
            var video = song.motionURL(resourceID: trackID)
            var albumIDs = song.albumIDs(songID: trackID)
            var albumStates: [AppleMusicPayload.MotionInspection] = []
            if video == nil {
                if albumIDs.isEmpty, AppleMusicCatalog.isAuthorized {
                    // 拡張応答にalbumsの関連付けが省略されたときだけ、公開MusicKitで同じ曲を解決する。
                    var lookup = MusicCatalogResourceRequest<Song>(matching: \.id, equalTo: MusicItemID(trackID))
                    lookup.properties = [.albums]
                    if let found = try? await lookup.response().items.first,
                       found.id.rawValue == trackID {
                        albumIDs = (found.albums ?? []).map { $0.id.rawValue }.filter(AppleMusicPayload.isCatalogID)
                    }
                }
                record("関連アルバム：\(albumIDs.isEmpty ? "確認できません" : albumIDs.joined(separator: ", "))", scope: "motion", traceID: traceID)
                for albumID in albumIDs.prefix(2) {
                    try Task.checkCancellation()
                    guard generation == revision,
                          let albumURL = AppleMusicPayload.url(storefront: storefront, kind: "albums", id: albumID) else { return nil }
                    do {
                        let album = try await request(albumURL, scope: "motion", traceID: traceID)
                        let state = album.motionInspection(resourceID: albumID)
                        albumStates.append(state)
                        record("アルバム \(albumID)：\(motionSummary(state))", scope: "motion", traceID: traceID)
                        video = album.motionURL(resourceID: albumID)
                        if video != nil { break }
                    } catch Failure.notFound {
                        albumStates.append(.missingResource)
                        continue
                    }
                }
            }
            guard !Task.isCancelled, generation == revision, AppleMusicWebSettings.motionEnabled else { return nil }
            let resultStatus: String
            if video != nil {
                resultStatus = "動画URL取得成功（再生可否は表示時に確認）"
            } else if !albumStates.isEmpty, albumStates.allSatisfy({ $0 == .emptyVideoField }) {
                resultStatus = "取得したアルバム応答の動画項目は空です"
            } else {
                resultStatus = "動画URLを確認できませんでした（認証経路・応答項目を診断で確認）"
            }
            if activeTraces["motion"] == traceID { motionStatus = resultStatus }
            // 項目の省略や未解決のアルバムを「動画なし」としてキャッシュしない。
            if video != nil || (!albumStates.isEmpty && albumStates.allSatisfy({ $0 == .emptyVideoField })) {
                if motionCache.count >= 64 { motionCache = [:] }
                motionCache[key] = CachedMotion(url: video, status: resultStatus,
                                                diagnostics: activeTraces["motion"] == traceID ? motionDiagnostics : [],
                                                expires: .now.addingTimeInterval(video == nil ? 300 : 21600))
            }
            return video
        } catch {
            if generation == revision, activeTraces["motion"] == traceID, !Task.isCancelled { motionStatus = status(error) }
            return nil
        }
    }

    private func storefront() async throws -> String {
        // MusicKitが利用できる場合はユーザーの地域。Web認証だけの場合は設定で選んだ地域。
        if AppleMusicCatalog.isAuthorized, let country = try? await MusicDataRequest.currentCountryCode {
            return country.lowercased()
        }
        return AppleMusicWebSettings.storefront
    }

    private func request(_ url: URL, scope: String, traceID: UUID,
                         credentials: AppleMusicCredentials? = nil) async throws -> AppleMusicPayload {
        try Task.checkCancellation()
        guard !denied.contains(scope) else { throw Failure.message("認証が拒否されています。認証情報を更新して再試行してください。") }
        guard retryAfter[scope, default: .distantPast] <= .now else { throw Failure.message("通信を一時停止しています。1分後に再試行できます。") }
        let generation = revision
        do {
            let data: Data
            if scope == "motion" || credentials != nil {
                record("GET \(url.host ?? "")\(url.path)\(url.query == nil ? "（基本要求）" : "（拡張要求）")", scope: scope, traceID: traceID)
                var request = URLRequest(url: url)
                let bearer: String
                if scope == "lyrics", let saved = credentials?.bearer, !saved.isEmpty { bearer = saved }
                else { bearer = try await publicWebBearer() }
                request.setValue("Bearer \(bearer)", forHTTPHeaderField: "Authorization")
                if scope == "lyrics", let user = credentials?.userToken, !user.isEmpty {
                    request.setValue(user, forHTTPHeaderField: "media-user-token")
                }
                request.setValue("https://music.apple.com", forHTTPHeaderField: "Origin")
                request.setValue("https://music.apple.com/", forHTTPHeaderField: "Referer")
                let (body, response) = try await session.data(for: request)
                guard let http = response as? HTTPURLResponse else { throw Failure.message("HTTP応答を確認できませんでした") }
                record("HTTP \(http.statusCode)", scope: scope, traceID: traceID)
                // 本文やサーバーの自由文は記録せず、Appleの数値エラーコードだけを表示する。
                if !(200..<300).contains(http.statusCode),
                   let payload = try? JSONDecoder().decode(AppleMusicPayload.self, from: body) {
                    for code in (payload.errors ?? []).prefix(5).compactMap({ $0.code.flatMap(Int.init) }) {
                        record("Appleエラーコード \(code)", scope: scope, traceID: traceID)
                    }
                }
                try check(http.statusCode, scope: scope, generation: generation)
                data = body
            } else {
                guard AppleMusicCatalog.isAuthorized else { throw Failure.message("MusicKitの許可、または保存した認証情報が必要です") }
                var components = URLComponents(url: url, resolvingAgainstBaseURL: false)!
                components.host = "api.music.apple.com"
                record("MusicKit GET api.music.apple.com\(url.path)\(url.query == nil ? "（基本要求）" : "（拡張要求）")", scope: scope, traceID: traceID)
                do {
                    data = try await MusicDataRequest(urlRequest: URLRequest(url: components.url!)).response().data
                    record("MusicKit要求成功", scope: scope, traceID: traceID)
                } catch let error as MusicDataRequest.Error {
                    record("HTTP \(error.status)／Appleエラーコード \(error.code)", scope: scope, traceID: traceID)
                    if case .parameter(let parameter) = error.source,
                       ["extend", "l[lyrics]", "include", "ids"].contains(parameter) {
                        record("Appleが示した対象パラメータ：\(parameter)", scope: scope, traceID: traceID)
                    }
                    try check(error.status, scope: scope, generation: generation)
                    throw Failure.message("MusicKitから取得できませんでした")
                }
            }
            try Task.checkCancellation()
            guard generation == revision else { throw CancellationError() }
            let payload = try JSONDecoder().decode(AppleMusicPayload.self, from: data)
            if let error = payload.errors?.first {
                let code = Int(error.status ?? "") ?? 0
                let apiCode = error.code.flatMap(Int.init).map { "／Appleエラーコード \($0)" } ?? ""
                record("応答内のAPIエラー：status \(code)\(apiCode)", scope: scope, traceID: traceID)
                if !(200..<300).contains(code) { try check(code, scope: scope, generation: generation) }
                throw Failure.message("応答にAPIエラーが含まれています")
            }
            record("data \(payload.data.count)件／TTML \(payload.ttml == nil ? "項目なし・空" : "あり")", scope: scope, traceID: traceID)
            return payload
        } catch {
            if generation == revision, !Task.isCancelled,
               !(error is Failure), !(error is CancellationError) {
                retryAfter[scope] = .now.addingTimeInterval(60)
            }
            throw error
        }
    }

    private func publicWebBearer() async throws -> String {
        if let webToken, webToken.expires.timeIntervalSinceNow > 300 { return webToken.value }
        if let bootstrapTask { return try await bootstrapTask.value.value }
        let generation = revision
        let task = Task { () throws -> AppleMusicWebBootstrap.Token in
            let page = URL(string: "https://music.apple.com/us/browse")!
            let (htmlData, pageResponse) = try await publicSession.data(from: page)
            guard (pageResponse as? HTTPURLResponse)?.statusCode == 200,
                  let html = String(data: htmlData, encoding: .utf8),
                  let bundle = AppleMusicWebBootstrap.bundleURL(in: html) else {
                throw Failure.message("Apple Webの初期化データを取得できませんでした")
            }
            let (jsData, bundleResponse) = try await publicSession.data(from: bundle)
            guard (bundleResponse as? HTTPURLResponse)?.statusCode == 200,
                  let js = String(data: jsData, encoding: .utf8),
                  let token = AppleMusicWebBootstrap.token(in: js) else {
                throw Failure.message("Apple Webの公開クライアント認証を読み取れませんでした")
            }
            try Task.checkCancellation()
            return token
        }
        bootstrapTask = task
        do {
            let token = try await task.value
            guard generation == revision else { throw CancellationError() }
            webToken = token
            bootstrapTask = nil
            return token.value
        } catch {
            if generation == revision { bootstrapTask = nil }
            throw error
        }
    }

    private func beginTrace(scope: String, trackID: String) -> UUID {
        let id = UUID()
        activeTraces[scope] = id
        let heading = "曲ID \(trackID)"
        if scope == "lyrics" { lyricsDiagnostics = [heading] }
        else { motionDiagnostics = ["\(heading)／認証：\(Self.motionAuthentication)"] }
        return id
    }

    private func record(_ text: String, scope: String, traceID: UUID) {
        guard activeTraces[scope] == traceID else { return }
        if scope == "lyrics" { lyricsDiagnostics.append(text) } else { motionDiagnostics.append(text) }
    }

    private func motionSummary(_ state: AppleMusicPayload.MotionInspection) -> String {
        switch state {
        case .available: return "動画URLあり"
        case .missingResource: return "要求IDに一致するデータなし"
        case .omittedVideoField: return "editorialVideo項目なし（動画の有無は未確定）"
        case .emptyVideoField: return "editorialVideoは空"
        case .unsupportedVideoFields: return "editorialVideoあり・対応する安全な動画URLを読めません"
        }
    }

    private func check(_ code: Int, scope: String, generation: Int) throws {
        switch code {
        case 200..<300: return
        case 401, 403:
            if generation == revision { denied.insert(scope) }
            throw Failure.message("HTTP \(code)：認証・権限が拒否されました（再試行まで停止）")
        case 404: throw Failure.notFound
        case 400: throw Failure.badQuery
        default:
            if generation == revision { retryAfter[scope] = .now.addingTimeInterval(60) }
            throw Failure.message("HTTP \(code)：取得できませんでした（1分待って再試行）")
        }
    }

    private func status(_ error: Error) -> String {
        if case Failure.message(let message) = error { return message }
        if case Failure.notFound = error { return "カタログに見つかりませんでした" }
        if case Failure.badQuery = error { return "HTTP 400：この問い合わせ形式は受け付けられませんでした" }
        if error is DecodingError { return "応答形式を読めませんでした" }
        return "通信できませんでした。接続を確かめて再試行してください。"
    }

    enum Failure: LocalizedError {
        case message(String), notFound, badQuery
        var errorDescription: String? {
            if case .message(let text) = self { return text }
            return "見つかりませんでした"
        }
    }
}

/// リダイレクト先に認証ヘッダーを転送しない。レスポンス本文・トークンはログに出さない。
private final class AppleMusicRedirectGuard: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let allowPublicWebRedirects: Bool
    init(allowPublicWebRedirects: Bool = false) { self.allowPublicWebRedirects = allowPublicWebRedirects }
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        // 公開HTML・JSだけは同じApple Webホスト内の移動を許可。認証付きAPI要求は全て拒否する。
        if allowPublicWebRedirects, request.url?.scheme == "https", request.url?.host == "music.apple.com" {
            completionHandler(request)
        } else { completionHandler(nil) }
    }
}

private struct AppleMusicCredentials: Codable, Sendable {
    let bearer: String
    let userToken: String
    // 研究版で保存した項目をそのまま継承するため service/account は変更しない。
    private static let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                               kSecAttrService as String: "com.ryotahamaguchi.soundwalk.research",
                                               kSecAttrAccount as String: "apple-music"]
    private static let queue = DispatchQueue(label: "com.soundwalk.apple-music-keychain", qos: .utility)

    static func read() async throws -> Self? { try await perform { try load() } }

    func store() async throws { try await Self.perform { try save() } }

    static func remove() async throws { try await perform { try delete() } }

    private static func perform<Value: Sendable>(_ work: @escaping @Sendable () throws -> Value) async throws -> Value {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { continuation.resume(with: Result(catching: work)) }
        }
    }

    private static func load() throws -> Self? {
        var query = query
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var value: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &value)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = value as? Data else { throw keychainError }
        return try JSONDecoder().decode(Self.self, from: data)
    }
    private func save() throws {
        let data = try JSONEncoder().encode(self)
        let attributes: [String: Any] = [kSecValueData as String: data,
                                       kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly]
        let status = SecItemUpdate(Self.query as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            var query = Self.query
            attributes.forEach { query[$0.key] = $0.value }
            guard SecItemAdd(query as CFDictionary, nil) == errSecSuccess else { throw Self.keychainError }
        } else if status != errSecSuccess { throw Self.keychainError }
    }
    private static func delete() throws {
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw keychainError }
    }
    private static var keychainError: Error { AppleMusicWebClient.Failure.message("Keychainを更新・読み取りできませんでした") }
}
