import MapKit
import SoundWalkCore

/// Includes both the projected line query and the spherical distance check for single points.
struct NearbyRouteArea {
    let south: Double
    let north: Double
    let west: Double
    let east: Double

    init(point: GeoPoint, radius: Double, rect: MKMapRect) {
        // Use a conservative lower bound for Earth's local radius when bounding the point query.
        let latitudePadding = radius / 6_300_000 * 180 / .pi
        let padded = rect.insetBy(dx: -2, dy: -2)
        let top = MKMapPoint(x: padded.midX, y: padded.minY).coordinate.latitude
        let bottom = MKMapPoint(x: padded.midX, y: padded.maxY).coordinate.latitude
        south = min(point.latitude - latitudePadding, bottom)
        north = max(point.latitude + latitudePadding, top)
        let maxLatitude = max(abs(south), abs(north))
        let longitudePadding = maxLatitude < 80
            ? max(latitudePadding / cos(maxLatitude * .pi / 180), padded.size.width / MKMapRect.world.size.width * 180)
            : 180
        west = point.longitude - longitudePadding
        east = point.longitude + longitudePadding
    }

    func mayIntersect(_ bounds: MapPlayRecord.RouteBounds?) -> Bool {
        switch bounds {
        case nil: return true  // An older route still needs its first exact check.
        case .noRoute: return false
        case .area(let sw, let ne):
            // Coordinates beyond the Mercator projection's effective range are checked exactly.
            guard south > -80, north < 80, sw.latitude > -85, ne.latitude < 85,
                  sw.longitude >= -180, ne.longitude <= 180 else { return true }
            guard sw.latitude <= north, ne.latitude >= south else { return false }
            if sw.longitude <= east && ne.longitude >= west { return true }
            if west < -180 { return ne.longitude >= west + 360 }
            if east > 180 { return sw.longitude <= east - 360 }
            return false
        }
    }

    /// 範囲のない旧記録や補正済みの経路も残し、ストアで安全に除外できるものだけを外す。
    func storedCandidates() -> Predicate<TrackPlayRecord> {
        let processed = TrackPlayStatus.processed.rawValue
        let unversioned = Date.distantPast
        // 日付変更線と高緯度では、経度で除外せず従来の地理判定に渡す。
        guard south > -80, north < 80, west >= -180, east <= 180 else {
            return #Predicate { $0.statusRaw == processed }
        }
        typealias Expressions = PredicateExpressions
        return Predicate { play in
            let status = Expressions.KeyPath(root: play, keyPath: \.statusRaw)
            let source = Expressions.KeyPath(root: play, keyPath: \.routeBoundsSource)
            let matched = Expressions.KeyPath(root: play, keyPath: \.roadMatchedAt)
            let processedAt = Expressions.KeyPath(root: play, keyPath: \.processedAt)
            let defaultDate = Expressions.Value(unversioned)
            let revision = Expressions.NilCoalesce(lhs: matched,
                rhs: Expressions.NilCoalesce(lhs: processedAt, rhs: defaultDate))
            let noSource = Expressions.Equal(lhs: source, rhs: Expressions.Value<Date?>(nil))
            let staleBounds = Expressions.NotEqual(lhs: Expressions.NilCoalesce(lhs: source, rhs: defaultDate), rhs: revision)
            let unknownBounds = Expressions.Disjunction(lhs: noSource, rhs: staleBounds)

            let south = Expressions.NilCoalesce(lhs: Expressions.KeyPath(root: play, keyPath: \.routeSouth),
                                                rhs: Expressions.Value(-90.0))
            let north = Expressions.NilCoalesce(lhs: Expressions.KeyPath(root: play, keyPath: \.routeNorth),
                                                rhs: Expressions.Value(90.0))
            let west = Expressions.NilCoalesce(lhs: Expressions.KeyPath(root: play, keyPath: \.routeWest),
                                               rhs: Expressions.Value(-181.0))
            let east = Expressions.NilCoalesce(lhs: Expressions.KeyPath(root: play, keyPath: \.routeEast),
                                               rhs: Expressions.Value(181.0))
            let polar = Expressions.Disjunction(
                lhs: Expressions.Comparison(lhs: south, rhs: Expressions.Value(-85.0), op: .lessThanOrEqual),
                rhs: Expressions.Comparison(lhs: north, rhs: Expressions.Value(85.0), op: .greaterThanOrEqual))
            let outsideWorld = Expressions.Disjunction(
                lhs: Expressions.Comparison(lhs: west, rhs: Expressions.Value(-180.0), op: .lessThan),
                rhs: Expressions.Comparison(lhs: east, rhs: Expressions.Value(180.0), op: .greaterThan))
            let overlap = Expressions.Conjunction(
                lhs: Expressions.Comparison(lhs: west, rhs: Expressions.Value(self.east), op: .lessThanOrEqual),
                rhs: Expressions.Comparison(lhs: east, rhs: Expressions.Value(self.west), op: .greaterThanOrEqual))
            let needsExactCheck = Expressions.Disjunction(lhs: unknownBounds,
                rhs: Expressions.Disjunction(lhs: polar, rhs: outsideWorld))
            return Expressions.Conjunction(lhs: Expressions.Equal(lhs: status, rhs: Expressions.Value(processed)),
                rhs: Expressions.Disjunction(lhs: needsExactCheck, rhs: overlap))
        }
    }
}

/// 記録順に区切ったまとまりの範囲。検索するたびに遠い記録を一曲ずつ確認しない。
struct NearbyRouteBlocks: Sendable {
    private static let blockSize = 32
    private var bounds: [MapPlayRecord.RouteBounds?]

    init?(_ plays: [MapPlayRecord]) throws {
        guard plays.count >= 256 else { return nil }
        bounds = try stride(from: 0, to: plays.count, by: Self.blockSize).map { start in
            try Task.checkCancellation()
            return Self.envelope(of: plays[start..<min(start + Self.blockSize, plays.count)])
        }
    }

    func updating(_ plays: [MapPlayRecord], at indices: [Int]) -> Self {
        var updated = self
        for block in Set(indices.map { $0 / Self.blockSize }) {
            let start = block * Self.blockSize
            updated.bounds[block] = Self.envelope(of: plays[start..<min(start + Self.blockSize, plays.count)])
        }
        return updated
    }

    func matchingRanges(in area: NearbyRouteArea, playCount: Int) throws -> [Range<Int>]? {
        var ranges: [Range<Int>] = []
        var candidates = 0
        for (block, box) in bounds.enumerated() {
            try Task.checkCancellation()
            guard area.mayIntersect(box) else { continue }
            let start = block * Self.blockSize
            let range = start..<min(start + Self.blockSize, playCount)
            candidates += range.count
            // 多くの記録が近い日は、まとまりに分ける費用を抑えて順に調べる。
            guard candidates < playCount / 2 else { return nil }
            ranges.append(range)
        }
        return ranges
    }

    private static func envelope(of plays: ArraySlice<MapPlayRecord>) -> MapPlayRecord.RouteBounds? {
        var south = Double.infinity, west = Double.infinity
        var north = -Double.infinity, east = -Double.infinity
        for play in plays {
            switch play.indexedBounds {
            case nil: return nil // 未計算の経路は、候補から外さない。
            case .noRoute: continue
            case let .area(sw, ne):
                guard sw.latitude.isFinite, ne.latitude.isFinite, sw.longitude.isFinite, ne.longitude.isFinite,
                      sw.latitude <= ne.latitude, sw.longitude <= ne.longitude else { return nil }
                south = min(south, sw.latitude)
                west = min(west, sw.longitude)
                north = max(north, ne.latitude)
                east = max(east, ne.longitude)
            }
        }
        guard south.isFinite else { return .noRoute }
        return .area(southWest: GeoPoint(latitude: south, longitude: west),
                     northEast: GeoPoint(latitude: north, longitude: east))
    }
}
