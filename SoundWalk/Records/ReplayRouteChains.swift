import CoreLocation

/// 再生する全体の線と、各曲の終わりがそのどこにあるか。
struct ReplayRouteChains: Sendable {
    struct Prefix {
        let complete: ArraySlice<MapRouteStrokeGeometry>
        let partial: MapRouteStrokeGeometry?

        var indices: Range<Int> { complete.startIndex..<(complete.endIndex + (partial == nil ? 0 : 1)) }

        subscript(index: Int) -> MapRouteStrokeGeometry {
            if index == complete.endIndex, let partial { return partial }
            return complete[index]
        }
    }

    private struct Boundary: Sendable {
        let chainIndex: Int
        let pointCount: Int
    }

    let background: [MapRouteStrokeGeometry]
    private let traveled: [MapRouteStrokeGeometry]
    private let boundaries: [Boundary?]

    init(_ paths: [[CLLocationCoordinate2D]]) throws {
        var chains: [[CLLocationCoordinate2D]] = []
        var boundaries: [Boundary?] = [nil]
        boundaries.reserveCapacity(paths.count + 1)
        for points in paths {
            try Task.checkCancellation()
            if points.count >= 2 {
                if let last = chains.last?.last, let first = points.first,
                   CLLocation(latitude: last.latitude, longitude: last.longitude)
                    .distance(from: CLLocation(latitude: first.latitude, longitude: first.longitude)) < 80 {
                    chains[chains.count - 1].append(contentsOf: points)
                } else {
                    chains.append(points)
                }
            }
            boundaries.append(chains.last.map { Boundary(chainIndex: chains.count - 1, pointCount: $0.count) })
        }
        self.boundaries = boundaries
        background = chains.map(MapRouteStrokeGeometry.init(coordinates:))
        // 下地と通過済みの線は座標バッファを共有し、MapKit のオーバーレイは別々に持つ。
        traveled = chains.map(MapRouteStrokeGeometry.init(coordinates:))
    }

    func walked(before legIndex: Int?) -> Prefix {
        guard let legIndex, boundaries.indices.contains(legIndex), let boundary = boundaries[legIndex] else {
            return Prefix(complete: [], partial: nil)
        }
        let chain = traveled[boundary.chainIndex]
        if boundary.pointCount == chain.pointCount {
            return Prefix(complete: traveled.prefix(boundary.chainIndex + 1), partial: nil)
        }
        let partial = chain.prefix(boundary.pointCount)
        return Prefix(complete: traveled.prefix(boundary.chainIndex), partial: partial)
    }
}
