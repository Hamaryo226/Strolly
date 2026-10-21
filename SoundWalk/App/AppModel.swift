import UIKit
import CoreLocation
import CoreMotion
import Foundation
import MusicKit
import Network
import SoundWalkCore
import Observation
import SwiftData

/// ログイン状態とRecordingCoordinatorを束ねる。
///
/// 常時記録: イントロを終えて位置情報が許可されていれば、起動するたび（iOSによるバックグラウンドでの
/// 再起動を含む）自動で記録を始め、止めるまで続ける。記録ボタンはない
@MainActor
@Observable
final class AppModel {
    enum AccountState: Equatable {
        case checking
        /// 自分の開発者アプリの Client ID が未入力
        case needsClientID
        case loggedOut
        case notPremium
        /// Apple Music を使うが、ミュージックへのアクセスが許可されていない
        case needsMusicAccess
        case ready(displayName: String?)
    }

    /// 曲の再生に使うサービス（設定の「音楽サービス」で切り替える）
    private(set) var service = MusicServiceSettings.current
    private var appleMusic: AppleMusicCatalog { .shared }

    private(set) var account: AccountState = .checking
    private(set) var authError: String?

    /// 入力し直しているときに、前のエラーの表示を消す
    func clearAuthError() {
        if authError != nil { authError = nil }
    }
    let coordinator: RecordingCoordinator
    let locationPermission = LocationPermission()
    private(set) var isRoadMatchingEnabled = RoadMatchingSettings.isEnabled
    /// 常時記録をオンにしているか（設定でオフにできる）
    private(set) var isAutoRecordingEnabled = AutoRecordingSettings.isEnabled
    /// 記録を始められない理由。nil なら記録中か、常時記録がオフ
    private(set) var recordingBlocker: StartBlocker?
    /// 「最近再生した曲」を読む許可がない古いログイン。補完には再ログインが必要
    private(set) var needsReloginForBackfill = false

    private let client: SpotifyAPIClient
    /// 曲ID → アルバムID（Spotify で開くページ用。一度調べた曲は覚えておく）
    @ObservationIgnored private var albumIDs: [String: String] = [:]
    /// 曲ID → アーティスト（ID と名前。アーティストのページ用）
    @ObservationIgnored private var artistLinks: [String: [(id: String, name: String)]] = [:]
    @ObservationIgnored private var albums: [String: SpotifyAlbum] = [:]
    @ObservationIgnored private var artistPages: [String: SpotifyArtistPage] = [:]
    private let auth = SpotifyAuthService()
    private let processingQueue: ProcessingQueue
    private let context: ModelContext
    private let backfill: RecentlyPlayedBackfill
    private var backfillTask: Task<Void, Never>?
    @ObservationIgnored private var networkMonitor: NWPathMonitor?
    /// アプリが動いている間（バックグラウンドを含む）に「最近再生した曲」を確かめる間隔
    private let backfillInterval: TimeInterval = 10 * 60

    init(container: ModelContainer) {
        let client = SpotifyAPIClient()
        self.client = client
        let queue = ProcessingQueue(context: container.mainContext)
        processingQueue = queue
        context = container.mainContext
        var source: any MusicSource = MusicServiceSettings.current == .appleMusic
            ? AppleMusicSource() as any MusicSource : SpotifySource(client: client)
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
        backfill = RecentlyPlayedBackfill(context: container.mainContext, client: client, processingQueue: queue)
        // 前回の強制終了などで取り残された再生を片付ける
        queue.recoverLeftovers()
        // 以前の不具合で、同じ時間に重ねて補ってしまった「推定」の再生を消す
        backfill.removeDuplicates()
        startNetworkMonitor()
        // iOSに位置の変化で再起動されたときは画面が出ないので、ここで記録を再開する
        Task {
            await refreshAccount()
            await resumeRecordingIfNeeded()
        }
    }

    // MARK: - 常時記録

    /// 起動時・前面に戻ったとき・許可が変わったときに呼ぶ。条件がそろっていれば記録を始める
    func resumeRecordingIfNeeded() async {
        guard isAutoRecordingEnabled, AutoRecordingSettings.onboardingCompleted else {
            recordingBlocker = nil
            return
        }
        if coordinator.isRecording {
            coordinator.locationAuthorizationChanged()
            recordingBlocker = nil
            return
        }
        recordingBlocker = await startRecording()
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

    /// アプリが止まっていた間の曲を補う。動いている間は一定間隔で繰り返す
    private func startBackfillLoop() {
        guard backfillTask == nil else { return }
        backfillTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                await self.backfillNow()
                try? await Task.sleep(for: .seconds(self.backfillInterval))
            }
        }
    }

    /// 通信が戻ったら、待たずに再生状態を取り直し、途切れていた間の曲を補う。
    /// オフラインで聴いた曲は Spotify アプリが通信を取り戻してから「最近再生した曲」に届くので、少しあとにもう一度補う
    private func startNetworkMonitor() {
        let monitor = NWPathMonitor()
        // 呼ばれるのは下の専用の列の上だけなので、前回の状態はそこで読み書きする
        final class LastState: @unchecked Sendable { var wasOffline = false }
        let state = LastState()
        monitor.pathUpdateHandler = { [weak self] path in
            let online = path.status == .satisfied
            defer { state.wasOffline = !online }
            guard online, state.wasOffline else { return }
            Task { @MainActor [weak self] in
                SpotifyPollPacer.shared.pollNow()
                await self?.backfillNow()
                try? await Task.sleep(for: .seconds(120))
                await self?.backfillNow()
            }
        }
        monitor.start(queue: DispatchQueue(label: "SoundWalk.network"))
        networkMonitor = monitor
    }

    /// 前面に戻ったときに呼ぶ。待たずにすぐ補う（Spotify の「最近再生した曲」から。Apple Music には
    /// 聴いた時刻の分かる履歴がないので補わない）
    func backfillNow() async {
        guard service == .spotify else {
            needsReloginForBackfill = false
            return
        }
        let result = await backfill.run()
        let isLoggedIn = await client.isLoggedIn
        needsReloginForBackfill = result == nil && isLoggedIn
    }

    func refreshAccount() async {
        #if DEBUG
        if DemoSettings.isPlaybackEnabled {
            account = .ready(displayName: "デモ")
            coordinator.restartPlayback()
            return
        }
        #endif
        if service == .appleMusic {
            // Apple Music: ミュージックへのアクセスが許可されていれば使える（再生はミュージックアプリで）
            if MusicAuthorization.currentStatus == .authorized {
                account = .ready(displayName: nil)
                await appleMusic.refreshSubscription()
                Task { await repairAppleMusicArtwork() }
                coordinator.restartPlayback()
            } else {
                account = .needsMusicAccess
            }
            return
        }
        guard SpotifyConfig.hasClientID else {
            account = .needsClientID
            return
        }
        guard await client.isLoggedIn else {
            account = .loggedOut
            return
        }
        do {
            let user = try await client.currentUser()
            // product が返らない（Development Mode）場合は判定できないので通す
            account = user.isPremium == false ? .notPremium : .ready(displayName: user.displayName)
            if case .ready = account { accountBecameReady() }
        } catch SpotifyAPIError.notAuthorized {
            account = .loggedOut
        } catch SpotifyAPIError.forbidden {
            // 開発者アプリの所有者と別のSpotifyアカウントでログインした
            authError = SpotifyAPIError.forbidden.localizedDescription
            await client.logout()
            account = .loggedOut
        } catch {
            // オフライン等。ログイン済みとして扱い、記録開始時に再確認される
            authError = error.localizedDescription
            account = .ready(displayName: nil)
            accountBecameReady()
        }
    }

    /// 音楽サービスを切り替える。記録はそのまま続け、再生情報の取り方だけ替える
    func setService(_ newValue: MusicService) async {
        guard newValue != service else { return }
        service = newValue
        MusicServiceSettings.current = newValue
        authError = nil
        if newValue == .appleMusic {
            backfillTask?.cancel()
            backfillTask = nil
        }
        #if DEBUG
        if DemoSettings.isPlaybackEnabled {
            await refreshAccount()
            return
        }
        #endif
        coordinator.replaceSource(newValue == .appleMusic ? AppleMusicSource() as any MusicSource : SpotifySource(client: client))
        account = .checking
        await refreshAccount()
    }

    /// ミュージックへのアクセスの許可を求める（Apple Music を使うとき）
    func requestMusicAccess() async {
        let status = await MusicAuthorization.request()
        if status == .denied || status == .restricted {
            authError = "ミュージックへのアクセスが許可されていません。設定 > SoundWalk でオンにしてください。"
        }
        await refreshAccount()
    }

    /// アプリの中で再生した曲の記録のうち、ジャケットが musicKit:// の URL（MusicKit の部品でしか描けない）で
    /// 残ってしまったものを、カタログの画像の URL に直す（直す前のビルドで記録した曲。直す曲がなければ何もしない）
    private func repairAppleMusicArtwork() async {
        guard let records = try? context.fetch(FetchDescriptor<TrackPlayRecord>()) else { return }
        let broken = records.filter { record in
            guard let url = record.artworkURL else { return false }
            return url.scheme != "https" && url.scheme != "http" && !url.isFileURL
        }
        guard !broken.isEmpty else { return }
        var fixed: [String: URL] = [:]
        for record in broken {
            if fixed[record.trackID] == nil, record.trackID.allSatisfy(\.isNumber),
               let url = try? await appleMusic.song(id: record.trackID).artwork?.url(width: 600, height: 600),
               url.scheme == "https" {
                fixed[record.trackID] = url
            }
            if let url = fixed[record.trackID] { record.artworkURL = url }
        }
        try? context.save()
    }

    /// ミュージックへのアクセスの状態（設定の画面に出す）
    var musicAccessStatus: MusicAuthorization.Status { MusicAuthorization.currentStatus }

    private func accountBecameReady() {
        // 位置だけ先に記録していた場合や、ログインし直した場合に再生情報の取得をやり直す
        coordinator.restartPlayback()
        startBackfillLoop()
    }

    func login() async {
        authError = nil
        do {
            let tokens = try await auth.authorize()
            await client.setTokens(tokens)
            await refreshAccount()
        } catch SpotifyAuthError.cancelled {
            // 何もしない
        } catch {
            authError = error.localizedDescription
        }
    }

    func logout() async {
        backfillTask?.cancel()
        backfillTask = nil
        await client.logout()
        account = SpotifyConfig.hasClientID ? .loggedOut : .needsClientID
    }

    /// Client ID を保存する。トークンは発行元の Client ID に紐づくので、変更時はログアウトする
    /// 保存できたら true。Spotify に一時的に繋がらない（呼び出し制限・通信の失敗）だけなら保存はできているので true
    @discardableResult
    func saveClientID(_ value: String) async -> Bool {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard SpotifyConfig.isValidClientID(trimmed) else {
            authError = "Client IDは32桁の英数字（0〜9、a〜f）です"
            return false
        }
        authError = nil
        if trimmed != SpotifyConfig.clientID {
            await client.logout()
            SpotifyConfig.clientID = trimmed
        }
        await refreshAccount()
        return SpotifyConfig.clientID == trimmed
    }

    enum StartBlocker: Equatable {
        case permissionPending
        case locationDenied
        case locationRestricted
        case reducedAccuracy
    }

    /// 位置情報の許可を確かめてから記録を始める。始められなければ理由を返す。
    /// 位置の記録はSpotifyのログインを待たずに始める（ログイン後に再生情報の取得がつながる）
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
            guard await permission.requestTemporaryFullAccuracy() else { return .reducedAccuracy }
        case .ready:
            break
        }
        coordinator.start(crossfade: AutoRecordingSettings.crossfade)
        return nil
    }

    /// アプリを終了するとき。記録を閉じ、位置情報の取得・大幅な位置変化の監視・
    /// バックグラウンドの位置情報の表示をすべて止める（Dynamic Island の表示が残らないように）。
    /// 次に開いたときにまた自動で始まる
    func applicationWillTerminate() {
        coordinator.stop()
    }

    // MARK: - 開発用

    #if DEBUG
    private(set) var isDemoPlayback = DemoSettings.isPlaybackEnabled

    /// 疑似再生（Spotify なし）に切り替える。記録はそのまま続く
    /// 切り替えはすぐ反映し（スイッチがもたつかないように）、ログイン状態の確かめ直しはあとで行う
    func setDemoPlayback(_ enabled: Bool) {
        guard enabled != isDemoPlayback else { return }
        DemoSettings.isPlaybackEnabled = enabled
        isDemoPlayback = enabled
        if enabled { DemoPlayer.shared.load(from: context) }
        coordinator.replaceSource(enabled ? DemoMusicSource()
                                  : service == .appleMusic ? AppleMusicSource() as any MusicSource : SpotifySource(client: client))
        Task { await refreshAccount() }
    }

    /// 今いるあたりにデモの記録を作る
    func makeDemoRecords() {
        DemoPlayer.shared.load(from: context)
        let center = coordinator.trail.last?.last ?? CLLocationCoordinate2D(latitude: 35.6812, longitude: 139.7671)
        DemoRecords.make(context: context, processingQueue: processingQueue, near: center)
    }

    func removeDemoRecords() {
        DemoRecords.removeAll(context: context)
    }
    #endif

    // MARK: - プレイヤー

    /// スキップ・お気に入りができるか。スコープを足す前のログインなら false（再ログインが必要）
    func canControlPlayback() async -> Bool {
        #if DEBUG
        if DemoSettings.isPlaybackEnabled { return true }
        #endif
        if service == .appleMusic { return AppleMusicCatalog.isAuthorized }
        return await client.canControlPlayback
    }

    /// 「次に再生」の曲を読めるか（Apple Music は、アプリの中で再生しているときだけ。
    /// ミュージックアプリの次に再生する曲を読む仕組みはない）
    var canReadQueue: Bool {
        #if DEBUG
        if DemoSettings.isPlaybackEnabled { return true }
        #endif
        return service == .spotify || appleMusic.isPlayingInApp
    }

    /// お気に入りを使えるか（Apple Music には、曲をお気に入りにする公開の仕組みがない）
    var canSaveTracks: Bool {
        #if DEBUG
        if DemoSettings.isPlaybackEnabled { return true }
        #endif
        return service == .spotify
    }

    /// 再生の操作。終わったらすぐ再生状態を取り直して画面に反映する。
    /// スキップした曲は「最後まで聴いた」にならないので記録されない
    func sendPlayerCommand(_ command: SpotifyAPIClient.PlayerCommand) async throws {
        #if DEBUG
        if DemoSettings.isPlaybackEnabled {
            DemoPlayer.shared.handle(command)
            coordinator.restartPlayback()
            return
        }
        #endif
        if service == .appleMusic {
            try await appleMusic.send(command)
            try? await Task.sleep(for: .milliseconds(250))
            coordinator.restartPlayback()
            return
        }
        try await client.send(command)
        // Spotify 側の反映を少し待ってから取り直す
        try? await Task.sleep(for: .milliseconds(350))
        coordinator.restartPlayback()
    }

    /// 曲の入っているアルバム（シングル）のページの中身。一度読んだアルバムは覚えておく
    func album(forTrack trackID: String) async throws -> SpotifyAlbum {
        #if DEBUG
        if DemoSettings.isPlaybackEnabled { throw SpotifyAPIError.forbidden }
        #endif
        if MusicService.of(trackID: trackID) == .appleMusic { return try await appleMusic.album(forTrack: trackID) }
        let albumID: String
        if let known = albumIDs[trackID] {
            albumID = known
        } else if let loaded = try await loadLinks(trackID: trackID).albumID {
            albumID = loaded
        } else {
            throw SpotifyAPIError.invalidResponse
        }
        return try await album(id: albumID)
    }

    /// アルバムの中身（ID から。アーティストのページから開くとき）
    func album(id albumID: String) async throws -> SpotifyAlbum {
        #if DEBUG
        if DemoSettings.isPlaybackEnabled { throw SpotifyAPIError.forbidden }
        #endif
        if MusicService.of(trackID: albumID) == .appleMusic { return try await appleMusic.album(id: albumID) }
        if let cached = albums[albumID] { return cached }
        let album = try await client.album(id: albumID)
        albums[albumID] = album
        return album
    }

    /// 曲のアーティスト（名前と ID。共演なら複数）
    func artists(ofTrack trackID: String) async -> [SpotifyArtistRef] {
        #if DEBUG
        if DemoSettings.isPlaybackEnabled { return [] }
        #endif
        if MusicService.of(trackID: trackID) == .appleMusic { return await appleMusic.artists(ofTrack: trackID) }
        var links = artistLinks[trackID]
        if links == nil { links = (try? await loadLinks(trackID: trackID))?.artists }
        return (links ?? []).map { SpotifyArtistRef(id: $0.id, name: $0.name) }
    }

    /// アーティストのページの中身。写真・人気の曲・作品は、それぞれ読めたものだけ出す
    /// （Spotify の開発者向けの制限で読めないものがあっても、ページは出す）
    func artistPage(id: String) async throws -> SpotifyArtistPage {
        #if DEBUG
        if DemoSettings.isPlaybackEnabled { throw SpotifyAPIError.forbidden }
        #endif
        if MusicService.of(trackID: id) == .appleMusic { return try await appleMusic.artistPage(id: id) }
        if let cached = artistPages[id] { return cached }
        async let profile = client.artist(id: id)
        async let top = try? client.artistTopTracks(id: id)
        async let albums = try? client.artistAlbums(id: id)
        let (name, imageURL) = try await profile
        // 人気の曲は開発者モードのアプリでは読めないことがある。そのときは検索でそのアーティストの曲を探す
        var topTracks = await top
        if topTracks?.isEmpty ?? true { topTracks = try? await client.searchTracks(byArtist: name) }
        let page = SpotifyArtistPage(id: id, name: name, imageURL: imageURL,
                                     topTracks: topTracks, albums: await albums)
        artistPages[id] = page
        return page
    }

    /// アーティストのページの上で流す短い映像（Apple Music のアーティストだけ。Spotify からは読めない）
    func artistMotionVideo(id: String) async -> URL? {
        guard MusicService.of(trackID: id) == .appleMusic else { return nil }
        return await appleMusic.artistMotionVideo(id: id)
    }

    /// 曲を並べて、そのうちの1曲から再生する（アーティストの人気の曲）
    func play(tracks: [TrackInfo], from index: Int) async throws {
        if tracks.first?.source == .appleMusic {
            try await appleMusic.play(trackIDs: tracks.map(\.id), from: index)
            try? await Task.sleep(for: .milliseconds(350))
            coordinator.restartPlayback()
            return
        }
        try await client.play(trackIDs: tracks.map(\.id), from: index)
        try? await Task.sleep(for: .milliseconds(350))
        coordinator.restartPlayback()
    }

    /// アルバムの曲を再生する（その曲からアルバムの順に流れる）。聴いていた曲は最後まで聴いていないので記録されない
    /// - Parameter shuffle: nil ならシャッフルはそのまま。true・false なら切り替えてから再生する
    ///   （ミュージックアプリと同じく、「再生」は順に、シャッフルのボタンはばらばらに流す）
    func play(album: SpotifyAlbum, fromTrack trackID: String, shuffle: Bool? = nil) async throws {
        if MusicService.of(trackID: album.id) == .appleMusic {
            try await appleMusic.play(album: album, fromTrack: trackID, shuffle: shuffle)
            try? await Task.sleep(for: .milliseconds(350))
            coordinator.restartPlayback()
            return
        }
        if let shuffle { try await client.setShuffle(shuffle) }
        try await client.play(albumID: album.id, fromTrack: trackID)
        try? await Task.sleep(for: .milliseconds(350))
        coordinator.restartPlayback()
    }

    // MARK: - ミュージックのタブ（Apple Music。どれもアプリの中のプレイヤーで鳴らす）

    /// 曲を1曲再生する（検索の結果から）
    func playAppleMusicSong(id: String) async throws {
        try await appleMusic.play(trackIDs: [id], from: 0)
        await playbackStartedInApp()
    }

    /// プレイリストをその曲から再生する
    func playPlaylist(id: String, from index: Int, shuffle: Bool) async throws {
        try await appleMusic.playPlaylist(id: id, from: index, shuffle: shuffle)
        await playbackStartedInApp()
    }

    /// ステーションを再生する
    func playStation(id: String) async throws {
        try await appleMusic.playStation(id: id)
        await playbackStartedInApp()
    }

    private func playbackStartedInApp() async {
        try? await Task.sleep(for: .milliseconds(350))
        coordinator.restartPlayback()
    }

    /// 「次に再生」の index 番目の曲を再生する。Spotify にはキューの曲を指定して再生する仕組みがないので、
    /// その曲まで次の曲へ送る（ミュージックアプリと同じく、間の曲は飛ばす。聴いている途中の曲と飛ばした曲は
    /// 最後まで聴いていないので記録されない）
    func playQueueItem(at index: Int) async throws {
        #if DEBUG
        if DemoSettings.isPlaybackEnabled {
            for _ in 0...index { DemoPlayer.shared.handle(.next) }
            coordinator.restartPlayback()
            return
        }
        #endif
        if service == .appleMusic {
            try await appleMusic.playQueueItem(at: index)
            try? await Task.sleep(for: .milliseconds(250))
            coordinator.restartPlayback()
            return
        }
        for _ in 0...index {
            try await client.send(.next)
            // 続けて送りすぎると Spotify が取りこぼすので、少し間を空ける
            try? await Task.sleep(for: .milliseconds(250))
        }
        // Spotify 側の反映を少し待ってから取り直す（取り直しが遅れて見えるだけのときに送り足すと行き過ぎるので、
        // 確かめて送り足すことはしない）
        try? await Task.sleep(for: .milliseconds(350))
        coordinator.restartPlayback()
    }

    func queue() async throws -> [TrackInfo] {
        #if DEBUG
        if DemoSettings.isPlaybackEnabled { return DemoPlayer.shared.upNext }
        #endif
        if service == .appleMusic { return appleMusic.upNext() ?? [] }
        return try await client.queue()
    }

    /// Spotify が今鳴らしている機器の名前
    func playbackDeviceName() async throws -> String? {
        #if DEBUG
        if DemoSettings.isPlaybackEnabled { return UIDevice.current.name }
        #endif
        if service == .appleMusic { return appleMusic.outputDeviceName() }
        return try await client.playbackDeviceName()
    }

    /// その曲のサービス（Spotify・ミュージック）でその曲を開く URL。
    /// Spotify は、曲のページを開くとその曲を再生し始めてしまう（今聴いている曲が止まる）ので、
    /// 曲を選んだ状態のアルバムのページにする。アルバムが分からなければ曲のページ
    func pageURL(trackID: String) async -> URL? {
        if MusicService.of(trackID: trackID) == .appleMusic { return await appleMusic.songURL(id: trackID) }
        guard let trackURL = SpotifyBrand.trackURL(trackID: trackID) else { return nil }
        if let albumID = albumIDs[trackID] { return SpotifyBrand.albumURL(albumID: albumID, trackID: trackID) }
        guard let links = try? await loadLinks(trackID: trackID), let albumID = links.albumID else { return trackURL }
        return SpotifyBrand.albumURL(albumID: albumID, trackID: trackID) ?? trackURL
    }

    private func loadLinks(trackID: String) async throws -> (albumID: String?, artists: [(id: String, name: String)]) {
        let links = try await client.trackLinks(trackID: trackID)
        if let albumID = links.albumID { albumIDs[trackID] = albumID }
        artistLinks[trackID] = links.artists
        return links
    }

    func isSaved(trackID: String) async throws -> Bool {
        #if DEBUG
        if DemoSettings.isPlaybackEnabled { return DemoPlayer.shared.isSaved(trackID) }
        #endif
        guard MusicService.of(trackID: trackID) == .spotify, service == .spotify else { throw AppleMusicError.unsupported }
        return try await client.isSaved(trackID: trackID)
    }

    func setSaved(_ saved: Bool, trackID: String) async throws {
        #if DEBUG
        if DemoSettings.isPlaybackEnabled {
            DemoPlayer.shared.setSaved(saved, trackID: trackID)
            return
        }
        #endif
        guard service == .spotify else { throw AppleMusicError.unsupported }
        try await client.setSaved(saved, trackID: trackID)
    }

    /// ルートを道に沿って補正するか
    func setRoadMatching(_ enabled: Bool) {
        isRoadMatchingEnabled = enabled
        processingQueue.setRoadMatching(enabled: enabled)
    }

    /// 電車の区間を線路に合わせるか
    private(set) var isRailMatchingEnabled = RailMatchingSettings.isEnabled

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

    /// 設定画面から Client ID を入れ直す
    func changeClientID() async {
        backfillTask?.cancel()
        backfillTask = nil
        await client.logout()
        account = .needsClientID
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
