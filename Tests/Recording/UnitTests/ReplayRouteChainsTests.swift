import MapKit
import XCTest

@MainActor
final class ReplayRouteChainsTests: XCTestCase {
    func testContinuousAndSeparateStrokesStayInOrderWhenSeekingBothWays() throws {
        let first = path([139, 139.001])
        let second = path([139.0011, 139.002])
        let third = path([139.02, 139.021])
        let fourth = path([139.0211, 139.022])
        let last = path([139.1, 139.12])
        let routes = try ReplayRouteChains([first, second, [], third, fourth, last])
        XCTAssertEqual(routes.background.map { $0.coordinates.map(\.longitude) }, [
            [139, 139.001, 139.0011, 139.002],
            [139.02, 139.021, 139.0211, 139.022],
            [139.1, 139.12]
        ])

        XCTAssertTrue(routes.walked(before: nil).indices.isEmpty)
        XCTAssertTrue(routes.walked(before: 0).indices.isEmpty)
        let early = routes.walked(before: 1)
        XCTAssertTrue(early.complete.isEmpty)
        XCTAssertEqual(early.partial?.coordinates.map(\.longitude), [139, 139.001])
        let afterFirst = routes.walked(before: 2)
        let firstCompleted = try XCTUnwrap(afterFirst.complete.first)
        XCTAssertNil(afterFirst.partial)
        XCTAssertEqual(afterFirst.indices.count, 1)
        XCTAssertTrue(routes.walked(before: 3).complete.first === firstCompleted)

        let halfway = routes.walked(before: 4)
        XCTAssertEqual(halfway.indices.count, 2)
        XCTAssertTrue(halfway[0] === firstCompleted)
        XCTAssertEqual(halfway[1].coordinates.map(\.longitude), [139.02, 139.021])
        let end = routes.walked(before: 6)
        XCTAssertEqual(end.indices.count, 3)
        XCTAssertNil(end.partial)
        XCTAssertTrue(end[0] === firstCompleted)
        XCTAssertEqual(end[2].coordinates.map(\.longitude), [139.1, 139.12])

        let rewind = routes.walked(before: 1)
        XCTAssertEqual(rewind.partial?.coordinates.map(\.longitude), early.partial?.coordinates.map(\.longitude))
        XCTAssertTrue(routes.walked(before: 5).complete.first === firstCompleted)

        let background = try XCTUnwrap(routes.background.first?.makePolyline())
        let traveled = try XCTUnwrap(firstCompleted.makePolyline())
        XCTAssertFalse(background === traveled)
        XCTAssertTrue(routes.walked(before: 5).complete.first?.makePolyline() === traveled)

        let partial = try XCTUnwrap(early.partial)
        let shape = try XCTUnwrap(partial.makePolyline())
        XCTAssertEqual(shape.pointCount, 2)
        XCTAssertEqual(shape.points()[1].coordinate.longitude, 139.001, accuracy: 0.000001)
    }

    private func path(_ longitudes: [Double]) -> [CLLocationCoordinate2D] {
        longitudes.map { CLLocationCoordinate2D(latitude: 35, longitude: $0) }
    }
}
