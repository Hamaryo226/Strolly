import CoreLocation
import Observation
import SoundWalkCore
import UIKit
import UserNotifications

/// 自宅の座標は端末内にだけ保存する。滞在中も出発を検出するため、位置の監視自体は残す。
@MainActor @Observable
final class HomePresence: NSObject, CLLocationManagerDelegate {
    static let shared = HomePresence()
    private let manager = CLLocationManager()
    private let defaults = UserDefaults.standard
    private let innerID = "footnote.home.arrival"
    private let outerID = "footnote.home.departure"
    private(set) var coordinate: CLLocationCoordinate2D?
    private(set) var enabled = false
    private(set) var isHome: Bool?
    private(set) var lastFix: CLLocation?
    private(set) var notificationsEnabled = false
    private(set) var error: String?
    var onChange: (() -> Void)?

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
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyBest
        enabled = defaults.bool(forKey: "homePause.enabled")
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
        defaults.set(enabled, forKey: "homePause.enabled")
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
        for region in manager.monitoredRegions where region.identifier == innerID || region.identifier == outerID {
            manager.stopMonitoring(for: region)
        }
        guard enabled, let coordinate else { return }
        if manager.authorizationStatus == .authorizedAlways,
           CLLocationManager.isMonitoringAvailable(for: CLCircularRegion.self) {
            for (id, radius) in [(innerID, HomeBoundary.arrivalMeters), (outerID, HomeBoundary.departureMeters)] {
                let region = CLCircularRegion(center: coordinate, radius: radius, identifier: id)
                manager.startMonitoring(for: region)
                manager.requestState(for: region)
            }
        }
        requestFix()
    }

    func requestFix() {
        error = nil
        guard manager.authorizationStatus == .authorizedAlways || manager.authorizationStatus == .authorizedWhenInUse else { return }
        manager.requestLocation()
    }

    func observe(_ fix: CLLocation) {
        guard fix.horizontalAccuracy >= 0, abs(fix.timestamp.timeIntervalSinceNow) <= 30 else { return }
        lastFix = fix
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
        MainActor.assumeIsolated { for location in locations { observe(location) } }
    }
    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        MainActor.assumeIsolated { refreshMonitoring() }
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
        MainActor.assumeIsolated { error = "現在地を取得できませんでした。もう一度お試しください。" }
    }
    nonisolated func locationManager(_ manager: CLLocationManager, monitoringDidFailFor region: CLRegion?, withError failure: Error) {
        MainActor.assumeIsolated { error = "自宅の見守りを開始できませんでした。位置情報の許可を確認してください。" }
    }
}
