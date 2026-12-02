import MapKit
import SoundWalkCore
import XCTest

@MainActor
final class RecordingTrailStrokeTests: XCTestCase {
    func testFullTrailReusesTheMiddleAndUpdatesBothEndsWithoutChangingTheShape() throws {
        var trail = RecordingTrail(limit: 10, gap: 120)
        for range in [0..<3, 3..<7, 7..<10] {
            trail.endLine()
            for value in range { trail.append(sample(value)) }
        }
        let original = try RecordingTrailStroke.update(trail.segments, reusing: [])
        let middle = try XCTUnwrap(original[1].geometry.makePolyline())

        XCTAssertTrue(trail.append(sample(10)))
        var strokes = try RecordingTrailStroke.update(trail.segments, reusing: original)
        XCTAssertEqual(strokes.map(\.id), original.map(\.id))
        XCTAssertFalse(strokes[0].geometry === original[0].geometry)
        XCTAssertTrue(strokes[1].geometry === original[1].geometry)
        XCTAssertTrue(strokes[1].geometry.makePolyline() === middle)
        XCTAssertFalse(strokes[2].geometry === original[2].geometry)
        XCTAssertEqual(points(of: strokes), expectedPoints(in: trail))

        trail.append(sample(11))
        trail.append(sample(12))
        strokes = try RecordingTrailStroke.update(trail.segments, reusing: strokes)
        XCTAssertEqual(strokes.map(\.id), Array(original.map(\.id).dropFirst()))
        XCTAssertTrue(strokes[0].geometry === original[1].geometry)
        XCTAssertEqual(points(of: strokes), expectedPoints(in: trail))

        trail.append(sample(13))
        strokes = try RecordingTrailStroke.update(trail.segments, reusing: strokes)
        XCTAssertFalse(strokes[0].geometry === original[1].geometry)
        XCTAssertEqual(points(of: strokes), expectedPoints(in: trail))
    }

    func testNewSegmentAndReloadDoNotReuseAnOldLineAtTheSameArrayPosition() throws {
        var trail = RecordingTrail(limit: 10, gap: 120)
        trail.append(sample(0))
        trail.append(sample(1))
        let initial = try RecordingTrailStroke.update(trail.segments, reusing: [])
        trail.endLine()
        trail.append(sample(2))
        let split = try RecordingTrailStroke.update(trail.segments, reusing: initial)
        XCTAssertTrue(split[0].geometry === initial[0].geometry)
        XCTAssertEqual(split[1].geometry.coordinates.count, 1)
        XCTAssertNil(split[1].geometry.makePolyline())

        var reloaded = RecordingTrail(limit: 10, gap: 120)
        reloaded.append(sample(4))
        reloaded.append(sample(5))
        let result = try RecordingTrailStroke.update(reloaded.segments, reusing: split)
        XCTAssertFalse(result[0].geometry === split[0].geometry)
        XCTAssertEqual(points(of: result), expectedPoints(in: reloaded))
    }

    func testStationarySamplesReuseTheStrokeWhileTheRawTrailStillAdvances() throws {
        var trail = RecordingTrail(limit: 5, gap: 120)
        func append(_ time: Int, position: Int) {
            let point = TimedCoordinate(timestamp: sample(time).timestamp, coordinate: sample(position).coordinate)
            trail.append(point)
        }

        for time in 0..<5 { append(time, position: time < 2 ? 0 : 10) }
        let original = try RecordingTrailStroke.update(trail.segments, reusing: [])
        let revision = trail.geometryRevision
        append(5, position: 10)
        XCTAssertEqual(trail.geometryRevision, revision)
        XCTAssertEqual(Array(trail.segments[0].points), [sample(0).coordinate] + Array(repeating: sample(10).coordinate, count: 4))
        let stationary = try RecordingTrailStroke.update(trail.segments, reusing: original)
        XCTAssertTrue(stationary[0].geometry === original[0].geometry)
        XCTAssertEqual(points(of: stationary), expectedPoints(in: trail))

        append(6, position: 10)
        XCTAssertNotEqual(trail.geometryRevision, revision)
        let clipped = try RecordingTrailStroke.update(trail.segments, reusing: stationary)
        XCTAssertFalse(clipped[0].geometry === stationary[0].geometry)
        XCTAssertEqual(points(of: clipped), expectedPoints(in: trail))
    }

    private func sample(_ value: Int) -> TimedCoordinate {
        TimedCoordinate(timestamp: Date(timeIntervalSince1970: Double(value)),
                        coordinate: GeoPoint(latitude: 35.67 + Double(value % 3) * 0.0001,
                                             longitude: 139.77 + Double(value) * 0.0001))
    }

    private func points(of strokes: [RecordingTrailStroke]) -> [[GeoPoint]] {
        strokes.map { $0.geometry.coordinates.map { GeoPoint(latitude: $0.latitude, longitude: $0.longitude) } }
    }

    private func expectedPoints(in trail: RecordingTrail) -> [[GeoPoint]] {
        trail.lines.map { LineSimplifier.simplify(Array($0), toleranceMeters: 2) }
    }
}
