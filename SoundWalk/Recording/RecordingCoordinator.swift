import CoreLocation
import Foundation
import Observation
import SoundWalkCore
import SwiftData
import UIKit

/// 記録セッションの統括。位置情報と再生情報を受け取り、PlaybackTracker の判定結果を SwiftData に保存する。
///
/// 常時記録なので、セッションは「アプリが記録を続けていた1回分」（起動・再起動ごとに1つ）。
/// 完走が確定した再生は `pending` で保存して ProcessingQueue に渡し、
/// 位置情報との突き合わせが終わったものから processed になる。
@MainActor
@Observable
final class RecordingCoordinator {
    private(set) var isRecording = false
    private(set) var nowPlaying: NowPlaying?
    /// 最後に取れた再生状態（プレイヤー画面の再生位置の表示に使う）
    private(set) var lastSnapshot: PlaybackSnapshot?
    private(set) var lastError: String?

    /// 再生中で位置を連続で取っているか（何も再生していない間は止めている）
    private(set) var isLocating = true
    private(set) var isPausedAtHome = false
    private var recordingCrossfade: TimeInterval = 0
    /// 今日歩いた軌跡（地図に薄く描く）。間が空いたところで分ける
    @ObservationIgnored private var trail = RecordingTrail(limit: RecordingCoordinator.maxTrailPoints, gap: RecordingCoordinator.trailGap)
    private(set) var displayTrail: [RecordingTrailStroke] = []

    private let context: ModelContext
    private let inputWriter: RecordingInputWriter
    @ObservationIgnored private var inputRevision = 0
    @ObservationIgnored private var submittedInputRevision = 0
    @ObservationIgnored private var committedInputRevision = 0
    @ObservationIgnored private var observedInputSaves = 0
    @ObservationIgnored private var inputSaveError: String?
    @ObservationIgnored private var pendingLocationSave: Task<Void, Never>?
    private var source: any MusicSource
    private let processingQueue: ProcessingQueue
    private let locationRecorder: LocationRecorder
    private let checkpoints: RecordingCheckpoints
    private var tracker: PlaybackTracker?
    private var session: RecordingSession?
    private var locationTask: Task<Void, Never>?
    private let playbackSampler = PlaybackSampler()
    /// 再生状態が届かなくなっていないか見張る
    private var watchdogTask: Task<Void, Never>?
    /// 最後に再生状態が届いた時刻
    private var lastSnapshotReceivedAt = Date()
    /// これだけ再生状態が届かなければ（アプリが止まっていた・ミュージックから読めない）、再生しているか分からないので
    /// 位置を取り続ける（取らずにいると、オフラインで聴いた曲のルートが残らない）
    private let unknownPlaybackAfter: TimeInterval = 40
    /// これより長く届かなければ（飛行機・長い圏外）、位置を取り続けるのをやめて眠る（電池のため）
    private let giveUpUnknownAfter: TimeInterval = 30 * 60
    private var lastSnapshotWasIdle = false
    /// 最後に残した再生状態（残す間隔を決める）
    private var lastStoredSnapshot: PlaybackSnapshot?
    private var lastPlayingAt: Date?
    /// 再生状態が変わらない間にも、受け取った位置はここまでに保存する。
    private static let locationSaveInterval: Duration = .seconds(30)

    /// 何も再生しなくなってから位置の取得を止めるまで（一時停止をはさんでもすぐには止めない）
    private let preciseHoldInterval: TimeInterval = 60
    /// 軌跡を分ける間隔
    private static let trailGap: TimeInterval = 120
    private static let maxTrailPoints = 5000

    init(context: ModelContext, source: any MusicSource, processingQueue: ProcessingQueue,
         locationRecorder: LocationRecorder) {
        self.context = context
        self.inputWriter = RecordingInputWriter(container: context.container)
        self.source = source
        self.processingQueue = processingQueue
        self.locationRecorder = locationRecorder
        checkpoints = RecordingCheckpoints { [weak locationRecorder] in locationRecorder?.refreshFix() }
        HomePresence.shared.onChange = { [weak self] in self?.homePresenceChanged() }
        locationRecorder.onFix = { HomePresence.shared.observe($0) }
        processingQueue.prepareLocationInputs = { [weak self] in
            guard let self else { return }
            try await self.flushInputs()
        }
    }

    func start(crossfade: TimeInterval) {
        guard !isRecording else { return }
        recordingCrossfade = crossfade
        isPausedAtHome = HomePresence.shared.pausesRecording
        let now = Date()
        let session = RecordingSession(startedAt: now)
        context.insert(session)
        self.session = session
        tracker = PlaybackTracker(recordingStartedAt: now, config: TrackerConfig(crossfade: crossfade))
        isRecording = true
        lastError = nil
        lastStoredSnapshot = nil
        lastSnapshotWasIdle = false
        // 起動時点で再生中かもしれないので高精度から始め、何も再生していなければ落とす
        lastPlayingAt = now
        isLocating = true
        locationRecorder.onWake = { [weak self] in self?.woke() }
        loadTodayTrail()

        let locations = locationRecorder.start(active: !isPausedAtHome)
        setLocating(!isPausedAtHome)
        if isPausedAtHome { HomePresence.shared.refreshHomeState(reusingRecent: true) }
        locationTask = Task { [weak self] in
            for await batch in locations {
                self?.record(batch)
            }
        }

        startPlayback()
        startWatchdog()
        save()
        AppEventLog.record("recordingStarted")
    }

    /// 再生状態が届かない間は、再生しているか分からないので位置を取り続ける。
    /// 届くようになったら、いつもどおり再生状態で切り替える（何も再生していなければ1分後に止める）
    private func startWatchdog() {
        watchdogTask?.cancel()
        lastSnapshotReceivedAt = Date()
        watchdogTask = Task { [weak self] in
            var lastTick = Date()
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(10)) }
                catch { return }
                // 10秒ごとのはずが大きく空いた＝その間 iOS に眠らされていた（開発用のログに残す）
                let slept = Date().timeIntervalSince(lastTick) - 10
                if slept > 50 { AppEventLog.record("suspended", "seconds=\(Int(slept))") }
                lastTick = Date()
                self?.recordActivityIfDue()
                // 開いたまま日付が変わったとき（位置が来なくても）前の日の足跡を消す
                self?.refreshTrailIfNewDay()
                guard let self, self.isRecording, self.lastError == nil else { continue }
                let now = Date()
                let silent = now.timeIntervalSince(self.lastSnapshotReceivedAt)
                guard silent > self.unknownPlaybackAfter else { continue }
                if silent > self.giveUpUnknownAfter {
                    if self.isLocating { self.setLocating(false) }
                    continue
                }
                self.lastPlayingAt = now
                if !self.isLocating { self.setLocating(true) }
            }
        }
    }

    /// 再生情報の取得元を差し替える（開発用の疑似再生の切り替え）
    func replaceSource(_ source: any MusicSource) {
        self.source = source
        restartPlayback()
    }

    /// 記録中に位置情報の許可が「常に」へ変わったとき
    /// 位置情報の取り方（開発用の表示）
    var locationDiagnostics: String { locationRecorder.diagnostics }

    func locationAuthorizationChanged() {
        guard isRecording else { return }
        // 「常に」になったら、Dynamic Island に表示を出さない取り方へ切り替え、移動で起こしてもらう監視も始める
        locationRecorder.authorizationChanged()
    }

    /// ログインし直したときなど、再生情報の取得だけをやり直す（位置の記録は続けたまま）
    func restartPlayback() {
        guard isRecording else { return }
        lastError = nil
        startPlayback()
    }

    private func startPlayback() {
        playbackSampler.start(source: source) { [weak self] in self?.handle($0) }
    }

    /// 操作後の1回分を現在の監視に予約する。
    func refreshPlayback(after delay: DispatchTimeInterval = .nanoseconds(0)) {
        playbackSampler.refresh(after: delay)
    }

    func stop() {
        guard isRecording else { return }
        playbackSampler.stop()
        locationTask?.cancel()
        watchdogTask?.cancel()
        watchdogTask = nil
        checkpoints.reset()
        locationTask = nil
        locationRecorder.stop()
        flushWhenBackgrounding()
        endWakeTask()
        AppEventLog.record("recordingStopped")

        let now = Date()
        if !HomePresence.shared.pausesRecording, let events = tracker?.finish(at: now) { apply(events) }
        session?.endedAt = now
        if let sessionID = session?.id {
            processingQueue.flush(sessionID: sessionID)
        }
        tracker = nil
        session = nil
        nowPlaying = nil
        lastSnapshot = nil
        isRecording = false
        save()
    }

    // MARK: - 電池の調査用の記録

    /// 1時間ごとに、その間に動いた回数を移動ログに残す（どの処理が裏で電池を使っているかを実機で確かめる）
    private struct Activity {
        var since = Date()
        var locations = 0
        var snapshots = 0
        var saves = 0
        /// 前面・裏・位置を取っていた時間（秒。10秒ごとに足す）
        var foreground: TimeInterval = 0
        var background: TimeInterval = 0
        var locating: TimeInterval = 0
    }
    private var activity = Activity()
    private var activityTickAt = Date()

    private func recordActivityIfDue() {
        let now = Date()
        // 眠らされていた間は数えない（10秒ごとの見張りの間隔より大きく空いた分）
        let elapsed = min(now.timeIntervalSince(activityTickAt), 15)
        activityTickAt = now
        if UIApplication.shared.applicationState == .background {
            activity.background += elapsed
        } else {
            activity.foreground += elapsed
        }
        if isLocating { activity.locating += elapsed }
        guard now.timeIntervalSince(activity.since) >= 3600 else { return }
        AppEventLog.record("activity", "minutes=\(Int(now.timeIntervalSince(activity.since) / 60))"
            + " awakeFg=\(Int(activity.foreground)) awakeBg=\(Int(activity.background)) locating=\(Int(activity.locating))"
            + " locations=\(activity.locations) snapshots=\(activity.snapshots) saves=\(activity.saves)"
            + " lowPower=\(ProcessInfo.processInfo.isLowPowerModeEnabled)")
        activity = Activity(since: now)
    }

    // MARK: - 精度の切り替え

    private func setLocating(_ locating: Bool) {
        let locating = locating && !HomePresence.shared.pausesRecording
        guard isLocating != locating || locationRecorder.isActive != locating else { return }
        isLocating = locating
        locationRecorder.setActive(locating)
        AppEventLog.record("locating", locating ? "on" : "off")
    }

    /// 自宅の出入りで保存するセッションを分ける。在宅前後の位置が1本の線でつながらないようにする。
    private func homePresenceChanged() {
        let paused = HomePresence.shared.pausesRecording
        guard isRecording, paused != isPausedAtHome else { return }
        if !isPausedAtHome, let events = tracker?.finish(at: Date()) { apply(events) }
        session?.endedAt = Date()
        if let id = session?.id { processingQueue.flush(sessionID: id) }
        let next = RecordingSession(startedAt: Date())
        context.insert(next)
        session = next
        tracker = PlaybackTracker(recordingStartedAt: next.startedAt, config: TrackerConfig(crossfade: recordingCrossfade))
        lastStoredSnapshot = nil
        lastSnapshotWasIdle = false
        trail.endLine()
        startsNewTrailLine = true
        checkpoints.reset()
        isPausedAtHome = paused
        setLocating(!paused)
        save()
    }

    /// 前面に出たとき。裏で起こされて始めた位置の連続取得を、前面でかけ直す
    func appBecameActive(refreshPlayback: Bool, reloadTrail: Bool) {
        loadTodayTrail(force: reloadTrail && trailRead == nil)
        renderTrailIfNeeded()
        guard isRecording else { return }
        HomePresence.shared.refreshHomeState()
        locationRecorder.restartInForeground()
        // 裏にいた間に曲が変わっていても、次の読み取り（2秒ごと）を待たずにすぐ今の曲を読む
        if lastError != nil { restartPlayback() }
        else if refreshPlayback { self.refreshPlayback() }
    }

    func appNoLongerActive() {
        cancelTrailRender()
    }

    private func updatePrecision(with snapshot: PlaybackSnapshot) {
        if snapshot.content != nil && snapshot.isPlaying {
            lastPlayingAt = snapshot.observedAt
            if !isLocating { setLocating(true) }
        } else if isLocating,
                  snapshot.observedAt.timeIntervalSince(lastPlayingAt ?? .distantPast) > preciseHoldInterval {
            setLocating(false)
        }
    }

    // MARK: - 眠っている間に起こされたとき

    private var wakeTask: UIBackgroundTaskIdentifier = .invalid

    /// 位置の取得を止めて眠っている間に、大きく移動してiOSに起こされた。
    /// すぐに再生状態を確かめ、再生中なら位置の取得を再開する（確かめ終わるまで眠らないよう時間をもらう）
    private func woke() {
        guard isRecording, wakeTask == .invalid else { return }
        AppEventLog.record("woke")
        wakeTask = UIApplication.shared.beginBackgroundTask(withName: "CheckPlayback") { [weak self] in
            self?.endWakeTask()
        }
        refreshPlayback()  // 次の周期を待たずにすぐ確かめる
    }

    private func endWakeTask() {
        guard wakeTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(wakeTask)
        wakeTask = .invalid
    }

    // MARK: - 軌跡

    /// 日付が変わっていたら、今日の軌跡を読み直す（前の日の足跡を今日の地図に残さない）。
    /// 記録はずっと続くので、日をまたいでも記録を始め直さない。前面に戻ったときにも呼ぶ
    func refreshTrailIfNewDay() {
        guard let trailDay, Calendar.current.dateInterval(of: .day, for: .now) != trailDay else { return }
        loadTodayTrail()
        WidgetBridge.refreshCountsIfNeeded()
    }

    @ObservationIgnored private var trailDay: DateInterval?
    @ObservationIgnored private var trailHasLoadedHistory = false
    @ObservationIgnored private var trailRead: TrailRead?
    @ObservationIgnored private var startsNewTrailLine = false

    /// ストアの読み出しを予約したあとに届いた位置。保存の順序や線を分ける指示もこの順で反映する。
    private struct TrailRead {
        struct Update {
            let point: TimedCoordinate
            let startsNewLine: Bool
        }

        let id = UUID()
        var updates: ArraySlice<Update> = []

        mutating func append(_ point: TimedCoordinate, startsNewLine: Bool, limit: Int) {
            updates.append(Update(point: point, startsNewLine: startsNewLine))
            if updates.count > limit {
                updates.removeFirst()
                if updates.startIndex >= limit { updates = Array(updates)[...] }
            }
        }
    }

    /// 今日の軌跡を読み直す（記録を消したとき）
    func reloadTodayTrail(clearDisplayed: Bool = false) {
        loadTodayTrail(force: true, clearDisplayed: clearDisplayed)
    }

    private func loadTodayTrail(force: Bool = false, clearDisplayed: Bool = false) {
        guard let day = Calendar.current.dateInterval(of: .day, for: .now) else { return }
        let newDay = trailDay != day
        if force || newDay || clearDisplayed {
            cancelTrailRender()
            trailRead = nil
            trailHasLoadedHistory = false
        }

        if newDay || clearDisplayed {
            trail = RecordingTrail(limit: Self.maxTrailPoints, gap: Self.trailGap)
            if !displayTrail.isEmpty { displayTrail = [] }
        }
        trailDay = day
        // 記録・保存には表示用の履歴が不要。地図を開いたときだけ読み込む。
        guard trailViewers > 0, UIApplication.shared.applicationState == .active,
              !trailHasLoadedHistory, trailRead == nil else { return }
        cancelTrailRender()
        let read = TrailRead()
        trailRead = read
        // 読み出しをキューに入れた後の位置は、上のメモリ側の更新にだけ記録する。
        inputWriter.readTrail(day: day, limit: Self.maxTrailPoints, gap: Self.trailGap) { [weak self] loaded in
            self?.finishTrailRead(id: read.id, day: day, loaded: loaded)
        }
    }

    #if DEBUG
    func latestTrailCoordinate() async -> CLLocationCoordinate2D? {
        guard let day = Calendar.current.dateInterval(of: .day, for: .now) else { return nil }
        if trailDay == day, trailHasLoadedHistory { return trail.segments.last?.points.last?.clCoordinate }
        return await withCheckedContinuation { continuation in
            inputWriter.readTrail(day: day, limit: 1, gap: Self.trailGap) { loaded in
                continuation.resume(returning: loaded?.segments.last?.points.last?.clCoordinate)
            }
        }
    }
    #endif

    private func finishTrailRead(id: UUID, day: DateInterval, loaded: RecordingTrail?) {
        guard let read = trailRead, read.id == id else { return }
        trailRead = nil
        guard Calendar.current.dateInterval(of: .day, for: .now) == day else {
            loadTodayTrail()
            return
        }
        if var loaded {
            for update in read.updates {
                if update.startsNewLine { loaded.endLine() }
                loaded.append(update.point)
            }
            if startsNewTrailLine { loaded.endLine() }
            trail = loaded
            trailHasLoadedHistory = true
        }
        requestTrailRender()
    }

    /// ウィジェットに最後に渡した今の曲
    private var widgetSentNowPlaying: NowPlaying?
    @ObservationIgnored private var trailRenderTask: Task<Void, Never>?
    @ObservationIgnored private var trailRenderGeneration = 0
    @ObservationIgnored private var trailNeedsRender = false
    @ObservationIgnored private var trailViewers = 0

    /// 表示中の地図の .task から呼ぶ。離れたらキャンセルされ、最後の地図を閉じたとき表示用の計算を止める。
    func observeTrailWhileVisible() async {
        guard !Task.isCancelled else { return }
        let (stream, continuation) = AsyncStream<Void>.makeStream()
        trailViewers += 1
        defer {
            continuation.finish()
            trailViewers -= 1
            if trailViewers == 0 { cancelTrailRender() }
        }
        loadTodayTrail()
        renderTrailIfNeeded()
        for await _ in stream {}
    }

    private func cancelTrailRender() {
        guard let task = trailRenderTask else { return }
        trailRenderGeneration &+= 1
        task.cancel()
        trailRenderTask = nil
        trailNeedsRender = true
    }

    private func requestTrailRender() {
        trailNeedsRender = true
        renderTrailIfNeeded()
    }

    private func renderTrailIfNeeded() {
        guard trailNeedsRender, trailRenderTask == nil, trailRead == nil, trailViewers > 0,
              UIApplication.shared.applicationState == .active else { return }
        let segments = trail.segments
        let previous = displayTrail
        let generation = trailRenderGeneration
        trailNeedsRender = false
        let worker = Task.detached(priority: .utility) {
            try RecordingTrailStroke.update(segments, reusing: previous)
        }
        trailRenderTask = Task { [weak self] in
            let result = await withTaskCancellationHandler { try? await worker.value } onCancel: { worker.cancel() }
            guard let self, let result, generation == self.trailRenderGeneration, !Task.isCancelled else { return }
            self.trailRenderTask = nil
            if self.trailViewers == 0 || UIApplication.shared.applicationState != .active {
                self.trailNeedsRender = true
            } else if result != self.displayTrail {
                self.displayTrail = result
            }
            self.renderTrailIfNeeded()
        }
    }

    private func appendTrailPoint(_ point: TimedCoordinate) {
        let startsNewLine = startsNewTrailLine
        startsNewTrailLine = false
        // 初めて地図を開くまでは、保存に渡した位置の表示用コピーを持たない。
        guard trailHasLoadedHistory || trailRead != nil || trailViewers > 0 else { return }
        trailRead?.append(point, startsNewLine: startsNewLine, limit: Self.maxTrailPoints)
        let geometryRevision = trail.geometryRevision
        trail.append(point)
        if trail.geometryRevision != geometryRevision { requestTrailRender() }
    }

    // MARK: - 入力処理

    private func record(_ locations: [CLLocation]) {
        activity.locations += locations.count
        guard let first = locations.first, !HomePresence.shared.pausesRecording, let session else { return }
        let now = Date()
        if trailDay.map({ !($0.start <= now && now < $0.end) }) ?? true {
            loadTodayTrail()
        }
        if locations.count == 1 {
            let fix = Self.fix(first)
            stageInput(.location(session.id, fix))
            didStageLocation(fix.point, sessionID: session.id)
        } else {
            let fixes = locations.map(Self.fix)
            let firstRevision = inputRevision + 1
            inputRevision += fixes.count
            inputWriter.stageLocations(fixes, sessionID: session.id, firstRevision: firstRevision) { [weak self] result in
                self?.didWriteInputs(result)
            }
            for fix in fixes { didStageLocation(fix.point, sessionID: session.id) }
        }
        scheduleLocationSave()
    }

    private static func fix(_ location: CLLocation) -> RecordingInputWriter.Fix {
        let coordinate = location.coordinate
        let point = TimedCoordinate(timestamp: location.timestamp,
                                    coordinate: GeoPoint(latitude: coordinate.latitude, longitude: coordinate.longitude))
        return .init(point: point, accuracy: location.horizontalAccuracy, speed: location.speed)
    }

    private func didStageLocation(_ point: TimedCoordinate, sessionID: UUID) {
        // 日付が変わってから届いた前日の位置も保存する。今日の地図には今日の位置だけを足す。
        if let day = trailDay, day.start <= point.timestamp, point.timestamp < day.end {
            appendTrailPoint(point)
        }
        processingQueue.locationRecorded(at: point.timestamp, sessionID: sessionID)
    }

    /// 再生状態を残す間隔（秒）。状態が変わらない間はこの間隔でだけ残す（判定のテストもこの間隔で回している）
    private static let snapshotStoreInterval: TimeInterval = 12

    private func handle(_ snapshot: PlaybackSnapshot) {
        activity.snapshots += 1
        guard let session, tracker != nil else { return }
        defer {
            if wakeTask != .invalid {
                flushWhenBackgrounding()
                endWakeTask()
            }
        }
        lastSnapshot = snapshot
        lastSnapshotReceivedAt = Date()
        updatePrecision(with: snapshot)
        // 再生画面は使えるまま、在宅中の位置・再生履歴は保存しない
        if HomePresence.shared.pausesRecording {
            _ = tracker?.ingest(snapshot)
            nowPlaying = tracker?.nowPlaying
            return
        }
        // 常時記録では何も再生していない時間が長いので、「何も再生していない」は切り替わりのときだけ残す
        let isIdle = snapshot.content == nil
        // 再生状態はこまめに届くので、残すのは状態が変わったときと、一定の間隔（12秒）ごとだけにする
        let changed = snapshot.content != lastStoredSnapshot?.content || snapshot.isPlaying != lastStoredSnapshot?.isPlaying
        let due = snapshot.observedAt.timeIntervalSince(lastStoredSnapshot?.observedAt ?? .distantPast)
            >= Self.snapshotStoreInterval - 0.5
        let storesSnapshot = !(isIdle && lastSnapshotWasIdle) && (changed || due)
        if storesSnapshot {
            stageInput(.playback(session.id, snapshot))
            lastStoredSnapshot = snapshot
        }
        lastSnapshotWasIdle = isIdle

        let events = tracker?.ingest(snapshot) ?? []
        apply(events)
        let updated = tracker?.nowPlaying
        if let updated, updated.isEligible, updated.playID == nowPlaying?.playID,
           nowPlaying?.track.artworkURL == nil, let artwork = updated.track.artworkURL {
            fetchPlay(updated.playID)?.artworkURL = artwork
        }
        nowPlaying = updated
        // 再生表示を更新し、完走した曲の集計は保存後の通知で更新する。
        if nowPlaying?.track != widgetSentNowPlaying?.track || nowPlaying?.isPlaying != widgetSentNowPlaying?.isPlaying {
            widgetSentNowPlaying = nowPlaying
            WidgetBridge.update(nowPlaying: nowPlaying)
        }
        checkpoints.update(after: snapshot, nowPlaying: updated)
        save(flushingInputs: storesSnapshot)
    }

    private func apply(_ events: [TrackerEvent]) {
        for event in events {
            switch event {
            case .started(let playID, let track, let eligible, let at):
                // 記録対象外（途中から始まっていた等）は保存しない
                guard eligible else { continue }
                let play = TrackPlayRecord(playID: playID, track: track, observedAt: at, sessionID: session?.id)
                context.insert(play)

            case .completed(let completed):
                guard let play = fetchPlay(completed.playID) else { continue }
                if play.artworkURL == nil { play.artworkURL = completed.track.artworkURL }
                play.runs = completed.runs
                play.startedAt = completed.startedAt
                play.endedAt = completed.endedAt
                play.status = .pending
                processingQueue.enqueue(playID: completed.playID)

            case .discarded(let playID, let track, let reason, _):
                guard let play = fetchPlay(playID) else { continue }
                if play.artworkURL == nil { play.artworkURL = track.artworkURL }
                play.status = .discarded
                play.discardReason = reason
            }
        }
    }

    private func fetchPlay(_ playID: UUID) -> TrackPlayRecord? {
        var descriptor = FetchDescriptor<TrackPlayRecord>(predicate: #Predicate { $0.playID == playID })
        descriptor.fetchLimit = 1
        return try? context.fetch(descriptor).first
    }

    private func save(flushingInputs: Bool = true) {
        let hasChanges = context.hasChanges
        defer {
            // 監視で同じ再生状態を読み取っただけなら、位置は次の保存にまとめる。
            if flushingInputs || hasChanges || inputSaveError != nil { submitInputs() }
        }
        guard hasChanges else { return }
        activity.saves += 1
        do {
            try RecordChanges.shared.savePlaybackChanges(in: context)
        } catch {
            lastError = "保存に失敗しました: \(error.localizedDescription)"
        }
    }

    private var hasUncommittedInputs: Bool { inputRevision > committedInputRevision }

    private func stageInput(_ input: RecordingInputWriter.Input) {
        inputRevision += 1
        inputWriter.stage(input, revision: inputRevision) { [weak self] result in self?.didWriteInputs(result) }
    }

    /// InterruptedRecordingRecovery が経路を再計算する前に、前回の位置をストアへ戻す。
    func restorePendingLocations() async -> Bool {
        let result = await inputWriter.flush(retryOnFailure: true)
        didWriteInputs(result)
        if let error = result.error { AppEventLog.record("locationRecoverySave", error) }
        if result.saves > 0 { reloadTodayTrail() }
        return result.restoredJournal && result.error == nil
    }

    /// 次の位置や再生イベントを待たず、最初の位置を受け取った時刻から保存期限を決める。
    private func scheduleLocationSave() {
        guard pendingLocationSave == nil else { return }
        let deadline = ContinuousClock.now.advanced(by: Self.locationSaveInterval)
        pendingLocationSave = Task(priority: .utility) { [weak self] in
            do { try await Task.sleep(until: deadline) }
            catch { return }
            guard let self, !Task.isCancelled else { return }
            self.pendingLocationSave = nil
            self.save()
        }
    }

    private func submitInputs() {
        pendingLocationSave?.cancel()
        pendingLocationSave = nil
        guard inputRevision > submittedInputRevision || (inputSaveError != nil && hasUncommittedInputs) else { return }
        submittedInputRevision = inputRevision
        inputWriter.submit { [weak self] result in self?.didWriteInputs(result) }
    }

    private func didWriteInputs(_ result: RecordingInputWriter.WriteResult) {
        if result.saves > observedInputSaves {
            activity.saves += result.saves - observedInputSaves
            observedInputSaves = result.saves
        }
        // 追記ファイルの復元に失敗しても、同じ処理で保存できた入力は確定済みとして扱う。
        committedInputRevision = max(committedInputRevision, result.committedRevision)
        if committedInputRevision == inputRevision, let inputSaveError {
            if lastError == inputSaveError { lastError = nil }
            self.inputSaveError = nil
        }
        guard let error = result.error, result.attemptedRevision > committedInputRevision else { return }
        let message = "保存に失敗しました: \(error)"
        inputSaveError = message
        if lastError != message { lastError = message }
    }

    func flushInputs() async throws {
        guard hasUncommittedInputs else { return }
        pendingLocationSave?.cancel()
        pendingLocationSave = nil
        let retry = inputRevision > submittedInputRevision || inputSaveError != nil
        submittedInputRevision = inputRevision
        let result = await inputWriter.flush(retryOnFailure: retry)
        didWriteInputs(result)
        if let error = result.error { throw InputSaveError(description: error) }
    }

    func flushInputsSynchronously() -> Bool {
        pendingLocationSave?.cancel()
        pendingLocationSave = nil
        submittedInputRevision = inputRevision
        let result = inputWriter.flushSynchronously()
        didWriteInputs(result)
        return result.error == nil
    }

    func deleteDay(_ day: DateInterval) async throws -> [UUID] {
        try await inputWriter.deleteDay(day) { didWriteInputs($0) }
    }

    @ObservationIgnored private var inputBackgroundTask: UIBackgroundTaskIdentifier = .invalid

    func flushWhenBackgrounding() {
        guard hasUncommittedInputs, inputBackgroundTask == .invalid else { return }
        inputBackgroundTask = UIApplication.shared.beginBackgroundTask(withName: "SaveRecordingInputs") { [weak self] in
            self?.endInputBackgroundTask()
        }
        let taskID = inputBackgroundTask
        Task { [weak self] in
            guard let self else { return }
            try? await self.flushInputs()
            if self.inputBackgroundTask == taskID { self.endInputBackgroundTask() }
        }
    }

    private func endInputBackgroundTask() {
        guard inputBackgroundTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(inputBackgroundTask)
        inputBackgroundTask = .invalid
    }

    private struct InputSaveError: LocalizedError {
        let description: String
        var errorDescription: String? { description }
    }
}
