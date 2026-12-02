import MapKit
import XCTest

final class MapRouteLineCoordinatesTests: XCTestCase {
    func testKeepsTheFirstExactLineAndPreservesDistinctVertexOrder() {
        let start = CLLocationCoordinate2D(latitude: -0.0, longitude: 139)
        let sameStart = CLLocationCoordinate2D(latitude: 0.0, longitude: 139)
        let middle = CLLocationCoordinate2D(latitude: 35, longitude: 139.5)
        let nearbyMiddle = CLLocationCoordinate2D(latitude: 35.0.nextUp, longitude: 139.5)
        let end = CLLocationCoordinate2D(latitude: 36, longitude: 140)
        let lines = [
            [start, middle, end],
            [sameStart, middle, end],
            [sameStart, nearbyMiddle, end],
            [end, middle, sameStart],
            [sameStart, end],
            [start, middle, end],
        ]
        var seen = Set<MapRouteLineCoordinates>()
        let firstOccurrences = lines.indices.filter { seen.insert(.init(points: lines[$0])).inserted }
        XCTAssertEqual(firstOccurrences, [0, 2, 3, 4])
    }
}
