import MapKit
import SoundWalkCore

/// MapKit の徒歩経路で、区切りの間を道沿いの経路にする。
///
/// 経路検索ではAppleの地図サービスに区間の始点と終点の座標を送る（設定画面で説明している）。
/// MKDirections は短時間に呼びすぎると `loadingThrottled` になるので、間隔を空けて1件ずつ呼ぶ。
actor MapKitLegRouter: LegRouter {
    private let clock = ContinuousClock()
    private var nextRequestAt: ContinuousClock.Instant?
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
            // 待っている間にも別の呼び出しが始められるため、起きたところで間隔を確認し直す。
            while let deadline = nextRequestAt, deadline > clock.now {
                try await clock.sleep(until: deadline)
            }
            try Task.checkCancellation()
            nextRequestAt = clock.now.advanced(by: .seconds(1))

            let request = MKDirections.Request()
            request.source = MKMapItem(placemark: MKPlacemark(coordinate: start.clCoordinate))
            request.destination = MKMapItem(placemark: MKPlacemark(coordinate: end.clCoordinate))
            request.transportType = .walking
            request.requestsAlternateRoutes = alternates

            do {
                let directions = await WalkingDirectionsRequest(MKDirections(request: request))
                let response = try await directions.calculate()
                try Task.checkCancellation()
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

/// 経路検索を止めるときは MapKit の完了を待たずに呼び出し側も解放する。
@MainActor
private final class WalkingDirectionsRequest {
    private let directions: MKDirections
    private var continuation: CheckedContinuation<MKDirections.Response, any Error>?

    init(_ directions: MKDirections) { self.directions = directions }

    func calculate() async throws -> MKDirections.Response {
        try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                self.continuation = continuation
                directions.calculate { [weak self] response, error in
                    Task { @MainActor in self?.finish(response, error: error) }
                }
            }
        } onCancel: {
            Task { @MainActor in self.cancel() }
        }
    }

    private func finish(_ response: MKDirections.Response?, error: (any Error)?) {
        guard let continuation else { return }
        self.continuation = nil
        if let error { continuation.resume(throwing: error) }
        else if let response { continuation.resume(returning: response) }
        else { continuation.resume(throwing: MKError(.directionsNotFound)) }
    }

    private func cancel() {
        guard let continuation else { return }
        self.continuation = nil
        directions.cancel()
        continuation.resume(throwing: CancellationError())
    }
}

enum RoadMatchingSettings {
    static let key = "roadMatchingEnabled"

    /// 初期値はオン
    static var isEnabled: Bool {
        UserDefaults.standard.object(forKey: key) as? Bool ?? true
    }
}
