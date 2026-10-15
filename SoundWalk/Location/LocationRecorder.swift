import CoreLocation
import Foundation

/// 位置情報の連続取得。
///
/// liveUpdates ではなく CLLocationManager の連続更新を使うのは、静止中も更新を止めずに
/// アプリをバックグラウンドで生かし続けるため（その間にSpotifyのポーリングを回す）。
/// `CLBackgroundActivitySession` により「使用中のみ許可」でもバックグラウンド継続できる（iOS 17+）。
@MainActor
final class LocationRecorder: NSObject {
    private let manager = CLLocationManager()
    private var backgroundSession: CLBackgroundActivitySession?
    private var continuation: AsyncStream<CLLocation>.Continuation?

    /// この精度より悪いサンプルは捨てる（m）
    var maximumAccuracy: CLLocationAccuracy = 50

    override init() {
        super.init()
        manager.delegate = self
        manager.activityType = .fitness
        manager.desiredAccuracy = kCLLocationAccuracyBest
        manager.distanceFilter = 5
        manager.pausesLocationUpdatesAutomatically = false
    }

    var authorizationStatus: CLAuthorizationStatus { manager.authorizationStatus }

    func requestAuthorization() {
        if manager.authorizationStatus == .notDetermined {
            manager.requestWhenInUseAuthorization()
        }
    }

    /// フォアグラウンドで呼ぶこと（バックグラウンド継続の条件）
    func start() -> AsyncStream<CLLocation> {
        stop()
        backgroundSession = CLBackgroundActivitySession()
        manager.allowsBackgroundLocationUpdates = true
        manager.showsBackgroundLocationIndicator = true

        let stream = AsyncStream<CLLocation> { continuation in
            self.continuation = continuation
        }
        manager.startUpdatingLocation()
        return stream
    }

    func stop() {
        manager.stopUpdatingLocation()
        manager.allowsBackgroundLocationUpdates = false
        backgroundSession?.invalidate()
        backgroundSession = nil
        continuation?.finish()
        continuation = nil
    }
}

extension LocationRecorder: CLLocationManagerDelegate {
    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        MainActor.assumeIsolated {
            for location in locations
            where location.horizontalAccuracy >= 0 && location.horizontalAccuracy <= maximumAccuracy {
                continuation?.yield(location)
            }
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        // 一時的な失敗（kCLErrorLocationUnknown）は無視して更新を待つ
    }
}
