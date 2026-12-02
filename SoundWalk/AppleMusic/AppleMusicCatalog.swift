import AVFoundation
import Combine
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
/// - 通常再生はアプリ専用の`ApplicationMusicPlayer`を使い、曲順を直接読み取る。
/// - 視聴履歴への反映はキューのaffectsListeningHistoryと端末の設定に従う。
@MainActor
final class AppleMusicCatalog {
    static let shared = AppleMusicCatalog()

    private var tracks = MusicDetailCache<String, TrackInfo>(countLimit: 512)
    private var missingQueueArtwork = MusicDetailCache<String, ContinuousClock.Instant>(countLimit: 128)
    private lazy var queueArtworkRequests = QueueArtworkRequests { [weak self] tracks in
        await self?.resolveQueueArtwork(tracks) ?? [:]
    }
    private var songs = MusicDetailCache<String, Song>(countLimit: 1024)
    private let songRequests = SharedMusicRequests<String, Song>()
    private let libraryTrackRequests = SharedMusicRequests<String, Track>()
    private struct AlbumLookup: Hashable { let id: String; let inLibrary: Bool }
    private var albums = MusicDetailCache<AlbumLookup, MusicAlbum>(countLimit: 48, costLimit: 4096)
    var libraryAlbumResources = MusicDetailCache<String, Album>(countLimit: 256, costLimit: 4096)
    var libraryTrackResources = MusicDetailCache<String, Track>(countLimit: 512)
    private var artistPages = MusicDetailCache<String, ArtistPageContent>(countLimit: 24, costLimit: 4096)
    /// 読んでいる途中のアルバム・アーティストのページ（先読みと、開いたときの読み込みを1回にまとめる）
    private var albumTasks: [AlbumLookup: Task<MusicAlbum, Error>] = [:]
    private var trackAlbumTasks: [AlbumLookup: Task<MusicAlbum, Error>] = [:]
    private var artistTasks: [String: Task<ArtistPageContent, Error>] = [:]
    private let artistAlbumRequests = SharedMusicRequests<UUID, ArtistPageContent>()
    /// 曲の入っているアルバムの ID
    private var albumIDOfTrack = MusicDetailCache<AlbumLookup, AlbumLookup>(countLimit: 512)
    private var appPlayer: AppleMusicPlayback { .shared }
    /// Apple Music のメンバーシップ（設定の画面に出す。読めるまでは nil）
    private(set) var subscription: MusicSubscription?
    private var subscriptionRequest: Task<Void, Never>?
    /// ミュージックのタブで読んだプレイリスト・ステーション（`AppleMusicHome.swift`。開く・再生するときに使う）
    struct PlaylistKey: Hashable, Sendable {
        let id: String
        let inLibrary: Bool
    }
    var playlists = MusicDetailCache<PlaylistKey, Playlist>(countLimit: 256, costLimit: 4096)
    private struct RelatedAlbumShelves: Sendable {
        let artist: Artist?
        let appearsOn: [MusicShelfItem]
        let related: [MusicShelfItem]
    }

    private let relatedAlbumShelves = MusicDetailLoader<String, RelatedAlbumShelves>(
        countLimit: 32, costLimit: 768, freshFor: .seconds(MusicPageCache.freshFor)
    ) { $0.appearsOn.count + $0.related.count }
    private let artistAlbumShelves = MusicDetailLoader<String, [MusicShelfItem]>(
        countLimit: 16, costLimit: 800, freshFor: .seconds(MusicPageCache.freshFor), cost: \.count
    )
    private let artistExtrasLoader = MusicDetailLoader<String, ArtistExtras>(
        countLimit: 16, costLimit: 1200, freshFor: .seconds(MusicPageCache.freshFor), cost: \.itemCount
    )
    struct PlaylistDetails: Sendable {
        let resource: Playlist
        let page: MusicPlaylistPage
        let libraryRevision: UInt64?
        let trackIndices: [String: Int]

        func track(id: String) -> Track? {
            trackIndices[id].flatMap { page.playbackTracks?[$0] }
        }
    }
    var playlistDetails = MusicDetailCache<PlaylistKey, PlaylistDetails>(countLimit: 16, costLimit: 4000)
    var playlistNavigationTracks = MusicDetailCache<String, Track>(countLimit: 64)
    /// 曲まで読んでいる途中のプレイリスト（先読みと、開いたときの読み込みを1回にまとめる）
    struct PlaylistRequest: Hashable, Sendable { let key: PlaylistKey; let libraryRevision: UInt64? }
    let playlistRequests = SharedMusicRequests<PlaylistRequest, PlaylistDetails>()
    /// プレイリストに入っている曲のアーティスト（プレイリストのページのいちばん下に出す）
    var playlistArtistsCache = MusicDetailCache<UUID, [MusicShelfItem]>(countLimit: 16)
    let playlistArtistRequests = SharedMusicRequests<UUID, [MusicShelfItem]>()
    var stationResources = MusicDetailCache<String, Station>(countLimit: 128)
    /// 検索の「カテゴリーを探す」のジャンル（ジャンルのページでチャートを読むときに使う）
    var genres: [Genre] = []

    static var isAuthorized: Bool { MusicAuthorization.currentStatus == .authorized }

    // MARK: - 鳴っている曲

    /// アプリの中のプレイヤーで鳴っている曲の再生状態
    func snapshot() -> PlaybackSnapshot {
        if let preview = PhotoVideoPreview.recordingSnapshot(at: .now) { return preview }
        let sample = appPlayer.synchronize(position: .snapshot)
        let entry = appPlayer.queue.currentEntry
        let song = entry?.soundWalkSong
        guard let entry, let song, let sample else {
            cancelPlaybackArtwork()
            // ライブラジオ（Apple Music 1 など）は曲ではないので記録しない。再生中のバーにだけ出す
            LiveRadioState.shared.update(entry: song == nil ? entry : nil, isPlaying: song == nil && appPlayer.displayIsPlaying)
            displayClock.clear()
            return PlaybackSnapshot(observedAt: .now, content: nil)
        }
        LiveRadioState.shared.update(entry: nil, isPlaying: false)
        let position = sample.seconds
        let validPosition = position.isFinite && position >= 0 && position < Double(Int.max) / 2000
        let key = PlaybackDisplayClock.Key(entryID: entry.id, trackID: song.id.rawValue)
        let progressMs = validPosition ? Int(position * 1000) : 0
        if validPosition {
            displayClock.observe(.init(key: key, milliseconds: progressMs, observedAt: sample.at, isPlaying: sample.isPlaying), at: .now)
        }
        if audioBadgeViewers[key.trackID] != nil { refreshAudioBadge(for: key) }
        return PlaybackSnapshot(observedAt: sample.at, content: .track(playbackTrackInfo(song)),
                                progressMs: progressMs, isPlaying: sample.isPlaying)
    }

    private var playbackArtwork: (id: String, task: Task<Void, Never>)?
    private var playbackArtworkRetry: [String: ContinuousClock.Instant] = [:]

    /// 曲内位置を記録する処理はジャケットの通信を待たない。
    private func playbackTrackInfo(_ song: Song) -> TrackInfo {
        let id = song.id.rawValue
        if playbackArtwork?.id != id { cancelPlaybackArtwork() }
        if let known = tracks.value(for: id), Self.isWebURL(known.artworkURL) {
            if playbackArtwork != nil { cancelPlaybackArtwork() }
            return known
        }
        let track = tracks.peek(id) ?? Self.checkpointTrackInfo(song)
        if Self.isWebURL(track.artworkURL) {
            tracks.insert(track, for: id)
            return track
        }
        guard playbackArtwork == nil, playbackArtworkRetry[id].map({ ContinuousClock.now >= $0 }) ?? true else { return track }
        let task = Task(priority: .utility) { [weak self] in
            guard let self, !Task.isCancelled else { return }
            let catalog: Song?
            if id.allSatisfy(\.isNumber) {
                catalog = (try? await withTimeout(seconds: 2, { try await self.song(id: id) })) ?? nil
            } else {
                catalog = (try? await withTimeout(seconds: 3, { try await self.catalogMatch(title: song.title, artist: song.artistName) })) ?? nil
            }
            guard !Task.isCancelled else { return }
            self.playbackArtwork = nil
            if let url = catalog?.artwork?.url(width: 600, height: 600), Self.isWebURL(url) {
                var updated = self.tracks.peek(id) ?? track
                updated.artworkURL = url
                self.tracks.insert(updated, for: id)
            } else {
                let now = ContinuousClock.now
                self.playbackArtworkRetry = self.playbackArtworkRetry.filter { $0.value > now }
                self.playbackArtworkRetry[id] = now.advanced(by: .seconds(30))
            }
        }
        playbackArtwork = (id, task)
        return track
    }

    private func cancelPlaybackArtwork() {
        playbackArtwork?.task.cancel()
        playbackArtwork = nil
    }

    /// ライブラリだけの曲に当たるカタログの曲（曲名とアーティスト名が合うもの）
    private func catalogMatch(title: String, artist: String) async throws -> Song? {
        var request = MusicCatalogSearchRequest(term: "\(title) \(artist)", types: [Song.self])
        request.limit = 5
        return try await request.response().songs.first {
            MusicTextMatching.matches($0.title, title) && MusicTextMatching.matches($0.artistName, artist)
        }
    }

    private static func isWebURL(_ url: URL?) -> Bool {
        url?.scheme == "https" || url?.scheme == "http"
    }

    // MARK: - カタログ

    func legacyTrackArtwork(id: String) async -> URL? {
        let song = try? await withTimeout(seconds: 3) { try await self.song(id: id) }
        guard let url = song?.artwork?.url(width: 600, height: 600), url.scheme == "https" else { return nil }
        return url
    }

    /// 曲を読む。アルバムとアーティストも同じ問い合わせで読んでおく（アルバム・アーティストのページへ移るとき、
    /// 曲から読み直さなくてよいように）
    func song(id: String) async throws -> Song {
        guard Self.isAuthorized else { throw AppleMusicError.notAuthorized }
        if let cached = songs.value(for: id) { return cached }
        return try await songRequests.value(for: id) { [self] in
            guard Self.isAuthorized else { throw AppleMusicError.notAuthorized }
            if let cached = songs.value(for: id) { return cached }
            var request = MusicCatalogResourceRequest<Song>(matching: \.id, equalTo: MusicItemID(id))
            request.properties = [.albums, .artists]
            guard let song = try await request.response().items.first else { throw AppleMusicError.notInCatalog }
            try Task.checkCancellation()
            guard Self.isAuthorized else { throw AppleMusicError.notAuthorized }
            songs.insert(song, for: id)
            return song
        }
    }

    /// 曲の入っているアルバムのページの中身
    func album(forTrack trackID: String, inLibrary requestedLibrary: Bool = false) async throws -> MusicAlbum {
        guard Self.isAuthorized else { throw AppleMusicError.notAuthorized }
        let inLibrary = requestedLibrary || !MusicLinks.isCatalogID(trackID)
        let source = AlbumLookup(id: trackID, inLibrary: inLibrary)
        if let albumID = albumIDOfTrack.value(for: source), let known = albums.value(for: albumID) { return known }
        if let running = trackAlbumTasks[source] { return try await running.value }
        let task = Task { try await resolveAlbum(forTrack: source) }
        trackAlbumTasks[source] = task
        defer { trackAlbumTasks[source] = nil }
        return try await task.value
    }

    func cachedAlbum(id: String, inLibrary: Bool) -> MusicAlbum? {
        guard Self.isAuthorized else { return nil }
        return albums.value(for: AlbumLookup(id: id, inLibrary: inLibrary || !MusicLinks.isCatalogID(id)))
    }

    func cachedAlbum(forTrack id: String, inLibrary: Bool) -> MusicAlbum? {
        guard Self.isAuthorized else { return nil }
        let lookup = AlbumLookup(id: id, inLibrary: inLibrary || !MusicLinks.isCatalogID(id))
        return albumIDOfTrack.value(for: lookup).flatMap { albums.value(for: $0) }
    }

    private func resolveAlbum(forTrack source: AlbumLookup) async throws -> MusicAlbum {
        let trackID = source.id
        let inLibrary = source.inLibrary
        var track = try await inLibrary ? libraryTrack(id: trackID) : .song(song(id: trackID))

        if track.albums == nil {
            let source: MusicPropertySource = inLibrary ? .library : .catalog
            switch track {
            case .song(let song):
                if let detailed = try? await song.with([.albums], preferredSource: source) { track = .song(detailed) }
            case .musicVideo(let video):
                if let detailed = try? await video.with([.albums], preferredSource: source) { track = .musicVideo(detailed) }
            @unknown default: break
            }
        }
        if let resource = track.albums?.first {
            let id = resource.id.rawValue
            let fromLibrary = inLibrary || !MusicLinks.isCatalogID(id)
            if fromLibrary && !libraryAlbumResources.contains(id) { rememberLibraryAlbumResource(resource) }
            do {
                let result = try await album(id: id, inLibrary: fromLibrary)
                if !fromLibrary || !result.tracks.isEmpty {
                    albumIDOfTrack.insert(AlbumLookup(id: id, inLibrary: fromLibrary), for: source)
                    return result
                }
            } catch where inLibrary && !Task.isCancelled {
                // カタログから外れた作品でも、手元のアルバムや取り込み曲を表示できる。
            }
        }
        if inLibrary, let title = track.albumTitle,
           let result = try? await libraryAlbum(containing: track, title: title) {
            albumIDOfTrack.insert(AlbumLookup(id: result.id, inLibrary: true), for: source)
            return result
        }
        // 関連データにカタログの作品が入っている場合は、ライブラリ側に曲がなければそちらで補う。
        if inLibrary, let id = track.albums?.first?.id.rawValue, MusicLinks.isCatalogID(id),
           let result = try? await album(id: id), !result.tracks.isEmpty {
            albumIDOfTrack.insert(AlbumLookup(id: id, inLibrary: false), for: source)
            return result
        }
        try Task.checkCancellation()

        // 収録先を持たない取り込み曲なども、手元にある曲とジャケットを表示する。
        let id = "track:\(trackID)"
        return MusicAlbum(id: id, name: track.albumTitle ?? track.title, artist: track.artistName, kind: .single,
                          releaseDate: track.releaseDate.map(Self.dateString),
                          artworkURL: track.artwork?.url(width: 1000, height: 1000),
                          tracks: [Self.albumTrack(track, artists: [])],
                          libraryArtwork: inLibrary ? track.artwork : nil, isFromLibrary: inLibrary,
                          playbackTracks: [track])
    }

    func libraryTrack(id: String) async throws -> Track {
        if let known = cachedLibraryTrack(id: id) { return known }
        return try await libraryTrackRequests.value(for: id) { [self] in
            if let known = cachedLibraryTrack(id: id) { return known }
            var request = MusicLibraryRequest<Track>()
            request.filter(matching: \.id, equalTo: MusicItemID(id))
            guard let track = try await request.response().items.first else { throw AppleMusicError.notInCatalog }
            try Task.checkCancellation()
            libraryTrackResources.insert(track, for: id)
            return track
        }
    }

    private func cachedLibraryTrack(id: String) -> Track? {
        if let known = playlistNavigationTracks.value(for: id) { return known }
        if let known = libraryTrackResources.value(for: id) { return known }
        if let known = loadedPlaylistTrack(id: id, libraryOnly: true) { return known }
        return MusicLinks.isCatalogID(id) ? nil : loadedPlaylistTrack(id: id)
    }

    /// アルバムのページの中身。読んでいる途中なら（先読みしていた）、それを待つ
    func album(id: String, inLibrary requestedLibrary: Bool = false) async throws -> MusicAlbum {
        guard Self.isAuthorized else { throw AppleMusicError.notAuthorized }
        let key = AlbumLookup(id: id, inLibrary: requestedLibrary || !MusicLinks.isCatalogID(id))
        if let cached = albums.value(for: key) { return cached }
        if let running = albumTasks[key] { return try await running.value }
        let task = Task {
            let result = try await key.inLibrary ? fetchLibraryAlbum(id: id) : fetchAlbum(id: id)
            if !key.inLibrary || !result.tracks.isEmpty {
                albums.insert(result, for: key, cost: result.tracks.count)
            }
            return result
        }
        albumTasks[key] = task
        defer { albumTasks[key] = nil }
        return try await task.value
    }

    /// アルバムを、曲とアーティストも含めて1回の問い合わせで読む
    private func fetchAlbum(id: String) async throws -> MusicAlbum {
        var request = MusicCatalogResourceRequest<Album>(matching: \.id, equalTo: MusicItemID(id))
        request.properties = [.tracks, .artists, .audioVariants]
        guard var album = try await request.response().items.first else { throw AppleMusicError.notInCatalog }
        if album.tracks == nil { album = try await album.with([.tracks, .artists]) }
        return Self.makeAlbum(album, tracks: Array(album.tracks ?? []))
    }

    private func fetchLibraryAlbum(id: String) async throws -> MusicAlbum {
        let album: Album
        if let resource = libraryAlbumResources.value(for: id) {
            album = resource
        } else {
            var request = MusicLibraryRequest<Album>()
            request.filter(matching: \.id, equalTo: MusicItemID(id))
            guard let found = try await request.response().items.first else { throw AppleMusicError.notInCatalog }
            album = found
            rememberLibraryAlbumResource(found)
        }
        let detailed = (try? await album.with([.tracks], preferredSource: .library)) ?? album
        var tracks = await libraryTracks(detailed.tracks)
        if tracks.isEmpty {
            var trackRequest = MusicLibraryRequest<Track>()
            trackRequest.filter(matching: \.albums, contains: album)
            if let response = try? await trackRequest.response() {
                tracks = await libraryTracks(response.items)
            }
        }
        if tracks.isEmpty {
            // 関連取得が 404 の作品は、同名作品との混同を避けてライブラリの曲を探す。
            var albumsByTitle = MusicLibraryRequest<Album>()
            albumsByTitle.filter(matching: \.title, equalTo: album.title)
            albumsByTitle.limit = 2
            if let matches = try? await albumsByTitle.response().items, matches.count == 1, matches.first?.id == album.id {
                var request = MusicLibraryRequest<Track>()
                request.filter(matching: \.albumTitle, equalTo: Optional(album.title))
                if let response = try? await request.response() {
                    tracks = await libraryTracks(response.items)
                }
            }
        }
        try Task.checkCancellation()
        tracks.sort { ($0.discNumber ?? 1, $0.trackNumber ?? 0) < ($1.discNumber ?? 1, $1.trackNumber ?? 0) }
        return Self.makeAlbum(detailed, tracks: tracks, inLibrary: true)
    }

    private func libraryTracks(_ first: MusicItemCollection<Track>?) async -> [Track] {
        var tracks = Array(first ?? [])
        var batch = first
        while !Task.isCancelled, let next = try? await batch?.nextBatch() {
            tracks.append(contentsOf: next)
            batch = next
        }
        return tracks
    }

    /// アルバムへの関連が返らないライブラリ曲は、同じ名前の作品から曲IDが一致するものを探す。
    private func libraryAlbum(containing track: Track, title: String) async throws -> MusicAlbum? {
        var request = MusicLibraryRequest<Album>()
        request.filter(matching: \.title, equalTo: title)
        for candidate in try await request.response().items {
            try Task.checkCancellation()
            rememberLibraryAlbumResource(candidate)
            if let result = try? await album(id: candidate.id.rawValue, inLibrary: true),
               result.tracks.contains(where: { $0.id == track.id.rawValue }) { return result }
        }
        return nil
    }

    private static func albumTrack(_ track: Track, artists: [ArtistRef]) -> MusicAlbum.Track {
        MusicAlbum.Track(id: track.id.rawValue, title: track.title, artist: track.artistName, artists: artists,
                         durationMs: Int((track.duration ?? 0) * 1000),
                         number: track.trackNumber ?? 0, disc: track.discNumber ?? 1,
                         isPlayable: track.playParameters != nil)
    }

    private static func makeAlbum(_ album: Album, tracks: [Track], inLibrary: Bool = false) -> MusicAlbum {
        let artists = (album.artists ?? []).map { ArtistRef(id: $0.id.rawValue, name: $0.name) }
        let items = tracks.map { albumTrack($0, artists: $0.artistName == album.artistName ? artists : []) }
        return MusicAlbum(id: album.id.rawValue, name: album.title, artist: album.artistName,
                                  artists: artists, kind: Self.kind(of: album),
                                  releaseDate: album.releaseDate.map(Self.dateString),
                                  artworkURL: album.artwork?.url(width: 1000, height: 1000), tracks: items,
                                  webURL: album.url, audioBadges: AudioBadge.badges(for: album.audioVariants),
                                  genre: album.genreNames.first { $0 != "ミュージック" && $0 != "Music" },
                                  notes: (album.editorialNotes?.standard ?? album.editorialNotes?.short).flatMap(Self.plainText),
                                  copyright: album.copyright,
                                  isAppleDigitalMaster: album.isAppleDigitalMaster ?? false,
                                  artworkBackground: album.artwork?.backgroundColor.flatMap(Self.rgb),
                                  isUpcoming: album.releaseDate.map { $0 > Date() } ?? false,
                                  libraryArtwork: inLibrary ? album.artwork : nil, isFromLibrary: inLibrary,
                                  playbackTracks: inLibrary ? tracks : nil)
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
    func albumShelves(id: String, onRelatedAvailable: (AlbumShelves) -> Void) async -> AlbumShelves {
        guard Self.isAuthorized, let related = try? await relatedAlbumShelves.value(for: id, load: { [self] in
            var request = MusicCatalogResourceRequest<Album>(matching: \.id, equalTo: MusicItemID(id))
            request.properties = [.artists, .appearsOn, .relatedAlbums]
            guard let album = try await request.response().items.first else { throw AppleMusicError.notInCatalog }
            try Task.checkCancellation()
            return RelatedAlbumShelves(artist: album.artists?.first,
                                       appearsOn: (album.appearsOn ?? []).prefix(12).map { remember($0) },
                                       related: (album.relatedAlbums ?? []).prefix(12).map(remember))
        }) else { return AlbumShelves() }

        var shelves = AlbumShelves(appearsOn: related.appearsOn, related: related.related)
        guard let artist = related.artist else { return shelves }
        // 同じアーティストの作品一覧を使う。未取得なら、すでに読めた棚を先に表示する。
        let works: [MusicShelfItem]
        if let cached = artistAlbumShelves.cachedValue(for: artist.id.rawValue) {
            works = cached
        } else {
            if !shelves.appearsOn.isEmpty || !shelves.related.isEmpty { onRelatedAvailable(shelves) }
            works = (try? await otherAlbums(by: artist)) ?? []
        }
        guard !Task.isCancelled else { return AlbumShelves() }
        shelves.moreByArtist = Array(works.lazy.filter { $0.id != id }.prefix(12))
        return shelves
    }

    private func otherAlbums(by artist: Artist) async throws -> [MusicShelfItem] {
        try await artistAlbumShelves.value(for: artist.id.rawValue) {
            let detailed = try await artist.with([.albums])
            try Task.checkCancellation()
            return (detailed.albums ?? []).map { album in
                MusicShelfItem(id: album.id.rawValue, kind: .album, title: album.title,
                               subtitle: album.releaseDate.map { "\(Calendar.current.component(.year, from: $0))年" },
                               artwork: album.artwork)
            }
        }
    }

    func cachedArtistExtras(id: String) -> ArtistExtras? {
        Self.isAuthorized ? artistExtrasLoader.cachedValue(for: id) : nil
    }

    func artistExtras(id: String) async throws -> ArtistExtras {
        guard Self.isAuthorized else { throw AppleMusicError.notAuthorized }
        return try await artistExtrasLoader.value(for: id) { try await ArtistExtras.load(id: id) }
    }

    /// 曲のアーティスト（名前と ID。共演なら複数）
    func artists(ofTrack trackID: String) async -> [ArtistRef] {
        guard let artists = try? await songArtists(trackID: trackID) else { return [] }
        return artists.map { ArtistRef(id: $0.id.rawValue, name: $0.name) }
    }

    private func songArtists(trackID: String) async throws -> MusicItemCollection<Artist>? {
        let song = try await song(id: trackID)
        if let artists = song.artists { return artists }
        try Task.checkCancellation()
        return try await song.with([.artists]).artists
    }

    /// ホームのカードは、曲のクレジットから写真だけを取得する。
    func artistPhoto(ofTrack trackID: String, matching name: String) async throws -> URL? {
        guard let artists = try await songArtists(trackID: trackID),
              let artist = artists.first(where: { MusicTextMatching.matches($0.name, name) }) ?? artists.first else {
            throw AppleMusicError.notInCatalog
        }
        try Task.checkCancellation()
        let id = artist.id.rawValue
        if let cached = artistPages.peek(id) { return cached.imageURL }
        if let photo = artist.artwork?.url(width: 1500, height: 1500) { return photo }

        let resource: Artist?
        if MusicLinks.isCatalogID(id) {
            let request = MusicCatalogResourceRequest<Artist>(matching: \.id, equalTo: artist.id)
            resource = try await request.response().items.first
        } else {
            var request = MusicLibraryRequest<Artist>()
            request.filter(matching: \.id, equalTo: artist.id)
            resource = try await request.response().items.first
        }
        guard let resource else { throw AppleMusicError.notInCatalog }
        return resource.artwork?.url(width: 1500, height: 1500)
    }

    /// アーティストのページの中身（写真・人気の曲・作品）。読んでいる途中なら（先読みしていた）、それを待つ
    func artistPage(id: String) async throws -> ArtistPageContent {
        guard Self.isAuthorized else { throw AppleMusicError.notAuthorized }
        if let cached = artistPages.value(for: id) { return cached }
        if let running = artistTasks[id] { return try await running.value }
        let task = Task {
            let page = try await MusicLinks.isCatalogID(id) ? fetchArtistPage(id: id) : fetchLibraryArtistPage(id: id)
            rememberArtistPage(page)
            return page
        }
        artistTasks[id] = task
        defer { artistTasks[id] = nil }
        return try await task.value
    }

    func cachedArtistPage(id: String) -> ArtistPageContent? {
        Self.isAuthorized ? artistPages.value(for: id) : nil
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
        for id in ids where MusicLinks.isCatalogID(id) {
            let key = AlbumLookup(id: id, inLibrary: false)
            if !albums.contains(key), albumTasks[key] == nil {
                Task(priority: .utility) { _ = try? await album(id: id) }
            }
        }
    }

    /// アーティストのページを先に読んでおく
    func prefetchArtists(_ ids: [String]) {
        guard Self.isAuthorized else { return }
        for id in ids where MusicLinks.isCatalogID(id) && !artistPages.contains(id) && artistTasks[id] == nil {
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
                TopTrack(track: Self.trackInfo(song), year: song.releaseDate.map { Self.dateString($0).prefix(4) }.map(String.init),
                         isExplicit: song.contentRating == .explicit)
            }
        }
        let releases = artist.albums
        return ArtistPageContent(id: id, name: artist.name, imageURL: artist.artwork?.url(width: 1500, height: 1500),
                                 topTracks: topTracks, albums: releases.map { $0.map(Self.artistAlbumSummary).sorted(by: Self.newerRelease) },
                                 genres: (artist.genreNames ?? []).filter { $0 != "ミュージック" && $0 != "Music" },
                                 notes: (artist.editorialNotes?.standard ?? artist.editorialNotes?.short).flatMap(Self.plainText),
                                 artworkBackground: artist.artwork?.backgroundColor.flatMap(Self.rgb),
                                 albumContinuation: releases.flatMap(Self.albumContinuation(after:)))
    }

    private static func albumContinuation(after collection: MusicItemCollection<Album>) -> ArtistAlbumContinuation? {
        guard collection.hasNextBatch else { return nil }
        return ArtistAlbumContinuation {
            guard isAuthorized else { throw AppleMusicError.notAuthorized }
            guard let next = try await collection.nextBatch() else {
                return ArtistAlbumBatch(albums: [], continuation: nil)
            }
            return ArtistAlbumBatch(albums: next.map(artistAlbumSummary), continuation: albumContinuation(after: next))
        }
    }

    /// 一覧を表示しているページがカーソルを持つので、キャッシュから外れても続けられる。
    func nextArtistAlbums(after page: ArtistPageContent) async throws -> ArtistPageContent {
        guard let continuation = page.albumContinuation else { return page }
        return try await artistAlbumRequests.value(for: continuation.id) { [self] in
            if let cached = artistPages.value(for: page.id), cached.albumSession == page.albumSession,
               cached.albumRevision > page.albumRevision { return cached }
            let batch = try await continuation.load()
            try Task.checkCancellation()
            var updated = page
            var albums = page.albums ?? []
            var seen = Set(albums.map(\.id))
            albums.append(contentsOf: batch.albums.filter { seen.insert($0.id).inserted })
            updated.albums = albums.sorted(by: Self.newerRelease)
            updated.albumRevision += 1
            updated.albumContinuation = batch.continuation
            if artistPages.peek(page.id).map({ $0.albumContinuation == continuation }) != false {
                rememberArtistPage(updated)
            }
            return updated
        }
    }

    private func rememberArtistPage(_ page: ArtistPageContent) {
        artistPages.insert(page, for: page.id, cost: (page.topTracks?.count ?? 0) + (page.albums?.count ?? 0))
    }

    private static func artistAlbumSummary(_ album: Album) -> AlbumSummary {
        AlbumSummary(id: album.id.rawValue, name: album.title, kind: kind(of: album), releaseDate: album.releaseDate.map(dateString),
                     artworkURL: album.artwork?.url(width: 600, height: 600), totalTracks: album.trackCount,
                     isExplicit: album.contentRating == .explicit)
    }

    private static func newerRelease(_ a: AlbumSummary, _ b: AlbumSummary) -> Bool {
        (a.releaseDate ?? "") > (b.releaseDate ?? "")
    }

    private func fetchLibraryArtistPage(id: String) async throws -> ArtistPageContent {
        var request = MusicLibraryRequest<Artist>()
        request.filter(matching: \.id, equalTo: MusicItemID(id))
        guard let artist = try await request.response().items.first else { throw AppleMusicError.notInCatalog }

        var songRequest = MusicLibraryRequest<Song>()
        songRequest.filter(matching: \.artists, contains: artist)
        songRequest.sort(by: \.playCount, ascending: false)
        songRequest.limit = 25
        async let songs = try? songRequest.response().items
        async let detailed = try? artist.with([.albums], preferredSource: .library)
        let topTracks = await songs?.map { song in
            libraryTrackResources.insert(.song(song), for: song.id.rawValue)
            return TopTrack(track: Self.trackInfo(song), year: nil, isExplicit: song.contentRating == .explicit)
        }
        let albums = await detailed?.albums?.map { album in
            rememberLibraryAlbumResource(album)
            return AlbumSummary(id: album.id.rawValue, name: album.title, kind: Self.kind(of: album),
                         releaseDate: album.releaseDate.map(Self.dateString),
                         artworkURL: album.artwork?.url(width: 600, height: 600), totalTracks: album.trackCount,
                         isExplicit: album.contentRating == .explicit, libraryArtwork: album.artwork, isFromLibrary: true)
        }
        return ArtistPageContent(id: id, name: artist.name, imageURL: artist.artwork?.url(width: 1500, height: 1500),
                                 topTracks: topTracks, albums: albums, libraryArtwork: artist.artwork)
    }

    // MARK: - 歌詞・短い映像（Apple Music API を MusicKit の MusicDataRequest で直に読む）

    /// 歌詞を読んだ結果
    enum LyricsResult: Sendable {
        /// 歌詞（TTML）
        case ttml(String)
        /// この曲には歌詞がない・カタログにない
        case none
        /// 認証・権限または通信の問題で取得できなかった
        case unavailable
    }

    /// 最後に歌詞を読んだときの状態（認証情報は含まない）。
    private(set) var lastLyricsStatus = "まだ読んでいません"

    func lyrics(trackID: String) async -> LyricsResult {
        guard AppleMusicPayload.isCatalogID(trackID), AppleMusicWebSettings.lyricsEnabled else { return .none }
        if let ttml = await AppleMusicWebClient.shared.lyrics(trackID: trackID) {
            lastLyricsStatus = "TTML取得成功"
            return .ttml(ttml)
        }
        lastLyricsStatus = AppleMusicWebClient.shared.lyricsStatus
        return .unavailable
    }

    /// アーティスト本人に設定された見出し動画。個人の認証情報は使わない。
    func artistMotionVideo(id: String) async -> URL? {
        await artistHeroArtwork(id: id)?.videoURL
    }

    func artistHeroArtwork(id: String) async -> ArtistMotionArtworkClient.Artwork? {
        guard !Task.isCancelled, AppleMusicPayload.isCatalogID(id) else { return nil }
        let country = Self.isAuthorized ? (try? await MusicDataRequest.currentCountryCode) : nil
        return await ArtistMotionArtworkClient.shared.artwork(id: id, storefront: country?.lowercased() ?? "jp")
    }

    /// ミュージックで曲を開くリンク
    func songURL(id: String) async -> URL? {
        try? await song(id: id).url
    }

    private static func trackInfo(_ song: Song, includeArtwork: Bool = true) -> TrackInfo {
        TrackInfo(id: song.id.rawValue, title: song.title, artist: song.artistName, album: song.albumTitle,
                  durationMs: Int((song.duration ?? 0) * 1000),
                  artworkURL: includeArtwork ? song.artwork?.url(width: 600, height: 600) : nil, source: .appleMusic)
    }

    static func checkpointTrackInfo(_ song: Song) -> TrackInfo {
        var track = trackInfo(song)
        if !isWebURL(track.artworkURL) { track.artworkURL = nil }
        return track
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

    private let displayClock = PlaybackDisplayClock()
    var lyricPlayheadRevision: UInt64 { displayClock.playheadRevision }

    private var displayKey: PlaybackDisplayClock.Key? {
        guard let entry = appPlayer.queue.currentEntry, let song = entry.soundWalkSong else { return nil }
        return PlaybackDisplayClock.Key(entryID: entry.id, trackID: song.id.rawValue)
    }

    func displaySample(for trackID: String) -> PlaybackDisplayClock.Sample? {
        guard let key = displayKey, key.trackID == trackID else { return nil }
        return displayClock.sample(for: key)
    }

    /// 描画とは別に、再生位置が必要な画面からだけ呼ぶ。記録側の計測が新しければ同じ値を共有する。
    func refreshDisplayPosition(for trackID: String) {
        #if DEBUG
        guard !DemoSettings.isPlaybackEnabled else { return }
        #endif
        guard UIApplication.shared.applicationState == .active, Self.isAuthorized, !PhotoVideoPreview.isActive,
              let key = displayKey, key.trackID == trackID else { return }
        let start = ContinuousClock.now
        guard displayClock.beginRead(at: start) else { return }
        guard let position = appPlayer.positionForDisplay(entryID: key.entryID) else { return }
        let end = ContinuousClock.now
        let components = start.duration(to: end).components
        let took = Double(components.seconds) + Double(components.attoseconds) / 1e18
        if took > 0.05 {
            displayClock.deferRead(until: end + .seconds(min(10, max(2, took * 20))))
            AppEventLog.record("slowPlayerQuery", "ms=\(Int(took * 1000))")
        }
        if let sample = PlaybackDisplayClock.Sample(key: key, seconds: position.seconds,
                                                    observedAt: position.at, isPlaying: position.isPlaying) {
            displayClock.observe(sample, at: end)
        }
    }

    /// 今鳴っている音の形式の印（Dolby Atmos・ロスレスなど。ふつうのステレオなら nil）
    private var audioBadgeViewers: [String: Int] = [:]
    private var nextAudioBadgeRead: ContinuousClock.Instant?
    private var audioBadge: (key: PlaybackDisplayClock.Key, value: AudioBadge?)?
    var playingAudioBadge: AudioBadge? {
        _ = displayClock.revision
        return audioBadge?.key == displayKey ? audioBadge?.value : nil
    }

    /// 表示を開いたときと再生状態の変更時に確認する。通常のスナップショットでも補う。
    func observeAudioBadgeWhileVisible(for trackID: String) async {
        do { try await Task.sleep(for: PlaybackDisplayClock.interval) }
        catch { return }
        guard !Task.isCancelled, Self.isAuthorized else { return }
        audioBadgeViewers[trackID, default: 0] += 1
        defer {
            let remaining = audioBadgeViewers[trackID, default: 1] - 1
            audioBadgeViewers[trackID] = remaining == 0 ? nil : remaining
        }
        if let key = displayKey, key.trackID == trackID { refreshAudioBadge(for: key) }
        for await _ in appPlayer.state.objectWillChange.values {
            // objectWillChange は値の変更前に届く。
            await Task.yield()
            guard !Task.isCancelled else { return }
            if let key = displayKey, key.trackID == trackID { refreshAudioBadge(for: key) }
        }
    }

    private func refreshAudioBadge(for key: PlaybackDisplayClock.Key) {
        guard UIApplication.shared.applicationState == .active, !PhotoVideoPreview.isActive,
              MusicLinks.isCatalogID(key.trackID) else { return }
        let start = ContinuousClock.now
        if audioBadge?.key == key, let nextAudioBadgeRead, start < nextAudioBadgeRead { return }
        let badge = appPlayer.state.audioVariant.flatMap(AudioBadge.init)
        let end = ContinuousClock.now
        // 開いた直後の確認と既存のスナップショットが重なっても続けて読まない。
        nextAudioBadgeRead = end + (start.duration(to: end) > .milliseconds(50) ? .seconds(4) : .seconds(1))
        if audioBadge?.key != key || audioBadge?.value != badge {
            audioBadge = (key, badge)
            displayClock.invalidateDisplay()
        }
    }

    // MARK: - メンバーシップ

    /// Apple Music のメンバーシップを読み直す
    func refreshSubscription() async {
        if let subscriptionRequest {
            await subscriptionRequest.value
            return
        }
        let request = Task { [weak self] in
            let current = try? await MusicSubscription.current
            self?.subscription = current
            self?.subscriptionRequest = nil
        }
        subscriptionRequest = request
        await request.value
    }

    // MARK: - 再生の操作

    let playbackRequests = PlaybackRequests()

    func send(_ command: PlayerCommand) async throws {
        guard Self.isAuthorized else { throw AppleMusicError.notAuthorized }
        try Task.checkCancellation()
        let request = playbackRequests.begin()
        await appPlayer.endPreview()
        try playbackRequests.check(request)
        let revision = appPlayer.revision
        switch command {
        case .next: try await appPlayer.skipToNextEntry()
        case .previous: try await appPlayer.skipToPreviousEntry()
        case .play:
            if try await playSavedQueue(request: request) { return }
            try playbackRequests.check(request)
            do {
                do {
                    try await appPlayer.play(isCurrent: { self.playbackRequests.isCurrent(request) })
                } catch where AppleMusicError.isCancellation(error) {
                    // 準備の途中で取り消されたときは、もう一度だけ頼む。
                    try await Task.sleep(for: .milliseconds(300))
                    try playbackRequests.check(request)
                    if appPlayer.revision == revision, appPlayer.state.playbackStatus != .playing {
                        try await appPlayer.play(isCurrent: { self.playbackRequests.isCurrent(request) })
                    }
                }
            } catch {
                try playbackRequests.check(request)
                if try await playSavedQueue(request: request, afterPlaybackFailure: true) { return }
                throw error
            }
        case .pause:
            let sample = appPlayer.pause()
            if let key = displayKey {
                if let sample, let paused = PlaybackDisplayClock.Sample(key: key, seconds: sample.seconds, observedAt: .now, isPlaying: false) {
                    displayClock.applyCommand(paused, at: .now)
                } else if let cached = displayClock.sample(for: key) {
                    displayClock.applyCommand(.init(key: key, milliseconds: cached.position(at: .now),
                                                    observedAt: .now, isPlaying: false), at: .now)
                }
            }
        case .seek(let ms):
            appPlayer.playbackTime = Double(max(ms, 0)) / 1000
            if let key = displayKey {
                let playing = displayClock.sample(for: key)?.isPlaying ?? (appPlayer.state.playbackStatus == .playing)
                displayClock.applyCommand(.init(key: key, milliseconds: max(ms, 0), observedAt: .now, isPlaying: playing), at: .now)
            }
        }
    }

    private func playSavedQueue(request: PlaybackRequests.Request, afterPlaybackFailure: Bool = false) async throws -> Bool {
        let isCurrent = { self.playbackRequests.isCurrent(request) }
        guard let restored = try await appPlayer.restoreMissingQueue(afterPlaybackFailure: afterPlaybackFailure, isCurrent: isCurrent) else { return false }
        do {
            try await appPlayer.playRestoredQueue(session: restored.session, checkpoint: restored.checkpoint, isCurrent: isCurrent)
        } catch where AppleMusicError.isCancellation(error) {
            try await Task.sleep(for: .milliseconds(300))
            if isCurrent(), appPlayer.queueSession == restored.session {
                try await appPlayer.playRestoredQueue(session: restored.session, checkpoint: restored.checkpoint, isCurrent: isCurrent)
            }
        }
        return true
    }

    /// 曲を並べて、そのうちの1曲からアプリの中で再生する（Apple Music のカタログの曲。メンバーシップが要る）
    func play(trackIDs: [String], from index: Int, shuffle: Bool? = nil, inLibrary: Bool = false) async throws {
        try await playbackRequests.run { [self] request in
            try await playTracks(trackIDs, from: index, shuffle: shuffle, inLibrary: inLibrary, request: request)
        }
    }

    func playTracks(_ trackIDs: [String], from index: Int, shuffle: Bool?, inLibrary: Bool,
                    request: PlaybackRequests.Request) async throws {
        guard Self.isAuthorized else { throw AppleMusicError.notAuthorized }
        if trackIDs.indices.contains(index), inLibrary || !MusicLinks.isCatalogID(trackIDs[index]) {
            try await playLibraryIDs(trackIDs, from: index, shuffle: shuffle, allFromLibrary: inLibrary, request: request)
            return
        }
        let ids = trackIDs.filter(MusicLinks.isCatalogID)
        guard !ids.isEmpty else { throw AppleMusicError.notInCatalog }
        let found = try await songs(ids: ids)
        try playbackRequests.check(request)
        let entries = trackIDs.enumerated().compactMap { offset, id in
            found[id].map { (offset, AppleMusicPlayback.Entry($0)) }
        }
        guard let first = entries.first else { throw AppleMusicError.notInCatalog }
        let start = entries.first(where: { $0.0 == index })?.1 ?? first.1
        try await playInApp(ApplicationMusicPlayer.Queue(entries.map(\.1), startingAt: start), request: request, shuffle: shuffle)
    }

    private func playLibraryIDs(_ ids: [String], from index: Int, shuffle: Bool?, allFromLibrary: Bool,
                                request: PlaybackRequests.Request) async throws {
        let selectedID = ids[index]
        let selected = try await libraryTrack(id: selectedID)
        try playbackRequests.check(request)
        var found = [selectedID: selected]
        var libraryIDs: Set<String> = [selectedID]
        var missing: [String] = []
        for id in Set(ids) where id != selectedID {
            if let track = cachedLibraryTrack(id: id) {
                found[id] = track
                libraryIDs.insert(id)
            } else if !allFromLibrary, let song = songs.value(for: id) {
                found[id] = .song(song)
            } else {
                missing.append(id)
            }
        }
        // Its original Track can be fetched from the library even after the search result was evicted.
        let missingLibraryIDs = allFromLibrary ? missing : missing.filter { !MusicLinks.isCatalogID($0) }
        let missingCatalogIDs = allFromLibrary ? [] : missing.filter(MusicLinks.isCatalogID)
        async let library = try? fetchSongs(missingLibraryIDs, library: true)
        async let catalog = try? songs(ids: missingCatalogIDs)
        let (loadedLibrary, loadedCatalog) = await (library, catalog)
        try playbackRequests.check(request)
        for (id, song) in loadedLibrary ?? [:] {
            libraryTrackResources.insert(.song(song), for: id)
            found[id] = .song(song)
            libraryIDs.insert(id)
        }
        for (id, song) in loadedCatalog ?? [:] { found[id] = .song(song) }
        let entries = ids.enumerated().compactMap { offset, id in
            found[id].map { (offset, AppleMusicPlayback.Entry($0)) }
        }
        guard let start = entries.first(where: { $0.0 == index })?.1 else { throw AppleMusicError.notInCatalog }
        try await playInApp(ApplicationMusicPlayer.Queue(entries.map(\.1), startingAt: start), request: request, shuffle: shuffle,
                            requiresSubscription: false, libraryTrackIDs: libraryIDs)
    }

    /// 並びをアプリの中のプレイヤーで鳴らす（メンバーシップが要る）
    func playInApp(_ queue: ApplicationMusicPlayer.Queue, shuffle: Bool?, requiresSubscription: Bool = true,
                   libraryTrackIDs: Set<String>? = nil,
                   sharedStart: (() -> (position: TimeInterval, isPlaying: Bool)?)? = nil) async throws {
        guard sharedStart == nil || sharedStart?() != nil else { return }
        try await playbackRequests.run { [self] request in
            _ = try await playInApp(queue, request: request, shuffle: shuffle, requiresSubscription: requiresSubscription,
                                   libraryTrackIDs: libraryTrackIDs, sharedStart: sharedStart)
        }
    }

    @discardableResult
    func playInApp(_ queue: ApplicationMusicPlayer.Queue, request: PlaybackRequests.Request,
                   shuffle: Bool?, requiresSubscription: Bool = true, libraryTrackIDs: Set<String>? = nil,
                   sharedStart: (() -> (position: TimeInterval, isPlaying: Bool)?)? = nil) async throws -> UInt64 {
        try playbackRequests.check(request)
        guard Self.isAuthorized else { throw AppleMusicError.notAuthorized }
        if requiresSubscription {
            await refreshSubscription()
            try playbackRequests.check(request)
            if subscription?.canPlayCatalogContent == false { throw AppleMusicError.notSubscribed }
        }
        guard sharedStart == nil || sharedStart?() != nil else { throw CancellationError() }
        await appPlayer.endPreview()
        try playbackRequests.check(request)
        guard sharedStart == nil || sharedStart?() != nil else { throw CancellationError() }
        if sharedStart != nil, appPlayer.state.playbackStatus == .playing { appPlayer.pause() }
        replacePlaybackQueue(queue, libraryTrackIDs: libraryTrackIDs)
        let session = appPlayer.queueSession
        if let shuffle { appPlayer.state.shuffleMode = shuffle ? .songs : .off }

        func isCurrent() -> Bool {
            playbackRequests.isCurrent(request) && !PhotoVideoPreview.isActive && session == appPlayer.queueSession
        }

        func beginPlayback() async throws {
            guard isCurrent() else { throw CancellationError() }
            if let sharedStart {
                // 準備中に新しい再生状態が届くので、鳴らす直前に位置と一時停止を合わせる。
                guard let desired = sharedStart() else { return }
                if !desired.isPlaying, appPlayer.state.playbackStatus == .playing { appPlayer.pause() }
                appPlayer.playbackTime = desired.position
                if !desired.isPlaying { return }
            }
            try await appPlayer.play()
        }

        do {
            try await appPlayer.prepareToPlay()
            try await beginPlayback()
        } catch where AppleMusicError.isCancellation(error) {
            // あとから別の曲を頼んだので取り消された。あとの方が鳴るので知らせない
            guard isCurrent(), sharedStart == nil || sharedStart?() != nil else { throw CancellationError() }
            // 準備が取り消されただけ（起動の直後などに起きる）。もう一度だけ鳴らしてみる
            try? await Task.sleep(for: .milliseconds(300))
            guard isCurrent() else { throw CancellationError() }
            if appPlayer.state.playbackStatus == .playing { return session }
            do {
                if sharedStart != nil {
                    guard sharedStart?() != nil else { throw CancellationError() }
                    try await appPlayer.prepareToPlay()
                }
                try await beginPlayback()
            } catch where AppleMusicError.isCancellation(error) {
                guard isCurrent() else { throw CancellationError() }
                if appPlayer.state.playbackStatus == .playing { return session }
                throw error
            }
        }
        guard isCurrent() else { throw CancellationError() }
        return session
    }

    /// キューを作った時点で、実際に聴いたときに Apple Music の視聴履歴へ反映できるようにする。
    func replacePlaybackQueue(_ queue: ApplicationMusicPlayer.Queue, libraryTrackIDs: Set<String>? = nil) {
        appPlayer.replaceQueue(queue, libraryTrackIDs: libraryTrackIDs ?? [])
        PlayNextOrder.ids = []
    }

    /// 読んだ曲を覚えておく（あとで再生するとき読み直さない）
    func rememberSong(_ song: Song) {
        let id = song.id.rawValue
        if MusicLinks.isCatalogID(id) { songs.insert(song, for: id) }
        else { libraryTrackResources.insert(.song(song), for: id) }
    }

    func cachedSong(id: String) -> Song? {
        if let song = songs.peek(id) { return song }
        if case .song(let song)? = libraryTrackResources.peek(id) { return song }
        return nil
    }

    /// アルバムをその曲から再生する（続きもアルバムの順）
    func play(album: MusicAlbum, fromTrack trackID: String, shuffle: Bool?) async throws {
        try await playbackRequests.run { [self] request in
            try await playAlbum(album, fromTrack: trackID, shuffle: shuffle, request: request)
        }
    }

    private func playAlbum(_ album: MusicAlbum, fromTrack trackID: String, shuffle: Bool?,
                           request: PlaybackRequests.Request) async throws {
        if let tracks = album.playbackTracks {
            let playable = tracks.filter { $0.playParameters != nil }
            guard !playable.isEmpty else { throw AppleMusicError.notInCatalog }
            let start = shuffle == true ? playable.randomElement() : playable.first { $0.id.rawValue == trackID }
            try await playInApp(ApplicationMusicPlayer.Queue(for: playable, startingAt: start ?? playable.first),
                                request: request,
                                shuffle: shuffle, requiresSubscription: !album.isFromLibrary,
                                libraryTrackIDs: album.isFromLibrary ? Set(playable.map(\.id.rawValue)) : nil)
            return
        }
        let ids = album.tracks.map(\.id)
        let start = shuffle == true ? Int.random(in: 0..<max(ids.count, 1)) : (ids.firstIndex(of: trackID) ?? 0)
        try await playTracks(ids, from: start, shuffle: shuffle, inLibrary: album.isFromLibrary, request: request)
    }

    func playRecommendation(id: String) async throws -> UInt64 {
        try await playbackRequests.run { [self] request in
            let seed = try await song(id: id)
            try playbackRequests.check(request)
            return try await playInApp(ApplicationMusicPlayer.Queue(for: [seed]), request: request, shuffle: false)
        }
    }

    func playableLibraryAlbumTracks(id: String) async throws -> [Track] {
        let tracks: [Track]
        if id.hasPrefix("track:") {
            guard Self.isAuthorized else { throw AppleMusicError.notAuthorized }
            tracks = [try await libraryTrack(id: String(id.dropFirst("track:".count)))]
        } else {
            tracks = try await album(id: id, inLibrary: true).playbackTracks ?? []
        }
        return tracks.filter { $0.playParameters != nil }
    }

    /// まとめて曲を読む（一度読んだ曲は覚えておく）
    func songs(ids: [String]) async throws -> [String: Song] {
        var found: [String: Song] = [:]
        var missing: [String] = []
        var seen = Set<String>()
        for id in ids where seen.insert(id).inserted {
            if let song = songs.value(for: id) { found[id] = song }
            else { missing.append(id) }
        }
        let loaded = try await fetchSongs(missing, library: false)
        try Task.checkCancellation()
        for (id, song) in loaded {
            songs.insert(song, for: id)
            found[id] = song
        }
        return found
    }

    /// 保存した ID から MusicKit の再生可能な項目を取り直す。
    func resolveResumeSongs(checkpoint: PlaybackResumeCheckpoint, isCurrent: () -> Bool) async throws -> [String: Song] {
        let resolved: [String: Song]
        do {
            resolved = try await PlaybackResumeSongLoader.load(checkpoint: checkpoint, isCatalogID: MusicLinks.isCatalogID,
                                                               isCurrent: isCurrent) { batch in
                try await Self.fetchSongBatch(batch.ids[...], library: batch.isLibrary, playableOnly: true)
            }
        } catch PlaybackResumeSongLoader.LoadError.missingCurrentTrack {
            throw AppleMusicError.notInCatalog
        }
        try Task.checkCancellation()
        guard isCurrent() else { throw CancellationError() }
        let libraryTrackIDs = checkpoint.libraryTrackIDs
        for (id, song) in resolved {
            if libraryTrackIDs.contains(id) || !MusicLinks.isCatalogID(id) {
                libraryTrackResources.insert(.song(song), for: id)
            } else {
                songs.insert(song, for: id)
            }
        }
        return resolved
    }

    private func fetchSongs(_ ids: [String], library: Bool) async throws -> [String: Song] {
        var found: [String: Song] = [:]
        for start in stride(from: 0, to: ids.count, by: 50) {
            try Task.checkCancellation()
            let batch = try await Self.fetchSongBatch(ids[start..<min(start + 50, ids.count)], library: library)
            found.merge(batch) { _, new in new }
        }
        return found
    }

    private nonisolated static func fetchSongBatch(_ ids: ArraySlice<String>, library: Bool,
                                                   playableOnly: Bool = false) async throws -> [String: Song] {
        try Task.checkCancellation()
        let batch = ids.map { MusicItemID($0) }
        var items: MusicItemCollection<Song>
        if library {
            var request = MusicLibraryRequest<Song>()
            request.filter(matching: \.id, memberOf: batch)
            request.limit = batch.count
            items = try await request.response().items
        } else {
            var request = MusicCatalogResourceRequest<Song>(matching: \.id, memberOf: batch)
            request.limit = batch.count
            items = try await request.response().items
        }
        var found: [String: Song] = [:]
        var missing = Set(ids)
        while true {
            try Task.checkCancellation()
            for song in items where !playableOnly || song.playParameters != nil {
                let id = song.id.rawValue
                if missing.remove(id) != nil { found[id] = song }
            }
            guard !missing.isEmpty, items.hasNextBatch,
                  let next = try await items.nextBatch(limit: batch.count) else { break }
            items = next
        }
        return found
    }

    /// 曲順と項目IDを揃え、表示用の変換は必要な行に任せる。
    func queueRows() -> PlaybackQueueRows {
        appPlayer.synchronizeQueue()
        return PlaybackQueueRows(entries: appPlayer.followingEntries())
    }

    /// 全画面のジャケット用の先読みは、表示している行の画像補完と共有する。
    func upcomingArtwork(limit: Int) async -> [URL] {
        let upcoming = upNextNow(limit: limit)
        return await withTaskGroup(of: (Int, URL?).self) { group in
            for (index, track) in upcoming.enumerated() {
                group.addTask { (index, await self.queueArtwork(for: track)) }
            }
            var urls = [URL?](repeating: nil, count: upcoming.count)
            for await (index, url) in group { urls[index] = url }
            return urls.compactMap { $0 }
        }
    }

    func queueArtwork(for track: TrackInfo) async -> URL? {
        if let url = track.artworkURL, Self.isWebURL(url) { return url }
        if let url = tracks.value(for: track.id)?.artworkURL, Self.isWebURL(url) { return url }
        if let retry = missingQueueArtwork.value(for: track.id), retry > .now { return nil }
        return await queueArtworkRequests.artwork(for: track)
    }

    private func resolveQueueArtwork(_ requested: [TrackInfo]) async -> [String: URL] {
        guard !Task.isCancelled else { return [:] }
        let catalogIDs = requested.filter { MusicLinks.isCatalogID($0.id) }.map(\.id)
        let found = catalogIDs.isEmpty ? [:]
            : ((try? await withTimeout(seconds: 4, { try await self.songs(ids: catalogIDs) })) ?? nil) ?? [:]
        guard !Task.isCancelled else { return [:] }
        var urls: [String: URL] = [:]
        var libraryTracks: [TrackInfo] = []
        for track in requested {
            if let url = found[track.id]?.artwork?.url(width: 600, height: 600), Self.isWebURL(url) {
                urls[track.id] = url
            } else if !MusicLinks.isCatalogID(track.id) || appPlayer.isLibraryTrack(id: track.id) {
                libraryTracks.append(track)
            }
        }
        await withTaskGroup(of: (String, URL?).self) { group in
            for track in libraryTracks {
                group.addTask { [self] in
                    let match = (try? await withTimeout(seconds: 2, {
                        try await self.catalogMatch(title: track.title, artist: track.artist)
                    })) ?? nil
                    return (track.id, match?.artwork?.url(width: 600, height: 600))
                }
            }
            for await (id, url) in group {
                if let url, Self.isWebURL(url) { urls[id] = url }
            }
        }
        // 画面を離れて取り消した取得を、ジャケットなしとしてキャッシュしない。
        guard !Task.isCancelled else { return [:] }
        for var track in requested {
            if let url = urls[track.id] {
                track.artworkURL = url
                tracks.insert(track, for: track.id)
            } else {
                missingQueueArtwork.insert(.now + .seconds(30), for: track.id)
            }
        }
        return urls
    }

    /// SwiftUIの表示を作る途中では、MusicKitへの問い合わせやキュー全体の読み直しをしない。
    func cachedTrackPreview() -> TrackInfo? {
        guard let song = appPlayer.queue.currentEntry?.soundWalkSong else { return nil }
        if let known = tracks.peek(song.id.rawValue) { return known }
        var track = Self.trackInfo(song)
        if !Self.isWebURL(track.artworkURL) { track.artworkURL = nil }
        return track
    }

    /// 直近の曲だけを問い合わせずに返す（歌詞の先読みにも使う）。
    func upNextNow(limit: Int) -> [TrackInfo] {
        appPlayer.synchronizeQueue()
        return appPlayer.followingEntries().lazy.compactMap(\.soundWalkSong).prefix(limit).map { queueTrackPreview($0) }
    }

    func queueTrackPreview(_ song: Song, includeSourceURL: Bool = true) -> TrackInfo {
        var track = tracks.peek(song.id.rawValue) ?? Self.trackInfo(song, includeArtwork: includeSourceURL)
        if !Self.isWebURL(track.artworkURL) { track.artworkURL = nil }
        return track
    }

    /// 把握できる並びの指定曲へ移る。外部で変更された未知の並びを推測でスキップしない。
    func playQueueItem(entryID: String, trackID: String) async throws {
        try Task.checkCancellation()
        let request = playbackRequests.begin()
        await appPlayer.endPreview()
        try playbackRequests.check(request)
        guard appPlayer.queue.isReadable else { throw AppleMusicError.unsupported }
        guard let target = appPlayer.followingEntries().first(where: { entry in
            entry.id == entryID && entry.soundWalkSong?.id.rawValue == trackID
        })
        else { throw AppleMusicError.unsupported }
        appPlayer.select(target)
        if appPlayer.state.playbackStatus != .playing {
            try await appPlayer.play(isCurrent: { self.playbackRequests.isCurrent(request) })
        }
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
        let player = AppleMusicPlayback.shared
        if player.state.playbackStatus == .playing {
            player.pause()
            isPlaying = false
        } else {
            Task {
            guard !PhotoVideoPreview.isActive else { return }
            try? await player.play()
        }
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
    private static var activation: Task<Void, Error>?
    private static let audioSessionQueue = DispatchQueue(label: "soundwalk.audio-session", qos: .userInitiated)

    private enum ConfigurationRequest { case ifNeeded, forced }
    private static var pendingConfiguration: ConfigurationRequest?
    private static var configuration: Task<Void, Never>?

    private struct ActivationFailed: LocalizedError {
        let errorDescription: String? = "音声を有効にできませんでした。"
    }

    /// 起動したときに呼ぶ
    static func start() {
        guard observers.isEmpty else { return }
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification,
                                            object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                AppEventLog.record("audio", "reset")
                requestConfiguration(.forced)
                Task {
                    await waitForConfiguration()
                    await resumeIfStopped()
                }
            }
        })
        observeInterruptions(center)
        // 低電力モードに切り替わったとき（裏にいても届く）。設定がそのままか確かめる
        observers.append(center.addObserver(forName: .NSProcessInfoPowerStateDidChange,
                                            object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                AppEventLog.record("lowPower", ProcessInfo.processInfo.isLowPowerModeEnabled ? "on" : "off")
                requestConfiguration()
            }
        })
        requestConfiguration()
    }

    private static func observeInterruptions(_ center: NotificationCenter) {
        if #available(iOS 27.0, *) {
            observers.append(center.addObserver(forName: AVAudioSession.didBecomeInactiveNotification,
                                                object: nil, queue: .main) { note in
                guard let context = note.userInfo?[AVAudioSession.deactivationContextKey] as? AVAudioSession.DeactivationContext,
                      context.source == .system, context.interruptionContext != nil else { return }
                MainActor.assumeIsolated { interruptionBegan() }
            })
            observers.append(center.addObserver(forName: AVAudioSession.resumptionRecommendationNotification,
                                                object: nil, queue: .main) { note in
                guard let context = note.userInfo?[AVAudioSession.resumptionContextKey] as? AVAudioSession.ResumptionContext else { return }
                MainActor.assumeIsolated { interruptionEnded(mayResume: context.recommendation == .shouldResume) }
            })
        } else {
            observers.append(center.addObserver(forName: AVAudioSession.interruptionNotification,
                                                object: nil, queue: .main) { note in
                let type = (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt)
                    .flatMap(AVAudioSession.InterruptionType.init(rawValue:))
                let options = AVAudioSession.InterruptionOptions(rawValue: note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0)
                MainActor.assumeIsolated {
                    if type == .began { interruptionBegan() }
                    else if type == .ended { interruptionEnded(mayResume: options.contains(.shouldResume)) }
                }
            })
        }
    }

    private static func interruptionBegan() {
        AppleMusicPlayback.shared.noteSleepInterruption(.blocksResume)
        AppEventLog.record("audio", "interrupted")
    }

    private static func interruptionEnded(mayResume: Bool) {
        AppleMusicPlayback.shared.noteSleepInterruption(mayResume ? .permitsResume : .blocksResume)
        AppEventLog.record("audio", "interruptionEnded")
        requestConfiguration()
        Task {
            await waitForConfiguration()
            LyricsOutputTiming.shared.invalidate()
        }
    }

    private static func requestConfiguration(_ request: ConfigurationRequest = .ifNeeded) {
        // 通知が重なっても設定を並行させず、リセット後の強制設定を優先する。
        if pendingConfiguration != .forced { pendingConfiguration = request }
        guard configuration == nil else { return }
        configuration = Task {
            while let request = pendingConfiguration {
                pendingConfiguration = nil
                await withCheckedContinuation { continuation in
                    audioSessionQueue.async {
                        applyConfiguration(force: request == .forced)
                        continuation.resume()
                    }
                }
            }
            configuration = nil
        }
    }

    static func waitForConfiguration() async {
        while let configuration { await configuration.value }
    }

    /// 復帰・試聴では現在の設定を確認してから再生を始める。
    static func configure() async {
        if configuration == nil { requestConfiguration() }
        await waitForConfiguration()
    }

    private nonisolated static func applyConfiguration(force: Bool) {
        let session = AVAudioSession.sharedInstance()
        guard force || session.category != .playback || !session.categoryOptions.contains(.mixWithOthers) else { return }
        try? session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
    }

    /// 音量の監視と試聴が同時に始まるときは、同じセッションの有効化を待つ。
    static func activate() async throws {
        try Task.checkCancellation()
        let task: Task<Void, Error>
        if let activation {
            task = activation
        } else {
            task = Task {
                defer { activation = nil }
                await configure()
                if #available(iOS 27.0, *) {
                    guard try await AVAudioSession.sharedInstance().activate(options: []) else {
                        throw ActivationFailed()
                    }
                } else {
                    try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                        audioSessionQueue.async {
                            do {
                                try AVAudioSession.sharedInstance().setActive(true)
                                continuation.resume()
                            } catch {
                                continuation.resume(throwing: error)
                            }
                        }
                    }
                }
                LyricsOutputTiming.shared.invalidate()
            }
            activation = task
        }
        try await task.value
        try Task.checkCancellation()
    }

    /// 音の仕組みがやり直されると、アプリの中のプレイヤーが止まることがある。鳴らしかけていた曲を続ける
    private static func resumeIfStopped() async {
        let player = AppleMusicPlayback.shared
        guard AppleMusicCatalog.isAuthorized, !PhotoVideoPreview.isActive, player.queue.currentEntry != nil, player.state.playbackStatus == .interrupted else { return }
        try? await player.play()
    }
}

/// seconds 以内に終わらなければ nil にする
@MainActor
private func withTimeout<T: Sendable>(seconds: Double, _ work: @escaping @MainActor () async throws -> T) async throws -> T? {
    do { return try await MusicRequestDeadline.run(after: .seconds(seconds), work) }
    catch is MusicRequestDeadline.Expired { return nil }
}
