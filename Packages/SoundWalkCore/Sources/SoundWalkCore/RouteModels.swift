import Foundation

/// 緯度経度。CoreLocationに依存させず macOS の `swift test` で検証できるよう独自型にしている
public struct GeoPoint: Sendable, Hashable, Codable {
    public var latitude: Double
    public var longitude: Double

    public init(latitude: Double, longitude: Double) {
        self.latitude = latitude
        self.longitude = longitude
    }

    /// 2点間の距離（m、haversine）
    public func distance(to other: GeoPoint) -> Double {
        let r = 6_371_000.0
        let lat1 = latitude * .pi / 180, lat2 = other.latitude * .pi / 180
        let dLat = lat2 - lat1
        let dLon = (other.longitude - longitude) * .pi / 180
        let a = sin(dLat / 2) * sin(dLat / 2) + cos(lat1) * cos(lat2) * sin(dLon / 2) * sin(dLon / 2)
        return 2 * r * atan2(sqrt(a), sqrt(1 - a))
    }

    /// 線形補間（徒歩の数秒〜数十秒間隔なら十分な精度）
    func interpolated(to other: GeoPoint, fraction f: Double) -> GeoPoint {
        GeoPoint(latitude: latitude + (other.latitude - latitude) * f,
                 longitude: longitude + (other.longitude - longitude) * f)
    }
}

/// 時刻付きの座標。位置サンプルにも、切り出したルートの点にも使う
public struct TimedCoordinate: Sendable, Hashable, Codable {
    public var timestamp: Date
    public var coordinate: GeoPoint

    public init(timestamp: Date, coordinate: GeoPoint) {
        self.timestamp = timestamp
        self.coordinate = coordinate
    }
}

/// 1本の再生ラン（一時停止なしの区間）に対応するルート
public struct RouteSegment: Sendable, Equatable, Codable {
    public var songStartMs: Int
    public var songEndMs: Int
    /// 先頭と末尾は再生ランの開始・終了時刻に補間した点。2点以上
    public var points: [TimedCoordinate]

    public var wallStart: Date { points.first!.timestamp }
    public var wallEnd: Date { points.last!.timestamp }

    public var distanceMeters: Double {
        zip(points, points.dropFirst()).reduce(0) { $0 + $1.0.coordinate.distance(to: $1.1.coordinate) }
    }
}

/// 1回の完走に対応するルート。マップ表示とシークバー連動に使う
public struct PlayRoute: Sendable, Equatable, Codable {
    public var segments: [RouteSegment]
    /// 位置サンプルが端点から離れていて、端点を最寄りのサンプルで代用した場合 true
    public var hasApproximateEdges: Bool

    public var distanceMeters: Double { segments.reduce(0) { $0 + $1.distanceMeters } }

    /// 曲の始点を p に合わせたもの（続けて聴いた前の曲の終点と同じ所にする）。
    /// maxShift より離れていれば合わせない（間に記録の切れ目があった等）
    public func withStart(at p: GeoPoint, maxShift: Double) -> PlayRoute {
        var copy = self
        guard let first = copy.segments.first?.points.first, first.coordinate.distance(to: p) <= maxShift else { return self }
        copy.segments[0].points[0].coordinate = p
        return copy
    }

    /// 曲の終点を p に合わせたもの（続けて聴いた次の曲の始点と同じ所にする）
    public func withEnd(at p: GeoPoint, maxShift: Double) -> PlayRoute {
        var copy = self
        guard let s = copy.segments.indices.last, let k = copy.segments[s].points.indices.last,
              copy.segments[s].points[k].coordinate.distance(to: p) <= maxShift else { return self }
        copy.segments[s].points[k].coordinate = p
        return copy
    }

    /// マップに描くための全座標（セグメントごと）
    public var polylines: [[GeoPoint]] { segments.map { $0.points.map(\.coordinate) } }

    /// 一時停止した地点（再生ランの切れ目）
    public var pausePoints: [GeoPoint] { segments.dropLast().compactMap { $0.points.last?.coordinate } }

    public var startPoint: GeoPoint? { segments.first?.points.first?.coordinate }

    /// 位置が届かなかった間（建物の中・地下など）とみなす、点と点の時間の間隔（秒）
    public static let unknownGap: TimeInterval = 90
    /// その間に、これより動いていたら「どこを通ったか分からない区間」（m。立ち止まっていただけなら除く）
    static let unknownGapMinDistance: Double = 30

    /// 位置が届かず、どこを通ったか分からない区間の数（前後の点を直線でつないである）
    public var unknownStretchCount: Int {
        segments.reduce(0) { $0 + Self.unknownStretchIndices($1.points, gap: Self.unknownGap).count }
    }

    /// 位置が届かなかった間の手前の点の添字（i と i+1 の間が分からない区間）
    static func unknownStretchIndices(_ points: [TimedCoordinate], gap: TimeInterval) -> [Int] {
        guard points.count >= 2 else { return [] }
        return (0..<(points.count - 1)).filter { i in
            points[i + 1].timestamp.timeIntervalSince(points[i].timestamp) > gap
                && points[i].coordinate.distance(to: points[i + 1].coordinate) > unknownGapMinDistance
        }
    }
    public var endPoint: GeoPoint? { segments.last?.points.last?.coordinate }

    /// 曲内位置 → その瞬間にいた座標（シークバーのつまみ位置 → マップ上のピン）
    public func coordinate(atSongMs ms: Int) -> GeoPoint? {
        guard let first = segments.first, let last = segments.last else { return nil }
        let ms = min(max(ms, first.songStartMs), last.songEndMs)
        guard let segment = segments.first(where: { ms <= $0.songEndMs }) else { return nil }
        let t = segment.wallStart.addingTimeInterval(Double(ms - segment.songStartMs) / 1000)
        return Self.interpolate(segment.points, at: t)
    }

    /// 座標 → ルート上で最も近い点の曲内位置（マップをタップ → 「この曲の2:14」）
    public func songMs(nearest target: GeoPoint) -> Int? {
        nearest(to: target)?.songMs
    }

    /// ルート上で target に最も近い点の曲内位置と、そこまでの距離（m）
    public func nearest(to target: GeoPoint) -> (songMs: Int, distanceMeters: Double)? {
        var best: (songMs: Int, distanceMeters: Double)?
        for segment in segments {
            for (a, b) in zip(segment.points, segment.points.dropFirst()) {
                let (point, fraction) = Self.project(target, ontoSegmentFrom: a.coordinate, to: b.coordinate)
                let d = point.distance(to: target)
                if let current = best, current.distanceMeters <= d { continue }
                let t = a.timestamp.addingTimeInterval(b.timestamp.timeIntervalSince(a.timestamp) * fraction)
                let ms = segment.songStartMs + Int((t.timeIntervalSince(segment.wallStart) * 1000).rounded())
                best = (min(max(ms, segment.songStartMs), segment.songEndMs), d)
            }
        }
        return best
    }

    /// ルートを囲む範囲（南西・北東）。カメラを合わせるときに使う
    public var bounds: (southWest: GeoPoint, northEast: GeoPoint)? {
        guard let first = segments.first(where: { !$0.points.isEmpty })?.points.first?.coordinate else { return nil }
        var sw = first, ne = first
        for segment in segments {
            for point in segment.points {
                let coordinate = point.coordinate
                sw.latitude = min(sw.latitude, coordinate.latitude)
                sw.longitude = min(sw.longitude, coordinate.longitude)
                ne.latitude = max(ne.latitude, coordinate.latitude)
                ne.longitude = max(ne.longitude, coordinate.longitude)
            }
        }
        return (sw, ne)
    }

    /// 時刻順の点列から時刻tの座標を線形補間。範囲外は端点
    public static func interpolate(_ points: [TimedCoordinate], at t: Date) -> GeoPoint? {
        guard let first = points.first, let last = points.last else { return nil }
        if t <= first.timestamp { return first.coordinate }
        if t >= last.timestamp { return last.coordinate }
        // 二分探索で t を挟む2点を探す
        var lo = 0, hi = points.count - 1
        while hi - lo > 1 {
            let mid = (lo + hi) / 2
            if points[mid].timestamp <= t { lo = mid } else { hi = mid }
        }
        let a = points[lo], b = points[hi]
        let span = b.timestamp.timeIntervalSince(a.timestamp)
        guard span > 0 else { return a.coordinate }
        return a.coordinate.interpolated(to: b.coordinate, fraction: t.timeIntervalSince(a.timestamp) / span)
    }

    /// 平面近似での線分への射影（数十m以内の区間なので十分）
    private static func project(_ p: GeoPoint, ontoSegmentFrom a: GeoPoint, to b: GeoPoint) -> (GeoPoint, Double) {
        let scale = cos(a.latitude * .pi / 180)
        let ax = a.longitude * scale, ay = a.latitude
        let bx = b.longitude * scale, by = b.latitude
        let px = p.longitude * scale, py = p.latitude
        let dx = bx - ax, dy = by - ay
        let lengthSquared = dx * dx + dy * dy
        guard lengthSquared > 0 else { return (a, 0) }
        let f = min(max(((px - ax) * dx + (py - ay) * dy) / lengthSquared, 0), 1)
        return (a.interpolated(to: b, fraction: f), f)
    }
}
