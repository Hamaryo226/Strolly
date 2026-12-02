import MapKit
import SoundWalkCore
import XCTest

final class MapAnnotationIndexTests: XCTestCase {
    func testPanningInsideTheSameCandidateRangesReusesTheSelection() throws {
        let fixture = Fixture()
        let index = try fixture.index()
        var cache = MapAnnotationIndex.SelectionCache()
        let first = try XCTUnwrap(index.select(in: fixture.viewport(x: 2, y: 2), points: fixture.points,
                                               selectedStart: nil, selectedMiddle: nil, reusing: &cache))
        let next = try XCTUnwrap(index.select(in: fixture.viewport(x: 8, y: 10), points: fixture.points,
                                              selectedStart: nil, selectedMiddle: nil, reusing: &cache))
        XCTAssertEqual(first, next)
        first.overlays.withUnsafeBufferPointer { firstBuffer in
            next.overlays.withUnsafeBufferPointer { nextBuffer in
                XCTAssertEqual(firstBuffer.baseAddress, nextBuffer.baseAddress)
            }
        }
        XCTAssertEqual(first.overlays, first.overlays.sorted(by: >))
        XCTAssertEqual(Set(first.points), fixture.pointsInside(fixture.viewport(x: 2, y: 2)))
    }

    func testCrossingTheViewportEdgeAndChangingSelectedAnchorsRebuildsTheResult() throws {
        let fixture = Fixture()
        let index = try fixture.index()
        var cache = MapAnnotationIndex.SelectionCache()
        let first = fixture.viewport(x: 2, y: 2)
        let shifted = fixture.viewport(x: 33, y: 31)
        let original = try XCTUnwrap(index.select(in: first, points: fixture.points, selectedStart: nil,
                                                  selectedMiddle: nil, reusing: &cache))
        let moved = try XCTUnwrap(index.select(in: shifted, points: fixture.points, selectedStart: nil,
                                               selectedMiddle: nil, reusing: &cache))
        XCTAssertNotEqual(original, moved)
        XCTAssertEqual(Set(moved.points), fixture.pointsInside(shifted))

        let selectedStart = fixture.points.count - 2
        let selectedMiddle = fixture.points.count - 1
        let selected = try XCTUnwrap(index.select(in: shifted, points: fixture.points, selectedStart: selectedStart,
                                                   selectedMiddle: selectedMiddle, reusing: &cache))
        XCTAssertEqual(Set(selected.points), fixture.pointsInside(shifted).union([selectedStart, selectedMiddle]))
        XCTAssertEqual(selected.overlays, fixture.overlaysUsing(Set(selected.points)))
        XCTAssertEqual(index.select(in: shifted, points: fixture.points, selectedStart: nil,
                                    selectedMiddle: nil, reusing: &cache), moved)
    }

    func testCacheDoesNotSurviveARebuiltIndexWithDifferentSongMembership() throws {
        let fixture = Fixture()
        let index = try fixture.index()
        let updated = try XCTUnwrap(MapAnnotationIndex(points: fixture.points, overlayCount: fixture.points.count) {
            let reverseIndex = fixture.points.count - 1 - $0
            return (reverseIndex, reverseIndex)
        })
        let viewport = fixture.viewport(x: 2, y: 2)
        var cache = MapAnnotationIndex.SelectionCache()
        let original = try XCTUnwrap(index.select(in: viewport, points: fixture.points, selectedStart: nil,
                                                  selectedMiddle: nil, reusing: &cache))
        let rebuilt = try XCTUnwrap(updated.select(in: viewport, points: fixture.points, selectedStart: nil,
                                                   selectedMiddle: nil, reusing: &cache))
        XCTAssertEqual(original.points, rebuilt.points)
        XCTAssertNotEqual(original.overlays, rebuilt.overlays)
        XCTAssertEqual(rebuilt.overlays, rebuilt.points.map { fixture.points.count - 1 - $0 }.sorted(by: >))
    }

    func testDenseViewportFallbackStillAllowsReturningToASparseViewport() throws {
        let fixture = Fixture()
        let index = try fixture.index()
        var cache = MapAnnotationIndex.SelectionCache()
        let wide = MapAnnotationViewport(bounds: MKMapRect(x: fixture.origin.x - 1, y: fixture.origin.y - 1,
                                                          width: 3_300, height: 3_300))
        for _ in 0..<2 {
            XCTAssertNil(index.select(in: wide, points: fixture.points, selectedStart: nil,
                                      selectedMiddle: nil, reusing: &cache))
        }
        let narrow = fixture.viewport(x: 2, y: 2)
        let selection = try XCTUnwrap(index.select(in: narrow, points: fixture.points, selectedStart: nil,
                                                   selectedMiddle: nil, reusing: &cache))
        XCTAssertEqual(selection.overlays, fixture.overlaysUsing(fixture.pointsInside(narrow)))
    }

    func testCandidateSelectionWorkForTenThousandPoints() throws {
        let fixture = Fixture()
        let index = try fixture.index()
        let viewports = (0..<160).map { fixture.viewport(x: 2 + Double($0) * 1.5, y: 2 + Double($0) * 0.7) }
        func run(reusing reuse: Bool) -> (elapsed: Duration, counts: [Int]) {
            var cache = MapAnnotationIndex.SelectionCache()
            let start = ContinuousClock.now
            let counts = viewports.map { viewport in
                if !reuse { cache = MapAnnotationIndex.SelectionCache() }
                return index.select(in: viewport, points: fixture.points, selectedStart: nil,
                                    selectedMiddle: nil, reusing: &cache)?.overlays.count ?? 0
            }
            return (start.duration(to: .now), counts)
        }
        let uncached = run(reusing: false)
        let cached = run(reusing: true)
        XCTAssertEqual(uncached.counts, cached.counts)
        XCTAssertTrue(cached.counts.allSatisfy { $0 > 0 })
        print("MAP_CANDIDATE_WORK frames=\(viewports.count) uncached=\(uncached.elapsed) cached=\(cached.elapsed)")
    }
}

private struct Fixture {
    let origin = MKMapPoint(CLLocationCoordinate2D(latitude: 35.65, longitude: 139.75))
    let points: [MapAnnotationPoint]

    init() {
        let origin = self.origin
        points = (0..<10_000).map { index in
            let projected = MKMapPoint(x: origin.x + Double(index % 100) * 32,
                                       y: origin.y + Double(index / 100) * 32)
            return MapAnnotationPoint(coordinate: GeoPoint(latitude: projected.coordinate.latitude,
                                                           longitude: projected.coordinate.longitude))
        }
    }

    func viewport(x: Double, y: Double) -> MapAnnotationViewport {
        MapAnnotationViewport(bounds: MKMapRect(x: origin.x + x, y: origin.y + y, width: 640, height: 448))
    }

    func index() throws -> MapAnnotationIndex {
        try XCTUnwrap(MapAnnotationIndex(points: points, overlayCount: points.count) {
            let pair = anchors($0)
            return (pair.start, pair.middle)
        })
    }

    func pointsInside(_ viewport: MapAnnotationViewport) -> Set<Int> {
        Set(points.indices.filter { points[$0].mapPoint.map(viewport.contains) == true })
    }

    func overlaysUsing(_ points: Set<Int>) -> [Int] {
        self.points.indices.reversed().filter { index in
            let (start, middle) = anchors(index)
            return points.contains(start) || points.contains(middle)
        }
    }

    private func anchors(_ index: Int) -> (start: Int, middle: Int) {
        (index, index.isMultiple(of: 7) ? min(index + 1, points.count - 1) : index)
    }
}
