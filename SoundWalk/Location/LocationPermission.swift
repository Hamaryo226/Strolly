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
    @ObservationIgnored var onAuthorizationChange: (() -> Void)?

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

    /// 「常に許可」か。常時記録で、アプリが終了したあと位置の変化で再起動されるのに必要
    var isAlways: Bool { authorization == .authorizedAlways }

    /// 「使用中のみ」から「常に」へ変える確認を出したか。iOSはこの確認を1回しか出さないので、
    /// 出したあとも「使用中のみ」なら設定アプリへ案内する
    private(set) var didAskAlways = UserDefaults.standard.bool(forKey: LocationPermission.didAskAlwaysKey)
    private static let didAskAlwaysKey = "locationDidAskAlways"

    func request() {
        guard authorization == .notDetermined else { return }
        manager.requestWhenInUseAuthorization()
    }

    /// 「使用中のみ」のときに「常に許可」へ変える確認を出す。もう出したあとなら設定アプリを開く
    func requestAlways() {
        guard authorization == .authorizedWhenInUse else { return }
        guard !didAskAlways else {
            openSettings()
            return
        }
        didAskAlways = true
        UserDefaults.standard.set(true, forKey: Self.didAskAlwaysKey)
        manager.requestAlwaysAuthorization()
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
        let status = manager.authorizationStatus
        let precision = manager.accuracyAuthorization
        let changed = authorization != status
        if changed { authorization = status }
        if accuracy != precision { accuracy = precision }
        if changed { onAuthorizationChange?() }
    }
}

extension LocationPermission: CLLocationManagerDelegate {
    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        MainActor.assumeIsolated { refresh() }
    }
}
