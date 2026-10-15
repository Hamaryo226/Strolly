import CoreLocation
import Observation
import UIKit

/// 位置情報の許可状態を監視する。イントロ画面と記録開始時のチェックで使う
@MainActor
@Observable
final class LocationPermission: NSObject {
    enum State: Equatable {
        /// まだ確認を出していない
        case notDetermined
        /// 「許可しない」が選ばれた、または設定でオフ
        case denied
        /// スクリーンタイムなどの制限で使えない
        case restricted
        /// 許可されているが「正確な位置情報」がオフ（数km単位のおおまかな位置しか取れない）
        case reducedAccuracy
        /// 使える
        case ready
    }

    /// Info.plist の NSLocationTemporaryUsageDescriptionDictionary のキー
    static let temporaryPurposeKey = "RouteRecording"

    private(set) var authorization: CLAuthorizationStatus
    private(set) var accuracy: CLAccuracyAuthorization

    @ObservationIgnored private let manager = CLLocationManager()

    override init() {
        authorization = manager.authorizationStatus
        accuracy = manager.accuracyAuthorization
        super.init()
        manager.delegate = self
    }

    var state: State {
        switch authorization {
        case .notDetermined: return .notDetermined
        case .denied: return .denied
        case .restricted: return .restricted
        default: return accuracy == .fullAccuracy ? .ready : .reducedAccuracy
        }
    }

    func request() {
        guard authorization == .notDetermined else { return }
        manager.requestWhenInUseAuthorization()
    }

    /// 「正確な位置情報」がオフのとき、このアプリの使用中だけ正確な位置情報を使う確認を出す
    /// - Returns: 正確な位置情報が使えるようになったか
    @discardableResult
    func requestTemporaryFullAccuracy() async -> Bool {
        guard state == .reducedAccuracy else { return state == .ready }
        try? await manager.requestTemporaryFullAccuracyAuthorization(withPurposeKey: Self.temporaryPurposeKey)
        refresh()
        return state == .ready
    }

    func openSettings() {
        if let url = URL(string: UIApplication.openSettingsURLString) {
            UIApplication.shared.open(url)
        }
    }

    private func refresh() {
        authorization = manager.authorizationStatus
        accuracy = manager.accuracyAuthorization
    }
}

extension LocationPermission: CLLocationManagerDelegate {
    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        MainActor.assumeIsolated { refresh() }
    }
}
