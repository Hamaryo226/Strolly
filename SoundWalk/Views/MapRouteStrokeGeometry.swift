import MapKit
import SwiftUI

/// 「すべて」の同色の線は、座標列が一致したときに描画を共有する。
struct MapRouteLineCoordinates: Hashable {
    private let points: [CLLocationCoordinate2D]
    private let coordinateHash: Int

    init(points: [CLLocationCoordinate2D]) {
        self.points = points
        // 集合を広げるときも、座標を再び読み直さない。
        var hasher = Hasher()
        hasher.combine(points.count)
        for point in points {
            hasher.combine(point.latitude)
            hasher.combine(point.longitude)
        }
        coordinateHash = hasher.finalize()
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        guard lhs.coordinateHash == rhs.coordinateHash else { return false }
        return lhs.points.elementsEqual(rhs.points) { $0.latitude == $1.latitude && $0.longitude == $1.longitude }
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(coordinateHash)
    }
}

/// 座標はルートの下準備で作り、MapKit が使っている形状を表示更新の間で再利用する。
final class MapRouteStrokeGeometry: Sendable {
    private let storage: [CLLocationCoordinate2D]
    let pointCount: Int
    var coordinates: [CLLocationCoordinate2D] {
        pointCount == storage.count ? storage : Array(storage.prefix(pointCount))
    }
    @MainActor private weak var polyline: MKPolyline?

    convenience init(coordinates: [CLLocationCoordinate2D]) {
        self.init(storage: coordinates, pointCount: coordinates.count)
    }

    private init(storage: [CLLocationCoordinate2D], pointCount: Int) {
        self.storage = storage
        self.pointCount = pointCount
    }

    /// 途中までの線も、MapKit に渡すまで元の座標バッファを使う。
    func prefix(_ count: Int) -> MapRouteStrokeGeometry {
        MapRouteStrokeGeometry(storage: storage, pointCount: min(max(0, count), pointCount))
    }

    @MainActor func makePolyline() -> MKPolyline? {
        guard pointCount >= 2 else { return nil }
        if let polyline { return polyline }
        let shape = MKPolyline(coordinates: storage, count: pointCount)
        polyline = shape
        return shape
    }

    @MainActor var content: MapPolyline {
        if let polyline = makePolyline() { return MapPolyline(polyline) }
        return MapPolyline(coordinates: coordinates)
    }
}
