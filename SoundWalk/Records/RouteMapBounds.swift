import MapKit
import SoundWalkCore

enum RouteMapBounds {
    static func covering<Paths: Collection>(_ paths: Paths, pointSize: Double = 1) -> MKMapRect? where Paths.Element == [GeoPoint] {
        var south = Double.infinity, west = Double.infinity
        var north = -Double.infinity, east = -Double.infinity
        for path in paths {
            guard !Task.isCancelled else { return nil }
            for point in path {
                guard point.latitude.isFinite, point.longitude.isFinite else {
                    return projectingEachPoint(paths, pointSize: pointSize)
                }
                south = min(south, point.latitude)
                west = min(west, point.longitude)
                north = max(north, point.latitude)
                east = max(east, point.longitude)
            }
        }
        guard south <= north else { return nil }
        // メルカトル図法では経度と緯度がそれぞれ一方の軸を決める。
        // 極付近・経度の端・範囲外の記録は MapKit の点ごとの処理に任せる。
        guard south >= -85, north <= 85, west > -180, east < 180 else {
            return projectingEachPoint(paths, pointSize: pointSize)
        }
        let topLeft = MKMapPoint(CLLocationCoordinate2D(latitude: north, longitude: west))
        let bottomRight = MKMapPoint(CLLocationCoordinate2D(latitude: south, longitude: east))
        return MKMapRect(x: topLeft.x, y: topLeft.y,
                         width: (bottomRight.x + pointSize) - topLeft.x,
                         height: (bottomRight.y + pointSize) - topLeft.y)
    }

    private static func projectingEachPoint<Paths: Collection>(_ paths: Paths, pointSize: Double) -> MKMapRect?
    where Paths.Element == [GeoPoint] {
        var rect = MKMapRect.null
        for path in paths {
            guard !Task.isCancelled else { return nil }
            for coordinate in path {
                let point = MKMapPoint(coordinate.clCoordinate)
                rect = rect.union(MKMapRect(x: point.x, y: point.y, width: pointSize, height: pointSize))
            }
        }
        return rect.isNull ? nil : rect
    }
}
