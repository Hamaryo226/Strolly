import CoreLocation
import Foundation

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
@MainActor
final class LocationRecorder: NSObject {
    private let manager = CLLocationManager()
    private var backgroundSession: CLBackgroundActivitySession?
    private var continuation: AsyncStream<CLLocation>.Continuation?
    private(set) var isActive = true
    private var isRecording = false

    /// 眠っている間に大きく移動して起こされたとき（idle 中の位置の通知）
    var onWake: (() -> Void)?

    /// この精度より悪いサンプルは捨てる（m）
    var maximumAccuracy: CLLocationAccuracy = 50

    override init() {
        super.init()
        manager.delegate = self
        manager.activityType = .fitness
        manager.pausesLocationUpdatesAutomatically = false
    }

    var authorizationStatus: CLAuthorizationStatus { manager.authorizationStatus }

    /// 「常に許可」ならバックグラウンドで起こされたときにも呼べる。
    /// 「使用中のみ許可」のときはフォアグラウンドで呼ぶこと（バックグラウンド継続の条件）
    func start() -> AsyncStream<CLLocation> {
        stop()
        isRecording = true
        let stream = AsyncStream<CLLocation> { continuation in
            self.continuation = continuation
        }
        isActive = false
        setActive(true)
        startRelaunchMonitoringIfAllowed()
        return stream
    }

    /// 記録中に「常に許可」へ変わったときにも呼ぶ
    func startRelaunchMonitoringIfAllowed() {
        guard isRecording, manager.authorizationStatus == .authorizedAlways,
              CLLocationManager.significantLocationChangeMonitoringAvailable() else { return }
        manager.startMonitoringSignificantLocationChanges()
    }

    func stop() {
        isRecording = false
        manager.stopUpdatingLocation()
        manager.stopMonitoringSignificantLocationChanges()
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
        guard isRecording, isActive else { return }
        if let lastDeliveredAt, Date().timeIntervalSince(lastDeliveredAt) < age { return }
        manager.stopUpdatingLocation()
        manager.startUpdatingLocation()
    }

    /// 再生中は連続で取る。再生していない間は止める（「使用中のみ」のときは精度を落として生かすだけ）
    func setActive(_ active: Bool) {
        guard isRecording, active != isActive else { return }
        isActive = active
        if active {
            applyBackgroundMode()
            manager.desiredAccuracy = kCLLocationAccuracyBest
            manager.distanceFilter = 5
            // かけ直して、立ち止まっていてもすぐ今の地点が届くようにする
            // （届かないと、その場で聴いた曲の地点が分からない）
            manager.stopUpdatingLocation()
            manager.startUpdatingLocation()
        } else if manager.authorizationStatus == .authorizedAlways {
            // 止めて眠る。大幅な位置変化で起こしてもらう
            manager.stopUpdatingLocation()
            manager.showsBackgroundLocationIndicator = false
            endBackgroundSession()
            startRelaunchMonitoringIfAllowed()
        } else {
            manager.desiredAccuracy = kCLLocationAccuracyKilometer
            manager.distanceFilter = 500
        }
    }

    /// 前面に出たときに、連続の取得をかけ直す。iOS に起こされて裏で始めた取得は、そのまま裏に戻ると
    /// 眠らされることがある（電車で曲を聴いていても数分おきにしか位置が取れない）。前面で始め直しておく
    func restartInForeground() {
        guard isRecording, isActive else { return }
        applyBackgroundMode()
        manager.stopUpdatingLocation()
        manager.startUpdatingLocation()
    }

    /// 記録中に許可が変わったとき（「常に」になったら、表示を出さない取り方へ切り替える）
    func authorizationChanged() {
        guard isRecording else { return }
        if isActive {
            applyBackgroundMode()
        } else if manager.authorizationStatus == .authorizedAlways {
            // 「使用中のみ」の間は再生していなくても精度を落として取り続けていた。「常に」になったら止めて眠る
            manager.stopUpdatingLocation()
            manager.showsBackgroundLocationIndicator = false
            endBackgroundSession()
        }
        startRelaunchMonitoringIfAllowed()
    }

    /// 裏で取り続けるための設定。「常に許可」なら表示を出さず、「使用中のみ」なら表示付きのセッションで続ける
    private func applyBackgroundMode() {
        manager.allowsBackgroundLocationUpdates = true
        if manager.authorizationStatus == .authorizedAlways {
            manager.showsBackgroundLocationIndicator = false
            endBackgroundSession()
        } else {
            manager.showsBackgroundLocationIndicator = true
            if backgroundSession == nil { backgroundSession = CLBackgroundActivitySession() }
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
        return "許可: \(authorization) / 記録: \(isRecording ? (isActive ? "連続" : "休止") : "停止")"
            + " / 表示付きセッション: \(backgroundSession == nil ? "なし" : "あり")"
            + " / 表示の指定: \(manager.showsBackgroundLocationIndicator ? "出す" : "出さない")"
    }

    private func endBackgroundSession() {
        backgroundSession?.invalidate()
        backgroundSession = nil
    }
}

extension LocationRecorder: CLLocationManagerDelegate {
    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        MainActor.assumeIsolated {
            if !isActive { onWake?() }
            for location in locations
            where location.horizontalAccuracy >= 0 && location.horizontalAccuracy <= maximumAccuracy {
                continuation?.yield(location)
                lastDeliveredAt = location.timestamp
            }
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
