import MapKit
import SoundWalkCore
import XCTest

@MainActor
final class ReplayActiveStrokeTests: XCTestCase {
    private let start = Date(timeIntervalSinceReferenceDate: 800_000_000)

    func testForwardAndBackwardFramesKeepAllSamplesAndTheInterpolatedEnd() throws {
        let points = [point(at: 0, longitude: 139), point(at: 10, longitude: 139.001),
                      point(at: 10, longitude: 139.002), point(at: 20, longitude: 139.003)]
        let stroke = ReplayActiveStroke()
        let earlyEnd = coordinate(139.0005)
        let early = try XCTUnwrap(stroke.frame(leg: 0, points: points, at: start + 5, endingAt: earlyEnd, isComplete: false).tail)
        let nextEnd = coordinate(139.0025)
        let next = try XCTUnwrap(stroke.frame(leg: 0, points: points, at: start + 15, endingAt: nextEnd, isComplete: false).tail)
        assertSame(early, as: [coordinate(139), earlyEnd])
        assertSame(next, as: [coordinate(139), coordinate(139.001), coordinate(139.002), nextEnd])
        XCTAssertTrue(stroke.frame(leg: 0, points: points, at: start + 15, endingAt: nextEnd, isComplete: false).tail === next)

        let rewind = try XCTUnwrap(stroke.frame(leg: 0, points: points, at: start + 5, endingAt: earlyEnd, isComplete: false).tail)
        assertSame(rewind, as: [coordinate(139), earlyEnd])
        let complete = try XCTUnwrap(stroke.frame(leg: 0, points: points, at: start + 20,
                                                      endingAt: coordinate(139.003), isComplete: true).tail)
        assertSame(complete, as: points.map(\.coordinate.clCoordinate))
        assertSame(next, as: [coordinate(139), coordinate(139.001), coordinate(139.002), nextEnd])

        let nextLeg = [point(at: 30, longitude: 140), point(at: 45, longitude: 140.001)]
        let other = try XCTUnwrap(stroke.frame(leg: 1, points: nextLeg, at: start + 32,
                                                   endingAt: coordinate(140.0001), isComplete: false).tail)
        assertSame(other, as: [coordinate(140), coordinate(140.0001)])
    }

    func testDateLineUsesTheSameWrappingAsAnOrdinaryMapKitPolyline() throws {
        let stroke = ReplayActiveStroke()
        let points = [point(at: 0, longitude: 179.95), point(at: 30, longitude: -179.98)]
        let closeToDateLine = coordinate(-179.99)
        let partial = try XCTUnwrap(stroke.frame(leg: 0, points: points, at: start + 20,
                                                     endingAt: closeToDateLine, isComplete: false).tail)
        assertSame(partial, as: [coordinate(179.95), closeToDateLine])
        let whole = try XCTUnwrap(stroke.frame(leg: 0, points: points, at: start + 30,
                                                   endingAt: coordinate(-179.98), isComplete: true).tail)
        assertSame(whole, as: points.map(\.coordinate.clCoordinate))
    }

    func testLongStrokeKeepsFinishedChunksAndPreservesJunctionsWhenSeeking() throws {
        let stroke = ReplayActiveStroke()
        let points = (0...768).map { point(at: Double($0), longitude: 139 + Double($0) / 100_000) }
        func position(_ time: Double) -> CLLocationCoordinate2D { coordinate(139 + time / 100_000) }
        func frame(_ time: Double, leg: Int = 0, complete: Bool = false) -> ReplayActiveStroke.Frame {
            stroke.frame(leg: leg, points: points, at: start + time, endingAt: position(time), isComplete: complete)
        }

        let early = frame(255.5)
        XCTAssertTrue(early.completed.isEmpty)
        XCTAssertEqual(early.tail?.pointCount, 257)

        let next = frame(256.5)
        XCTAssertEqual(next.completed.count, 1)
        let firstChunk = try XCTUnwrap(next.completed.first)
        assertSame(firstChunk, as: points[0...256].map(\.coordinate.clCoordinate))
        assertSame(try XCTUnwrap(next.tail), as: [points[256].coordinate.clCoordinate, position(256.5)])

        let advanced = frame(700.5)
        XCTAssertEqual(advanced.completed.count, 2)
        XCTAssertTrue(advanced.completed.first === firstChunk)
        assertSame(advanced.completed[1], as: points[256...512].map(\.coordinate.clCoordinate))
        assertSame(try XCTUnwrap(advanced.tail), as: points[512...700].map(\.coordinate.clCoordinate) + [position(700.5)])

        let rewound = frame(128.5)
        XCTAssertTrue(rewound.completed.isEmpty)
        XCTAssertEqual(rewound.tail?.pointCount, 130)
        let complete = frame(768, complete: true)
        XCTAssertEqual(complete.completed.count, 3)
        XCTAssertTrue(complete.completed.first === firstChunk)
        XCTAssertNil(complete.tail)
        assertSame(complete.completed[2], as: points[512...768].map(\.coordinate.clCoordinate))

        XCTAssertFalse(frame(256.5, leg: 1).completed.first === firstChunk)
    }

    func testDateLineKeepsOnePolylineEvenWithEnoughPointsToSplit() throws {
        let points = (0...600).map { point(at: Double($0), longitude: $0 < 300 ? 179.9 : -179.9) }
        let frame = ReplayActiveStroke().frame(leg: 0, points: points, at: start + 600,
                                               endingAt: coordinate(-179.9), isComplete: true, canSplit: false)
        XCTAssertTrue(frame.completed.isEmpty)
        assertSame(try XCTUnwrap(frame.tail), as: points.map(\.coordinate.clCoordinate))
    }

    private func point(at offset: TimeInterval, longitude: Double) -> TimedCoordinate {
        TimedCoordinate(timestamp: start + offset, coordinate: GeoPoint(coordinate(longitude)))
    }

    private func coordinate(_ longitude: Double) -> CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: 35, longitude: longitude)
    }

    private func assertSame(_ actual: MKPolyline, as coordinates: [CLLocationCoordinate2D],
                            file: StaticString = #filePath, line: UInt = #line) {
        let expected = MKPolyline(coordinates: coordinates, count: coordinates.count)
        XCTAssertEqual(actual.pointCount, expected.pointCount, file: file, line: line)
        XCTAssertTrue(MKMapRectEqualToRect(actual.boundingMapRect, expected.boundingMapRect), file: file, line: line)
        for index in 0..<min(actual.pointCount, expected.pointCount) {
            XCTAssertTrue(MKMapPointEqualToPoint(actual.points()[index], expected.points()[index]), file: file, line: line)
        }
    }
}
