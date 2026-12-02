import Foundation

/// 線路の辺を緯度・経度の範囲で絞り込む。両端が範囲の外にある長い辺も取りこぼさない。
struct RailEdgeIndex: Sendable {
    struct Span: Sendable {
        let edge: Int
        let lower: Double
        var maximumUpper: Double
    }

    private struct Axis: Sendable {
        let spans: [Span]

        init(nodes: [GeoPoint], edges: [RailNetwork.Edge], coordinate: KeyPath<GeoPoint, Double>) {
            var spans = edges.enumerated().map { index, edge in
                let a = nodes[edge.a][keyPath: coordinate], b = nodes[edge.b][keyPath: coordinate]
                return Span(edge: index, lower: min(a, b), maximumUpper: max(a, b))
            }
            spans.sort { $0.lower < $1.lower }
            var upper = -Double.infinity
            for index in spans.indices {
                upper = max(upper, spans[index].maximumUpper)
                spans[index].maximumUpper = upper
            }
            self.spans = spans
        }

        func overlapping(_ range: ClosedRange<Double>) -> ArraySlice<Span> {
            let first = boundary { $0.maximumUpper >= range.lowerBound }
            let end = boundary { $0.lower > range.upperBound }
            return spans[first..<max(first, end)]
        }

        private func boundary(_ predicate: (Span) -> Bool) -> Int {
            var lower = 0, upper = spans.count
            while lower < upper {
                let middle = lower + (upper - lower) / 2
                if predicate(spans[middle]) { upper = middle }
                else { lower = middle + 1 }
            }
            return lower
        }
    }

    private let latitudes: Axis
    private let longitudes: Axis

    init?(nodes: [GeoPoint], edges: [RailNetwork.Edge]) {
        guard edges.count >= 256, nodes.allSatisfy(Self.isGeographic) else { return nil }
        latitudes = Axis(nodes: nodes, edges: edges, coordinate: \.latitude)
        longitudes = Axis(nodes: nodes, edges: edges, coordinate: \.longitude)
    }

    func candidates(near point: GeoPoint, plane: Geo.Plane, radius: Double) -> ArraySlice<Span>? {
        guard radius.isFinite, Self.isGeographic(point) else { return nil }
        // 射影時の丸めで、距離の上限上にある辺を落とさない。
        let reach = radius + 0.001
        let dy = reach / plane.ky, dx = reach / abs(plane.kx)
        let latitude = latitudes.overlapping((point.latitude - dy)...(point.latitude + dy))
        let longitude = longitudes.overlapping((point.longitude - dx)...(point.longitude + dx))
        return latitude.count <= longitude.count ? latitude : longitude
    }

    private static func isGeographic(_ point: GeoPoint) -> Bool {
        abs(point.latitude) <= 90 && abs(point.longitude) <= 180
    }
}
