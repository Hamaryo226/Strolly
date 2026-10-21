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

    /// MusicKit のエラーを、何をすればよいか分かる文にする（MusicKit のエラーでなければ nil）
    static func message(for error: Error) -> String? {
        if let error = error as? AppleMusicError { return error.errorDescription }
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

/// Apple Music のカタログ（MusicKit）と、iPhone の「ミュージック」アプリの再生の操作。
///
/// - 曲・アルバム・アーティストのページの中身は MusicKit のカタログから読む（Spotify のページと同じ形にする）。
///   カタログを読むには、App ID の App Services で MusicKit を有効にしておく必要がある
/// - アプリから曲を再生するときは、アプリの中のプレイヤー（`ApplicationMusicPlayer`）で鳴らす
///   （Apple Music のメンバーシップが要る。ミュージックアプリの再生とは別で、「次に再生」の一覧も読める）
/// - ミュージックアプリで鳴っている曲（`MPMusicPlayerController.systemMusicPlayer`）も、これまでどおり読んで操作する。
///   どちらを読むかは、最後に鳴り始めた方（`isPlayingInApp`）
@MainActor
final class AppleMusicCatalog {
    static let shared = AppleMusicCatalog()

    private var tracks: [String: TrackInfo] = [:]
    private var songs: [String: Song] = [:]
    private var albums: [String: SpotifyAlbum] = [:]
    private var artistPages: [String: SpotifyArtistPage] = [:]
    private var player: MPMusicPlayerController { .systemMusicPlayer }
    private var appPlayer: ApplicationMusicPlayer { .shared }
    /// 今の曲がアプリの中のプレイヤーで鳴っているか（false ならミュージックアプリの再生を読む・操作する）
    private(set) var isPlayingInApp = false
    /// Apple Music のメンバーシップ（設定の画面に出す。読めるまでは nil）
    private(set) var subscription: MusicSubscription?
    /// ミュージックのタブで読んだプレイリスト・ステーション（`AppleMusicHome.swift`。開く・再生するときに使う）
    var playlists: [String: Playlist] = [:]
    var playlistTracks: [String: [Track]] = [:]
    var stations: [String: Station] = [:]

    static var isAuthorized: Bool { MusicAuthorization.currentStatus == .authorized }

    // MARK: - 鳴っている曲

    /// 今鳴っている曲の再生状態。アプリの中のプレイヤーとミュージックアプリのうち、最後に鳴り始めた方を読む
    func snapshot() async -> PlaybackSnapshot {
        let observedAt = Date()
        let appPlaying = appPlayer.state.playbackStatus == .playing
        if appPlaying {
            isPlayingInApp = true
        } else if player.playbackState == .playing {
            isPlayingInApp = false
        }
        if isPlayingInApp {
            guard let entry = appPlayer.queue.currentEntry, case .song(let song)? = entry.item else {
                return PlaybackSnapshot(observedAt: observedAt, content: nil)
            }
            let track = await inAppTrackInfo(song)
            let position = appPlayer.playbackTime
            return PlaybackSnapshot(observedAt: observedAt, content: .track(track),
                                    progressMs: position.isFinite ? max(0, Int(position * 1000)) : 0,
                                    isPlaying: appPlaying)
        }
        guard let item = player.nowPlayingItem else {
            return PlaybackSnapshot(observedAt: observedAt, content: nil)
        }
        let track = await trackInfo(for: item)
        let state = player.playbackState
        let position = player.currentPlaybackTime
        return PlaybackSnapshot(observedAt: observedAt, content: .track(track),
                                progressMs: position.isFinite ? max(0, Int(position * 1000)) : 0,
                                isPlaying: state == .playing || state == .seekingForward || state == .seekingBackward)
    }

    /// ミュージックアプリで鳴っている曲の情報。ジャケットはカタログの画像の URL（読めなければ書き出した画像）
    func trackInfo(for item: MPMediaItem) async -> TrackInfo {
        let storeID = item.playbackStoreID
        let isCatalog = !storeID.isEmpty && storeID != "0" && storeID.allSatisfy(\.isNumber)
        let id = isCatalog ? storeID : "library-\(item.persistentID)"
        if let known = tracks[id] { return known }
        var track = TrackInfo(id: id, title: item.title ?? "", artist: item.artist ?? "",
                              album: item.albumTitle,
                              durationMs: Int((item.playbackDuration.isFinite ? item.playbackDuration : 0) * 1000),
                              artworkURL: nil, source: .appleMusic)
        // カタログのジャケット（長く待たない。間に合わなければ、ミュージックアプリの画像を書き出して使う）
        if isCatalog, let song = try? await withTimeout(seconds: 2, { try await self.song(id: storeID) }) {
            track.artworkURL = song.artwork?.url(width: 600, height: 600)
            if track.durationMs == 0, let duration = song.duration { track.durationMs = Int(duration * 1000) }
        }
        if track.artworkURL == nil { track.artworkURL = Self.exportArtwork(item.artwork, id: id) }
        tracks[id] = track
        return track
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

    /// ミュージックアプリの画像を書き出して、その場所（キャッシュの中）。画像がなければ nil
    private static func exportArtwork(_ artwork: MPMediaItemArtwork?, id: String) -> URL? {
        guard let artwork, let image = artwork.image(at: CGSize(width: 600, height: 600)),
              let data = image.jpegData(compressionQuality: 0.85),
              let folder = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
                .appendingPathComponent("Artwork", isDirectory: true) else { return nil }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent("\(id).jpg")
        guard (try? data.write(to: url)) != nil else { return nil }
        return url
    }

    // MARK: - カタログ

    func song(id: String) async throws -> Song {
        guard Self.isAuthorized else { throw AppleMusicError.notAuthorized }
        if let cached = songs[id] { return cached }
        let request = MusicCatalogResourceRequest<Song>(matching: \.id, equalTo: MusicItemID(id))
        guard let song = try await request.response().items.first else { throw AppleMusicError.notInCatalog }
        songs[id] = song
        return song
    }

    /// 曲の入っているアルバムのページの中身
    func album(forTrack trackID: String) async throws -> SpotifyAlbum {
        let song = try await song(id: trackID).with([.albums])
        guard let album = song.albums?.first else { throw AppleMusicError.notInCatalog }
        return try await self.album(id: album.id.rawValue)
    }

    /// アルバムのページの中身（Spotify のアルバムのページと同じ形）
    func album(id: String) async throws -> SpotifyAlbum {
        guard Self.isAuthorized else { throw AppleMusicError.notAuthorized }
        if let cached = albums[id] { return cached }
        let request = MusicCatalogResourceRequest<Album>(matching: \.id, equalTo: MusicItemID(id))
        guard let found = try await request.response().items.first else { throw AppleMusicError.notInCatalog }
        let album = try await found.with([.tracks, .artists])
        let artists = (album.artists ?? []).map { SpotifyArtistRef(id: $0.id.rawValue, name: $0.name) }
        let items = (album.tracks ?? []).map { track in
            SpotifyAlbum.Track(id: track.id.rawValue, title: track.title, artist: track.artistName,
                               artists: track.artistName == album.artistName ? artists : [],
                               durationMs: Int((track.duration ?? 0) * 1000),
                               number: track.trackNumber ?? 0, disc: track.discNumber ?? 1)
        }
        let result = SpotifyAlbum(id: album.id.rawValue, name: album.title, artist: album.artistName,
                                  artists: artists, kind: Self.kind(of: album),
                                  releaseDate: album.releaseDate.map(Self.dateString),
                                  artworkURL: album.artwork?.url(width: 1000, height: 1000), tracks: items,
                                  webURL: album.url)
        albums[id] = result
        return result
    }

    /// 曲のアーティスト（名前と ID。共演なら複数）
    func artists(ofTrack trackID: String) async -> [SpotifyArtistRef] {
        guard let song = try? await song(id: trackID).with([.artists]) else { return [] }
        return (song.artists ?? []).map { SpotifyArtistRef(id: $0.id.rawValue, name: $0.name) }
    }

    /// アーティストのページの中身（写真・人気の曲・作品）
    func artistPage(id: String) async throws -> SpotifyArtistPage {
        guard Self.isAuthorized else { throw AppleMusicError.notAuthorized }
        if let cached = artistPages[id] { return cached }
        let request = MusicCatalogResourceRequest<Artist>(matching: \.id, equalTo: MusicItemID(id))
        guard let found = try await request.response().items.first else { throw AppleMusicError.notInCatalog }
        let artist = try await found.with([.topSongs, .albums])
        let topTracks = artist.topSongs.map { songs in
            songs.map { song in
                SpotifyTopTrack(track: Self.trackInfo(song), year: song.releaseDate.map { Self.dateString($0).prefix(4) }.map(String.init))
            }
        }
        let albums = artist.albums.map { albums in
            albums.map { album in
                SpotifyAlbumSummary(id: album.id.rawValue, name: album.title, kind: Self.kind(of: album),
                                    releaseDate: album.releaseDate.map(Self.dateString),
                                    artworkURL: album.artwork?.url(width: 600, height: 600),
                                    totalTracks: album.trackCount)
            }
        }
        let page = SpotifyArtistPage(id: id, name: artist.name, imageURL: artist.artwork?.url(width: 1500, height: 1500),
                                     topTracks: topTracks, albums: albums)
        artistPages[id] = page
        return page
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
        guard Self.isAuthorized, trackID.allSatisfy(\.isNumber) else { return .unavailable }
        guard !lyricsDenied else { return .unavailable }
        guard let song = try? await song(id: trackID) else { return .unavailable }
        if song.hasLyrics == false {
            lastLyricsStatus = "歌詞のない曲（\(song.title)）"
            return .none
        }
        guard let storefront = try? await MusicDataRequest.currentCountryCode else { return .unavailable }
        for kind in ["syllable-lyrics", "lyrics"] {
            guard let url = URL(string: "https://api.music.apple.com/v1/catalog/\(storefront)/songs/\(trackID)/\(kind)") else { continue }
            do {
                let response = try await MusicDataRequest(urlRequest: URLRequest(url: url)).response()
                if let ttml = Self.ttml(in: response.data) {
                    lastLyricsStatus = "読めました（\(kind)・\(song.title)）"
                    return .ttml(ttml)
                }
            } catch let error as MusicDataRequest.Error {
                lastLyricsStatus = "\(kind): \(error.status) \(error.code)"
                if error.status == 401 || error.status == 403 {
                    lyricsDenied = true
                    return .unavailable
                }
            } catch {
                lastLyricsStatus = "\(kind): \(error.localizedDescription)"
                return .unavailable
            }
        }
        return .unavailable
    }

    /// 歌詞の応答の中の TTML（data[0].attributes.ttml。訳付きの版は ttmlLocalizations）
    private static func ttml(in data: Data) -> String? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let first = (json["data"] as? [[String: Any]])?.first,
              let attributes = first["attributes"] as? [String: Any] else { return nil }
        return (attributes["ttml"] as? String) ?? (attributes["ttmlLocalizations"] as? String)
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

    private static func kind(of album: Album) -> SpotifyAlbum.Kind {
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
        let seconds: TimeInterval
        let playing: Bool
        if isPlayingInApp {
            if case .song(let song)? = appPlayer.queue.currentEntry?.item { id = song.id.rawValue } else { id = nil }
            seconds = appPlayer.playbackTime
            playing = appPlayer.state.playbackStatus == .playing
        } else {
            let item = player.nowPlayingItem
            id = item.map { $0.playbackStoreID.isEmpty || $0.playbackStoreID == "0" ? "library-\($0.persistentID)" : $0.playbackStoreID }
            seconds = player.currentPlaybackTime
            playing = player.playbackState == .playing
        }
        guard let id, seconds.isFinite else { livePosition = nil; return nil }
        livePosition = (id, max(0, Int(seconds * 1000)), now, playing)
        return id == trackID ? livePosition?.ms : nil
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

    func send(_ command: SpotifyAPIClient.PlayerCommand) async throws {
        guard isPlayingInApp else {
            switch command {
            case .next: player.skipToNextItem()
            case .previous: player.skipToPreviousItem()
            case .play: player.play()
            case .pause: player.pause()
            case .seek(let ms): player.currentPlaybackTime = Double(max(ms, 0)) / 1000
            }
            return
        }
        switch command {
        case .next: try await appPlayer.skipToNextEntry()
        case .previous: try await appPlayer.skipToPreviousEntry()
        case .play: try await appPlayer.play()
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
        appPlayer.queue = queue
        if let shuffle { appPlayer.state.shuffleMode = shuffle ? .songs : .off }
        try await appPlayer.prepareToPlay()
        try await appPlayer.play()
        isPlayingInApp = true
    }

    /// 読んだ曲を覚えておく（あとで再生するとき読み直さない）
    func rememberSong(_ song: Song) {
        songs[song.id.rawValue] = song
    }

    /// アルバムをその曲から再生する（続きもアルバムの順）
    func play(album: SpotifyAlbum, fromTrack trackID: String, shuffle: Bool?) async throws {
        let ids = album.tracks.map(\.id)
        let start = shuffle == true ? Int.random(in: 0..<max(ids.count, 1)) : (ids.firstIndex(of: trackID) ?? 0)
        try await play(trackIDs: ids, from: start, shuffle: shuffle)
    }

    /// まとめて曲を読む（一度読んだ曲は覚えておく）
    private func songs(ids: [String]) async throws -> [String: Song] {
        let missing = ids.filter { songs[$0] == nil }
        if !missing.isEmpty {
            let request = MusicCatalogResourceRequest<Song>(matching: \.id, memberOf: missing.map { MusicItemID($0) })
            for song in try await request.response().items { songs[song.id.rawValue] = song }
        }
        return songs.filter { ids.contains($0.key) }
    }

    /// アプリの中で再生しているときの「次に再生」の曲（ミュージックアプリの再生なら nil。読む仕組みがない）
    func upNext() -> [TrackInfo]? {
        guard isPlayingInApp else { return nil }
        let entries = Array(appPlayer.queue.entries)
        guard let current = appPlayer.queue.currentEntry,
              let index = entries.firstIndex(where: { $0.id == current.id }) else { return [] }
        return entries[(index + 1)...].compactMap { entry in
            if case .song(let song)? = entry.item { return Self.trackInfo(song) }
            return nil
        }
    }

    /// 「次に再生」の index 番目の曲へ送る（アプリの中で再生しているときだけ）
    func playQueueItem(at index: Int) async throws {
        guard isPlayingInApp else { throw AppleMusicError.unsupported }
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
