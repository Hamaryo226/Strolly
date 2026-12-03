import XCTest
@testable import SoundWalkCore

final class RailEdgeIndexTests: XCTestCase {
    func testSearchWithinRadiusMatchesTheUnboundedSearchAndFilter() {
        for latitude in [0.0, 80.0] {
            var lines = (0..<18).flatMap { row in
                (0..<18).map { column -> RailLine in
                    let y = latitude + Double(row - 9) * 0.001
                    let x = 139 + Double(column - 9) * 0.001
                    let id = Int64(2 * (row * 18 + column))
                    let a = GeoPoint(latitude: y, longitude: x)
                    let b = GeoPoint(latitude: y + 0.0008, longitude: x + 0.0008)
                    return RailLine(nodeIDs: [id, id + 1], points: [a, b])
                }
            }
            // 両端が離れていても、範囲を横切る辺は候補に残る。
            lines.append(RailLine(nodeIDs: [1000, 1001], points: [
                GeoPoint(latitude: latitude, longitude: 138.98),
                GeoPoint(latitude: latitude, longitude: 139.02)
            ]))
            let network = RailNetwork(lines: lines, transferRadius: 0)
            let crossing = GeoPoint(latitude: latitude, longitude: 139.015)
            XCTAssertEqual(network.nearest(to: crossing, within: 1)?.edge, lines.count - 1)

            for index in 0..<20 {
                let query = GeoPoint(latitude: latitude + Double(index - 10) * 0.00091,
                                     longitude: 139 + Double(index % 7 - 3) * 0.00083)
                let all = network.nearest(to: query, count: 8)
                let closest = network.nearest(to: query)
                let radii: [Double] = [0, closest?.distance ?? 0, 60, 120, 200]
                for radius in radii {
                    XCTAssertEqual(network.nearest(to: query, count: 8, within: radius), all.filter { $0.distance <= radius })
                    XCTAssertEqual(network.nearest(to: query, within: radius), closest.flatMap { $0.distance <= radius ? $0 : nil })
                }
            }
        }
    }

    func testEquallyDistantEdgesKeepTheirOriginalOrder() {
        let latitudes = [0.0005, -0.0005] + (0..<260).map { 1 + Double($0) * 0.001 }
        let lines = latitudes.enumerated().map { index, y in
            RailLine(nodeIDs: [Int64(index * 2), Int64(index * 2 + 1)], points: [
                GeoPoint(latitude: y, longitude: -0.003),
                GeoPoint(latitude: y, longitude: 0.003)
            ])
        }
        let network = RailNetwork(lines: lines, transferRadius: 0)
        let query = GeoPoint(latitude: 0, longitude: 0)
        XCTAssertEqual(network.nearest(to: query, within: 100)?.edge, 0)
        XCTAssertEqual(network.nearest(to: query, count: 2, within: 100).map(\.edge), [0, 1])
    }
}
