import Foundation

/// 地図に描く線の点を減らす（Douglas–Peucker）。見た目が変わらない程度の誤差（数メートル）で、
/// まっすぐな所の点を省く。GPS は数秒ごとに点があるので、長い線ほど点が多く、地図の描き直しが重くなる
public enum LineSimplifier {
    /// toleranceMeters より線からずれない点は省く（先頭と末尾は必ず残す）
    public static func simplify(_ points: [GeoPoint], toleranceMeters: Double) -> [GeoPoint] {
        simplify(points, toleranceMeters: toleranceMeters, checkCancellation: {})
    }

    public static func simplify(_ points: [GeoPoint], toleranceMeters: Double, checkCancellation: () throws -> Void) rethrows -> [GeoPoint] {
        try checkCancellation()
        guard points.count > 2, toleranceMeters > 0 else { return points }
        return try simplifiedPoints(points[...], toleranceMeters: toleranceMeters, checkCancellation: checkCancellation)
    }

    public static func simplify(_ points: ArraySlice<GeoPoint>, toleranceMeters: Double,
                                checkCancellation: () throws -> Void) rethrows -> [GeoPoint] {
        try checkCancellation()
        guard points.count > 2, toleranceMeters > 0 else { return Array(points) }
        return try simplifiedPoints(points, toleranceMeters: toleranceMeters, checkCancellation: checkCancellation)
    }

    private static func simplifiedPoints(_ points: ArraySlice<GeoPoint>, toleranceMeters: Double,
                                         checkCancellation: () throws -> Void) rethrows -> [GeoPoint] {
        return try Geo.douglasPeucker(points, tolerance: toleranceMeters, checkCancellation: checkCancellation).map {
            points[points.startIndex + $0]
        }
    }
}
