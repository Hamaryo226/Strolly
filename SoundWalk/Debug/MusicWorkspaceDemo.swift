#if DEBUG
import CoreLocation
import SoundWalkCore
import SwiftUI

/// 実アカウント・位置記録に触れず、統合された音楽画面を確認する見本。
enum MusicWorkspaceDemo {
    static var isEnabled: Bool { ProcessInfo.processInfo.arguments.contains("--music-workspace-demo") }
    static var startsOnHome: Bool { ProcessInfo.processInfo.arguments.contains("--music-workspace-start-on-home") }
    @MainActor static var emptyPlayer: Bool {
        ProcessInfo.processInfo.arguments.contains("--music-workspace-empty") && !DemoPlayer.shared.hasSelectedTrack
    }
    static var failRequests: Bool { ProcessInfo.processInfo.arguments.contains("--music-workspace-error") }

    @MainActor
    static func openRecordedSongIfRequested() async {
        guard isEnabled, ProcessInfo.processInfo.arguments.contains("--open-recorded-song-intent") else { return }
        let day = Calendar.current.date(byAdding: .day, value: -1, to: .now) ?? .now
        let track = TrackInfo(id: "recorded-song-intent", title: "記録した曲", artist: "Demo", durationMs: 20_000)
        let play = TrackPlayRecord(playID: UUID(), track: track, observedAt: day)
        var intent = OpenPlayedSongIntent()
        intent.target = PlayedSongEntity(play: play, place: nil)
        _ = try? await intent.perform()
    }

    static var searchDebounce: Duration? {
        guard ProcessInfo.processInfo.arguments.contains("--music-search-debounce-ms") else { return nil }
        return delay(for: "--music-search-debounce-ms")
    }

    static var cachesHome: Bool { ProcessInfo.processInfo.arguments.contains("--music-workspace-cache-demo") }
    static var profilesGenreCache: Bool {
        isEnabled && ProcessInfo.processInfo.arguments.contains("--music-genre-cache-demo")
    }
    private static var failsStaleGenreRefresh: Bool {
        ProcessInfo.processInfo.arguments.contains("--music-genre-stale-cache-demo")
    }
    @MainActor private static var genreLoads: [String: Int] = [:]

    @MainActor
    static func genreSnapshotDate(id: String) -> Date {
        if failsStaleGenreRefresh, genreLoads[id] == 1 {
            return .now.addingTimeInterval(-MusicPageCache.freshFor - 60)
        }
        return .now
    }

    @MainActor
    static func loadGenreSections(id: String) async throws -> [MusicHomeSection] {
        let iteration = genreLoads[id, default: 0] + 1
        genreLoads[id] = iteration
        AppEventLog.record("genreCacheFixtureLoaded", "\(id):\(iteration)")
        try await Task.sleep(for: .milliseconds(240))
        if failsStaleGenreRefresh, iteration == 2 {
            AppEventLog.record("genreCacheFixtureOffline", id)
            throw URLError(.notConnectedToInternet)
        }
        return [MusicHomeSection(id: "demo-genre-\(id)", title: "ジャンルの取得 \(iteration) 回目", items: songs)]
    }
    static var showsCityCharts: Bool {
        isEnabled && ProcessInfo.processInfo.arguments.contains("--music-city-charts-demo")
    }
    @MainActor private(set) static var savedCityChartLocations: [String: CLLocation] = [:]
    @MainActor private static var cityChartAttempts: [String: Int] = [:]
    static var cityChartOrigin: CLLocation { CLLocation(latitude: 35.44, longitude: 139.64) }

    @MainActor
    static func geocodeCityChart(_ name: String) async throws -> CLLocation? {
        let attempt = cityChartAttempts[name, default: 0] + 1
        cityChartAttempts[name] = attempt
        AppEventLog.record("cityChartFixtureGeocodeStarted", "\(name):\(attempt)")
        do {
            try await Task.sleep(for: name == "大阪" && attempt == 1 ? .seconds(5) : .milliseconds(1100))
        } catch {
            AppEventLog.record("cityChartFixtureGeocodeCancelled", "\(name):\(attempt)")
            throw error
        }
        let found: CLLocation? = switch name {
        case "大阪": CLLocation(latitude: 34.69, longitude: 135.50)
        case "東京": CLLocation(latitude: 35.68, longitude: 139.69)
        case "横浜": cityChartOrigin
        default: nil
        }
        savedCityChartLocations[name] = found
        AppEventLog.record("cityChartFixtureGeocodeFinished", "\(name):\(attempt)")
        return found
    }

    private static var cityChartFixture: MusicHomeSection {
        let cities = [("osaka", "トップ25：大阪"), ("tokyo", "トップ25: 東京"),
                      ("yokohama", "トップ25：横浜"), ("yokohama-second", "Top 25: 横浜")]
        let items = cities.map { id, title in
            MusicShelfItem(id: "pl.workspace-city-\(id)", kind: .playlist, title: title, subtitle: "街のチャート", artwork: nil)
        }
        return MusicHomeSection(id: MusicHomeSection.cityChartsID, title: "街のチャート", items: items)
    }
    static var artistMotionFixtureURL: URL? {
        guard isEnabled, ProcessInfo.processInfo.arguments.contains("--artist-motion-video-fixture") else { return nil }
        return URL.documentsDirectory.appendingPathComponent("artist-motion-fixture.mp4")
    }

    @MainActor private static var artistHeroAttempts = 0

    @MainActor
    static func artistHeroArtwork(id: String) async -> ArtistMotionArtworkClient.Artwork? {
        guard isEnabled else { return nil }
        let video = artistMotionFixtureURL
        let delays = ProcessInfo.processInfo.arguments.contains("--music-artist-hero-load-demo")
        guard video != nil || delays, id == libraryArtist.id else { return nil }
        if delays {
            artistHeroAttempts += 1
            let attempt = "\(id):\(artistHeroAttempts)"
            AppEventLog.record("artistHeroFixtureStarted", attempt)
            do {
                try await Task.sleep(for: artistHeroAttempts == 1 ? .seconds(45) : .milliseconds(200))
            } catch {
                AppEventLog.record("artistHeroFixtureCancelled", attempt)
                return nil
            }
            AppEventLog.record("artistHeroFixtureFinished", attempt)
        }
        return .init(name: nil, imageURL: nil, videoURL: video, logo: nil)
    }

    private static var showsLibrarySync: Bool { ProcessInfo.processInfo.arguments.contains("--music-library-sync-demo") }
    private static var removesLastLibraryShelf: Bool {
        ProcessInfo.processInfo.arguments.contains("--music-library-empty-refresh-demo")
    }
    private static var stallsLibraryShelf: Bool {
        ProcessInfo.processInfo.arguments.contains("--music-library-stalled-shelf-demo")
    }
    private static var stallsAllLibraryShelves: Bool {
        ProcessInfo.processInfo.arguments.contains("--music-library-stalled-all-demo")
    }
    private static var cancelsLibraryShelves: Bool {
        ProcessInfo.processInfo.arguments.contains("--music-library-service-cancellation-demo")
    }
    static var usesLibraryShelfRequests: Bool {
        isEnabled && (removesLastLibraryShelf || stallsLibraryShelf || stallsAllLibraryShelves || cancelsLibraryShelves
            || ProcessInfo.processInfo.arguments.contains("--music-library-partial-failure-demo"))
    }
    private static var profilesBrowse: Bool { ProcessInfo.processInfo.arguments.contains("--profile-music-browse") }
    @MainActor static var libraryShelfDeadline: Duration {
        if stallsLibraryShelf && !profilesBrowse { return .seconds(2) }
        if stallsAllLibraryShelves { return .seconds(8) }
        return MusicLibrarySync.requestDeadline
    }
    @MainActor private static var libraryShelfRequests: [MusicLibraryShelf: Int] = [:]
    @MainActor private static var browseRequests: [WorkspaceBrowse: Int] = [:]
    private static var showsArtistShelves: Bool { ProcessInfo.processInfo.arguments.contains("--music-artist-shelves-demo") }
    private static var showsArtistPagination: Bool { ProcessInfo.processInfo.arguments.contains("--music-artist-pagination-demo") }
    @MainActor private static var failedArtistPageOnce = false
    static var loadsPlaylistArtistShelf: Bool { ProcessInfo.processInfo.arguments.contains("--music-playlist-artist-shelf-demo") }
    static var loadsVisibleRatings: Bool {
        isEnabled && ProcessInfo.processInfo.arguments.contains("--music-visible-ratings-demo")
    }
    @MainActor private static var playlistArtistShelfVersions: [String: UUID] = [:]
    private static var showsHistory: Bool { ProcessInfo.processInfo.arguments.contains("--music-recent-history-demo") }
    static var localHistory: [MusicShelfItem] {
        guard showsHistory else { return [] }
        let track = tracks[2]
        let first = tracks[0]
        return [MusicRecentShelf.albumFromTrack(id: track.id, title: track.album ?? track.title, artist: track.artist,
                                                  artworkURL: track.artworkURL, inLibrary: true),
                MusicRecentShelf.albumFromTrack(id: first.id, title: first.album ?? first.title, artist: first.artist,
                                                  artworkURL: first.artworkURL, inLibrary: false),
                MusicRecentShelf.albumFromTrack(id: "another-song-from-gene", title: "GENE", artist: first.artist, inLibrary: false)]
    }

    static func loadHome(onAvailable: ([MusicHomeSection], Bool) -> Void) async throws -> [MusicHomeSection] {
        if ProcessInfo.processInfo.arguments.contains("--music-home-preview-delay-ms") {
            try await Task.sleep(for: delay(for: "--music-home-preview-delay-ms"))
            if !failRequests { onAvailable(MusicHomeSection.addingApplePlaylists(to: [], catalogItems: editorialPlaylists), false) }
        }
        try await Task.sleep(for: delay(for: "--music-home-delay-ms"))
        if failRequests { throw AppleMusicError.unsupported }
        return MusicHomeSection.addingApplePlaylists(to: sections(mode: .personal), catalogItems: editorialPlaylists)
    }

    @MainActor
    static func loadBrowse(_ mode: WorkspaceBrowse, onPreview: ([MusicHomeSection]) -> Void = { _ in }) async throws -> [MusicHomeSection] {
        let attempt: Int?
        let trace: String?
        if profilesBrowse {
            let next = browseRequests[mode, default: 0] + 1
            browseRequests[mode] = next
            attempt = next
            trace = "\(mode.rawValue):\(next)"
            AppEventLog.record("browseFixtureStarted", trace)
        } else {
            attempt = nil
            trace = nil
        }
        defer {
            if let trace { AppEventLog.record(Task.isCancelled ? "browseFixtureCancelled" : "browseFixtureFinished", trace) }
        }
        let revision = showsLibrarySync && mode == .library ? MusicLibrarySync.shared.revision : 0
        if mode == .library, ProcessInfo.processInfo.arguments.contains("--music-library-preview-delay-ms"), !failRequests {
            try await Task.sleep(for: delay(for: "--music-library-preview-delay-ms"))
            onPreview(Array(sections(mode: mode, libraryRevision: revision).prefix(1)))
        }
        if mode == .newMusic, ProcessInfo.processInfo.arguments.contains("--music-browse-preview-demo"), !failRequests {
            let first = sections(mode: mode)
            onPreview(first)
            try await Task.sleep(for: delay(for: "--music-browse-delay-ms"))
            let suffix = attempt.map { "-\($0)" } ?? ""
            return first + [MusicHomeSection(id: "demo-new-extra\(suffix)", title: "最新リリース", items: albums)]
        }
        try await Task.sleep(for: delay(for: "--music-browse-delay-ms"))
        if failRequests { throw AppleMusicError.unsupported }
        return sections(mode: mode, libraryRevision: revision)
    }

    @MainActor
    static func loadLibraryShelf(_ shelf: MusicLibraryShelf) async throws -> [MusicShelfItem] {
        libraryShelfRequests[shelf, default: 0] += 1
        let attempt = libraryShelfRequests[shelf, default: 0]
        AppEventLog.record("libraryShelfFixture", "\(shelf.rawValue) attempt=\(attempt)")
        if cancelsLibraryShelves && attempt == 1 { throw CancellationError() }
        if removesLastLibraryShelf {
            if shelf == .recent, attempt == 1 { return [libraryAlbum] }
            if shelf == .artists, attempt > 1 {
                try await Task.sleep(for: .seconds(9))
                return [libraryArtist]
            }
            return []
        }
        if stallsAllLibraryShelves || stallsLibraryShelf {
            if attempt == 1 && (stallsAllLibraryShelves || shelf == .artists) {
                // MusicKit の応答がキャンセル後まで遅れる場合を再現する。
                await withCheckedContinuation { continuation in
                    Task {
                        try? await Task.sleep(for: .seconds(12))
                        continuation.resume()
                    }
                }
                return []
            }
            // 部分更新で取得済みの棚を重複して読んだら表示結果に現れるようにする。
            if stallsLibraryShelf && shelf != .artists && attempt > 1 { return [] }
        }
        if !stallsLibraryShelf && shelf == .artists && attempt == 1 { throw URLError(.notConnectedToInternet) }
        return switch shelf {
        case .recent: [libraryAlbum]
        case .playlists: [libraryPlaylist]
        case .artists: [libraryArtist]
        case .songs: []
        }
    }

    static func waitForAlbumResponse() async throws {
        if ProcessInfo.processInfo.arguments.contains("--music-album-delay-ms") {
            try await Task.sleep(for: delay(for: "--music-album-delay-ms"))
        }
    }

    private static func delay(for option: String) -> Duration {
        let arguments = ProcessInfo.processInfo.arguments
        if let index = arguments.firstIndex(of: option),
           index + 1 < arguments.count, let milliseconds = Int(arguments[index + 1]) {
            return .milliseconds(max(0, milliseconds))
        }
        return .milliseconds(150)
    }

    private static var folder: URL { FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("ShareEditorDemo") }
    private static var usesNumericLibraryIDs: Bool { ProcessInfo.processInfo.arguments.contains("--library-numeric-id-demo") }
    static var tracks: [TrackInfo] {
        let local = folder.appendingPathComponent("artwork.jpg")
        let artwork = FileManager.default.fileExists(atPath: local.path) ? local : ShareCardDemo.song.artworkURL
        if MusicRecommendationsDemo.isEnabled { return MusicRecommendationsDemo.tracks(artworkURL: artwork) }
        return [TrackInfo(id: "1752992582", title: "LAZY", artist: "a子", album: "GENE", durationMs: 180_000, artworkURL: artwork),
                TrackInfo(id: usesNumericLibraryIDs ? "820000002" : "workspace-night", title: "静かな帰り道", artist: "表示確認用のアーティスト", album: "Walk Notes", durationMs: 240_000, artworkURL: folder.appendingPathComponent("photo.jpg")),
                TrackInfo(id: "workspace-day", title: "朝の余白", artist: "表示確認用のアーティスト", album: "Morning", durationMs: 210_000, artworkURL: artwork)]
    }
    private static var songs: [MusicShelfItem] {
        tracks.map { MusicShelfItem(id: $0.id, kind: .song, title: $0.title, subtitle: $0.artist, artwork: nil,
                                   wideArtworkURL: $0.artworkURL, albumTitle: $0.album) }
    }
    private static var albums: [MusicShelfItem] {
        [MusicShelfItem(id: "1752992641", kind: .album, title: "GENE", subtitle: "a子", artwork: nil, wideArtworkURL: tracks[0].artworkURL),
         MusicShelfItem(id: "1752992642", kind: .playlist, title: "散歩の続き", subtitle: "表示確認用のプレイリスト", artwork: nil, wideArtworkURL: tracks[1].artworkURL)]
    }
    private static var libraryAlbum: MusicShelfItem {
        MusicShelfItem(id: usesNumericLibraryIDs ? "820000001" : "l.workspace-walk-notes", kind: .album, title: "Walk Notes",
                       subtitle: "表示確認用のアーティスト", artwork: nil, wideArtworkURL: tracks.first?.artworkURL, isFromLibrary: true)
    }
    private static var librarySongs: [MusicShelfItem] {
        songs.map {
            var item = $0
            item.isFromLibrary = true
            return item
        }
    }
    private static var libraryPlaylist: MusicShelfItem {
        MusicShelfItem(id: "p.workspace-walk", kind: .playlist, title: "ライブラリのプレイリスト",
                       subtitle: nil, artwork: nil, wideArtworkURL: tracks.first?.artworkURL)
    }
    private static var libraryArtist: MusicShelfItem {
        MusicShelfItem(id: "r.workspace-artist", kind: .artist, title: "表示確認用のアーティスト",
                       subtitle: nil, artwork: nil, wideArtworkURL: tracks.first?.artworkURL)
    }

    static func album(forTrack trackID: String, inLibrary: Bool) -> MusicAlbum? {
        guard isEnabled, let track = tracks.first(where: { $0.id == trackID }) else { return nil }
        if track.album == libraryAlbum.title { return album(id: libraryAlbum.id, inLibrary: inLibrary) }
        if track.album == albums[0].title { return album(id: albums[0].id, inLibrary: inLibrary) }
        return makeAlbum(id: "track:\(track.id)", title: track.album ?? track.title, tracks: [track])
    }

    static func album(id: String, inLibrary: Bool = false) -> MusicAlbum? {
        if isEnabled, showsArtistPagination, inLibrary, id.hasPrefix("l.workspace-artist-page-"),
           let number = Int(id.dropFirst("l.workspace-artist-page-".count)), (1...6).contains(number) {
            let release = pagedArtistRelease(number)
            return makeAlbum(id: id, title: release.name, tracks: [tracks[1]], inLibrary: true)
        }
        if isEnabled, showsArtistShelves, inLibrary, let release = artistShelfReleases.first(where: { $0.id == id }) {
            return makeAlbum(id: id, title: release.name, tracks: [tracks[1]], inLibrary: true, kind: release.kind)
        }
        guard isEnabled, let item = ([libraryAlbum] + albums).first(where: { $0.kind == .album && $0.id == id }) else { return nil }
        if item.isFromLibrary == true, usesNumericLibraryIDs, !inLibrary { return nil }
        let matching = tracks.filter { $0.album == item.title }
        return makeAlbum(id: id, title: item.title, tracks: matching, inLibrary: id == libraryAlbum.id)
    }

    private static func makeAlbum(id: String, title: String, tracks: [TrackInfo], inLibrary: Bool = false,
                                  kind: MusicAlbum.Kind = .album) -> MusicAlbum {
        let items = tracks.enumerated().map { index, track in
            MusicAlbum.Track(id: track.id, title: track.title, artist: track.artist,
                             durationMs: track.durationMs, number: index + 1, disc: 1)
        }
        return MusicAlbum(id: id, name: title, artist: tracks.first?.artist ?? "", kind: kind, releaseDate: nil,
                          artworkURL: tracks.first?.artworkURL, tracks: items, isFromLibrary: inLibrary)
    }
    private static var editorialPlaylists: [MusicShelfItem] {
        [
            MusicShelfItem(id: "pl.workspace-new", kind: .playlist, title: "New Music Daily", subtitle: "Apple Music",
                           artwork: nil, wideArtworkURL: tracks.first?.artworkURL),
            MusicShelfItem(id: "pl.workspace-pop", kind: .playlist, title: "J-Pop Now", subtitle: "Apple Music",
                           artwork: nil, wideArtworkURL: ShareCardDemo.song.artworkURL)
        ]
    }

    private static var syncedPlaylist: MusicShelfItem {
        MusicShelfItem(id: "p.workspace-synced", kind: .playlist, title: "同期したプレイリスト", subtitle: nil, artwork: nil,
                       wideArtworkURL: tracks.first?.artworkURL)
    }

    @MainActor
    static func playlistPage(id: String) -> MusicPlaylistPage? {
        guard isEnabled, let item = (editorialPlaylists + [libraryPlaylist, syncedPlaylist]).first(where: { $0.id == id }) else { return nil }
        let isLibrary = id.hasPrefix("p.")
        if showsLibrarySync && isLibrary {
            AppEventLog.record("demoLibraryPlaylistLoaded", "\(id):\(MusicLibrarySync.shared.revision)")
        }
        let movedTracks = showsLibrarySync && isLibrary && MusicLibrarySync.shared.revision >= 2
        let items = Array(songs.prefix(4))
        if loadsVisibleRatings {
            AppEventLog.record("demoRatingsPlaylistOpened", id)
            let track = tracks[0]
            let sample = (1...48).map { number in
                MusicShelfItem(id: String(810_000_000 + number), kind: .song, title: "表示確認曲 \(number)",
                               subtitle: track.artist, artwork: nil, wideArtworkURL: track.artworkURL)
            }
            return MusicPlaylistPage(id: id, name: item.title, curator: item.subtitle, artwork: nil,
                                     tracks: sample, durationMs: track.durationMs * sample.count, isFromLibrary: isLibrary)
        }
        if loadsPlaylistArtistShelf {
            AppEventLog.record("demoPlaylistOpened", id)
            var page = MusicPlaylistPage(id: id, name: item.title, curator: item.subtitle, artwork: nil,
                                         tracks: Array(repeating: items, count: 8).flatMap { $0 },
                                         durationMs: 8 * tracks.prefix(4).reduce(0) { $0 + $1.durationMs }, isFromLibrary: isLibrary)
            page.artistsVersion = playlistArtistShelfVersions[id, default: UUID()]
            playlistArtistShelfVersions[id] = page.artistsVersion
            return page
        }
        return MusicPlaylistPage(id: id, name: item.title, curator: item.subtitle, artwork: nil,
                                 tracks: movedTracks ? Array(items.reversed()) : items,
                                 durationMs: tracks.prefix(4).reduce(0) { $0 + $1.durationMs }, isFromLibrary: isLibrary)
    }

    @MainActor
    static func playlistArtists(for page: MusicPlaylistPage) async throws -> [MusicShelfItem] {
        guard loadsPlaylistArtistShelf else { return [] }
        AppEventLog.record("demoPlaylistArtistsRequested", page.id)
        try await Task.sleep(for: .milliseconds(350))
        return [libraryArtist]
    }

    @MainActor
    static func visibleRatings(ids: Set<String>) async throws -> Set<String> {
        AppEventLog.record("demoVisibleRatingsRequested", ids.sorted().joined(separator: ","))
        try await Task.sleep(for: .milliseconds(180))
        return ids.intersection(["810000001", "810000048"])
    }

    @MainActor
    static func syncedFavorites(ids: [String]) -> Set<String>? {
        guard isEnabled, showsLibrarySync else { return nil }
        return MusicLibrarySync.shared.revision == 3 ? Set(ids) : []
    }

    static func artistPage(id: String) -> ArtistPageContent? {
        guard isEnabled, id == libraryArtist.id else { return nil }
        let items = tracks.filter { $0.artist == libraryArtist.title }
        let topTracks = items.map { TopTrack(track: $0, year: nil) }
        let album = AlbumSummary(id: libraryAlbum.id, name: libraryAlbum.title, kind: .album,
                                 releaseDate: nil, artworkURL: libraryAlbum.wideArtworkURL, isFromLibrary: true)
        let releases = showsArtistShelves ? artistShelfReleases + [album] : [album]
        return ArtistPageContent(id: id, name: libraryArtist.title, imageURL: libraryArtist.wideArtworkURL,
                                 topTracks: topTracks, albums: releases,
                                 albumContinuation: showsArtistPagination ? artistContinuation(page: 1) : nil)
    }

    private static func artistContinuation(page: Int) -> ArtistAlbumContinuation {
        ArtistAlbumContinuation {
            try await Task.sleep(for: .milliseconds(250))
            if page == 2, !failedArtistPageOnce {
                failedArtistPageOnce = true
                throw AppleMusicError.unsupported
            }
            // ページ間で同じ作品が返っても、以前のカードを重ねない。
            let releases = page > 1 ? [pagedArtistRelease(page - 1), pagedArtistRelease(page)] : [pagedArtistRelease(page)]
            return ArtistAlbumBatch(albums: releases, continuation: page < 6 ? artistContinuation(page: page + 1) : nil)
        }
    }

    private static func pagedArtistRelease(_ page: Int) -> AlbumSummary {
        AlbumSummary(id: "l.workspace-artist-page-\(page)", name: "続きのアルバム \(page)", kind: .album,
                     releaseDate: "2025-01-0\(7 - page)", artworkURL: libraryAlbum.wideArtworkURL, isFromLibrary: true)
    }

    private static var artistShelfReleases: [AlbumSummary] {
        let shelves: [(name: String, kind: MusicAlbum.Kind, count: Int)] = [
            ("アルバム作品", .album, 5), ("シングル作品", .single, 5), ("ベスト盤", .compilation, 6)
        ]
        let artworkURL = libraryAlbum.wideArtworkURL
        return shelves.flatMap { shelf in
            (1...shelf.count).map { index in
                AlbumSummary(id: "l.workspace-\(shelf.kind.rawValue)-\(index)", name: "\(shelf.name) \(index)",
                             kind: shelf.kind, releaseDate: "2026-01-01", artworkURL: artworkURL, isFromLibrary: true)
            }
        }
    }

    static func sections(mode: WorkspaceBrowse, libraryRevision: UInt64 = 0) -> [MusicHomeSection] {
        if MusicRecommendationsDemo.isEnabled, mode == .personal {
            return MusicRecommendationsDemo.sections(artworkURL: tracks.first?.artworkURL)
        }
        if showsHistory, mode == .personal {
            return [MusicHomeSection(id: MusicRecentShelf.sectionID, title: "最近再生した項目", items: [albums[0], libraryAlbum]),
                    MusicHomeSection(id: "personal-recent-songs", title: "最近聴いた曲", items: [songs[0], songs[1]])]
        }
        let sections: [MusicHomeSection] = switch mode {
        case .personal:
            [MusicHomeSection(id: "demo-recent", title: "最近の一曲から", items: songs), MusicHomeSection(id: "demo-albums", title: "散歩の続きを聴く", items: albums)]
        case .library:
            [MusicHomeSection(id: "demo-library", title: "あなたの曲", items: librarySongs),
             MusicHomeSection(id: "demo-library-albums", title: "アルバムとプレイリスト",
                              items: (libraryRevision > 0 ? [syncedPlaylist] : []) + [libraryAlbum, libraryPlaylist] + albums),
             MusicHomeSection(id: "demo-library-artists", title: "アーティスト", items: [libraryArtist])]
        case .newMusic:
            [MusicHomeSection(id: "demo-new", title: "新しい出会い", items: Array(songs.reversed()))]
        case .radio:
            [MusicHomeSection(id: "demo-radio", title: "気分から選ぶ", items: albums)]
        }
        guard showsCityCharts, mode == .personal || mode == .newMusic else { return sections }
        let beforeCity = (1...3).map { index in
            MusicHomeSection(id: "demo-before-city-\(index)", title: "プレイリスト \(index)", items: editorialPlaylists)
        }
        return sections + beforeCity + [cityChartFixture]
    }
    static func search(_ term: String, scope: MusicSearchScope) async throws -> MusicSearchResults {
        let trace = ProcessInfo.processInfo.arguments.contains("--profile-music-search") ? "\(scope.rawValue):\(term)" : nil
        if let trace { await AppEventLog.record("musicSearchFixtureStarted", trace) }
        let revision = showsLibrarySync && scope == .library ? await MusicLibrarySync.shared.revision : 0
        do {
            try await Task.sleep(for: delay(for: "--music-search-delay-ms"))
        } catch {
            if let trace { await AppEventLog.record("musicSearchFixtureCancelled", trace) }
            throw error
        }
        if failRequests || ProcessInfo.processInfo.arguments.contains("--music-search-error") { throw AppleMusicError.unsupported }
        var items = scope == .library ? librarySongs + [libraryAlbum, libraryPlaylist, libraryArtist] : songs + albums
        if revision > 0 { items.append(syncedPlaylist) }
        let matches = items.filter {
            $0.title.localizedStandardContains(term) || $0.subtitle?.localizedStandardContains(term) == true
        }
        return MusicSearchResults(top: matches, songs: matches.filter { $0.kind == .song },
                                  artists: matches.filter { $0.kind == .artist }, albums: matches.filter { $0.kind == .album },
                                  playlists: matches.filter { $0.kind == .playlist })
    }

    static func searchSuggestions(_ term: String) async throws -> [MusicSearchSuggestions.Term] {
        let arguments = ProcessInfo.processInfo.arguments
        let profilesSearch = arguments.contains("--profile-music-search")
        if profilesSearch { await AppEventLog.record("musicSuggestionsFixtureStarted", term) }
        if arguments.contains("--music-search-suggestion-delay-ms") {
            do {
                try await Task.sleep(for: delay(for: "--music-search-suggestion-delay-ms"))
            } catch {
                if profilesSearch { await AppEventLog.record("musicSuggestionsFixtureCancelled", term) }
                throw error
            }
        }
        return (songs + albums).map(\.title).filter { $0.localizedStandardContains(term) }
            .map { .init(displayTerm: $0, searchTerm: $0) }
    }
    @MainActor static func play(_ item: MusicShelfItem) { DemoPlayer.shared.selectTrack(id: item.id) }
    static let lyrics = [
        LyricLine(id: 0, ms: 0, text: "いつもの道を ゆっくり歩こう", endMs: 8000),
        LyricLine(id: 1, ms: 8000, text: "街の音に 足音を重ねて", endMs: 16000),
        LyricLine(id: 2, ms: 16000, text: "まだ知らない景色のほうへ", endMs: 24000),
        LyricLine(id: 3, ms: 24000, text: "次の一曲と 出かけよう", endMs: 32000),
        LyricLine(id: 4, ms: 32000, text: "小さな今日を 覚えていよう", endMs: 40000)
    ]
}
#endif
