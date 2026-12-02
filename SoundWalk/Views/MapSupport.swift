import CoreLocation
import MapKit
import SoundWalkCore
import SwiftUI

/// マップに描く1曲分のデータ。TrackPlayRecord のJSONを毎フレームデコードしないようにまとめて持つ
struct PlayOverlay: Identifiable, Equatable, Sendable {
    let id: UUID
    let trackID: String
    let title: String
    let artist: String
    let artworkURL: URL?
    let durationMs: Int
    let startedAt: Date?
    let endedAt: Date?
    let startPointIndex: Int?
    /// 曲の再生時間の中央に対応する、ジャケットを載せる共有座標の添字。
    let middlePointIndex: Int?
    let roadMatch: RoadMatchStatus?
    /// 再生履歴から補った再生（以前の Spotify の版。シーク・スキップは未確認）
    let isEstimated: Bool
    /// 途中で通信が切れた・アプリが止まった曲を、あとから最後まで聴いたと確かめたもの（途切れた間のルートはつないだもの）
    let isRecovered: Bool
    /// 電車に乗っていた区間を線路に合わせた
    let hasRail: Bool
    let color: Color
    /// 地図に描く線（毎回の描き直しで座標を変換し直さないよう、先に作っておく）
    let lines: [MapRouteStrokeGeometry]
    /// ルートが変わった時刻（道沿い補正）。同じかどうかの比べ合いは、これと番号・色だけで行う
    /// （ルートの点を全部比べると、地図を描き直すたびに重い）
    let version: Date?
    /// 移動があったか（その場で止まって聴いた曲は false）
    let hasMovement: Bool

    static func == (a: PlayOverlay, b: PlayOverlay) -> Bool {
        a.id == b.id && a.version == b.version && a.color == b.color
    }

    init(record: MapPlayRecord, color: Color, geometry: MapRouteCache.Geometry,
         startPointIndex: Int?, middlePointIndex: Int?) {
        version = record.routeVersion
        lines = geometry.lines
        hasMovement = geometry.hasMovement
        id = record.playID
        trackID = record.trackID
        title = record.title
        artist = record.artist
        artworkURL = record.artworkURL
        durationMs = record.durationMs
        startedAt = record.startedAt
        endedAt = record.endedAt
        self.startPointIndex = startPointIndex
        self.middlePointIndex = middlePointIndex
        roadMatch = record.roadMatchRaw.flatMap(RoadMatchStatus.init(rawValue:))
        isEstimated = record.isEstimated
        isRecovered = record.isRecovered
        hasRail = record.hasRail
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

extension PlayRoute {
    /// ルート全体が収まるカメラ位置（周囲に余白を取る）
    func cameraPosition(padding: Double = 0.35) -> MapCameraPosition? {
        Self.cameraPosition(for: [self], padding: padding)
    }

    /// 曲を選んで詳細を見るときのカメラ位置。シークバーを動かしたときのピンの動きが見やすいよう、
    /// 移動の範囲が小さいほど寄る（その場で聴いた曲は通り1本ほどが見える高さ）
    var detailCameraPosition: MapCameraPosition? {
        guard let bounds else { return nil }
        let span = bounds.southWest.distance(to: bounds.northEast)
        // 範囲が小さいほど余白も詰める（大きい範囲は周りの道も見えるように少し余白を取る）
        let padding = span < 300 ? 0.12 : span < 1000 ? 0.2 : 0.3
        return Self.cameraPosition(for: [self], padding: padding, minimumMeters: 60)
    }

    /// 複数のルートがまとめて収まるカメラ位置
    /// - Parameter minimumMeters: 寄りすぎないよう確保する最小の範囲（m四方）
    /// - Parameter topCoveredFraction: 地図の上に重ねた部品で隠れる、見えている高さの割合。その分だけ上に空ける
    static func cameraPosition(for routes: [PlayRoute], padding: Double = 0.35,
                               minimumMeters: Double = 150, topCoveredFraction: Double = 0) -> MapCameraPosition? {
        cameraPosition(forBounds: routes.compactMap(\.bounds), padding: padding,
                       minimumMeters: minimumMeters, topCoveredFraction: topCoveredFraction)
    }

    static func cameraPosition(forBounds bounds: [(southWest: GeoPoint, northEast: GeoPoint)], padding: Double,
                               minimumMeters: Double = 150, topCoveredFraction: Double = 0) -> MapCameraPosition? {
        guard let first = bounds.first else { return nil }
        var minX = Double.infinity, maxX = -Double.infinity, minY = Double.infinity, maxY = -Double.infinity
        for item in bounds {
            let sw = MKMapPoint(item.southWest.clCoordinate), ne = MKMapPoint(item.northEast.clCoordinate)
            minX = min(minX, sw.x, ne.x); maxX = max(maxX, sw.x, ne.x)
            minY = min(minY, sw.y, ne.y); maxY = max(maxY, sw.y, ne.y)
        }
        var rect = MKMapRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
        // 短いルート（その場で聴いた曲など）でも寄りすぎないよう最低の範囲を確保
        let minimumSide = minimumMeters * MKMapPointsPerMeterAtLatitude(first.southWest.latitude)
        let side = max(rect.width, rect.height, minimumSide)
        rect = rect.insetBy(dx: -(side - rect.width) / 2 - side * padding,
                            dy: -(side - rect.height) / 2 - side * padding)
        // 上の隠れる分だけ、範囲を上（地図の座標では y の小さい方）へ広げる
        let covered = min(max(topCoveredFraction, 0), 0.6)
        if covered > 0 {
            let extra = rect.height * covered / (1 - covered)
            rect = MKMapRect(x: rect.minX, y: rect.minY - extra, width: rect.width, height: rect.height + extra)
        }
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
