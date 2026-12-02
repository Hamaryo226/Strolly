import XCTest
@testable import SoundWalkCore

final class PreparedPathTests: XCTestCase {
    func testRepeatedVerticesPreserveInterpolationAndFirstProjection() {
        let start = GeoPoint(latitude: 0, longitude: 0)
        let end = GeoPoint(latitude: 0, longitude: 0.01)
        let middle = GeoPoint(latitude: 0, longitude: 0.005)
        let legDistance = start.distance(to: end)
        let path = Geo.PreparedPath([start, start, end, end, start, end])

        XCTAssertEqual(path.distance(atVertex: 1), 0)
        XCTAssertEqual(path.distance(atVertex: 3), legDistance)
        XCTAssertEqual(path.point(at: 0), start)
        XCTAssertEqual(path.point(at: legDistance), end)
        XCTAssertEqual(path.point(at: legDistance / 2), middle)
        XCTAssertEqual(path.point(at: path.length + 1), end)
        let projection = path.project(middle)
        XCTAssertEqual(projection.distance, 0, accuracy: 1e-9)
        XCTAssertEqual(projection.along, legDistance / 2, accuracy: 1e-9)
    }

    func testInvalidDistanceDoesNotHideAnEarlierUsableSegment() {
        let start = GeoPoint(latitude: 0, longitude: 0)
        let end = GeoPoint(latitude: 0, longitude: 0.01)
        let invalid = GeoPoint(latitude: .nan, longitude: 0)
        let path = Geo.PreparedPath([start, end, invalid])

        XCTAssertTrue(path.length.isNaN)
        XCTAssertEqual(path.point(at: start.distance(to: end) / 2), GeoPoint(latitude: 0, longitude: 0.005))
        XCTAssertTrue(path.point(at: .infinity).latitude.isNaN)
    }
}
