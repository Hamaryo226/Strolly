import UIKit
import CoreLocation
import CoreMotion
import Foundation
import MusicKit
import SoundWalkCore
import Observation
import Security
import SwiftData

/// ミュージックへのアクセスの状態とRecordingCoordinatorを束ねる。
///
/// 常時記録: イントロを終えて位置情報が許可されていれば、起動するたび（iOSによるバックグラウンドでの
/// 再起動を含む）自動で記録を始め、止めるまで続ける。記録ボタンはない
@MainActor
@Observable
final class AppModel {
    enum AccountState: Equatable {
        case checking
        /// ミュージックへのアクセスが許可されていない
        case needsMusicAccess
        case ready
    }

    private var appleMusic: AppleMusicCatalog { .shared }

    private(set) var account: AccountState = .checking
    private(set) var musicAccessStatus: MusicAuthorization.Status = .notDetermined
    private(set) var authError: String?
    @ObservationIgnored private var artworkRepair: Task<Void, Never>?
    @ObservationIgnored private var artworkRepairIsActive = false
    @ObservationIgnored private var lastArtworkRepair: ContinuousClock.Instant?
    @ObservationIgnored private var startupRecovery: Task<Void, Never>?
    @ObservationIgnored private var recordingStart: Task<Void, Never>?

    /// 入力し直しているときに、前のエラーの表示を消す
    func clearAuthError() {
        if authError != nil { authError = nil }
    }
    let coordinator: RecordingCoordinator
    @ObservationIgnored private(set) lazy var locationPermission: LocationPermission = {
        let permission = LocationPermission()
        permission.onAuthorizationChange = { [weak self] in
            guard let self else { return }
            Task { await self.resumeRecordingIfNeeded() }
            PlaceMemories.shared.refresh()
        }
        return permission
    }()
    private(set) var isRoadMatchingEnabled = RoadMatchingSettings.isEnabled
    /// 常時記録をオンにしているか（設定でオフにできる）
    private(set) var isAutoRecordingEnabled = AutoRecordingSettings.isEnabled
    /// 記録を始められない理由。nil なら記録中か、常時記録がオフ
    private(set) var recordingBlocker: StartBlocker?

    private let processingQueue: ProcessingQueue
    private let context: ModelContext

    init(container: ModelContainer) {
        AppleMusicWebSettings.migrateIfNeeded()
        let queue = ProcessingQueue(context: container.mainContext)
        processingQueue = queue
        context = container.mainContext
        var source: any MusicSource = AppleMusicSource()
        #if DEBUG
        if DemoSettings.isPlaybackEnabled {
            DemoPlayer.shared.load(from: container.mainContext)
            source = DemoMusicSource()
        }
        #endif
        coordinator = RecordingCoordinator(context: container.mainContext,
                                           source: source,
                                           processingQueue: queue,
                                           locationRecorder: LocationRecorder())
        HomePresence.shared.refreshMonitoring()
        // 前回の強制終了などで取り残された再生を片付ける
        startupRecovery = Task(priority: .utility) { [coordinator] in
            let locationsRestored = await coordinator.restorePendingLocations()
            await queue.recoverLeftovers(locationsRestored: locationsRestored).value
        }
        Task.detached(priority: .utility) { Self.removeSpotifyLeftovers() }
        // iOSに位置の変化で再起動されたときは画面が出ないので、ここで記録を再開する
        Task { await resumeRecordingIfNeeded() }
        Task { await refreshAccount() }
    }

    /// 以前の版で Spotify に使っていた、端末に残ったログイン情報（Keychain）と設定を消す
    private nonisolated static func removeSpotifyLeftovers() {
        let defaults = UserDefaults.standard
        let migrated = "removedLegacySpotifyCredentials"
        guard !defaults.bool(forKey: migrated) else { return }
        let tokens: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                     kSecAttrService as String: "SoundWalk.Spotify"]
        let result = SecItemDelete(tokens as CFDictionary)
        for key in ["spotifyClientID", "musicService", "recentlyPlayedCursor", "recentlyPlayedFloor",
                    "estimatedDuplicatesRemoved_v2"] {
            defaults.removeObject(forKey: key)
        }
        if result == errSecSuccess || result == errSecItemNotFound { defaults.set(true, forKey: migrated) }
    }

    // MARK: - 常時記録

    /// 起動時・前面に戻ったとき・許可が変わったときに呼ぶ。条件がそろっていれば記録を始める
    func resumeRecordingIfNeeded() async {
        #if DEBUG
        if DemoSettings.isAppearanceDemo {
            recordingBlocker = nil
            return
        }
        #endif
        if let startupRecovery {
            await startupRecovery.value
            self.startupRecovery = nil
        }
        guard isAutoRecordingEnabled, AutoRecordingSettings.onboardingCompleted else {
            recordingBlocker = nil
            return
        }
        if coordinator.isRecording {
            coordinator.locationAuthorizationChanged()
            recordingBlocker = nil
            return
        }
        // 復帰と許可変更が同時でも、一時的な正確な位置情報の確認は同じ処理を待つ。
        if let recordingStart {
            await recordingStart.value
            return
        }
        let start = Task { [weak self] in
            guard let self else { return }
            defer { self.recordingStart = nil }
            let blocker = await self.startRecording()
            if self.isAutoRecordingEnabled, AutoRecordingSettings.onboardingCompleted {
                self.recordingBlocker = blocker
            }
        }
        recordingStart = start
        await start.value
    }

    func setAutoRecording(_ enabled: Bool) async {
        isAutoRecordingEnabled = enabled
        UserDefaults.standard.set(enabled, forKey: AutoRecordingSettings.key)
        if enabled {
            await resumeRecordingIfNeeded()
        } else {
            coordinator.stop()
            recordingBlocker = nil
        }
    }

    /// クロスフェードの秒数を変えたときに、判定をやり直すため記録を始め直す
    func restartRecording() async {
        guard coordinator.isRecording else { return }
        coordinator.stop()
        await resumeRecordingIfNeeded()
    }

    func refreshAccount(onlyIfAuthorizationChanged: Bool = false) async {
        let status = MusicAuthorization.currentStatus
        let authorizationChanged = status != musicAccessStatus
        if onlyIfAuthorizationChanged, !authorizationChanged, account != .checking { return }
        if authorizationChanged { musicAccessStatus = status }
        #if DEBUG
        if DemoSettings.isPlaybackEnabled {
            if account != .ready {
                account = .ready
                coordinator.restartPlayback()
            }
            return
        }
        #endif
        guard status == .authorized else {
            artworkRepair?.cancel()
            if account != .needsMusicAccess { account = .needsMusicAccess }
            return
        }
        if account != .ready || authorizationChanged {
            account = .ready
            coordinator.restartPlayback()
        }
        scheduleArtworkRepair()
        await appleMusic.refreshSubscription()
        MusicPageCache.shared.warmUp()
    }

    /// ミュージックへのアクセスの許可を求める
    func requestMusicAccess() async {
        let status = await MusicAuthorization.request()
        if status == .denied || status == .restricted {
            authError = "ミュージックへのアクセスが許可されていません。設定 > Strolly でオンにしてください。"
        }
        await refreshAccount()
    }

    func setArtworkRepairActive(_ active: Bool) {
        artworkRepairIsActive = active
        if active { scheduleArtworkRepair() }
        else { artworkRepair?.cancel() }
    }

    func repairRestoredArtwork() {
        lastArtworkRepair = nil
        artworkRepair?.cancel()
        scheduleArtworkRepair()
    }

    private func scheduleArtworkRepair() {
        #if DEBUG
        guard !DemoSettings.isPlaybackEnabled else { return }
        #endif
        guard artworkRepairIsActive, musicAccessStatus == .authorized, artworkRepair == nil,
              lastArtworkRepair.map({ $0.duration(to: .now) >= .seconds(60) }) != false else { return }
        artworkRepair = Task(priority: .utility) { [weak self] in
            guard let self else { return }
            defer {
                self.artworkRepair = nil
                if Task.isCancelled { self.scheduleArtworkRepair() }
                else { self.lastArtworkRepair = .now }
            }
            // 位置でバックグラウンド起動したときは実行せず、前面でも最初の表示を優先する。
            do { try await Task.sleep(for: .seconds(1)) }
            catch { return }
            await self.repairAppleMusicArtwork()
        }
    }

    private func repairAppleMusicArtwork() async {
        let container = context.container
        let scan = Task.detached(priority: .utility) { try LegacyArtworkRepair.load(in: container) }
        let work = await withTaskCancellationHandler { try? await scan.value } onCancel: { scan.cancel() }
        guard !Task.isCancelled, let work, !work.tracks.isEmpty else { return }

        var remaining = work.tracks
        var changed = false
        for (trackID, ids) in work.tracks {
            guard !Task.isCancelled else { break }
            let check = Task.detached(priority: .utility) {
                try LegacyArtworkRepair.playsNeedingRepair(trackID: trackID, playIDs: ids, in: container)
            }
            let playIDs = await withTaskCancellationHandler { try? await check.value } onCancel: { check.cancel() }
            guard let playIDs, !Task.isCancelled else { continue }
            if playIDs.isEmpty {
                remaining[trackID] = nil
                continue
            }
            guard let url = await appleMusic.legacyTrackArtwork(id: trackID), !Task.isCancelled else { continue }
            let writer = Task.detached(priority: .utility) {
                LegacyArtworkRepair.replaceArtwork(url, trackID: trackID, playIDs: playIDs, in: container)
            }
            let result = await withTaskCancellationHandler { await writer.value } onCancel: { writer.cancel() }
            changed = changed || result.changed
            if result.finished { remaining[trackID] = nil }
        }
        if changed { RecordChanges.shared.changed(widgetPlayIDs: []) }
        await Task.detached(priority: .utility) {
            LegacyArtworkRepair.saveRemaining(remaining, for: work, in: container)
        }.value
    }

    enum StartBlocker: Equatable {
        case permissionPending
        case locationDenied
        case locationRestricted
        case reducedAccuracy
    }

    /// 位置情報の許可を確かめてから記録を始める。始められなければ理由を返す。
    /// 位置の記録はミュージックへのアクセスの許可を待たずに始める（許可されたら再生情報の取得がつながる）
    private func startRecording() async -> StartBlocker? {
        let permission = locationPermission
        switch permission.state {
        case .notDetermined:
            // イントロを飛ばした場合など。確認は画面から出す
            return .permissionPending
        case .denied:
            return .locationDenied
        case .restricted:
            return .locationRestricted
        case .reducedAccuracy:
            // この記録の間だけ正確な位置情報を使えるよう確認を出す（前面にいるときだけ出せる）
            guard UIApplication.shared.applicationState == .active else { return .reducedAccuracy }
            guard await permission.requestTemporaryFullAccuracy() else { return .reducedAccuracy }
        case .ready:
            break
        }
        // 権限の確認中にも記録の設定は変わり得る。
        guard isAutoRecordingEnabled, AutoRecordingSettings.onboardingCompleted else { return nil }
        coordinator.start(crossfade: AutoRecordingSettings.crossfade)
        return nil
    }

    /// アプリを終了するとき。記録を閉じ、位置情報の取得・大幅な位置変化の監視・
    /// バックグラウンドの位置情報の表示をすべて止める（Dynamic Island の表示が残らないように）。
    /// 次に開いたときにまた自動で始まる
    func applicationWillTerminate() {
        coordinator.stop()
        _ = coordinator.flushInputsSynchronously()
    }

    // MARK: - 開発用

    #if DEBUG
    private(set) var isDemoPlayback = DemoSettings.isPlaybackEnabled

    /// 疑似再生に切り替える。記録はそのまま続く
    /// 切り替えはすぐ反映し（スイッチがもたつかないように）、ログイン状態の確かめ直しはあとで行う
    func setDemoPlayback(_ enabled: Bool) {
        guard enabled != isDemoPlayback else { return }
        DemoSettings.isPlaybackEnabled = enabled
        isDemoPlayback = enabled
        if enabled { DemoPlayer.shared.load(from: context) }
        coordinator.replaceSource(enabled ? DemoMusicSource() : AppleMusicSource())
        Task { await refreshAccount() }
    }

    /// 今いるあたりにデモの記録を作る
    func makeDemoRecords() async {
        let center = await coordinator.latestTrailCoordinate() ?? CLLocationCoordinate2D(latitude: 35.6812, longitude: 139.7671)
        DemoPlayer.shared.load(from: context)
        DemoRecords.make(context: context, processingQueue: processingQueue, near: center)
    }

    func removeDemoRecords() {
        let removal = ModelContext(context.container)
        removal.autosaveEnabled = false
        do { try DemoRecords.removeAll(context: removal) }
        catch {
            TopBanner.shared.report(error)
            return
        }
        RecordChanges.shared.changed(deleted: true)
    }
    #endif

    // MARK: - プレイヤー

    /// スキップなどの操作ができるか
    func canControlPlayback() async -> Bool {
        #if DEBUG
        if DemoSettings.isPlaybackEnabled { return true }
        #endif
        return AppleMusicCatalog.isAuthorized
    }

    var hasCompletePlaybackQueue: Bool {
        #if DEBUG
        if DemoSettings.isPlaybackEnabled { return true }
        #endif
        return AppleMusicPlayback.shared.queue.isComplete
    }

    /// 「次に再生」の曲を読めるか
    var canReadQueue: Bool {
        #if DEBUG
        if DemoSettings.isPlaybackEnabled { return true }
        #endif
        return AppleMusicCatalog.isAuthorized && AppleMusicPlayback.shared.queue.isReadable
    }

    @ObservationIgnored private var commandChain: Task<Void, Never>?

    private var transportFeedback: PlaybackTransportFeedback {
        #if DEBUG
        if isDemoPlayback { return DemoPlayer.shared.transportFeedback }
        #endif
        return AppleMusicPlayback.shared.transportFeedback
    }

    /// 最後に押した状態を先に表示し、確認後はプレイヤー自身の状態を使う。
    func shownPlaying(trackID: String, fallback: Bool) -> Bool {
        let feedback = transportFeedback
        if let optimistic = feedback.optimistic { return optimistic }
        #if DEBUG
        if isDemoPlayback { return feedback.observed ?? fallback }
        #endif
        guard !PhotoVideoPreview.isActive, AppleMusicPlayback.shared.queue.recoverable == nil,
              AppleMusicPlayback.shared.queue.currentSongID == trackID else { return fallback }
        return feedback.observed ?? fallback
    }

    /// ボタンからの再生の操作。押した順に1つずつ送り、前の操作が済むまでボタンを止めない（続けて押しても取りこぼさない）。
    /// 再生・一時停止は、押したらすぐ見た目を変える。失敗したら上からの知らせで伝える
    func queuePlayerCommand(_ command: PlayerCommand) {
        let feedback = transportFeedback
        let request: PlaybackTransportFeedback.Request?
        switch command {
        case .play: request = feedback.begin(playing: true)
        case .pause: request = feedback.begin(playing: false)
        default: request = nil
        }
        let previous = commandChain
        commandChain = Task {
            await previous?.value
            do {
                try await sendPlayerCommand(command)
                if let request { feedback.complete(request, succeeded: true) }
            } catch {
                if let request { feedback.complete(request, succeeded: false) }
                TopBanner.shared.report(error)
            }
        }
    }

    /// 再生の操作。終わったら少しして再生状態を取り直して画面に反映する（取り直すのは待たずに次の操作へ進む。
    /// シークバーを続けて動かしたときなどに、操作が待たされないように）。
    /// スキップした曲は「最後まで聴いた」にならないので記録されない
    private func sendPlayerCommand(_ command: PlayerCommand) async throws {
        #if DEBUG
        if DemoSettings.isPlaybackEnabled {
            DemoPlayer.shared.handle(command)
            coordinator.refreshPlayback()
            return
        }
        #endif
        try await appleMusic.send(command)
        coordinator.refreshPlayback(after: .milliseconds(250))
    }

    /// 曲の入っているアルバム（シングル）のページの中身。一度読んだアルバムは覚えておく
    func album(forTrack trackID: String, inLibrary: Bool = false) async throws -> MusicAlbum {
        #if DEBUG
        if let album = MusicWorkspaceDemo.album(forTrack: trackID, inLibrary: inLibrary) {
            try await MusicWorkspaceDemo.waitForAlbumResponse()
            return album
        }
        if DemoSettings.isPlaybackEnabled { throw AppleMusicError.unsupported }
        #endif
        return try await appleMusic.album(forTrack: trackID, inLibrary: inLibrary)
    }

    /// アルバムの中身（ID から。アーティストのページから開くとき）
    func album(id albumID: String, inLibrary: Bool = false) async throws -> MusicAlbum {
        #if DEBUG
        if let album = MusicRecommendationsDemo.album(id: albumID) { return album }
        if let album = MusicWorkspaceDemo.album(id: albumID, inLibrary: inLibrary) {
            try await MusicWorkspaceDemo.waitForAlbumResponse()
            return album
        }
        if DemoSettings.isPlaybackEnabled { throw AppleMusicError.unsupported }
        #endif
        return try await appleMusic.album(id: albumID, inLibrary: inLibrary)
    }

    /// 曲のアーティスト（名前と ID。共演なら複数）
    func artists(ofTrack trackID: String) async -> [ArtistRef] {
        #if DEBUG
        if DemoSettings.isPlaybackEnabled { return [] }
        #endif
        guard MusicLinks.isCatalogID(trackID) else { return [] }
        return await appleMusic.artists(ofTrack: trackID)
    }

    /// アーティストのページの中身。写真・人気の曲・作品は、それぞれ読めたものだけ出す
    func artistPage(id: String) async throws -> ArtistPageContent {
        #if DEBUG
        if let page = MusicWorkspaceDemo.artistPage(id: id) { return page }
        if DemoSettings.artistAppearance?.id == id {
            guard let artwork = await ArtistMotionArtworkClient.shared.artwork(id: id, storefront: "jp") else {
                throw AppleMusicError.unsupported
            }
            return ArtistPageContent(id: id, name: artwork.name ?? "アーティスト", imageURL: artwork.imageURL,
                                     topTracks: [], albums: [])
        }
        if DemoSettings.isPlaybackEnabled { throw AppleMusicError.unsupported }
        #endif
        return try await appleMusic.artistPage(id: id)
    }

    /// アーティストのページの上で流す短い映像
    func artistMotionVideo(id: String) async -> URL? {
        guard MusicLinks.isCatalogID(id) else { return nil }
        return await appleMusic.artistMotionVideo(id: id)
    }

    func artistHeroArtwork(id: String) async -> ArtistMotionArtworkClient.Artwork? {
        #if DEBUG
        if let fixture = await MusicWorkspaceDemo.artistHeroArtwork(id: id) { return fixture }
        #endif
        guard MusicLinks.isCatalogID(id) else { return nil }
        return await appleMusic.artistHeroArtwork(id: id)
    }

    /// 曲を並べて、そのうちの1曲から再生する（アーティストの人気の曲）
    /// - Parameter shuffle: nil ならシャッフルはそのまま。true・false なら切り替えてから再生する
    func play(tracks: [TrackInfo], from index: Int, shuffle: Bool? = nil, inLibrary: Bool = false) async throws {
        try await appleMusic.play(trackIDs: tracks.map(\.id), from: index, shuffle: shuffle, inLibrary: inLibrary)
        playbackStartedInApp()
    }

    /// アルバムの曲を再生する（その曲からアルバムの順に流れる）。聴いていた曲は最後まで聴いていないので記録されない
    /// - Parameter shuffle: nil ならシャッフルはそのまま。true・false なら切り替えてから再生する
    ///   （ミュージックアプリと同じく、「再生」は順に、シャッフルのボタンはばらばらに流す）
    func play(album: MusicAlbum, fromTrack trackID: String, shuffle: Bool? = nil) async throws {
        #if DEBUG
        if MusicWorkspaceDemo.isEnabled {
            try await appleMusic.playbackRequests.run { [self] _ in
                DemoPlayer.shared.playAlbum(album, fromTrack: trackID, shuffle: shuffle == true)
                coordinator.refreshPlayback()
            }
            return
        }
        #endif
        try await appleMusic.play(album: album, fromTrack: trackID, shuffle: shuffle)
        playbackStartedInApp()
    }

    // MARK: - ミュージックのタブ（Apple Music。どれもアプリの中のプレイヤーで鳴らす）

    /// 曲を1曲再生する（検索の結果から）
    func playAppleMusicSong(id: String, inLibrary: Bool = false) async throws {
        try await appleMusic.playSong(id: id, inLibrary: inLibrary)
        playbackStartedInApp()
    }

    /// 推薦棚の曲は、曲をすぐ再生してから、その曲に近い続きを非同期で準備する。
    func playRecommendedSong(id: String) async throws {
        let ticket = AutoPlay.shared.prepareRecommendation()
        do {
            #if DEBUG
            if MusicWorkspaceDemo.isEnabled {
                let requests = appleMusic.playbackRequests
                try await requests.run { request in
                    await MusicRecommendationsDemo.waitForDelayedSelection(id: id)
                    try requests.check(request)
                    DemoPlayer.shared.startRecommendation(id: id)
                    AutoPlay.shared.startRecommendation(ticket: ticket, songID: id, session: DemoPlayer.shared.queueContext.session)
                }
                coordinator.refreshPlayback()
                return
            }
            #endif
            let session = try await appleMusic.playRecommendation(id: id)
            AutoPlay.shared.startRecommendation(ticket: ticket, songID: id, session: session)
            playbackStartedInApp()
        } catch {
            AutoPlay.shared.cancelRecommendation(ticket: ticket)
            throw error
        }
    }

    /// プレイリストをその曲から再生する
    func playPlaylist(_ page: MusicPlaylistPage, from index: Int, shuffle: Bool) async throws {
        try await appleMusic.playPlaylist(page, from: index, shuffle: shuffle)
        playbackStartedInApp()
    }

    /// ステーションを再生する
    func playStation(id: String) async throws {
        try await appleMusic.playStation(id: id)
        playbackStartedInApp()
    }

    private func playbackStartedInApp() {
        coordinator.refreshPlayback(after: .milliseconds(350))
    }

    /// 「次に再生」の index 番目の曲を再生する（ミュージックアプリと同じく、間の曲は飛ばす。聴いている途中の曲と
    /// 飛ばした曲は最後まで聴いていないので記録されない）
    func playQueueItem(_ row: PlaybackQueueRow, at index: Int) async throws {
        #if DEBUG
        if DemoSettings.isPlaybackEnabled {
            for _ in 0...index { DemoPlayer.shared.handle(.next) }
            coordinator.refreshPlayback()
            return
        }
        #endif
        guard let trackID = row.trackID else { throw AppleMusicError.unsupported }
        try await appleMusic.playQueueItem(entryID: row.id, trackID: trackID)
        coordinator.refreshPlayback(after: .milliseconds(250))
    }

    func queueRows() -> PlaybackQueueRows {
        #if DEBUG
        if DemoSettings.isPlaybackEnabled {
            let player = DemoPlayer.shared
            return PlaybackQueueRows(demoTracks: player.upNext, revision: player.queueRevision)
        }
        #endif
        return appleMusic.queueRows()
    }

    func upcomingArtwork(limit: Int) async -> [URL] {
        #if DEBUG
        if DemoSettings.isPlaybackEnabled { return queueNow(limit: limit).compactMap(\.artworkURL) }
        #endif
        return await appleMusic.upcomingArtwork(limit: limit)
    }

    func queueArtwork(for track: TrackInfo) async -> URL? {
        #if DEBUG
        if DemoSettings.isPlaybackEnabled { return nil }
        #endif
        return await appleMusic.queueArtwork(for: track)
    }

    /// 今鳴っている曲（プレイヤーから直に。記録の側の nowPlaying が追いつく前に使う）。疑似再生のときは nil
    func currentTrackPreview() -> TrackInfo? {
        #if DEBUG
        if DemoSettings.isPlaybackEnabled { return nil }
        #endif
        return musicAccessStatus == .authorized ? appleMusic.cachedTrackPreview() : nil
    }

    /// 「次に再生」の、問い合わせずにすぐ出せる分（ジャケットは覚えている分だけ）
    func queueNow(limit: Int) -> [TrackInfo] {
        #if DEBUG
        if DemoSettings.isPlaybackEnabled { return Array(DemoPlayer.shared.upNext.prefix(limit)) }
        #endif
        return appleMusic.upNextNow(limit: limit)
    }

    /// 今鳴らしている機器の名前
    func playbackDeviceName() -> String? {
        #if DEBUG
        if DemoSettings.isPlaybackEnabled { return UIDevice.current.name }
        #endif
        return appleMusic.outputDeviceName()
    }

    /// ミュージックでその曲を開く URL
    func pageURL(trackID: String) async -> URL? {
        guard MusicLinks.isCatalogID(trackID) else { return nil }
        return await appleMusic.songURL(id: trackID)
    }

    /// ルートを道に沿って補正するか
    func setRoadMatching(_ enabled: Bool) {
        isRoadMatchingEnabled = enabled
        processingQueue.setRoadMatching(enabled: enabled)
    }

    /// 電車の区間を線路に合わせるか
    private(set) var isRailMatchingEnabled = RailMatchingSettings.isEnabled

    // MARK: - 記録の一覧から

    /// 記録の一覧や Spotlight から開く日。地図を選択したあと、地図の画面が受け取る。
    var mapDayRequest: Date?

    /// 曲の記録を消す
    func deletePlays(_ ids: [UUID]) {
        guard !ids.isEmpty else { return }
        let descriptor = FetchDescriptor<TrackPlayRecord>(predicate: #Predicate { ids.contains($0.playID) })
        do {
            for play in try context.fetch(descriptor) { context.delete(play) }
            try context.save()
        } catch {
            TopBanner.shared.report(error)
            return
        }
        SpotlightIndexer.remove(ids)
        let changed = Set(ids)
        RecordChanges.shared.changed(deleted: true, widgetPlayIDs: changed, mapPlayIDs: changed)
    }

    /// その日の記録をすべて消す（曲・歩いた位置・再生状態）
    func deleteDay(_ day: Date) async -> Bool {
        do {
            guard let interval = Calendar.current.dateInterval(of: .day, for: day) else { return false }
            if context.hasChanges { try context.save() }
            let ids = try await coordinator.deleteDay(interval)
            SpotlightIndexer.remove(ids)
            let changed = Set(ids)
            RecordChanges.shared.changed(deleted: true, widgetPlayIDs: changed, mapPlayIDs: changed)
            if Calendar.current.isDateInToday(interval.start) { coordinator.reloadTodayTrail(clearDisplayed: true) }
            return true
        } catch {
            AppEventLog.record("deleteDay", error.localizedDescription)
            TopBanner.shared.error("記録を削除できませんでした。もう一度お試しください。")
            return false
        }
    }

    func setRailMatching(_ enabled: Bool) {
        isRailMatchingEnabled = enabled
        processingQueue.setRailMatching(enabled: enabled)
    }

    /// 歩数と動きの種類をルートの補正に使うか
    private(set) var isMotionMatchingEnabled = MotionSettings.isEnabled
    /// 動きと運動の許可
    private(set) var motionAuthorization = MotionHistory.authorization
    var isMotionAvailable: Bool { MotionHistory.isAvailable }

    func setMotionMatching(_ enabled: Bool) async {
        if enabled, motionAuthorization == .notDetermined {
            _ = await MotionHistory.requestAuthorization()
        }
        isMotionMatchingEnabled = enabled
        motionAuthorization = MotionHistory.authorization
        processingQueue.setMotionMatching(enabled: enabled)
    }

    /// 動きと運動の許可を求める（イントロ）
    func requestMotionAuthorization() async {
        _ = await MotionHistory.requestAuthorization()
        refreshMotionAuthorization()
    }

    /// 許可が変わっていたら、使えるようになったルートを補正し直す
    func refreshMotionAuthorization() {
        let current = MotionHistory.authorization
        guard current != motionAuthorization else { return }
        motionAuthorization = current
        processingQueue.motionAuthorizationChanged()
    }

}

enum AutoRecordingSettings {
    static let key = "autoRecordingEnabled"

    /// 初期値はオン
    static var isEnabled: Bool {
        UserDefaults.standard.object(forKey: key) as? Bool ?? true
    }

    /// RootView の @AppStorage("onboardingCompleted") と同じ値。イントロ中は記録を始めない
    static var onboardingCompleted: Bool {
        UserDefaults.standard.bool(forKey: "onboardingCompleted")
    }

    /// HistoryView の @AppStorage("crossfadeSeconds") と同じ値
    static var crossfade: TimeInterval {
        UserDefaults.standard.double(forKey: "crossfadeSeconds")
    }
}
