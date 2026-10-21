import MapKit
import SoundWalkCore

/// MapKit の徒歩経路で、区切りの間を道沿いの経路にする。
///
/// 経路検索ではAppleの地図サービスに区間の始点と終点の座標を送る（設定画面で説明している）。
/// MKDirections は短時間に呼びすぎると `loadingThrottled` になるので、間隔を空けて1件ずつ呼ぶ。
actor MapKitLegRouter: LegRouter {
    private var lastRequestAt = Date.distantPast
    private let minimumInterval: TimeInterval = 1.0
    private let maxAttempts = 3

    func route(from start: GeoPoint, to end: GeoPoint) async throws -> [GeoPoint]? {
        try await request(from: start, to: end, alternates: false).first
    }

    /// 別の道も含めた候補（点がまばらな区間で、時間に合う道を選ぶため）
    func routes(from start: GeoPoint, to end: GeoPoint) async throws -> [[GeoPoint]] {
        try await request(from: start, to: end, alternates: true)
    }

    private func request(from start: GeoPoint, to end: GeoPoint, alternates: Bool) async throws -> [[GeoPoint]] {
        for attempt in 0..<maxAttempts {
            let wait = minimumInterval - Date().timeIntervalSince(lastRequestAt)
            if wait > 0 { try await Task.sleep(for: .seconds(wait)) }
            lastRequestAt = Date()

            let request = MKDirections.Request()
            request.source = MKMapItem(placemark: MKPlacemark(coordinate: start.clCoordinate))
            request.destination = MKMapItem(placemark: MKPlacemark(coordinate: end.clCoordinate))
            request.transportType = .walking
            request.requestsAlternateRoutes = alternates

            do {
                let response = try await MKDirections(request: request).calculate()
                return response.routes.compactMap { route in
                    let polyline = route.polyline
                    guard polyline.pointCount >= 2 else { return nil }
                    var coordinates = [CLLocationCoordinate2D](repeating: kCLLocationCoordinate2DInvalid,
                                                               count: polyline.pointCount)
                    polyline.getCoordinates(&coordinates, range: NSRange(location: 0, length: polyline.pointCount))
                    return coordinates.map(GeoPoint.init)
                }
            } catch let error as MKError where error.code == .loadingThrottled {
                // 呼びすぎ。少し待って再試行
                try await Task.sleep(for: .seconds(Double(10 * (attempt + 1))))
            } catch let error as MKError where error.code == .directionsNotFound {
                return []
            }
        }
        return []
    }
}

enum RoadMatchingSettings {
    static let key = "roadMatchingEnabled"

    /// 初期値はオン
    static var isEnabled: Bool {
        UserDefaults.standard.object(forKey: key) as? Bool ?? true
    }
}
