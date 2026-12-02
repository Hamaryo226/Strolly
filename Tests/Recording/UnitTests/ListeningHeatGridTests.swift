import CoreLocation
import XCTest

final class ListeningHeatGridTests: XCTestCase {
    func testRepeatedPassesAndSeparatedSegmentsCountOncePerSong() throws {
        let start = CLLocationCoordinate2D(latitude: 35, longitude: 139)
        let end = CLLocationCoordinate2D(latitude: 35.003, longitude: 139)
        var grid = ListeningHeatGrid()
        try grid.countPlay([[start, end, start, end], [start]])
        try grid.countPlay([[start]])

        let cells = try grid.cells()
        XCTAssertGreaterThan(cells.count, 2)
        XCTAssertEqual(cells.first?.intensity, 1)
        for cell in cells.dropFirst() {
            XCTAssertEqual(cell.intensity, log(2) / log(3), accuracy: 0.000_001)
        }
    }

    func testInvalidCoordinatesDoNotSetTheGridOrConnectAcrossGaps() throws {
        var grid = ListeningHeatGrid()
        let invalid = CLLocationCoordinate2D(latitude: .nan, longitude: 139)
        let outsideGlobe = CLLocationCoordinate2D(latitude: 35, longitude: 400)
        try grid.countPlay([[invalid, outsideGlobe]])
        XCTAssertTrue(try grid.cells().isEmpty)

        let start = CLLocationCoordinate2D(latitude: 35, longitude: 139)
        let end = CLLocationCoordinate2D(latitude: 36, longitude: 139)
        try grid.countPlay([[invalid, start, invalid, end, outsideGlobe]])
        let cells = try grid.cells()
        XCTAssertEqual(cells.count, 2)
        XCTAssertTrue(cells.allSatisfy { $0.intensity == 1 })
    }

    func testCellLimitRetainsTheMostVisitedCells() throws {
        var grid = ListeningHeatGrid()
        let points = (0..<950).map { index in
            CLLocationCoordinate2D(latitude: 34 + Double(index) * 0.002, longitude: 139)
        }
        try grid.countPlay(points.map { [$0] })
        try grid.countPlay([[points[870]], [points[887]]])
        try grid.countPlay([[points[887]]])

        let cells = try grid.cells()
        XCTAssertEqual(cells.count, ListeningHeatGrid.maxCells)
        XCTAssertEqual(cells[0].center.latitude, points[887].latitude, accuracy: 0.0005)
        XCTAssertEqual(cells[1].center.latitude, points[870].latitude, accuracy: 0.0005)
        XCTAssertEqual(cells[0].intensity, 1)
        XCTAssertEqual(cells[1].intensity, log(3) / log(4), accuracy: 0.000_001)
        XCTAssertEqual(cells[2].intensity, 0.5, accuracy: 0.000_001)
    }
}
