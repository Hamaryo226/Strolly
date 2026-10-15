import CoreLocation
import MapKit
import SoundWalkCore
import SwiftUI

/// マップに描く1曲分のデータ。TrackPlayRecord のJSONを毎フレームデコードしないようにまとめて持つ
struct PlayOverlay: Identifiable, Equatable {
    let id: UUID
    let trackID: String
    let title: String
    let artist: String
    let artworkURL: URL?
    let durationMs: Int
    let startedAt: Date?
    let endedAt: Date?
    let route: PlayRoute
    let roadMatch: RoadMatchStatus?
    let color: Color

    init?(record: TrackPlayRecord, color: Color) {
        guard let route = record.route, !route.segments.isEmpty else { return nil }
        id = record.playID
        trackID = record.trackID
        title = record.title
        artist = record.artist
        artworkURL = record.artworkURL
        durationMs = record.durationMs
        startedAt = record.startedAt
        endedAt = record.endedAt
        self.route = route
        roadMatch = record.roadMatch
        self.color = color
    }
}

enum RoutePalette {
    /// 隣り合う曲が見分けやすい順に並べた色
    static let colors: [Color] = [
        Color(red: 0.93, green: 0.30, blue: 0.40),
        Color(red: 0.20, green: 0.55, blue: 0.95),
        Color(red: 0.98, green: 0.65, blue: 0.15),
        Color(red: 0.30, green: 0.75, blue: 0.45),
        Color(red: 0.62, green: 0.40, blue: 0.90),
        Color(red: 0.10, green: 0.75, blue: 0.80),
        Color(red: 0.95, green: 0.45, blue: 0.75),
        Color(red: 0.55, green: 0.60, blue: 0.20),
    ]

    static func color(at index: Int) -> Color { colors[index % colors.count] }
}

extension GeoPoint {
    var clCoordinate: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
    }

    init(_ coordinate: CLLocationCoordinate2D) {
        self.init(latitude: coordinate.latitude, longitude: coordinate.longitude)
    }
}

extension PlayRoute {
    /// ルート全体が収まるカメラ位置（周囲に余白を取る）
    func cameraPosition(padding: Double = 0.35) -> MapCameraPosition? {
        guard let bounds else { return nil }
        let sw = MKMapPoint(bounds.southWest.clCoordinate)
        let ne = MKMapPoint(bounds.northEast.clCoordinate)
        var rect = MKMapRect(x: min(sw.x, ne.x), y: min(sw.y, ne.y),
                             width: abs(ne.x - sw.x), height: abs(ne.y - sw.y))
        // 短いルートでも寄りすぎないよう最低150m四方を確保
        let minimumSide = 150 * MKMapPointsPerMeterAtLatitude(bounds.southWest.latitude)
        let side = max(rect.width, rect.height, minimumSide)
        rect = rect.insetBy(dx: -(side - rect.width) / 2 - side * padding,
                            dy: -(side - rect.height) / 2 - side * padding)
        return .rect(rect)
    }
}

enum TimeText {
    /// 曲内位置の表示（例: 2:14）
    static func songPosition(_ ms: Int) -> String {
        let seconds = max(ms, 0) / 1000
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }

    static func clock(_ date: Date?) -> String {
        guard let date else { return "--:--" }
        return date.formatted(date: .omitted, time: .shortened)
    }

    static func distance(_ meters: Double) -> String {
        meters >= 1000 ? String(format: "%.2fkm", meters / 1000) : "\(Int(meters.rounded()))m"
    }
}
