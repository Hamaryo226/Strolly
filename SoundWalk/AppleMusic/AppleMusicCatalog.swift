import AVFoundation
import Foundation
import MediaPlayer
import MusicKit
import SoundWalkCore
import UIKit

enum AppleMusicError: LocalizedError {
    /// ミュージックへのアクセスが許可されていない
    case notAuthorized
    /// カタログの曲ではない（ライブラリに取り込んだ曲など）・見つからない
    case notInCatalog
    /// この操作は Apple Music ではできない
    case unsupported
    /// Apple Music のメンバーシップがない（カタログの曲を再生できない）
    case notSubscribed
    /// MusicKit を使えない（App ID の App Services で MusicKit がオンになっていない）
    case musicKitDisabled

    var errorDescription: String? {
        switch self {
        case .notAuthorized: return "ミュージックへのアクセスを許可してください。"
        case .notInCatalog: return "この曲は Apple Music のカタログにありません。"
        case .unsupported: return "Apple Music ではこの操作はできません。"
        case .notSubscribed: return "曲を再生するには Apple Music のメンバーシップが必要です。設定の「Apple Music」から登録できます。"
        case .musicKitDisabled:
            return "Apple Music のカタログを読めません。Apple Developer の Identifiers で、このアプリの App ID の App Services にある「MusicKit」をオンにしてください。"
        }
    }

    /// 取り消されただけのエラーか（知らせない）。プレイヤーへの頼みは、次の頼み（続けて押した再生・送り、
    /// 別の曲の再生）が来ると前のものが「取り消し」（MPError 6）で終わる。続けて押したときに出ていたのはこれ
    static func isCancellation(_ error: Error) -> Bool {
        if error is CancellationError { return true }
        let ns = error as NSError
        return (ns.domain == MPErrorDomain || ns.domain == "MPMusicPlayerControllerErrorDomain")
            && ns.code == MPError.Code.cancelled.rawValue
    }

    /// MusicKit のエラーを、何をすればよいか分かる文にする（MusicKit のエラーでなければ nil）
    static func message(for error: Error) -> String? {
        if let error = error as? AppleMusicError { return error.errorDescription }
        // アプリの中のプレイヤーのエラー（MPError。そのままだと「MPMusicPlayerControllerErrorDomain エラー 6」のように出る）
        let ns = error as NSError
        if ns.domain == MPErrorDomain || ns.domain == "MPMusicPlayerControllerErrorDomain" {
            switch MPError.Code(rawValue: ns.code) {
            case .permissionDenied: return AppleMusicError.notAuthorized.errorDescription
            case .cloudServiceCapabilityMissing: return AppleMusicError.notSubscribed.errorDescription
            case .networkConnectionFailed: return "Apple Musicに接続できませんでした。通信の状態を確かめてください。"
            case .notFound: return "この曲は今は再生できません。"
            case .notSupported: return "この曲はアプリの中では再生できません。"
            case .requestTimedOut: return "Apple Musicの応答がありませんでした。もう一度試してください。"
            default: return "再生を始められませんでした。もう一度試してください。"
            }
        }
        if let error = error as? MusicTokenRequestError {
            switch error {
            case .developerTokenRequestFailed: return AppleMusicError.musicKitDisabled.errorDescription
            case .permissionDenied: return AppleMusicError.notAuthorized.errorDescription
            case .userNotSignedIn: return "iPhoneでApple Accountにサインインしてください（設定 > Apple Account > メディアと購入）。"
            case .privacyAcknowledgementRequired:
                return "「ミュージック」アプリを一度開いて、Apple Musicのプライバシーの説明に同意してください。"
            default: return "Apple Musicのアカウントを確かめられませんでした（\(error)）。"
            }
        }
        if let error = error as? MusicDataRequest.Error {
            if error.status == 401 { return AppleMusicError.musicKitDisabled.errorDescription }
            return "Apple Musicから読めませんでした（\(error.status) \(error.code)）。"
        }
        return nil
    }
}

/// Apple Music のカタログ（MusicKit）と、アプリの中のプレイヤーの操作。
///
/// - 曲・アルバム・アーティストのページの中身は MusicKit のカタログから読む。
///   カタログを読むには、App ID の App Services で MusicKit を有効にしておく必要がある
/// - アプリから曲を再生するときは、アプリの中のプレイヤー（`ApplicationMusicPlayer`）で鳴らす
///   （Apple Music のメンバーシップが要る。「次に再生」の一覧も読める）
/// - ミュージックアプリの再生とは切り離す。ミュージックアプリで鳴っている曲は読まず、操作もしない
@MainActor
final class AppleMusicCatalog {
    static let shared = AppleMusicCatalog()

    private var tracks: [String: TrackInfo] = [:]
    private(set) var songs: [String: Song] = [:]
    private var albums: [String: MusicAlbum] = [:]
    private var artistPages: [String: ArtistPageContent] = [:]
    /// 読んでいる途中のアルバム・アーティストのページ（先読みと、開いたときの読み込みを1回にまとめる）
    private var albumTasks: [String: Task<MusicAlbum, Error>] = [:]
    private var artistTasks: [String: Task<ArtistPageContent, Error>] = [:]
    /// 曲の入っているアルバムの ID
    private var albumIDOfTrack: [String: String] = [:]
    private var appPlayer: ApplicationMusicPlayer { .shared }
    /// Apple Music のメンバーシップ（設定の画面に出す。読めるまでは nil）
    private(set) var subscription: MusicSubscription?
    /// ミュージックのタブで読んだプレイリスト・ステーション（`AppleMusicHome.swift`。開く・再生するときに使う）
    var playlists: [String: Playlist] = [:]
    private var albumShelvesCache: [String: AlbumShelves] = [:]
    var playlistTracks: [String: [Track]] = [:]
    /// 曲まで読んでいる途中のプレイリスト（先読みと、開いたときの読み込みを1回にまとめる）
    var playlistTasks: [String: Task<Playlist, Error>] = [:]
    var stations: [String: Station] = [:]
    /// 検索の「カテゴリーを探す」のジャンル（ジャンルのページでチャートを読むときに使う）
    var genres: [Genre] = []

    static var isAuthorized: Bool { MusicAuthorization.currentStatus == .authorized }

    // MARK: - 鳴っている曲

    /// アプリの中のプレイヤーで鳴っている曲の再生状態
    func snapshot() async -> PlaybackSnapshot {
        let observedAt = Date()
        guard let entry = appPlayer.queue.currentEntry, case .song(let song)? = entry.item else {
            // ライブラジオ（Apple Music 1 など）は曲ではないので記録しない。再生中のバーにだけ出す
            LiveRadioState.shared.update(entry: appPlayer.queue.currentEntry,
                                         isPlaying: appPlayer.state.playbackStatus == .playing)
            return PlaybackSnapshot(observedAt: observedAt, content: nil)
        }
        LiveRadioState.shared.update(entry: nil, isPlaying: false)
        let track = await inAppTrackInfo(song)
        let position = appPlayer.playbackTime
        return PlaybackSnapshot(observedAt: observedAt, content: .track(track),
                                progressMs: position.isFinite ? max(0, Int(position * 1000)) : 0,
                                isPlaying: appPlayer.state.playbackStatus == .playing)
    }

    /// アプリの中で鳴っている曲の情報。並びの中の曲のジャケットは musicKit:// の URL（MusicKit の部品でしか描けない）
    /// なので、カタログの画像の URL（https）に差し替える。ライブラリだけの曲は、曲名とアーティスト名でカタログを探す
    private func inAppTrackInfo(_ song: Song) async -> TrackInfo {
        let id = song.id.rawValue
        if let known = tracks[id] { return known }
        var track = Self.trackInfo(song)
        if !Self.isWebURL(track.artworkURL) {
            track.artworkURL = nil
            let catalog: Song?
            if id.allSatisfy(\.isNumber) {
                catalog = (try? await withTimeout(seconds: 2, { try await self.song(id: id) })) ?? nil
            } else {
                catalog = (try? await withTimeout(seconds: 3, { try await self.catalogMatch(for: song) })) ?? nil
            }
            if let url = catalog?.artwork?.url(width: 600, height: 600), Self.isWebURL(url) { track.artworkURL = url }
        }
        // 読めなかったときは覚えず、次に読むときにもう一度探す
        if track.artworkURL != nil { tracks[id] = track }
        return track
    }

    /// ライブラリだけの曲に当たるカタログの曲（曲名とアーティスト名が合うもの）
    private func catalogMatch(for song: Song) async throws -> Song? {
        var request = MusicCatalogSearchRequest(term: "\(song.title) \(song.artistName)", types: [Song.self])
        request.limit = 5
        return try await request.response().songs.first {
            LyricsQuery.matches($0.title, song.title) && LyricsQuery.matches($0.artistName, song.artistName)
        }
    }

    private static func isWebURL(_ url: URL?) -> Bool {
        url?.scheme == "https" || url?.scheme == "http"
    }

    // MARK: - カタログ

    /// 曲を読む。アルバムとアーティストも同じ問い合わせで読んでおく（アルバム・アーティストのページへ移るとき、
    /// 曲から読み直さなくてよいように）
    func song(id: String) async throws -> Song {
        guard Self.isAuthorized else { throw AppleMusicError.notAuthorized }
        if let cached = songs[id] { return cached }
        var request = MusicCatalogResourceRequest<Song>(matching: \.id, equalTo: MusicItemID(id))
        request.properties = [.albums, .artists]
        guard let song = try await request.response().items.first else { throw AppleMusicError.notInCatalog }
        songs[id] = song
        return song
    }

    /// 曲の入っているアルバムのページの中身
    func album(forTrack trackID: String) async throws -> MusicAlbum {
        if let albumID = albumIDOfTrack[trackID] { return try await album(id: albumID) }
        var song = try await song(id: trackID)
        // チャートなどから覚えた曲は、アルバムを読んでいない
        if song.albums == nil { song = try await song.with([.albums]) }
        guard let album = song.albums?.first else { throw AppleMusicError.notInCatalog }
        albumIDOfTrack[trackID] = album.id.rawValue
        return try await self.album(id: album.id.rawValue)
    }

    /// アルバムのページの中身。読んでいる途中なら（先読みしていた）、それを待つ
    func album(id: String) async throws -> MusicAlbum {
        guard Self.isAuthorized else { throw AppleMusicError.notAuthorized }
        if let cached = albums[id] { return cached }
        if let running = albumTasks[id] { return try await running.value }
        let task = Task { try await self.fetchAlbum(id: id) }
        albumTasks[id] = task
        defer { albumTasks[id] = nil }
        let result = try await task.value
        albums[id] = result
        return result
    }

    /// アルバムを、曲とアーティストも含めて1回の問い合わせで読む
    private func fetchAlbum(id: String) async throws -> MusicAlbum {
        var request = MusicCatalogResourceRequest<Album>(matching: \.id, equalTo: MusicItemID(id))
        request.properties = [.tracks, .artists, .audioVariants]
        guard var album = try await request.response().items.first else { throw AppleMusicError.notInCatalog }
        if album.tracks == nil { album = try await album.with([.tracks, .artists]) }
        let artists = (album.artists ?? []).map { ArtistRef(id: $0.id.rawValue, name: $0.name) }
        let items = (album.tracks ?? []).map { track in
            MusicAlbum.Track(id: track.id.rawValue, title: track.title, artist: track.artistName,
                               artists: track.artistName == album.artistName ? artists : [],
                               durationMs: Int((track.duration ?? 0) * 1000),
                               number: track.trackNumber ?? 0, disc: track.discNumber ?? 1)
        }
        let result = MusicAlbum(id: album.id.rawValue, name: album.title, artist: album.artistName,
                                  artists: artists, kind: Self.kind(of: album),
                                  releaseDate: album.releaseDate.map(Self.dateString),
                                  artworkURL: album.artwork?.url(width: 1000, height: 1000), tracks: items,
                                  webURL: album.url, audioBadges: AudioBadge.badges(for: album.audioVariants),
                                  genre: album.genreNames.first { $0 != "ミュージック" && $0 != "Music" },
                                  notes: (album.editorialNotes?.standard ?? album.editorialNotes?.short).flatMap(Self.plainText),
                                  copyright: album.copyright,
                                  isAppleDigitalMaster: album.isAppleDigitalMaster ?? false,
                                  artworkBackground: album.artwork?.backgroundColor.flatMap(Self.rgb))
        return result
    }

    /// 色を赤・緑・青（sRGB の 0〜1）にする
    private static func rgb(_ color: CGColor) -> [Double]? {
        guard let srgb = CGColorSpace(name: CGColorSpace.sRGB),
              let converted = color.converted(to: srgb, intent: .defaultIntent, options: nil),
              let c = converted.components, c.count >= 3 else { return nil }
        return [Double(c[0]), Double(c[1]), Double(c[2])]
    }

    /// 紹介文の HTML の印（<i>・<br> など）を外す
    private static func plainText(_ html: String) -> String? {
        let text = html
            .replacingOccurrences(of: "<br\\s*/?>", with: "\n", options: .regularExpression)
            .replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }

    /// アルバムをライブラリに追加する（アルバムのページの「＋」）
    func addAlbumToLibrary(id: String) async throws {
        let request = MusicCatalogResourceRequest<Album>(matching: \.id, equalTo: MusicItemID(id))
        guard let album = try await request.response().items.first else { throw AppleMusicError.notInCatalog }
        try await MusicLibrary.shared.add(album)
    }

    /// アルバムのページの下の段（ミュージックアプリと同じ）: アーティストのその他の作品・このアルバムが入っているプレイリスト
    /// （おすすめコンテンツ）・似たアルバム（他のおすすめ）。読めなかった段は空
    func albumShelves(id: String) async -> AlbumShelves {
        if let cached = albumShelvesCache[id] { return cached }
        var shelves = AlbumShelves()
        var request = MusicCatalogResourceRequest<Album>(matching: \.id, equalTo: MusicItemID(id))
        request.properties = [.artists, .appearsOn, .relatedAlbums]
        if let album = try? await request.response().items.first {
            shelves.appearsOn = (album.appearsOn ?? []).prefix(12).map(remember)
            shelves.related = (album.relatedAlbums ?? []).prefix(12).map(remember)
            if let artist = album.artists?.first, let detailed = try? await artist.with([.albums]) {
                // その他の作品は、アーティスト名ではなく発売年を下に出す（ミュージックアプリと同じ）
                shelves.moreByArtist = (detailed.albums ?? []).filter { $0.id.rawValue != id }.prefix(12).map { album in
                    MusicShelfItem(id: album.id.rawValue, kind: .album, title: album.title,
                                   subtitle: album.releaseDate.map { "\(Calendar.current.component(.year, from: $0))年" },
                                   artwork: album.artwork)
                }
            }
        }
        albumShelvesCache[id] = shelves
        return shelves
    }

    /// 曲のアーティスト（名前と ID。共演なら複数）
    func artists(ofTrack trackID: String) async -> [ArtistRef] {
        guard var song = try? await song(id: trackID) else { return [] }
        if song.artists == nil, let detailed = try? await song.with([.artists]) { song = detailed }
        return (song.artists ?? []).map { ArtistRef(id: $0.id.rawValue, name: $0.name) }
    }

    /// アーティストのページの中身（写真・人気の曲・作品）。読んでいる途中なら（先読みしていた）、それを待つ
    func artistPage(id: String) async throws -> ArtistPageContent {
        guard Self.isAuthorized else { throw AppleMusicError.notAuthorized }
        if let cached = artistPages[id] { return cached }
        if let running = artistTasks[id] { return try await running.value }
        let task = Task { try await self.fetchArtistPage(id: id) }
        artistTasks[id] = task
        defer { artistTasks[id] = nil }
        let page = try await task.value
        artistPages[id] = page
        return page
    }

    // MARK: - 先読み（ページを開く前に読んでおく。開いたときは覚えたものをすぐ出す）

    /// 曲のアルバムのページを先に読んでおく
    func prefetchAlbum(forTrack trackID: String) {
        guard Self.isAuthorized, MusicLinks.isCatalogID(trackID) else { return }
        Task(priority: .utility) { _ = try? await album(forTrack: trackID) }
    }

    /// アルバムのページを先に読んでおく
    func prefetchAlbums(_ ids: [String]) {
        guard Self.isAuthorized else { return }
        for id in ids where MusicLinks.isCatalogID(id) && albums[id] == nil && albumTasks[id] == nil {
            Task(priority: .utility) { _ = try? await album(id: id) }
        }
    }

    /// アーティストのページを先に読んでおく
    func prefetchArtists(_ ids: [String]) {
        guard Self.isAuthorized else { return }
        for id in ids where MusicLinks.isCatalogID(id) && artistPages[id] == nil && artistTasks[id] == nil {
            Task(priority: .utility) { _ = try? await artistPage(id: id) }
        }
    }

    /// アーティストを、人気の曲と作品も含めて1回の問い合わせで読む
    private func fetchArtistPage(id: String) async throws -> ArtistPageContent {
        var request = MusicCatalogResourceRequest<Artist>(matching: \.id, equalTo: MusicItemID(id))
        request.properties = [.topSongs, .albums]
        guard var artist = try await request.response().items.first else { throw AppleMusicError.notInCatalog }
        if artist.albums == nil { artist = try await artist.with([.topSongs, .albums]) }
        let topTracks = artist.topSongs.map { songs in
            songs.map { song in
                TopTrack(track: Self.trackInfo(song), year: song.releaseDate.map { Self.dateString($0).prefix(4) }.map(String.init))
            }
        }
        // 作品は一度に一部しか返ってこないので、続きも読む（作品がとても多いアーティストでも、読みすぎないよう数回まで）
        var allAlbums: [Album]? = artist.albums.map(Array.init)
        var batch = artist.albums
        for _ in 0..<4 {
            guard let current = batch, current.hasNextBatch, let next = try? await current.nextBatch() else { break }
            allAlbums?.append(contentsOf: next)
            batch = next
        }
        // 新しい順（ミュージックアプリと同じリリース順。発売日の分からない作品は最後）
        let albums = allAlbums.map { albums in
            albums.map { album in
                AlbumSummary(id: album.id.rawValue, name: album.title, kind: Self.kind(of: album),
                                    releaseDate: album.releaseDate.map(Self.dateString),
                                    artworkURL: album.artwork?.url(width: 600, height: 600),
                                    totalTracks: album.trackCount)
            }
            .sorted { ($0.releaseDate ?? "") > ($1.releaseDate ?? "") }
        }
        return ArtistPageContent(id: id, name: artist.name, imageURL: artist.artwork?.url(width: 1500, height: 1500),
                                 topTracks: topTracks, albums: albums)
    }

    // MARK: - 歌詞・短い映像（Apple Music API を MusicKit の MusicDataRequest で直に読む）

    /// 歌詞を読んだ結果
    enum LyricsResult: Sendable {
        /// 歌詞（TTML）
        case ttml(String)
        /// この曲には歌詞がない・カタログにない
        case none
        /// 読めなかった（このアプリには歌詞を読む許可がない・通信できない）。ほかの所で探す
        case unavailable
    }

    /// 歌詞の窓口に断られた（401・403）。このアプリには許可がないので、起動している間はもう問い合わせない
    private var lyricsDenied = false
    /// 開発者向けの画面に出す、最後に歌詞を読んだときの様子
    private(set) var lastLyricsStatus = "まだ読んでいません"
    private var motionVideos: [String: URL?] = [:]

    /// 曲の歌詞（音節ごとの時刻付きを先に、なければ行ごとの時刻）。
    /// Apple Music の歌詞の窓口は、Apple が許可したアプリでないと断られることがある。そのときは .unavailable
    func lyrics(trackID: String) async -> LyricsResult {
        #if DEBUG
        if ResearchMusicSettings.lyricsEnabled {
            if let ttml = await ResearchMusicClient.shared.lyrics(trackID: trackID) {
                lastLyricsStatus = "研究用：TTML取得成功"
                return .ttml(ttml)
            }
            lastLyricsStatus = ResearchMusicClient.shared.lyricsStatus
            return .unavailable
        }
        #endif
        guard Self.isAuthorized, trackID.allSatisfy(\.isNumber) else { return .unavailable }
        guard !lyricsDenied else { return .unavailable }
        guard let song = try? await song(id: trackID) else { return .unavailable }
        if song.hasLyrics == false {
            lastLyricsStatus = "歌詞のない曲（\(song.title)）"
            return .none
        }
        guard let storefront = try? await MusicDataRequest.currentCountryCode else { return .unavailable }
        // 訳・読みの付いた版（ttmlLocalizations）を、アプリの言語で頼む。断られたら付けずに読み直す
        let language = Locale.preferredLanguages.first.map { Locale(identifier: $0).language.languageCode?.identifier ?? $0 } ?? "ja"
        let localized = "?l%5Blyrics%5D=\(language)&extend=ttmlLocalizations"
        for kind in ["syllable-lyrics", "lyrics"] {
            for query in [localized, ""] {
                guard let url = URL(string: "https://api.music.apple.com/v1/catalog/\(storefront)/songs/\(trackID)/\(kind)\(query)") else { continue }
                do {
                    let response = try await MusicDataRequest(urlRequest: URLRequest(url: url)).response()
                    if let ttml = Self.ttml(in: response.data) {
                        lastLyricsStatus = "読めました（\(kind)\(query.isEmpty ? "" : "・訳付き")・\(song.title)）"
                        return .ttml(ttml)
                    }
                    break
                } catch let error as MusicDataRequest.Error {
                    lastLyricsStatus = "\(kind): \(error.status) \(error.code)"
                    if error.status == 401 || error.status == 403 {
                        lyricsDenied = true
                        return .unavailable
                    }
                    // 訳付きの頼み方を断られた（400）ときだけ、付けずに読み直す
                    if error.status != 400 { break }
                } catch {
                    lastLyricsStatus = "\(kind): \(error.localizedDescription)"
                    return .unavailable
                }
            }
        }
        return .unavailable
    }

    /// 歌詞の応答の中の TTML（data[0].attributes。訳・読みの付いた ttmlLocalizations を先に、なければ ttml）
    private static func ttml(in data: Data) -> String? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let first = (json["data"] as? [[String: Any]])?.first,
              let attributes = first["attributes"] as? [String: Any] else { return nil }
        let localized = (attributes["ttmlLocalizations"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        return localized ?? (attributes["ttml"] as? String)
    }

    /// アーティストのページの上で流す短い映像（ミュージックアプリと同じもの。HLS の URL）。なければ nil
    func artistMotionVideo(id: String) async -> URL? {
        guard Self.isAuthorized, id.allSatisfy(\.isNumber) else { return nil }
        if let known = motionVideos[id] { return known }
        guard let storefront = try? await MusicDataRequest.currentCountryCode,
              let url = URL(string: "https://api.music.apple.com/v1/catalog/\(storefront)/artists/\(id)?extend=editorialVideo"),
              let response = try? await MusicDataRequest(urlRequest: URLRequest(url: url)).response() else { return nil }
        let video = Self.motionVideo(in: response.data,
                                     keys: ["motionArtistSquare1x1", "motionArtistFullscreen16x9", "motionArtistWide16x9"])
        motionVideos[id] = video
        return video
    }

    /// 応答の data[0].attributes.editorialVideo の中から、keys の順に最初に見つかった映像
    private static func motionVideo(in data: Data, keys: [String]) -> URL? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let first = (json["data"] as? [[String: Any]])?.first,
              let videos = (first["attributes"] as? [String: Any])?["editorialVideo"] as? [String: Any] else { return nil }
        for key in keys {
            if let link = (videos[key] as? [String: Any])?["video"] as? String, let url = URL(string: link) { return url }
        }
        return nil
    }

    /// ミュージックで曲を開くリンク
    func songURL(id: String) async -> URL? {
        try? await song(id: id).url
    }

    private static func trackInfo(_ song: Song) -> TrackInfo {
        TrackInfo(id: song.id.rawValue, title: song.title, artist: song.artistName, album: song.albumTitle,
                  durationMs: Int((song.duration ?? 0) * 1000),
                  artworkURL: song.artwork?.url(width: 600, height: 600), source: .appleMusic)
    }

    private static func kind(of album: Album) -> MusicAlbum.Kind {
        if album.isCompilation == true { return .compilation }
        if album.isSingle == true { return .single }
        return .album
    }

    private static func dateString(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: date)
    }

    // MARK: - 今の再生位置（歌詞・進み具合の表示用）

    private var livePosition: (trackID: String, ms: Int, at: Date, playing: Bool)?

    /// 今の曲内位置（ミリ秒）を、プレイヤーから直に読む（2秒ごとの読み取りから時計で進めるより正確）。
    /// プレイヤーへの問い合わせは重いので、0.25秒に1回だけ読み、その間は時計で進める。
    /// 鳴っている曲が trackID でなければ nil
    func livePositionMs(trackID: String) -> Int? {
        let now = Date()
        if let last = livePosition, now.timeIntervalSince(last.at) < 0.25 {
            guard last.trackID == trackID else { return nil }
            return last.ms + (last.playing ? Int(now.timeIntervalSince(last.at) * 1000) : 0)
        }
        let id: String?
        if case .song(let song)? = appPlayer.queue.currentEntry?.item { id = song.id.rawValue } else { id = nil }
        let seconds = appPlayer.playbackTime
        let playing = appPlayer.state.playbackStatus == .playing
        guard let id, seconds.isFinite else { livePosition = nil; return nil }
        livePosition = (id, max(0, Int(seconds * 1000)), now, playing)
        return id == trackID ? livePosition?.ms : nil
    }

    /// 今鳴っている音の形式の印（Dolby Atmos・ロスレスなど。ふつうのステレオなら nil）
    var playingAudioBadge: AudioBadge? {
        appPlayer.state.audioVariant.flatMap(AudioBadge.init)
    }

    /// 音が実際に聞こえるまでの遅れ（ミリ秒。Bluetooth のイヤホンなどで長くなる）
    static var outputLatencyMs: Int {
        min(max(Int(AVAudioSession.sharedInstance().outputLatency * 1000), 0), 300)
    }

    // MARK: - メンバーシップ

    /// Apple Music のメンバーシップを読み直す
    func refreshSubscription() async {
        subscription = try? await MusicSubscription.current
    }

    // MARK: - 再生の操作

    func send(_ command: PlayerCommand) async throws {
        switch command {
        case .next: try await appPlayer.skipToNextEntry()
        case .previous: try await appPlayer.skipToPreviousEntry()
        case .play:
            do {
                try await appPlayer.play()
            } catch where AppleMusicError.isCancellation(error) {
                // 準備の途中で取り消されたときは、もう一度だけ頼む
                try? await Task.sleep(for: .milliseconds(300))
                if appPlayer.state.playbackStatus != .playing { try await appPlayer.play() }
            }
        case .pause: appPlayer.pause()
        case .seek(let ms): appPlayer.playbackTime = Double(max(ms, 0)) / 1000
        }
    }

    /// 曲を並べて、そのうちの1曲からアプリの中で再生する（Apple Music のカタログの曲。メンバーシップが要る）
    func play(trackIDs: [String], from index: Int, shuffle: Bool? = nil) async throws {
        guard Self.isAuthorized else { throw AppleMusicError.notAuthorized }
        let ids = trackIDs.filter { !$0.isEmpty && $0.allSatisfy(\.isNumber) }
        guard !ids.isEmpty else { throw AppleMusicError.notInCatalog }
        let found = try await songs(ids: ids)
        let queue = ids.compactMap { found[$0] }
        guard !queue.isEmpty else { throw AppleMusicError.notInCatalog }
        let start = trackIDs.indices.contains(index) ? found[trackIDs[index]] : nil
        try await playInApp(ApplicationMusicPlayer.Queue(for: queue, startingAt: start ?? queue.first), shuffle: shuffle)
    }

    /// 並びをアプリの中のプレイヤーで鳴らす（メンバーシップが要る）
    func playInApp(_ queue: ApplicationMusicPlayer.Queue, shuffle: Bool?) async throws {
        guard Self.isAuthorized else { throw AppleMusicError.notAuthorized }
        await refreshSubscription()
        if subscription?.canPlayCatalogContent == false { throw AppleMusicError.notSubscribed }
        playRequest &+= 1
        let request = playRequest
        appPlayer.queue = queue
        if let shuffle { appPlayer.state.shuffleMode = shuffle ? .songs : .off }
        do {
            try await appPlayer.prepareToPlay()
            try await appPlayer.play()
        } catch where AppleMusicError.isCancellation(error) {
            // あとから別の曲を頼んだので取り消された。あとの方が鳴るので知らせない
            guard request == playRequest else { return }
            // 準備が取り消されただけ（起動の直後などに起きる）。もう一度だけ鳴らしてみる
            try? await Task.sleep(for: .milliseconds(300))
            guard request == playRequest, appPlayer.state.playbackStatus != .playing else { return }
            do {
                try await appPlayer.play()
            } catch where AppleMusicError.isCancellation(error) {
                if request != playRequest || appPlayer.state.playbackStatus == .playing { return }
                throw error
            }
        }
    }

    /// 何回目の再生の頼みか（取り消されたのが古い頼みかを見分ける）
    private var playRequest = 0

    /// 読んだ曲を覚えておく（あとで再生するとき読み直さない）
    func rememberSong(_ song: Song) {
        songs[song.id.rawValue] = song
    }

    /// アルバムをその曲から再生する（続きもアルバムの順）
    func play(album: MusicAlbum, fromTrack trackID: String, shuffle: Bool?) async throws {
        let ids = album.tracks.map(\.id)
        let start = shuffle == true ? Int.random(in: 0..<max(ids.count, 1)) : (ids.firstIndex(of: trackID) ?? 0)
        try await play(trackIDs: ids, from: start, shuffle: shuffle)
    }

    /// まとめて曲を読む（一度読んだ曲は覚えておく）
    func songs(ids: [String]) async throws -> [String: Song] {
        let missing = ids.filter { songs[$0] == nil }
        if !missing.isEmpty {
            let request = MusicCatalogResourceRequest<Song>(matching: \.id, memberOf: missing.map { MusicItemID($0) })
            for song in try await request.response().items { songs[song.id.rawValue] = song }
        }
        return songs.filter { ids.contains($0.key) }
    }

    /// 「次に再生」の曲。並びの中の曲のジャケットは musicKit:// の URL（MusicKit の部品でしか描けない）なので、
    /// 今の曲と同じく、カタログの画像の URL（https）に差し替える（カタログの曲はまとめて1回で読む）。
    /// ライブラリだけの曲は、曲名とアーティスト名でカタログを探す（読む数を絞り、時間がかかれば待たない）
    func upNext() async -> [TrackInfo] {
        let songs = upNextSongs()
        var list = songs.map { tracks[$0.id.rawValue] ?? Self.trackInfo($0) }
        let missing = list.indices.filter { !Self.isWebURL(list[$0].artworkURL) }
        guard !missing.isEmpty else { return list }

        let catalogIDs = missing.map { list[$0].id }.filter { $0.allSatisfy(\.isNumber) }
        let found = catalogIDs.isEmpty ? [:]
            : ((try? await withTimeout(seconds: 4, { try await self.songs(ids: catalogIDs) })) ?? nil) ?? [:]
        var libraryOnly: [Int] = []
        for i in missing {
            let id = list[i].id
            if let url = found[id]?.artwork?.url(width: 600, height: 600), Self.isWebURL(url) {
                list[i].artworkURL = url
                tracks[id] = list[i]
            } else {
                list[i].artworkURL = nil
                if !id.allSatisfy(\.isNumber) { libraryOnly.append(i) }
            }
        }
        // ライブラリだけの曲は、近い10曲まで（並びが長くても待たせない）
        for i in libraryOnly.prefix(10) {
            let song = songs[i]
            let match = (try? await withTimeout(seconds: 2, { try await self.catalogMatch(for: song) })) ?? nil
            if let url = match?.artwork?.url(width: 600, height: 600), Self.isWebURL(url) {
                list[i].artworkURL = url
                tracks[list[i].id] = list[i]
            }
        }
        return list
    }

    /// 「次に再生」をすぐ出す分（問い合わせない。ジャケットは覚えている分だけで、ほかは音符の絵）。
    /// 一覧を開いたら先にこれを出し、`upNext()` が読めたら差し替える
    func upNextNow() -> [TrackInfo] {
        upNextSongs().map { song in
            if let known = tracks[song.id.rawValue] { return known }
            var track = Self.trackInfo(song)
            if !Self.isWebURL(track.artworkURL) { track.artworkURL = nil }
            return track
        }
    }

    /// 並びの中の、今の曲より後の曲
    private func upNextSongs() -> [Song] {
        let entries = Array(appPlayer.queue.entries)
        guard let current = appPlayer.queue.currentEntry,
              let index = entries.firstIndex(where: { $0.id == current.id }) else { return [] }
        return entries[(index + 1)...].compactMap { entry in
            if case .song(let song)? = entry.item { return song }
            return nil
        }
    }

    /// 「次に再生」の index 番目の曲へ送る。その曲へ直接移り、移れなければ1曲ずつ送る
    func playQueueItem(at index: Int) async throws {
        let entries = Array(appPlayer.queue.entries)
        if let current = appPlayer.queue.currentEntry,
           let position = entries.firstIndex(where: { $0.id == current.id }) {
            let songEntries = entries[(position + 1)...].filter { if case .song? = $0.item { return true } else { return false } }
            if songEntries.indices.contains(songEntries.startIndex + index) {
                let target = songEntries[songEntries.startIndex + index]
                appPlayer.queue.currentEntry = target
                if appPlayer.queue.currentEntry?.id == target.id {
                    if appPlayer.state.playbackStatus != .playing { try await appPlayer.play() }
                    return
                }
            }
        }
        for _ in 0...index { try await appPlayer.skipToNextEntry() }
    }

    /// カタログを読めるか確かめる（開発者向けのページ）。読めれば見つかった曲、読めなければ理由
    func checkCatalog() async -> String {
        guard Self.isAuthorized else { return AppleMusicError.notAuthorized.errorDescription ?? "" }
        do {
            var request = MusicCatalogSearchRequest(term: "Apple", types: [Song.self])
            request.limit = 1
            let response = try await request.response()
            await refreshSubscription()
            let storefront = (try? await MusicDataRequest.currentCountryCode) ?? "?"
            let member = subscription.map { $0.canPlayCatalogContent ? "あり" : "なし" } ?? "不明"
            return "読めました（\(storefront)・\(response.songs.first?.title ?? "曲なし")）。メンバーシップ: \(member)"
        } catch {
            // 原因を調べられるよう、元のエラーも添える
            return (AppleMusicError.message(for: error).map { $0 + "\n" } ?? "") + "（\(String(reflecting: error))）"
        }
    }

    /// いま音が出ている機器の名前（AirPlay のアイコンの下に出す）
    func outputDeviceName() -> String? {
        AVAudioSession.sharedInstance().currentRoute.outputs.first?.portName
    }
}

/// アプリの中のプレイヤーで鳴らしている、曲ではないもの（Apple Music 1 などのライブラジオ）。
/// 曲ではないので再生の記録には入れず、再生中のバーに番組の名前を出して、一時停止・再開だけできるようにする
@MainActor
@Observable
final class LiveRadioState {
    static let shared = LiveRadioState()

    struct Info: Equatable {
        let title: String
        let subtitle: String?
        let artworkURL: URL?
    }

    private(set) var info: Info?
    private(set) var isPlaying = false

    func update(entry: ApplicationMusicPlayer.Queue.Entry?, isPlaying: Bool) {
        let next = entry.map { Info(title: $0.title, subtitle: $0.subtitle,
                                    artworkURL: $0.artwork?.url(width: 120, height: 120)) }
        if next != info { info = next }
        if isPlaying != self.isPlaying { self.isPlaying = isPlaying }
    }

    func togglePlayback() {
        let player = ApplicationMusicPlayer.shared
        if player.state.playbackStatus == .playing {
            player.pause()
            isPlaying = false
        } else {
            Task { try? await player.play() }
            isPlaying = true
        }
    }
}

/// このアプリ自身の音声の設定（アプリの中の Apple Music のプレイヤーとは別。このアプリ自身は音を出さない）。
///
/// 音量の表示・アーティストの映像のために音声を有効にするので、次の2つを両方守る設定にする:
/// - ほかと一緒に鳴らす（`.mixWithOthers`）: 一緒に鳴らさない設定で有効にすると、アプリの中のプレイヤーもほかのアプリの再生も止まる
/// - 「再生」の種類（`.playback`）: 以前は「周りの音」（`.ambient`）にしていたが、これは裏で鳴らせない種類で、
///   裏で再生している間に低電力モードへ切り替えると、iOS がアプリの音を見直したときにアプリの中のプレイヤーまで止まっていた
/// 音の仕組みがやり直されたとき・割り込みが終わったときも設定し直し、鳴っていた曲を続ける
@MainActor
enum PlaybackAudioSession {
    private static var observers: [NSObjectProtocol] = []

    /// 起動したときに呼ぶ
    static func start() {
        guard observers.isEmpty else { return }
        configure()
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification,
                                            object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                AppEventLog.record("audio", "reset")
                configure(force: true)
                resumeIfStopped()
            }
        })
        observers.append(center.addObserver(forName: AVAudioSession.interruptionNotification,
                                            object: nil, queue: .main) { note in
            let type = (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt)
                .flatMap(AVAudioSession.InterruptionType.init(rawValue:))
            MainActor.assumeIsolated {
                AppEventLog.record("audio", type == .began ? "interrupted" : "interruptionEnded")
                if type == .ended { configure() }
            }
        })
        // 低電力モードに切り替わったとき（裏にいても届く）。設定がそのままか確かめる
        observers.append(center.addObserver(forName: .NSProcessInfoPowerStateDidChange,
                                            object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                AppEventLog.record("lowPower", ProcessInfo.processInfo.isLowPowerModeEnabled ? "on" : "off")
                configure()
            }
        })
    }

    /// 音声を有効にする前に呼ぶ（再生の種類で、ほかと一緒に鳴らす）
    static func configure(force: Bool = false) {
        let session = AVAudioSession.sharedInstance()
        guard force || session.category != .playback || !session.categoryOptions.contains(.mixWithOthers) else { return }
        try? session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
    }

    /// 音の仕組みがやり直されると、アプリの中のプレイヤーが止まることがある。鳴らしかけていた曲を続ける
    private static func resumeIfStopped() {
        let player = ApplicationMusicPlayer.shared
        guard player.queue.currentEntry != nil, player.state.playbackStatus == .interrupted else { return }
        Task { try? await player.play() }
    }
}

/// seconds 以内に終わらなければ nil にする
@MainActor
private func withTimeout<T: Sendable>(seconds: Double, _ work: @escaping @MainActor () async throws -> T) async throws -> T? {
    try await withThrowingTaskGroup(of: T?.self) { group in
        group.addTask { @MainActor in try await work() }
        group.addTask {
            try await Task.sleep(for: .seconds(seconds))
            return nil
        }
        let first = try await group.next() ?? nil
        group.cancelAll()
        return first
    }
}
