import MapKit
import XCTest

final class MapRouteBoundsIndexTests: XCTestCase {
    func testIndexedLookupPreservesDrawOrderAndKeepsSelectedAndUnboundedRoutes() throws {
        var bounds: [MKMapRect?] = (0..<512).map { index in
            let x = Double(index % 32) * 100
            let y = Double(index / 32) * 100
            return MKMapRect(x: x, y: y, width: 0, height: 0)
        }
        bounds[1] = nil
        bounds[7] = MKMapRect(x: 2000, y: 200, width: 0, height: 80)
        bounds[8] = MKMapRect(x: 2000, y: 200, width: 80, height: 0)
        let selected = [1, 7, 10, 12, 45]
        let index = try XCTUnwrap(MapRouteBoundsIndex(count: bounds.count) { bounds[$0] })

        for x in stride(from: 0.0, through: 3100, by: 100) {
            let viewport = MKMapRect(x: x, y: 150, width: 100, height: 100)
            let expected = bounds.indices.filter { offset in
                guard let route = bounds[offset], !selected.contains(offset) else { return true }
                return viewport.minX <= route.maxX && viewport.maxX >= route.minX
                    && viewport.minY <= route.maxY && viewport.maxY >= route.minY
            }
            XCTAssertEqual(index.select(in: viewport, including: selected) { bounds[$0] }, expected)
        }
    }

    func testSmallDataAndBroadViewUseSequentialScan() throws {
        let point = MKMapRect(x: 100, y: 100, width: 0, height: 0)
        XCTAssertNil(MapRouteBoundsIndex(count: 128) { _ in point })
        let index = try XCTUnwrap(MapRouteBoundsIndex(count: 512) { _ in point })
        XCTAssertNil(index.select(in: point, including: []) { _ in point })
    }
}
