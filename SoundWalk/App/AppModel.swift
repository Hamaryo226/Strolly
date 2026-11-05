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
        queue.recoverLeftovers()
        Self.removeSpotifyLeftovers()
        // iOSに位置の変化で再起動されたときは画面が出ないので、ここで記録を再開する
        Task {
            await refreshAccount()
            await resumeRecordingIfNeeded()
        }
    }

    /// 以前の版で Spotify に使っていた、端末に残ったログイン情報（Keychain）と設定を消す
    private static func removeSpotifyLeftovers() {
        let tokens: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                     kSecAttrService as String: "SoundWalk.Spotify"]
        SecItemDelete(tokens as CFDictionary)
        for key in ["spotifyClientID", "musicService", "recentlyPlayedCursor", "recentlyPlayedFloor",
                    "estimatedDuplicatesRemoved_v2"] {
            UserDefaults.standard.removeObject(forKey: key)
        }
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

    func refreshAccount() async {
        #if DEBUG
        if DemoSettings.isPlaybackEnabled {
            account = .ready
            coordinator.restartPlayback()
            return
        }
        #endif
        // ミュージックへのアクセスが許可されていれば使える
        if MusicAuthorization.currentStatus == .authorized {
            account = .ready
            await appleMusic.refreshSubscription()
            // ミュージックのタブを開いたとき、読み込み中を出さずにすぐ出せるよう、裏で先に読んでおく
            MusicPageCache.shared.warmUp()
            Task { await repairAppleMusicArtwork() }
            coordinator.restartPlayback()
        } else {
            account = .needsMusicAccess
        }
    }

    /// ミュージックへのアクセスの許可を求める
    func requestMusicAccess() async {
        let status = await MusicAuthorization.request()
        if status == .denied || status == .restricted {
            authError = "ミュージックへのアクセスが許可されていません。設定 > Strolly でオンにしてください。"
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
    func makeDemoRecords() {
        DemoPlayer.shared.load(from: context)
        let center = coordinator.trail.last?.last ?? CLLocationCoordinate2D(latitude: 35.6812, longitude: 139.7671)
        DemoRecords.make(context: context, processingQueue: processingQueue, near: center)
    }

    func removeDemoRecords() {
        DemoRecords.removeAll(context: context)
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

    /// 「次に再生」の曲を読めるか
    var canReadQueue: Bool {
        #if DEBUG
        if DemoSettings.isPlaybackEnabled { return true }
        #endif
        return AppleMusicCatalog.isAuthorized
    }

    /// 再生・一時停止を押した直後の見た目（プレイヤーの状態が追いつくまで、押した方を先に出す）
    private(set) var playingOverride: Bool?
    @ObservationIgnored private var commandChain: Task<Void, Never>?
    @ObservationIgnored private var overrideReset: Task<Void, Never>?
    /// 操作のあとに再生状態を取り直す（続けて操作したときは、最後の操作のあとに1回だけ）
    @ObservationIgnored private var playbackRefresh: Task<Void, Never>?

    /// 画面に出す「再生中か」（押した直後は押した方）
    var isPlayingShown: Bool { playingOverride ?? coordinator.nowPlaying?.isPlaying ?? false }

    /// ボタンからの再生の操作。押した順に1つずつ送り、前の操作が済むまでボタンを止めない（続けて押しても取りこぼさない）。
    /// 再生・一時停止は、押したらすぐ見た目を変える。失敗したら上からの知らせで伝える
    func queuePlayerCommand(_ command: PlayerCommand) {
        switch command {
        case .play: setPlayingOverride(true)
        case .pause: setPlayingOverride(false)
        default: break
        }
        let previous = commandChain
        commandChain = Task {
            await previous?.value
            do {
                try await sendPlayerCommand(command)
            } catch {
                playingOverride = nil
                TopBanner.shared.report(error)
            }
        }
    }

    /// 押した直後の見た目は、プレイヤーの状態が追いついたら（追いつかなければ2秒で）やめる
    private func setPlayingOverride(_ playing: Bool) {
        playingOverride = playing
        overrideReset?.cancel()
        overrideReset = Task {
            for _ in 0..<20 {
                try? await Task.sleep(for: .milliseconds(100))
                if Task.isCancelled { return }
                if coordinator.nowPlaying?.isPlaying == playing { break }
            }
            if !Task.isCancelled { playingOverride = nil }
        }
    }

    /// 再生の操作。終わったら少しして再生状態を取り直して画面に反映する（取り直すのは待たずに次の操作へ進む。
    /// シークバーを続けて動かしたときなどに、操作が待たされないように）。
    /// スキップした曲は「最後まで聴いた」にならないので記録されない
    func sendPlayerCommand(_ command: PlayerCommand) async throws {
        #if DEBUG
        if DemoSettings.isPlaybackEnabled {
            DemoPlayer.shared.handle(command)
            coordinator.restartPlayback()
            return
        }
        #endif
        try await appleMusic.send(command)
        playbackRefresh?.cancel()
        playbackRefresh = Task {
            try? await Task.sleep(for: .milliseconds(250))
            if !Task.isCancelled { coordinator.restartPlayback() }
        }
    }

    /// 曲の入っているアルバム（シングル）のページの中身。一度読んだアルバムは覚えておく
    func album(forTrack trackID: String) async throws -> MusicAlbum {
        #if DEBUG
        if DemoSettings.isPlaybackEnabled { throw AppleMusicError.unsupported }
        #endif
        guard MusicLinks.isCatalogID(trackID) else { throw AppleMusicError.unsupported }
        return try await appleMusic.album(forTrack: trackID)
    }

    /// アルバムの中身（ID から。アーティストのページから開くとき）
    func album(id albumID: String) async throws -> MusicAlbum {
        #if DEBUG
        if DemoSettings.isPlaybackEnabled { throw AppleMusicError.unsupported }
        #endif
        guard MusicLinks.isCatalogID(albumID) else { throw AppleMusicError.unsupported }
        return try await appleMusic.album(id: albumID)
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
        if DemoSettings.artistAppearance?.id == id {
            guard let artwork = await ArtistMotionArtworkClient.shared.artwork(id: id, storefront: "jp") else {
                throw AppleMusicError.unsupported
            }
            return ArtistPageContent(id: id, name: artwork.name ?? "アーティスト", imageURL: artwork.imageURL,
                                     topTracks: [], albums: [])
        }
        if DemoSettings.isPlaybackEnabled { throw AppleMusicError.unsupported }
        #endif
        guard MusicLinks.isCatalogID(id) else { throw AppleMusicError.unsupported }
        return try await appleMusic.artistPage(id: id)
    }

    /// アーティストのページの上で流す短い映像
    func artistMotionVideo(id: String) async -> URL? {
        guard MusicLinks.isCatalogID(id) else { return nil }
        return await appleMusic.artistMotionVideo(id: id)
    }

    func artistHeroArtwork(id: String) async -> ArtistMotionArtworkClient.Artwork? {
        guard MusicLinks.isCatalogID(id) else { return nil }
        return await appleMusic.artistHeroArtwork(id: id)
    }

    /// 曲を並べて、そのうちの1曲から再生する（アーティストの人気の曲）
    /// - Parameter shuffle: nil ならシャッフルはそのまま。true・false なら切り替えてから再生する
    func play(tracks: [TrackInfo], from index: Int, shuffle: Bool? = nil) async throws {
        try await appleMusic.play(trackIDs: tracks.map(\.id), from: index, shuffle: shuffle)
        try? await Task.sleep(for: .milliseconds(350))
        coordinator.restartPlayback()
    }

    /// アルバムの曲を再生する（その曲からアルバムの順に流れる）。聴いていた曲は最後まで聴いていないので記録されない
    /// - Parameter shuffle: nil ならシャッフルはそのまま。true・false なら切り替えてから再生する
    ///   （ミュージックアプリと同じく、「再生」は順に、シャッフルのボタンはばらばらに流す）
    func play(album: MusicAlbum, fromTrack trackID: String, shuffle: Bool? = nil) async throws {
        try await appleMusic.play(album: album, fromTrack: trackID, shuffle: shuffle)
        try? await Task.sleep(for: .milliseconds(350))
        coordinator.restartPlayback()
    }

    // MARK: - ミュージックのタブ（Apple Music。どれもアプリの中のプレイヤーで鳴らす）

    /// 曲を1曲再生する（検索の結果から）
    func playAppleMusicSong(id: String) async throws {
        try await appleMusic.playSong(id: id)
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

    /// 「次に再生」の index 番目の曲を再生する（ミュージックアプリと同じく、間の曲は飛ばす。聴いている途中の曲と
    /// 飛ばした曲は最後まで聴いていないので記録されない）
    func playQueueItem(at index: Int) async throws {
        #if DEBUG
        if DemoSettings.isPlaybackEnabled {
            for _ in 0...index { DemoPlayer.shared.handle(.next) }
            coordinator.restartPlayback()
            return
        }
        #endif
        try await appleMusic.playQueueItem(at: index)
        try? await Task.sleep(for: .milliseconds(250))
        coordinator.restartPlayback()
    }

    func queue() async throws -> [TrackInfo] {
        #if DEBUG
        if DemoSettings.isPlaybackEnabled { return DemoPlayer.shared.upNext }
        #endif
        return await appleMusic.upNext()
    }

    /// 今鳴っている曲（プレイヤーから直に。記録の側の nowPlaying が追いつく前に使う）。疑似再生のときは nil
    func currentTrackPreview() -> TrackInfo? {
        #if DEBUG
        if DemoSettings.isPlaybackEnabled { return nil }
        #endif
        return MusicAuthorization.currentStatus == .authorized ? appleMusic.currentTrackPreview() : nil
    }

    /// 「次に再生」の、問い合わせずにすぐ出せる分（ジャケットは覚えている分だけ）
    func queueNow() -> [TrackInfo] {
        #if DEBUG
        if DemoSettings.isPlaybackEnabled { return DemoPlayer.shared.upNext }
        #endif
        return appleMusic.upNextNow()
    }

    /// 今鳴らしている機器の名前
    func playbackDeviceName() async throws -> String? {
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

    /// 地図で開いてほしい日（記録の一覧の「地図で開く」。地図の画面が受け取って記録閲覧モードで出し、nil に戻す）
    var mapDayRequest: Date?

    /// 曲の記録を消す
    func deletePlays(_ plays: [TrackPlayRecord]) {
        for play in plays { context.delete(play) }
        try? context.save()
        RecordChanges.shared.changed(deleted: true)
    }

    /// その日の記録をすべて消す（曲・歩いた位置・再生状態）
    func deleteDay(_ day: Date) {
        let start = Calendar.current.startOfDay(for: day)
        guard let end = Calendar.current.date(byAdding: .day, value: 1, to: start) else { return }
        try? context.delete(model: TrackPlayRecord.self, where: #Predicate { $0.observedAt >= start && $0.observedAt < end })
        try? context.delete(model: LocationSample.self, where: #Predicate { $0.timestamp >= start && $0.timestamp < end })
        try? context.delete(model: PlaybackSnapshotRecord.self,
                            where: #Predicate { $0.observedAt >= start && $0.observedAt < end })
        try? context.save()
        RecordChanges.shared.changed(deleted: true)
        if Calendar.current.isDateInToday(start) { coordinator.reloadTodayTrail() }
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
