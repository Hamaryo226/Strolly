import CoreLocation
import Observation
import SoundWalkCore
import UIKit
import UserNotifications

/// 自宅の座標は端末内にだけ保存する。滞在中も出発を検出するため、位置の監視自体は残す。
@MainActor @Observable
final class HomePresence: NSObject, CLLocationManagerDelegate {
    static let shared = HomePresence()
    private static let enabledKey = "homePause.enabled"
    @ObservationIgnored private lazy var manager: CLLocationManager = {
        let manager = CLLocationManager()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyBest
        return manager
    }()
    private let defaults = UserDefaults.standard
    private let innerID = "footnote.home.arrival"
    private let outerID = "footnote.home.departure"
    private(set) var coordinate: CLLocationCoordinate2D?
    private(set) var enabled = false
    private(set) var isHome: Bool?
    @ObservationIgnored private var lastFix: CLLocation?
    private(set) var notificationsEnabled = false
    private(set) var error: String?
    var onChange: (() -> Void)?
    @ObservationIgnored private var isRequestingFix = false
    @ObservationIgnored private var needsHomeAccuracy = false
    @ObservationIgnored private var fixWaiters: [UUID: AsyncStream<CLLocation>.Continuation] = [:]

    #if DEBUG
    private static let profilesHomeMap = ProcessInfo.processInfo.arguments.contains("--profile-home-map")
    #endif

    var pausesRecording: Bool { enabled && coordinate != nil && isHome != false }
    var status: String {
        guard enabled, coordinate != nil else { return "オフ" }
        switch isHome {
        case true: return "自宅で記録を休止中"
        case false: return "外出中"
        default: return "現在地を確認中"
        }
    }

    private override init() {
        super.init()
        enabled = defaults.bool(forKey: Self.enabledKey)
        notificationsEnabled = defaults.bool(forKey: "homePause.notifications")
        if let lat = defaults.object(forKey: "homePause.latitude") as? Double,
           let lon = defaults.object(forKey: "homePause.longitude") as? Double {
            let value = CLLocationCoordinate2D(latitude: lat, longitude: lon)
            if CLLocationCoordinate2DIsValid(value) { coordinate = value }
        }
    }

    func configure(_ coordinate: CLLocationCoordinate2D) {
        guard CLLocationCoordinate2DIsValid(coordinate) else { return }
        self.coordinate = coordinate
        defaults.set(coordinate.latitude, forKey: "homePause.latitude")
        defaults.set(coordinate.longitude, forKey: "homePause.longitude")
        isHome = nil
        defaults.removeObject(forKey: "homePause.lastState")
        setEnabled(true)
    }

    func setEnabled(_ value: Bool) {
        enabled = value && coordinate != nil
        defaults.set(enabled, forKey: Self.enabledKey)
        defaults.removeObject(forKey: "homePause.lastState")
        isHome = nil
        onChange?()
        refreshMonitoring()
    }

    func removeHome() {
        setEnabled(false)
        coordinate = nil
        defaults.removeObject(forKey: "homePause.latitude")
        defaults.removeObject(forKey: "homePause.longitude")
    }

    func refreshMonitoring() {
        // 一度も設定していなければ解除対象もない。位置取得に使うまでマネージャーを作らない。
        guard defaults.object(forKey: Self.enabledKey) != nil else { return }
        let existing = manager.monitoredRegions.filter { $0.identifier == innerID || $0.identifier == outerID }
        if enabled, let coordinate, manager.authorizationStatus == .authorizedAlways,
           CLLocationManager.isMonitoringAvailable(for: CLCircularRegion.self) {
            for (id, radius) in [(innerID, HomeBoundary.arrivalMeters), (outerID, HomeBoundary.departureMeters)] {
                let region: CLCircularRegion
                if let registered = existing.first(where: { $0.identifier == id }) as? CLCircularRegion,
                   matches(registered), abs(registered.radius - radius) < 0.01,
                   registered.notifyOnEntry, registered.notifyOnExit {
                    region = registered
                } else {
                    // 同じIDで開始すると iOS が古い範囲を置き換える。
                    region = CLCircularRegion(center: coordinate, radius: radius, identifier: id)
                    manager.startMonitoring(for: region)
                }
                manager.requestState(for: region)
            }
        } else {
            for region in existing { manager.stopMonitoring(for: region) }
        }
        refreshHomeState()
    }

    func refreshHomeState(reusingRecent: Bool = false) {
        guard enabled, coordinate != nil else { return }
        if reusingRecent, canRequestFix,
           let fix = cachedRecentFix(maximumAccuracy: HomeBoundary.maximumAccuracyMeters, maximumAge: 5) {
            updateHomeState(using: fix)
            return
        }
        requestFix()
    }

    private func requestFix() {
        error = nil
        guard canRequestFix else { return }
        needsHomeAccuracy = true
        requestLocation()
    }

    var canRequestFix: Bool {
        manager.authorizationStatus == .authorizedAlways || manager.authorizationStatus == .authorizedWhenInUse
    }

    /// 記録や自宅の判定に届いた現在地を再利用し、必要なときだけ1回取得する。
    func recentFix() async -> CLLocation? {
        guard canRequestFix, !Task.isCancelled else { return nil }
        if let fix = cachedRecentFix() { return fix }
        return await nextFix()
    }

    /// 地図の初期表示は直近の精度のよい位置を使う。「現在地を表示」は改めて測る。
    func mapFix(reusingRecent: Bool) async -> CLLocation? {
        guard !Task.isCancelled else { return nil }
        error = nil
        guard canRequestFix else { return nil }
        if reusingRecent, let fix = cachedRecentFix(maximumAccuracy: HomeBoundary.maximumAccuracyMeters) {
            #if DEBUG
            if Self.profilesHomeMap { AppEventLog.record("homeMapReusedFix") }
            #endif
            return fix
        }
        return await nextFix(highAccuracy: true)
    }

    private func cachedRecentFix(maximumAccuracy: Double = .infinity, maximumAge: TimeInterval = 30) -> CLLocation? {
        if let lastFix, Self.isRecent(lastFix, maximumAge: maximumAge), lastFix.horizontalAccuracy <= maximumAccuracy {
            return lastFix
        }
        guard let fix = manager.location, Self.isRecent(fix, maximumAge: maximumAge),
              fix.horizontalAccuracy <= maximumAccuracy else { return nil }
        return fix
    }

    private func nextFix(highAccuracy: Bool = false) async -> CLLocation? {
        guard !Task.isCancelled else { return nil }
        let (stream, waiter) = AsyncStream.makeStream(of: CLLocation.self, bufferingPolicy: .bufferingNewest(1))
        let id = UUID()
        fixWaiters[id] = waiter
        defer { fixWaiters[id] = nil }
        if highAccuracy { needsHomeAccuracy = true }
        requestLocation()
        for await fix in stream { return Task.isCancelled ? nil : fix }
        return nil
    }

    private func requestLocation() {
        // 自宅の確認が重なったら、同じ要求の精度を上げる。
        manager.desiredAccuracy = needsHomeAccuracy ? kCLLocationAccuracyBest : kCLLocationAccuracyHundredMeters
        guard !isRequestingFix else { return }
        isRequestingFix = true
        #if DEBUG
        if Self.profilesHomeMap { AppEventLog.record("homeLocationRequested") }
        #endif
        manager.requestLocation()
    }

    private static func isRecent(_ fix: CLLocation, maximumAge: TimeInterval = 30) -> Bool {
        fix.horizontalAccuracy >= 0 && abs(fix.timestamp.timeIntervalSinceNow) <= maximumAge
            && CLLocationCoordinate2DIsValid(fix.coordinate)
    }

    private func finishFixWaiters(with fix: CLLocation?) {
        guard !fixWaiters.isEmpty else { return }
        for waiter in fixWaiters.values {
            if let fix { waiter.yield(fix) }
            waiter.finish()
        }
        fixWaiters.removeAll()
    }

    func observe(_ fix: CLLocation) {
        guard Self.isRecent(fix) else { return }
        lastFix = fix
        finishFixWaiters(with: fix)
        updateHomeState(using: fix)
    }

    private func updateHomeState(using fix: CLLocation) {
        guard enabled, let coordinate else { return }
        let center = CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude)
        if let value = HomeBoundary.isHome(distance: fix.distance(from: center), accuracy: fix.horizontalAccuracy,
                                           age: -fix.timestamp.timeIntervalSinceNow, previous: isHome) {
            transition(to: value)
        }
    }

    private func transition(to value: Bool) {
        guard isHome != value else { return }
        let previous = isHome ?? (defaults.object(forKey: "homePause.lastState") as? Bool)
        isHome = value
        defaults.set(value, forKey: "homePause.lastState")
        onChange?()
        // 最初の位置確認では挨拶しない。実際に出入りしたときだけ知らせる。
        guard previous != nil else { return }
        let message = value ? "おかえりなさい！" : "行ってらっしゃい！"
        if UIApplication.shared.applicationState == .active {
            TopBanner.shared.done(message)
        } else if notificationsEnabled {
            let content = UNMutableNotificationContent()
            content.title = message
            content.body = value ? "自宅に着いたので記録を休みます。" : "外に出たので記録を再開します。"
            content.sound = .default
            UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "homeGreeting", content: content, trigger: nil))
        }
    }

    func setNotifications(_ value: Bool) async {
        if value {
            notificationsEnabled = (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])) ?? false
        } else {
            notificationsEnabled = false
        }
        defaults.set(notificationsEnabled, forKey: "homePause.notifications")
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        MainActor.assumeIsolated {
            isRequestingFix = false
            needsHomeAccuracy = false
            for location in locations { observe(location) }
            finishFixWaiters(with: nil)
        }
    }
    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        MainActor.assumeIsolated {
            if !canRequestFix, isRequestingFix {
                manager.stopUpdatingLocation()
                isRequestingFix = false
                needsHomeAccuracy = false
                finishFixWaiters(with: nil)
            }
            refreshMonitoring()
        }
    }
    private func matches(_ region: CLRegion) -> Bool {
        guard enabled, let coordinate, let circle = region as? CLCircularRegion else { return false }
        return abs(circle.center.latitude - coordinate.latitude) < 0.000001
            && abs(circle.center.longitude - coordinate.longitude) < 0.000001
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didDetermineState state: CLRegionState, for region: CLRegion) {
        MainActor.assumeIsolated {
            guard matches(region) else { return }
            if region.identifier == innerID, state == .inside { transition(to: true) }
            if region.identifier == outerID, state == .outside { transition(to: false) }
        }
    }
    nonisolated func locationManager(_ manager: CLLocationManager, didEnterRegion region: CLRegion) {
        MainActor.assumeIsolated {
            if matches(region), region.identifier == innerID { transition(to: true) }
        }
    }
    nonisolated func locationManager(_ manager: CLLocationManager, didExitRegion region: CLRegion) {
        MainActor.assumeIsolated {
            if matches(region), region.identifier == outerID { transition(to: false) }
        }
    }
    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError failure: Error) {
        MainActor.assumeIsolated {
            if needsHomeAccuracy { error = "現在地を取得できませんでした。もう一度お試しください。" }
            isRequestingFix = false
            needsHomeAccuracy = false
            finishFixWaiters(with: nil)
        }
    }
    nonisolated func locationManager(_ manager: CLLocationManager, monitoringDidFailFor region: CLRegion?, withError failure: Error) {
        MainActor.assumeIsolated { error = "自宅の見守りを開始できませんでした。位置情報の許可を確認してください。" }
    }
}
