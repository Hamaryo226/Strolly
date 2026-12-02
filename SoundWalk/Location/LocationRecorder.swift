import CoreLocation
import CoreMotion
import Foundation
import SoundWalkCore
import UIKit

/// 位置情報の取得（常時記録）。曲を再生している間だけ連続で取り、何も再生していない間は止める。
///
/// - 再生中（active）: CLLocationManager の連続更新（高精度・5m間隔）。静止中も更新を止めずに
///   アプリをバックグラウンドで生かし続け、その間に再生状態を読む。
///   「常に許可」のときは、Dynamic Island（状態バー）に位置情報を使っている表示を出さずに裏で取り続ける
///   （`showsBackgroundLocationIndicator = false`。`CLBackgroundActivitySession` は表示を出すので使わない）。
///   「使用中のみ許可」のときは `CLBackgroundActivitySession` で裏でも続ける（iOS 17+）。この場合の表示は
///   iOS が必ず出すもので、アプリからは消せない
/// - 再生していない間（idle、「常に許可」のとき）: 連続更新とバックグラウンドの位置情報の表示を止め、
///   大幅な位置変化の監視（目安500m）だけを残す。アプリは眠るが、移動するとiOSが起こしてくれるので
///   `onWake` で再生を確かめ、再生中なら active に戻る。iOSにアプリを終了されていても同じく起こされる
///   （アプリスイッチャーで上にスワイプして終了した場合は起こされない）
/// - 「使用中のみ許可」では眠ると二度と起こされないので、idle でも止めずに精度を落として生かし続ける
/// - 再生中でも、90秒ほとんど動かなければ（20m以内）GPS を弱める（100m の精度・Wi-Fi と基地局。電池のため）。
///   取得は止めないのでアプリは生きたまま。弱めている間は、止まった地点を30秒ごとに今の時刻で届ける（その場で聴いた曲の地点）。
///   40m より離れた・速く動いている・動きの判定（モーションとフィットネスの許可があるとき）が歩く・走る・自転車・乗り物に
///   なったら、すぐ最高精度に戻す
@MainActor
final class LocationRecorder: NSObject {
    private lazy var manager: CLLocationManager = {
        let manager = CLLocationManager()
        manager.delegate = self
        manager.activityType = .fitness
        manager.pausesLocationUpdatesAutomatically = false
        return manager
    }()
    private var backgroundSession: CLBackgroundActivitySession?
    private var continuation: AsyncStream<[CLLocation]>.Continuation?
    private(set) var isActive = true
    private var isRecording = false
    private var isUpdatingLocation = false
    private var needsForegroundRestart = false
    private var appliedAuthorization: CLAuthorizationStatus?
    private var monitorsSignificantChanges = false

    /// 眠っている間に大きく移動して起こされたとき（idle 中の位置の通知）
    var onWake: (() -> Void)?
    /// 静止判定で省く前の位置（自宅の出入りを見逃さないため）
    var onFix: ((CLLocation) -> Void)?

    /// この精度より悪いサンプルは捨てる（m）
    var maximumAccuracy: CLLocationAccuracy = 50

    /// 止まっているので GPS を弱めているか
    private var isResting: Bool { restSchedule.isResting }
    /// これより動いていなければ止まっているとみなす（m）
    private let restRadius: CLLocationDistance = 20
    /// 弱めている間に、止まった地点からこれだけ離れたら動き出した（m）
    private let wakeRadius: CLLocationDistance = 40
    /// 止まっているかを測る地点と、次に確認する期限
    private var anchor: CLLocation?
    private var restSchedule = LocationRestSchedule()
    private var restTask: Task<Void, Never>?
    private lazy var activityManager = CMMotionActivityManager()
    private var isWatchingActivity = false

    #if DEBUG
    private static let profilesLocationUpdates = ProcessInfo.processInfo.arguments.contains("--profile-recording-location")
    #endif

    var authorizationStatus: CLAuthorizationStatus { manager.authorizationStatus }

    private var isAuthorized: Bool {
        authorizationStatus == .authorizedAlways || authorizationStatus == .authorizedWhenInUse
    }

    /// 「常に許可」ならバックグラウンドで起こされたときにも呼べる。
    /// 「使用中のみ許可」のときはフォアグラウンドで呼ぶこと（バックグラウンド継続の条件）
    func start(active: Bool) -> AsyncStream<[CLLocation]> {
        stop()
        isRecording = true
        let stream = AsyncStream<[CLLocation]> { continuation in
            self.continuation = continuation
        }
        isActive = active
        appliedAuthorization = manager.authorizationStatus
        updateRelaunchMonitoring()
        if isAuthorized { applySamplingMode() }
        return stream
    }

    /// 記録中に「常に許可」へ変わったときにも呼ぶ
    private func updateRelaunchMonitoring() {
        let shouldMonitor = isRecording && manager.authorizationStatus == .authorizedAlways
            && CLLocationManager.significantLocationChangeMonitoringAvailable()
        guard shouldMonitor != monitorsSignificantChanges else { return }
        monitorsSignificantChanges = shouldMonitor
        if shouldMonitor { manager.startMonitoringSignificantLocationChanges() }
        else { manager.stopMonitoringSignificantLocationChanges() }
    }

    func stop() {
        isRecording = false
        appliedAuthorization = nil
        lastDeliveredAt = nil
        stopRestWatch()
        stopContinuousUpdates()
        updateRelaunchMonitoring()
        manager.allowsBackgroundLocationUpdates = false
        manager.showsBackgroundLocationIndicator = false
        endBackgroundSession()
        continuation?.finish()
        continuation = nil
    }

    /// 最後に位置を渡した時刻
    private var lastDeliveredAt: Date?

    /// 今の地点を取り直す（曲の途中の区切りの点）。連続で取っていても、立ち止まっている・電波が弱いなどで
    /// しばらく位置が届いていないことがあるので、かけ直してすぐ今の地点を届けてもらう。
    /// 少し前に届いていれば、その点で足りるので何もしない
    func refreshFix(ifOlderThan age: TimeInterval = 5) {
        guard isRecording, isActive, isAuthorized else { return }
        // 弱めている間は止まった地点にいるので、その地点を今の時刻で届ける
        if isResting {
            deliverAnchor()
            return
        }
        if let lastDeliveredAt, Date().timeIntervalSince(lastDeliveredAt) < age { return }
        restartContinuousUpdates()
    }

    /// 再生中は連続で取る。再生していない間は止める（「使用中のみ」のときは精度を落として生かすだけ）
    func setActive(_ active: Bool) {
        guard isRecording, active != isActive else { return }
        isActive = active
        guard isAuthorized else { return }
        applySamplingMode()
    }

    private func applySamplingMode() {
        if isActive {
            applyBackgroundMode()
            configureActiveUpdates()
            // かけ直して、立ち止まっていてもすぐ今の地点が届くようにする
            // （届かないと、その場で聴いた曲の地点が分からない）
            restartContinuousUpdates()
        } else {
            applyIdleMode()
        }
    }

    private func applyIdleMode() {
        stopRestWatch()
        if manager.authorizationStatus == .authorizedAlways {
            // 止めて眠る。大幅な位置変化で起こしてもらう
            stopContinuousUpdates()
            manager.showsBackgroundLocationIndicator = false
            endBackgroundSession()
        } else {
            manager.desiredAccuracy = kCLLocationAccuracyKilometer
            manager.distanceFilter = 500
            if !isUpdatingLocation {
                applyBackgroundMode()
                startContinuousUpdates()
            }
        }
    }

    /// 前面に出たときに、連続の取得をかけ直す。iOS に起こされて裏で始めた取得は、そのまま裏に戻ると
    /// 眠らされることがある（電車で曲を聴いていても数分おきにしか位置が取れない）。前面で始め直しておく
    func restartInForeground() {
        guard isRecording, isAuthorized, needsForegroundRestart,
              isActive || authorizationStatus == .authorizedWhenInUse else { return }
        applyBackgroundMode()
        restartContinuousUpdates()
    }

    private func restartContinuousUpdates() {
        stopContinuousUpdates()
        startContinuousUpdates()
    }

    private func stopContinuousUpdates() {
        if isUpdatingLocation { manager.stopUpdatingLocation() }
        isUpdatingLocation = false
        needsForegroundRestart = false
    }

    private func startContinuousUpdates() {
        manager.startUpdatingLocation()
        isUpdatingLocation = true
        needsForegroundRestart = UIApplication.shared.applicationState == .background
        #if DEBUG
        if Self.profilesLocationUpdates {
            AppEventLog.record("locationUpdatesStarted", "accuracy=\(manager.desiredAccuracy) distanceFilter=\(manager.distanceFilter)")
        }
        #endif
    }

    private func configureActiveUpdates() {
        stopRestWatch()
        manager.desiredAccuracy = kCLLocationAccuracyBest
        manager.distanceFilter = 5
        startActivityWatch()
    }

    /// 記録中に許可が変わったとき（「常に」になったら、表示を出さない取り方へ切り替える）
    func authorizationChanged() {
        guard isRecording else { return }
        let authorization = manager.authorizationStatus
        let previous = appliedAuthorization
        guard authorization != previous else { return }
        appliedAuthorization = authorization
        updateRelaunchMonitoring()
        if !isAuthorized {
            stopRestWatch()
            lastDeliveredAt = nil
            stopContinuousUpdates()
            manager.allowsBackgroundLocationUpdates = false
            manager.showsBackgroundLocationIndicator = false
            endBackgroundSession()
            return
        }
        if isActive {
            applyBackgroundMode()
            if !isUpdatingLocation {
                configureActiveUpdates()
                startContinuousUpdates()
            }
        } else {
            applyIdleMode()
        }
    }

    /// 裏で取り続けるための設定。「常に許可」なら表示を出さず、「使用中のみ」なら表示付きのセッションで続ける
    private func applyBackgroundMode() {
        manager.allowsBackgroundLocationUpdates = true
        if manager.authorizationStatus == .authorizedAlways {
            manager.showsBackgroundLocationIndicator = false
            endBackgroundSession()
        } else {
            manager.showsBackgroundLocationIndicator = true
            if backgroundSession == nil {
                // A background launch may rejoin an outstanding session.
                backgroundSession = CLBackgroundActivitySession()
                if UIApplication.shared.applicationState == .background { needsForegroundRestart = true }
            }
        }
    }

    /// 今の取り方（開発用の表示）。許可・連続で取っているか・表示付きのセッションを開いているか
    var diagnostics: String {
        let authorization: String
        switch manager.authorizationStatus {
        case .authorizedAlways: authorization = "常に"
        case .authorizedWhenInUse: authorization = "使用中のみ"
        case .denied: authorization = "許可しない"
        case .restricted: authorization = "制限"
        case .notDetermined: authorization = "未確認"
        @unknown default: authorization = "不明"
        }
        return "許可: \(authorization) / 記録: \(isRecording ? (isActive ? (isResting ? "連続（止まっているので弱め）" : "連続") : "休止") : "停止")"
            + " / 表示付きセッション: \(backgroundSession == nil ? "なし" : "あり")"
            + " / 表示の指定: \(manager.showsBackgroundLocationIndicator ? "出す" : "出さない")"
    }

    // MARK: - 止まっている間は GPS を弱める

    private func scheduleRestCheckIfNeeded() {
        // 位置が続けて届いて期限が先に延びても、予約済みの確認を作り直さない。
        guard restTask == nil, restSchedule.deadline != nil else { return }
        restTask = Task { [weak self] in
            let clock = ContinuousClock()
            while !Task.isCancelled, let deadline = self?.restSchedule.deadline {
                do { try await clock.sleep(until: deadline, tolerance: .seconds(1)) }
                catch { return }
                guard !Task.isCancelled, let self else { return }
                guard self.isRecording, self.isActive, self.isAuthorized else {
                    self.restTask = nil
                    return
                }
                switch self.restSchedule.action(at: clock.now) {
                case .reduceAccuracy: self.enterRest()
                case .repeatAnchor: self.deliverAnchor()
                case nil: break
                }
            }
            if !Task.isCancelled { self?.restTask = nil }
        }
    }

    private func stopRestWatch() {
        restTask?.cancel()
        restTask = nil
        anchor = nil
        restSchedule = LocationRestSchedule()
        if isWatchingActivity {
            activityManager.stopActivityUpdates()
            isWatchingActivity = false
        }
    }

    /// 動きの判定（モーションの補助プロセッサが判定するので、電池はほとんど使わない）。許可がなければ距離だけで決める
    private func startActivityWatch() {
        guard !isWatchingActivity, MotionHistory.isEnabled, CMMotionActivityManager.isActivityAvailable() else { return }
        isWatchingActivity = true
        activityManager.startActivityUpdates(to: .main) { [weak self] activity in
            guard let activity, activity.confidence != .low,
                  activity.walking || activity.running || activity.cycling || activity.automotive else { return }
            MainActor.assumeIsolated {
                guard let self, self.isWatchingActivity else { return }
                self.restSchedule.observeMovement(at: .now)
                if self.isResting { self.leaveRest("motion") }
            }
        }
    }

    private func enterRest() {
        manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
        manager.distanceFilter = 25
        AppEventLog.record("gps", "rest")
    }

    private func leaveRest(_ reason: String) {
        guard isResting else { return }
        restSchedule.leaveRest(at: .now)
        restTask?.cancel()
        restTask = nil
        scheduleRestCheckIfNeeded()
        manager.desiredAccuracy = kCLLocationAccuracyBest
        manager.distanceFilter = 5
        // かけ直して、すぐ正確な地点を届けてもらう
        restartContinuousUpdates()
        AppEventLog.record("gps", "precise \(reason)")
    }

    /// 止まった地点を、今の時刻の位置として届ける
    private func deliverAnchor() {
        guard let anchor else { return }
        let now = Date()
        let location = CLLocation(coordinate: anchor.coordinate, altitude: anchor.altitude,
                                  horizontalAccuracy: anchor.horizontalAccuracy, verticalAccuracy: anchor.verticalAccuracy,
                                  course: -1, speed: 0, timestamp: now)
        continuation?.yield([location])
        lastDeliveredAt = now
    }

    /// 届いた位置で、止まっているか・動き出したかを決める。弱めている間の位置は粗いので、記録には使わない
    /// - Returns: 記録に使ってよいか
    private func observeMovement(_ location: CLLocation) -> Bool {
        if isResting {
            guard let anchor else {
                if location.horizontalAccuracy <= maximumAccuracy { self.anchor = location }
                return false
            }
            let moving = location.speed > 1.5 && location.speedAccuracy >= 0 && location.speedAccuracy < 1
            if moving || location.distance(from: anchor) > max(wakeRadius, location.horizontalAccuracy) {
                leaveRest(moving ? "speed" : "distance")
            }
            return false
        }
        guard location.horizontalAccuracy <= maximumAccuracy else { return false }
        if let anchor, location.distance(from: anchor) <= restRadius { return true }
        anchor = location
        restSchedule.setAnchor(at: .now)
        scheduleRestCheckIfNeeded()
        return true
    }

    private func endBackgroundSession() {
        backgroundSession?.invalidate()
        backgroundSession = nil
    }

    private func acceptsFix(_ location: CLLocation) -> Bool {
        guard location.horizontalAccuracy >= 0 else { return false }
        onFix?(location)
        if isActive {
            guard observeMovement(location) else { return false }
        } else if location.horizontalAccuracy > maximumAccuracy {
            return false
        }
        lastDeliveredAt = location.timestamp
        return true
    }
}

extension LocationRecorder: CLLocationManagerDelegate {
    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        MainActor.assumeIsolated {
            guard isRecording else { return }
            if !isActive { onWake?() }
            // 複数の位置が一度に届いたときは、順番を保ったまま同じまとまりで保存側へ渡す。
            if locations.count == 1 {
                if acceptsFix(locations[0]) { continuation?.yield(locations) }
                return
            }
            let accepted = locations.filter(acceptsFix)
            if !accepted.isEmpty { continuation?.yield(accepted) }
        }
    }

    /// 許可が変わったとき（設定アプリで「常に」に変えて戻ってきたときなど）。
    /// 起動直後に許可がまだ分かっていない間に表示付きのセッションを開いてしまった場合も、ここで閉じる
    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        MainActor.assumeIsolated { authorizationChanged() }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        // 一時的な失敗（kCLErrorLocationUnknown）は無視して更新を待つ
    }
}
