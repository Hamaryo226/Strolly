import Foundation

/// 地図に描く線の点を減らす（Douglas–Peucker）。見た目が変わらない程度の誤差（数メートル）で、
/// まっすぐな所の点を省く。GPS は数秒ごとに点があるので、長い線ほど点が多く、地図の描き直しが重くなる
public enum LineSimplifier {
    /// toleranceMeters より線からずれない点は省く（先頭と末尾は必ず残す）
    public static func simplify(_ points: [GeoPoint], toleranceMeters: Double) -> [GeoPoint] {
        guard points.count > 2, toleranceMeters > 0 else { return points }
        return Geo.douglasPeucker(points, tolerance: toleranceMeters).map { points[$0] }
    }
}
