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
    private(set) var trail: [[CLLocationCoordinate2D]] = []
    /// 地図に描く軌跡（trail の点を、見た目が変わらない程度に減らしたもの。地図の描き直しを軽くする）。
    /// 位置が来るたびに作り直すのは、伸びていく最後の線だけ
    private(set) var displayTrail: [[CLLocationCoordinate2D]] = []
    /// 軌跡の点を省くときの誤差（メートル）
    private static let trailSimplifyMeters: Double = 2

    private let context: ModelContext
    private var source: any MusicSource
    private let processingQueue: ProcessingQueue
    private let locationRecorder: LocationRecorder
    private var tracker: PlaybackTracker?
    private var session: RecordingSession?
    private var locationTask: Task<Void, Never>?
    private var playbackTask: Task<Void, Never>?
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
    private var lastSavedAt = Date.distantPast
    /// 位置だけ届いている間（ログイン前・通信できない間）の保存間隔
    private let locationSaveInterval: TimeInterval = 30

    /// 何も再生しなくなってから位置の取得を止めるまで（一時停止をはさんでもすぐには止めない）
    private let preciseHoldInterval: TimeInterval = 60
    /// 軌跡を分ける間隔
    private let trailGap: TimeInterval = 120
    private let maxTrailPoints = 5000

    /// 曲の始まりと終わりの間で位置を取り直す所（曲の長さに対する割合）。始点・終点だけだと、位置が
    /// あまり届かなかった曲は2点を結ぶしかなく、道の補正もどの道を通ったか決めにくい。間に3点あれば、
    /// 区切った区間ごとに道を選べる
    private let checkpointFractions: [Double] = [0.25, 0.5, 0.75]
    private var checkpointTask: Task<Void, Never>?
    /// 区切りの点を取っている再生と、取り終えた区切り
    private var checkpointPlayID: UUID?
    private var checkpointsDone: Set<Int> = []

    init(context: ModelContext, source: any MusicSource, processingQueue: ProcessingQueue,
         locationRecorder: LocationRecorder) {
        self.context = context
        self.source = source
        self.processingQueue = processingQueue
        self.locationRecorder = locationRecorder
        HomePresence.shared.onChange = { [weak self] in self?.homePresenceChanged() }
        locationRecorder.onFix = { HomePresence.shared.observe($0) }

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
        lastSnapshotWasIdle = false
        // 起動時点で再生中かもしれないので高精度から始め、何も再生していなければ落とす
        lastPlayingAt = now
        isLocating = true
        locationRecorder.onWake = { [weak self] in self?.woke() }
        loadTodayTrail()

        let locations = locationRecorder.start()
        setLocating(!isPausedAtHome)
        locationTask = Task { [weak self] in
            for await location in locations {
                self?.record(location)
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
                try? await Task.sleep(for: .seconds(10))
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
        playbackTask?.cancel()
        let snapshots = source.snapshots()
        playbackTask = Task { [weak self] in
            for await snapshot in snapshots {
                self?.handle(snapshot)
            }
            // ストリームが終わった＝アクセスが取り消されたなど
            if let self, self.isRecording, !Task.isCancelled {
                self.lastError = "再生情報を取得できなくなりました。ミュージックへのアクセスを確かめてください"
            }
        }
    }

    func stop() {
        guard isRecording else { return }
        playbackTask?.cancel()
        locationTask?.cancel()
        watchdogTask?.cancel()
        watchdogTask = nil
        checkpointTask?.cancel()
        checkpointTask = nil
        playbackTask = nil
        locationTask = nil
        locationRecorder.stop()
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
        lastTrailAt = nil
        checkpointTask?.cancel()
        isPausedAtHome = paused
        setLocating(!paused)
        save()
    }

    /// 前面に出たとき。裏で起こされて始めた位置の連続取得を、前面でかけ直す
    func appBecameActive() {
        if displayTrailIsStale {
            refreshDisplayTrail(all: true)
            displayTrailIsStale = false
        }
        guard isRecording else { return }
        HomePresence.shared.requestFix()
        locationRecorder.restartInForeground()
        // 裏にいた間に曲が変わっていても、次の読み取り（2秒ごと）を待たずにすぐ今の曲を読む
        restartPlayback()
    }

    private func updatePrecision(with snapshot: PlaybackSnapshot) {
        if snapshot.content != nil && snapshot.isPlaying {
            lastPlayingAt = snapshot.observedAt
            if !isLocating { setLocating(true) }
        } else if isLocating,
                  snapshot.observedAt.timeIntervalSince(lastPlayingAt ?? .distantPast) > preciseHoldInterval {
            setLocating(false)
        }
        endWakeTask()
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
        restartPlayback()  // 次の周期を待たずにすぐ確かめる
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
        guard let trailDay, !Calendar.current.isDateInToday(trailDay) else { return }
        loadTodayTrail()
    }

    /// 今の軌跡がどの日のものか
    private var trailDay: Date?

    /// 今日の軌跡を読み直す（記録を消したとき）
    func reloadTodayTrail() {
        loadTodayTrail()
    }

    private func loadTodayTrail() {
        let from = Calendar.current.startOfDay(for: Date())
        trailDay = from
        let descriptor = FetchDescriptor<LocationSample>(
            predicate: #Predicate { $0.timestamp >= from },
            sortBy: [SortDescriptor(\.timestamp)])
        trail = []
        lastTrailAt = nil
        for sample in (try? context.fetch(descriptor)) ?? [] {
            appendTrail(CLLocationCoordinate2D(latitude: sample.latitude, longitude: sample.longitude),
                        at: sample.timestamp, refreshDisplay: false)
        }
        refreshDisplayTrail(all: true)
    }

    /// 地図に描く軌跡を作り直す。all でなければ、最後の線だけ（線の数が変わったときは全部）
    private func refreshDisplayTrail(all: Bool) {
        func simplified(_ line: [CLLocationCoordinate2D]) -> [CLLocationCoordinate2D] {
            LineSimplifier.simplify(line.map { GeoPoint(latitude: $0.latitude, longitude: $0.longitude) },
                                    toleranceMeters: Self.trailSimplifyMeters)
                .map(\.clCoordinate)
        }
        if all || displayTrail.count != trail.count || displayTrail.isEmpty {
            displayTrail = trail.map(simplified)
        } else if let last = trail.last {
            displayTrail[displayTrail.count - 1] = simplified(last)
        }
    }

    private var lastTrailAt: Date?
    /// ウィジェットに最後に渡した今の曲
    private var widgetSentNowPlaying: NowPlaying?
    /// 裏にいる間に軌跡が伸びて、地図に描く線がまだ追いついていない
    private var displayTrailIsStale = false

    private func appendTrail(_ coordinate: CLLocationCoordinate2D, at timestamp: Date, refreshDisplay: Bool = true) {
        // 記録中に日付が変わった。前の日の足跡は消して、今日の分から描き始める
        if let trailDay, !Calendar.current.isDate(timestamp, inSameDayAs: trailDay) {
            trail = []
            lastTrailAt = nil
            self.trailDay = Calendar.current.startOfDay(for: timestamp)
        }
        if let last = lastTrailAt, timestamp.timeIntervalSince(last) <= trailGap, !trail.isEmpty {
            trail[trail.count - 1].append(coordinate)
        } else {
            trail.append([coordinate])
        }
        lastTrailAt = timestamp
        // 古い方から捨てる
        var total = trail.reduce(0) { $0 + $1.count }
        var trimmed = false
        while total > maxTrailPoints, !trail.isEmpty {
            let overflow = total - maxTrailPoints
            trimmed = true
            if trail[0].count <= overflow {
                total -= trail.removeFirst().count
            } else {
                trail[0].removeFirst(overflow)
                total -= overflow
            }
        }
        // 地図に描く線は、裏にいる間は作り直さない（見えないのに点を減らす計算を位置が来るたびにしていた）。前面に戻ったときにまとめて作る
        if refreshDisplay {
            if UIApplication.shared.applicationState == .background {
                displayTrailIsStale = true
            } else {
                refreshDisplayTrail(all: trimmed || displayTrailIsStale)
                displayTrailIsStale = false
            }
        }
    }

    // MARK: - 入力処理

    private func record(_ location: CLLocation) {
        activity.locations += 1
        guard !HomePresence.shared.pausesRecording, let session else { return }
        let sample = LocationSample(
            sessionID: session.id,
            timestamp: location.timestamp,
            latitude: location.coordinate.latitude,
            longitude: location.coordinate.longitude,
            horizontalAccuracy: location.horizontalAccuracy,
            speed: location.speed)
        sample.session = session
        context.insert(sample)
        appendTrail(location.coordinate, at: location.timestamp)
        // 位置は高頻度なので保存は基本スナップショット側のタイミングにまとめる（未保存でもfetchには含まれる）。
        // 再生情報が届かない間も失われないよう、一定間隔で保存する
        processingQueue.locationRecorded(at: location.timestamp, sessionID: session.id)
        if Date().timeIntervalSince(lastSavedAt) > locationSaveInterval { save() }
    }

    /// 再生状態を残す間隔（秒）。状態が変わらない間はこの間隔でだけ残す（判定のテストもこの間隔で回している）
    private static let snapshotStoreInterval: TimeInterval = 12

    private func handle(_ snapshot: PlaybackSnapshot) {
        activity.snapshots += 1
        guard let session, tracker != nil else { return }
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
        if !(isIdle && lastSnapshotWasIdle), changed || due {
            let record = PlaybackSnapshotRecord(snapshot)
            record.session = session
            context.insert(record)
            lastStoredSnapshot = snapshot
        }
        lastSnapshotWasIdle = isIdle

        let events = tracker?.ingest(snapshot) ?? []
        apply(events)
        nowPlaying = tracker?.nowPlaying
        // ウィジェットに今日の様子を渡す（曲・再生中かが変わったときと、曲を記録し終えたときだけ書く）
        if nowPlaying?.track.id != widgetSentNowPlaying?.track.id || nowPlaying?.isPlaying != widgetSentNowPlaying?.isPlaying
            || events.contains(where: { if case .completed = $0 { return true } else { return false } }) {
            widgetSentNowPlaying = nowPlaying
            WidgetBridge.update(context: context, nowPlaying: nowPlaying)
        }
        scheduleCheckpoint(after: snapshot)
        save()
    }

    // MARK: - 曲の途中の区切りの点

    /// 次の区切り（曲の 1/4・1/2・3/4）に来たら位置を取り直す。再生状態が届くたびに測り直す
    /// （一時停止・シークで時間がずれても、再生位置から決め直す）
    private func scheduleCheckpoint(after snapshot: PlaybackSnapshot) {
        checkpointTask?.cancel()
        checkpointTask = nil
        guard snapshot.isPlaying, let now = nowPlaying, now.isEligible,
              let duration = snapshot.track?.durationMs, duration > 0 else { return }
        if now.playID != checkpointPlayID {
            checkpointPlayID = now.playID
            checkpointsDone = []
        }
        // 今の再生位置（取得してからの時間を足す）
        let position = Double(snapshot.progressMs) / 1000 + Date().timeIntervalSince(snapshot.observedAt)
        // とうに過ぎた区切り（通信が途切れていた等）は取り直しても意味がないので飛ばす
        for (index, fraction) in checkpointFractions.enumerated()
        where fraction * Double(duration) / 1000 < position - 15 {
            checkpointsDone.insert(index)
        }
        guard let next = checkpointFractions.indices.first(where: { !checkpointsDone.contains($0) }) else { return }
        let wait = checkpointFractions[next] * Double(duration) / 1000 - position
        checkpointTask = Task { [weak self] in
            if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
            guard !Task.isCancelled, let self, self.checkpointPlayID == now.playID else { return }
            self.checkpointsDone.insert(next)
            self.locationRecorder.refreshFix()
            // 次の区切りは、次に届く再生状態で決める（区切り同士は曲の 1/4 離れている）
        }
    }

    private func apply(_ events: [TrackerEvent]) {
        for event in events {
            switch event {
            case .started(let playID, let track, let eligible, let at):
                // 記録対象外（途中から始まっていた等）は保存しない
                guard eligible else { continue }
                let play = TrackPlayRecord(playID: playID, track: track, observedAt: at)
                play.session = session
                context.insert(play)

            case .completed(let completed):
                guard let play = fetchPlay(completed.playID) else { continue }
                play.runs = completed.runs
                play.startedAt = completed.startedAt
                play.endedAt = completed.endedAt
                play.status = .pending
                processingQueue.enqueue(playID: completed.playID)

            case .discarded(let playID, _, let reason, _):
                guard let play = fetchPlay(playID) else { continue }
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

    /// 変わったものがあるときだけ書く（再生状態は2秒おきに届くが、たいていは何も残さないので、毎回書くと裏で無駄に電池を使う）
    private func save() {
        lastSavedAt = Date()
        guard context.hasChanges else { return }
        activity.saves += 1
        do {
            try context.save()
        } catch {
            lastError = "保存に失敗しました: \(error.localizedDescription)"
        }
    }
}
