import Combine
import Foundation
import MusicKit
import SoundWalkCore
import SwiftData

/// アプリ専用の再生キューの末尾へ、おすすめを追加する。
/// 既存の曲順を置き換えず、ユーザーが入れた曲も維持する。
/// おすすめは、今の曲と最近聴いた曲から選ぶ（公式の MusicKit だけを使う）:
/// - 今の曲のアーティストに似たアーティストの人気の曲
/// - 今の曲のアーティストの、ほかの人気の曲
/// - 最近よく聴いているアーティストの人気の曲
/// 今の曲のジャンルと同じ曲を先に選び、最近聴いた曲・並びにある曲は入れない
@MainActor
final class AutoPlay {
    static let shared = AutoPlay()
    /// 設定のキー（入っていなければオン）
    static let key = "autoPlayRecommendations"

    static var isEnabled: Bool {
        UserDefaults.standard.object(forKey: key) as? Bool ?? true
    }

    /// 一度に足す曲の数
    private static let batch = 10

    private var player: AppleMusicPlayback { .shared }
    private var queueObserver: AnyCancellable?
    private let automaticRefill = AutomaticQueueRefill()
    private var pendingCheck: Task<Void, Never>?
    private let continuation = RecommendationContinuation()
    private let recommendationSources = MusicRecommendationSeedCache<Recommender.SeedSources>()
    private var startTimeout: Task<Void, Never>?
    func prepareRecommendation() -> UUID {
        automaticRefill.reset()
        pendingCheck?.cancel()
        pendingCheck = nil
        stopStartTimeout()
        recommendationSources.reset()
        return continuation.prepare()
    }
    func cancelRecommendation(ticket: UUID) {
        continuation.cancel(ticket: ticket)
        if !continuation.isWaitingForQueue { stopStartTimeout() }
        if !continuation.isActive, !continuation.isPreparing { recommendationSources.reset() }
    }
    func startRecommendation(ticket: UUID, songID: String, session: UInt64) {
        guard continuation.waitForQueue(ticket: ticket, seedID: songID, session: session) else { return }
        observeRecommendationStart()
        guard continuation.isWaitingForQueue else { return }
        startTimeout = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(2)) }
            catch { return }
            guard let self, !Task.isCancelled, continuation.isWaitingForQueue else { return }
            startTimeout = nil
            // MusicKit の変更通知が届かなかった場合だけ、期限に一度読み直す。
            #if DEBUG
            if MusicWorkspaceDemo.isEnabled {
                cancelRecommendation(ticket: ticket)
                return
            }
            #endif
            player.synchronizeQueue(force: true)
            observeRecommendationStart()
            if continuation.isWaitingForQueue { cancelRecommendation(ticket: ticket) }
        }
    }

    private func stopStartTimeout() {
        startTimeout?.cancel()
        startTimeout = nil
    }

    @discardableResult
    private func observeRecommendationStart() -> Bool {
        guard continuation.isWaitingForQueue else { return false }
        #if DEBUG
        if MusicWorkspaceDemo.isEnabled {
            let demo = DemoPlayer.shared
            let snapshot = demo.queueContext
            return finishRecommendationStart(continuation.activateWhenReady(
                session: snapshot.session, currentSongID: demo.currentQueueTrackID, context: snapshot
            ))
        }
        #endif
        return finishRecommendationStart(continuation.activateWhenReady(
            session: player.queueSession, currentSongID: player.queue.currentSongID,
            context: player.observedRecommendationContext()
        ))
    }

    private func finishRecommendationStart(_ context: RecommendationContinuation.Context?) -> Bool {
        if !continuation.isWaitingForQueue { stopStartTimeout() }
        guard let context else { return false }
        checkRecommendation(context)
        return true
    }

    private func recommendationContext() -> RecommendationContinuation.Context? {
        #if DEBUG
        if MusicWorkspaceDemo.isEnabled { return DemoPlayer.shared.queueContext }
        #endif
        return player.recommendationContext()
    }
    private func checkRecommendation(_ context: RecommendationContinuation.Context) {
        guard continuation.isActive, !PhotoVideoPreview.isActive, !ListenTogether.shared.isFollowing else { return }
        continuation.consider(context, current: { [weak self] in self?.recommendationContext() }, select: { [recommendationSources] seedID, excluding in
            #if DEBUG
            if MusicWorkspaceDemo.isEnabled {
                if MusicRecommendationsDemo.delaysRefill, excluding.count > 1 {
                    do { try await Task.sleep(for: .seconds(7)) }
                    catch { return [] }
                }
                return MusicRecommendationsDemo.following(seedID: seedID, excluding: excluding)
            }
            #endif
            guard AppleMusicCatalog.isAuthorized, !Task.isCancelled else { return [] }
            let seed = if let cached = AppleMusicCatalog.shared.cachedSong(id: seedID) {
                Optional(cached)
            } else {
                try? await MusicRequestDeadline.run(after: MusicLibrarySync.requestDeadline) {
                    try await AppleMusicCatalog.shared.song(id: seedID)
                }
            }
            guard let seed, !Task.isCancelled else { return [] }
            let songs = await Recommender.songs(after: seed, count: Self.batch, excluding: excluding,
                                                includeListeningHistory: false, seedCache: recommendationSources)
            for song in songs { AppleMusicCatalog.shared.rememberSong(song) }
            return songs.map { $0.id.rawValue }
        }, append: { ids, expected in
            guard !ListenTogether.shared.isFollowing else { return false }
            #if DEBUG
            if MusicWorkspaceDemo.isEnabled { return DemoPlayer.shared.appendRecommendations(ids: ids, expected: expected) }
            #endif
            guard let songs = try? await AppleMusicCatalog.shared.songs(ids: ids), !Task.isCancelled else { return false }
            let entries = ids.compactMap { songs[$0] }.map { AppleMusicPlayback.Entry($0) }
            guard entries.count == ids.count else { return false }
            do {
                let added = try await AppleMusicPlayback.shared.appendRecommendations(entries, expected: expected)
                if added { AppEventLog.record("recommendedPlayback", "added=\(ids.count)") }
                return added
            } catch { return false }
        })
        if !continuation.isActive { recommendationSources.reset() }
    }

    /// 起動したときに呼ぶ。並びが変わるたびに、最後の曲になっていないか見る
    func start() {
        guard queueObserver == nil else { return }
        #if DEBUG
        if MusicWorkspaceDemo.isEnabled {
            queueObserver = DemoPlayer.shared.queueChanges.sink { [weak self] _ in self?.scheduleDemoCheck() }
            return
        }
        #endif
        queueObserver = player.queue.changes.sink { [weak self] _ in
            // 続けて変わったときは、最後の状態を1回だけ確認する。
            Task { @MainActor in self?.scheduleCheck() }
        }
    }

    #if DEBUG
    private func scheduleDemoCheck() {
        guard !observeRecommendationStart(), !continuation.isPreparing else { return }
        guard continuation.isActive else { return }
        let context = DemoPlayer.shared.queueContext
        observeRecommendationQueue(session: context.session, context: context)
        guard continuation.isActive, pendingCheck == nil else { return }
        // キューの行を選ぶ操作など、同じ操作中に続いた通知は最後の状態だけ調べる。
        pendingCheck = Task { [weak self] in
            guard let self, !Task.isCancelled else { return }
            pendingCheck = nil
            checkRecommendation(DemoPlayer.shared.queueContext)
        }
    }
    #endif

    private func observeRecommendationQueue(session: UInt64, context: RecommendationContinuation.Context?) {
        continuation.queueDidChange(session: session, context: context)
        if !continuation.isActive {
            recommendationSources.reset()
        } else if let context, context.remaining > RecommendationContinuation.refillThreshold {
            recommendationSources.cancelPending()
        }
    }

    private func scheduleCheck() {
        pendingCheck?.cancel()
        pendingCheck = nil
        // 通常の再生では、末尾を再生するまで MusicKit の再生モードも選曲も確認しない。
        let tail = automaticTail
        automaticRefill.cancelSelection(unless: player.queue.isComplete ? tail : nil)
        guard !observeRecommendationStart(), !continuation.isPreparing else { return }
        if continuation.isActive {
            let context = player.observedRecommendationContext()
            observeRecommendationQueue(session: player.queueSession, context: context)
            if continuation.isActive, let context, context.remaining > RecommendationContinuation.refillThreshold { return }
        }
        guard continuation.isActive || tail != nil else { return }
        pendingCheck = Task {
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled else { return }
            pendingCheck = nil
            check()
        }
    }

    private var automaticTail: AutomaticQueueRefill.Tail? {
        let queue = player.queue
        guard let current = queue.currentEntry, current.id == queue.entries.last?.id else { return nil }
        return .init(session: player.queueSession, revision: player.revision, entryID: current.id)
    }

    /// 今の曲が並びの最後なら、おすすめを足す（同じ曲では1回だけ）
    private func check() {
        guard !continuation.isPreparing, !ListenTogether.shared.isFollowing else { return }
        if continuation.isActive {
            if let context = recommendationContext() { checkRecommendation(context) }
            if continuation.isActive { return }
        }
        guard !PhotoVideoPreview.isActive, let tail = automaticTail, !automaticRefill.hasChecked(tail),
              allowsAutomaticRefill(),
              let expected = player.recommendationContext(),
              expected.entryID == tail.entryID, expected.remaining == 0,
              let song = player.queue.currentEntry?.soundWalkSong else { return }
        let target = AutomaticQueueRefill.Tail(session: expected.session, revision: expected.revision, entryID: expected.entryID)
        automaticRefill.start(at: target, select: {
            await Recommender.songs(after: song, count: Self.batch, excluding: expected.queuedIDs)
        }, append: { songs in
            do {
                // 挿入の直前に、ユーザーが並びや再生モードを変えていないかを確かめる。
                let added = try await self.player.appendRecommendations(
                    songs.map { AppleMusicPlayback.Entry($0) }, expected: expected,
                    isAllowed: { !self.continuation.isPreparing && !self.continuation.isActive && self.allowsAutomaticRefill() }
                )
                if added { AppEventLog.record("autoPlay", "added=\(songs.count)") }
                return added
            } catch {
                AppEventLog.record("autoPlay", "failed")
                return false
            }
        })
    }

    private func allowsAutomaticRefill() -> Bool {
        guard Self.isEnabled, AppleMusicCatalog.isAuthorized, !ListenTogether.shared.isFollowing else { return false }
        let state = player.state
        guard state.shuffleMode != .songs else { return false }
        return state.repeatMode.map { $0 == .none } ?? true
    }

    func resumeAfterPreview() {
        automaticRefill.reset()
        #if DEBUG
        if MusicWorkspaceDemo.isEnabled { scheduleDemoCheck(); return }
        #endif
        scheduleCheck()
    }
}

/// おすすめの曲を選ぶ
@MainActor
enum Recommender {
    struct SeedSources: Sendable {
        let artistName: String
        let topSongs: [Song]
        let relatedSongs: [[Song]]
    }

    static func songs(after seed: Song, count: Int, excluding inQueue: Set<String>, includeListeningHistory: Bool = true,
                      seedCache: MusicRecommendationSeedCache<SeedSources>? = nil) async -> [Song] {
        guard !Task.isCancelled else { return [] }
        async let recent = recentPlays(includingArtists: includeListeningHistory)
        let sources: SeedSources?
        if let seedCache {
            sources = await seedCache.value { await seedSources(for: seed) }
        } else {
            sources = await seedSources(for: seed)?.value
        }
        let history = await recent
        guard !Task.isCancelled else { return [] }
        var excluded = inQueue.union(history.trackIDs)
        excluded.insert(seed.id.rawValue)
        let seedGenres = Set(seed.genreNames.filter { $0 != "ミュージック" && $0 != "Music" })
        var groups: [[Song]] = []

        if let sources {
            for songs in sources.relatedSongs { groups.append(pick(songs, 3, excluded: excluded, genres: seedGenres)) }
            // 同じアーティストの、ほかの人気の曲
            groups.append(pick(sources.topSongs, 2, excluded: excluded, genres: []))
        }

        // 最近よく聴いているアーティスト（今の曲のアーティストのほかに2人）の人気の曲
        let seedName = sources?.artistName ?? seed.artistName
        // 名前で探すと別の人に当たることがあるので、記録した曲（カタログの曲）からアーティストをたどる
        let favorites = Dictionary(grouping: history.artists, by: \.artist)
            .filter { !$0.key.isEmpty && !MusicTextMatching.matches($0.key, seedName) }
            .sorted { $0.value.count > $1.value.count }
            .prefix(2).compactMap { $0.value.first?.trackID }
        let deadline = MusicLibrarySync.requestDeadline
        let favoriteSongs = await MusicRecommendationRequests.loadInOrder(favorites, limit: 2) { trackID in
            try? await MusicRequestDeadline.run(after: deadline) { await favoriteTopSongs(for: trackID) }
        }
        guard !Task.isCancelled else { return [] }
        for songs in favoriteSongs.compactMap({ $0 }) {
            // 好きなアーティストでも、今の曲とジャンルが違う曲は入れない（曲調が急に変わらないように）
            let matchingSongs = songs.filter { seedGenres.isEmpty || !seedGenres.isDisjoint(with: $0.genreNames) }
            groups.append(pick(matchingSongs, 2, excluded: excluded, genres: seedGenres))
        }

        // それぞれから順に1曲ずつ取り、同じ曲（別の版を含む）を除く
        var result: [Song] = []
        var seenTitles = history.recordingNames
        var seenRecordings = Set<String>()
        func rememberRecording(_ song: Song) {
            seenTitles.insert(MusicRecommendationHistory.trackKey(song.title, artist: song.artistName))
            if let isrc = song.isrc { seenRecordings.insert(isrc.uppercased()) }
        }
        rememberRecording(seed)
        for entry in AppleMusicPlayback.shared.queue.entries {
            if let song = entry.soundWalkSong, excluded.contains(song.id.rawValue) { rememberRecording(song) }
        }
        for id in excluded {
            if let song = AppleMusicCatalog.shared.cachedSong(id: id) { rememberRecording(song) }
        }
        var queues = groups.map { $0[...] }
        while result.count < count, queues.contains(where: { !$0.isEmpty }) {
            for i in queues.indices where result.count < count {
                guard let song = queues[i].popFirst() else { continue }
                let key = MusicRecommendationHistory.trackKey(song.title, artist: song.artistName)
                guard song.playParameters != nil, !excluded.contains(song.id.rawValue), seenTitles.insert(key).inserted else { continue }
                if let isrc = song.isrc, !seenRecordings.insert(isrc.uppercased()).inserted { continue }
                excluded.insert(song.id.rawValue)
                result.append(song)
            }
        }
        guard !result.isEmpty else { return [] }
        let ids = result.map { $0.id.rawValue }
        let ratings = (try? await MusicRequestDeadline.run(after: deadline) {
            await MusicPersonalRecommendations.songRatings(ids: ids)
        }) ?? [:]
        guard !Task.isCancelled else { return [] }
        return result.filter { ratings[$0.id.rawValue] != -1 }
    }

    private static func seedSources(for seed: Song) async -> (value: SeedSources, isComplete: Bool)? {
        let deadline = MusicLibrarySync.requestDeadline
        guard let seedArtist = try? await MusicRequestDeadline.run(after: deadline, { await artist(of: seed) }),
              !Task.isCancelled else { return nil }
        return await withTaskGroup(of: [Song]?.self) { group in
            for artist in (seedArtist.similarArtists ?? []).prefix(4) {
                group.addTask {
                    try? await MusicRequestDeadline.run(after: deadline) { await topSongs(of: artist) }
                }
            }
            var relatedSongs: [[Song]] = []
            var isComplete = true
            for await songs in group {
                if let songs { relatedSongs.append(songs) }
                else { isComplete = false }
            }
            return (SeedSources(artistName: seedArtist.name, topSongs: Array(seedArtist.topSongs ?? []),
                                relatedSongs: relatedSongs), isComplete)
        }
    }

    /// 曲の中から n 曲を選ぶ（ジャンルが同じ曲を先に、その中は混ぜて）
    private static func pick(_ songs: [Song], _ n: Int, excluded: Set<String>, genres: Set<String>) -> [Song] {
        let fresh = songs.filter { !excluded.contains($0.id.rawValue) }.shuffled()
        guard !genres.isEmpty else { return Array(fresh.prefix(n)) }
        let same = fresh.filter { !genres.isDisjoint(with: $0.genreNames) }
        let other = fresh.filter { genres.isDisjoint(with: $0.genreNames) }
        return Array((same + other).prefix(n))
    }

    private static func artist(of song: Song) async -> Artist? {
        if MusicLinks.isCatalogID(song.id.rawValue), let first = await firstArtist(of: song) {
            guard !Task.isCancelled else { return nil }
            return try? await first.with([.similarArtists, .topSongs])
        }
        return await searchArtist(song.artistName)
    }

    private static func firstArtist(of song: Song) async -> Artist? {
        if let first = song.artists?.first { return first }
        guard !Task.isCancelled else { return nil }
        return (try? await song.with([.artists]))?.artists?.first
    }

    /// カタログの曲からアーティストをたどる
    private static func favoriteTopSongs(for trackID: String) async -> [Song]? {
        guard !Task.isCancelled else { return nil }
        var request = MusicCatalogResourceRequest<Song>(matching: \.id, equalTo: MusicItemID(trackID))
        request.properties = [.artists]
        guard let song = try? await request.response().items.first,
              let first = await firstArtist(of: song) else { return nil }
        return await topSongs(of: first)
    }

    private static func searchArtist(_ name: String) async -> Artist? {
        guard !Task.isCancelled else { return nil }
        var request = MusicCatalogSearchRequest(term: name, types: [Artist.self])
        request.limit = 3
        guard let found = try? await request.response().artists, !Task.isCancelled,
              let artist = found.first(where: { MusicTextMatching.matches($0.name, name) }) ?? found.first else { return nil }
        return try? await artist.with([.similarArtists, .topSongs])
    }

    private nonisolated static func topSongs(of artist: Artist) async -> [Song]? {
        guard !Task.isCancelled else { return nil }
        if let songs = artist.topSongs { return Array(songs) }
        guard let expanded = try? await artist.with([.topSongs]) else { return nil }
        return Array(expanded.topSongs ?? [])
    }

    /// 最近記録した曲（新しい順）
    private static func recentPlays(includingArtists: Bool) async -> LocalMusicHistory.RefillHistory {
        guard let container = RecordStore.container else { return .init() }
        let worker = Task.detached(priority: .utility) {
            try LocalMusicHistory.refillHistory(in: ModelContext(container), includingArtists: includingArtists)
        }
        return await withTaskCancellationHandler { (try? await worker.value) ?? .init() } onCancel: { worker.cancel() }
    }
}
